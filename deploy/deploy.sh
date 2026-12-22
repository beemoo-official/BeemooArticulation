#!/usr/bin/env bash
# Deploys the BEEMOO backend to AWS. Run from the repo root on the Mac:   ./deploy/deploy.sh
#
# Needs: Docker Desktop running, and the AWS command-line tool signed in to the BeeMoo account
# (`aws login`). The first run creates everything (about 20 minutes, most of it AWS creating the
# database) and stops once to ask you to add DNS records in Cloudflare. Later runs only ship a new
# server version (about 5 minutes). Safe to run again if something stops halfway.
set -euo pipefail

STACK=beemoo
REGION=us-east-1
DOMAIN=api.beemoo.com
SIWA_KEY_FILE=backend/secrets/AuthKey_DWQ9F4DQ9K.p8
export AWS_REGION=$REGION AWS_PAGER=""

cd "$(dirname "$0")/.."
say() { printf '\n\033[1m%s\033[0m\n' "$*"; }
output() { aws cloudformation describe-stacks --stack-name $STACK \
             --query "Stacks[0].Outputs[?OutputKey=='$1'].OutputValue" --output text; }

say "Checking the AWS sign-in..."
ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
echo "AWS account $ACCOUNT, region $REGION"
docker info >/dev/null 2>&1 || { echo "Docker isn't running: open Docker Desktop and try again."; exit 1; }

# A first attempt that failed leaves an empty stack AWS won't update: remove it and start again.
STATUS=$(aws cloudformation describe-stacks --stack-name $STACK --query "Stacks[0].StackStatus" --output text 2>/dev/null || true)
if [ "$STATUS" = "ROLLBACK_COMPLETE" ]; then
  say "Removing the earlier attempt that didn't finish..."
  aws cloudformation delete-stack --stack-name $STACK
  aws cloudformation wait stack-delete-complete --stack-name $STACK
fi

# 1. Everything except the server itself (it needs an image first).
if ! aws cloudformation describe-stacks --stack-name $STACK >/dev/null 2>&1; then
  say "Creating the AWS setup (network, database, load balancer, media storage)..."
  aws cloudformation create-stack --stack-name $STACK --template-body file://deploy/beemoo-aws.yaml \
    --capabilities CAPABILITY_IAM --parameters ParameterKey=ImageTag,ParameterValue=none >/dev/null

  say "Waiting for the HTTPS certificate's DNS check..."
  RECORD=""
  for _ in $(seq 1 60); do
    CERT=$(aws acm list-certificates --query "CertificateSummaryList[?DomainName=='$DOMAIN'].CertificateArn | [0]" --output text)
    if [ "$CERT" != "None" ] && [ -n "$CERT" ]; then
      RECORD=$(aws acm describe-certificate --certificate-arn "$CERT" \
        --query "Certificate.DomainValidationOptions[0].ResourceRecord.[Name,Value]" --output text 2>/dev/null || true)
      [ -n "$RECORD" ] && [ "$RECORD" != "None" ] && break
    fi
    sleep 5
  done
  read -r NAME VALUE <<<"$RECORD"
  cat <<MSG

  ┌─ Add this record in Cloudflare (beemoo.com → DNS → Add record) ───────────────
  │  Type:    CNAME
  │  Name:    ${NAME%.beemoo.com.}
  │  Target:  ${VALUE%.}
  │  Proxy:   OFF (grey cloud, "DNS only")
  └──────────────────────────────────────────────────────────────────────────────
  AWS keeps waiting until it sees it (usually a few minutes after you save it).
MSG
  aws cloudformation wait stack-create-complete --stack-name $STACK
  say "AWS setup created."
fi

# 2. Sign in with Apple key (from the Mac's secrets folder straight into Secrets Manager).
if [ -f "$SIWA_KEY_FILE" ]; then
  say "Storing the Sign in with Apple key in Secrets Manager..."
  aws secretsmanager put-secret-value --secret-id "$(output AppleSignInKeySecretArn)" \
    --secret-string "file://$SIWA_KEY_FILE" >/dev/null
fi

# 2b. SendGrid key for sign-in emails (from the Mac's secrets folder, like the Apple key). The
# server refuses to start without working email, so stop here if AWS doesn't have the key yet.
SENDGRID_FILE=backend/secrets/sendgrid-api-key
SENDGRID_SECRET=beemoo/sendgrid-api-key
if [ -f "$SENDGRID_FILE" ]; then
  say "Storing the SendGrid key in Secrets Manager..."
  KEY=$(tr -d '[:space:]' < "$SENDGRID_FILE")
  if aws secretsmanager describe-secret --secret-id $SENDGRID_SECRET >/dev/null 2>&1; then
    aws secretsmanager put-secret-value --secret-id $SENDGRID_SECRET --secret-string "$KEY" >/dev/null
  else
    aws secretsmanager create-secret --name $SENDGRID_SECRET --secret-string "$KEY" \
      --description "beemoo SendGrid API key (Mail Send only), for sign-in emails" >/dev/null
  fi
  unset KEY
elif ! aws secretsmanager describe-secret --secret-id $SENDGRID_SECRET >/dev/null 2>&1; then
  echo "No SendGrid key yet: save it in $SENDGRID_FILE (one line) and run this again."
  exit 1
fi

# 3. Sounds and pictures.
say "Uploading sounds and pictures (only new or changed files)..."
aws s3 sync backend/media "s3://$(output MediaBucketName)/" --only-show-errors \
  --exclude ".DS_Store" --exclude "*/.DS_Store" --cache-control "public, max-age=86400"

# 4. The server image.
TAG=$(date -u +%Y%m%d-%H%M%S)
REPO=$(output ImageRepositoryUri)
say "Building and uploading server version $TAG..."
aws ecr get-login-password | docker login --username AWS --password-stdin "${REPO%%/*}" >/dev/null
docker buildx build --platform linux/amd64 -f backend/Dockerfile.prod -t "$REPO:$TAG" --push backend

# 5. Run it (database migrations run as it starts).
say "Starting server version $TAG..."
aws cloudformation deploy --stack-name $STACK --template-file deploy/beemoo-aws.yaml \
  --capabilities CAPABILITY_IAM --no-fail-on-empty-changeset \
  --parameter-overrides ImageTag="$TAG" DesiredCount=1

say "Checking https://$DOMAIN/healthz ..."
for _ in $(seq 1 30); do
  if curl -fsS "https://$DOMAIN/healthz" 2>/dev/null; then echo; break; fi
  sleep 10
done

cat <<MSG

Done.
  Server:  https://$DOMAIN
  Media:   $(output MediaBaseUrl)
  If $DOMAIN doesn't answer yet: in Cloudflare add a CNAME "api" → $(output LoadBalancerDns)
  (Proxy OFF / grey cloud).
  Server logs: aws logs tail /beemoo/server --follow
MSG
