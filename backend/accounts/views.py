from datetime import timedelta

import logging

from django.conf import settings
from django.contrib.auth import get_user_model
from django.contrib.auth.hashers import make_password
import hashlib
import secrets

from django.db import IntegrityError, connection, transaction
from django.utils import timezone
from rest_framework import permissions, status
from rest_framework.response import Response
from rest_framework.throttling import ScopedRateThrottle
from rest_framework.views import APIView

from .apple_account import AppleNotConfigured, AppleProofError, verify_notification, verify_signed_transaction
from .subscriptions import apply_transaction, from_ms
from .emails import (send_account_closed_email, send_account_exists_email, send_code_email,
                     send_no_account_email)
from .models import (AppAccountToken, AppleSubscription, AuthCounter, AuthToken, EmailSignInCode, SignInIdentity,
                     SubscriptionLink)
from .serializers import (
    AppleSignInSerializer,
    DeleteAccountSerializer,
    GoogleSignInSerializer,
    AppleTransactionSerializer,
    EmailCodeVerifySerializer,
    EmailOnlySerializer,
    EmailSignUpSerializer,
    PasswordResetSerializer,
    SignUpConfirmSerializer,
    SignInSerializer,
    account_payload,
    mask_email,
    normalize_email,
    valid_email,
    premium_payload,
)
from .services import create_parent, find_parent
from . import apple_siwa
from .social import SocialNotConfigured, SocialTokenError, verify_apple_identity_token, verify_google_id_token

User = get_user_model()


logger = logging.getLogger(__name__)


# --- Email accounts: password, or a 6-digit code (roadmap 2, steps L1, L2, L6, L10, L11) ---------
#
# Apple and Google sign in, or create the account, from any screen (views further down). An email
# account has a password and a confirmed email: it's created only when the code emailed at sign-up
# is entered, on the phone that started the sign-up. Logging in takes the password or an emailed
# code. Every endpoint that emails something gives the same answer whatever the email, and does
# roughly the same work (one password hash at sign-up, one email in every case), so none of them
# tells a stranger who has an account; the email itself says what happened (a code, or a notice).

SENT = {"sent": True, "expiresInMinutes": EmailSignInCode.LIFETIME_MINUTES}
CODE_REFUSED = {"detail": "That code isn't right or has expired. Ask for a new one.", "code": "invalid_code"}
WRONG_LOGIN = {"detail": "That email or password isn't right.", "code": "invalid_credentials"}
EMAIL_FAILED = {"detail": "We couldn't send the email just now. Try again in a moment.", "code": "email_failed"}
TOO_MANY_EMAILS = {"detail": "Too many emails asked for. Try again in an hour.", "code": "too_many_codes"}
TOO_MANY_TRIES = {"detail": "Too many tries. Wait a few minutes and try again.", "code": "too_many_tries"}

MAX_EMAILS_PER_ADDRESS_PER_HOUR = 5
MAX_PASSWORD_FAILURES = 10           # per email, then a wait
PASSWORD_FAILURE_WINDOW = 15 * 60    # seconds


def _counter_key(kind: str, email: str) -> str:
    """A fixed-length key: any length of email fits, and the raw address isn't stored."""
    return f"{kind}:{hashlib.sha256(email.encode()).hexdigest()}"


def _emails_key(email):
    return _counter_key("emails", email)


def _password_failures_key(email):
    return _counter_key("password-attempts", email)


def _email_allowed(email: str) -> bool:
    """At most five emails an hour to one address, whatever they are (codes or notices)."""
    return AuthCounter.bump(_emails_key(email), 3600) <= MAX_EMAILS_PER_ADDRESS_PER_HOUR


def _one_at_a_time(email: str):
    """Inside a transaction: waits for this email's turn and holds it until the transaction ends
    (a PostgreSQL advisory lock). Every email sign-in request (sign up, codes, password, reset) and
    account deletion takes the turn first, before any row lock or counter, so two of them can never
    wait on each other (a deadlock) and none can slip in between another's check and change. Never
    held while an email is being sent. Apple and Google sign-in don't take it yet (roadmap step L7)."""
    if connection.vendor != "postgresql":
        return   # SQLite (local fallback) runs one write at a time anyway
    number = int.from_bytes(hashlib.sha256(email.encode()).digest()[:8], "big", signed=True)
    with connection.cursor() as c:
        c.execute("SELECT pg_advisory_xact_lock(%s)", [number])


def _deliver_code(row, code, deliver_to: str) -> Response:
    """Sends a code issued under `row.email`'s turn, to the account's own address. It starts
    working (and replaces older ones) only once the email has gone out; if sending fails, the code
    the parent already has keeps working."""
    try:
        send_code_email(deliver_to, code, row.purpose)
    except Exception:
        logger.exception("Couldn't send a %s code", row.purpose)
        EmailSignInCode.objects.filter(pk=row.pk).delete()
        return Response(EMAIL_FAILED, status=status.HTTP_503_SERVICE_UNAVAILABLE)
    with transaction.atomic():
        _one_at_a_time(row.email)
        row.mark_sent()
    return Response(SENT)


def _send_notice(send, email: str) -> Response:
    try:
        send(email)
    except Exception:
        logger.exception("Couldn't send a sign-in notice")
        return Response(EMAIL_FAILED, status=status.HTTP_503_SERVICE_UNAVAILABLE)
    return Response(SENT)


class EmailAuthView(APIView):
    permission_classes = [permissions.AllowAny]
    authentication_classes = []
    throttle_classes = [ScopedRateThrottle]
    throttle_scope = "auth"


class EmailSignUpView(EmailAuthView):
    """POST /api/v1/auth/email/signup/ — email + password (+ country, marketing choice). Emails a
    code to confirm the address and answers with a `signupId` for this phone; the account is
    created when the code and that id come back (/auth/email/signup/confirm/). If the email already
    has an account, it gets a note saying so instead, and the answer here looks the same."""

    def post(self, request):
        s = EmailSignUpSerializer(data=request.data)
        s.is_valid(raise_exception=True)
        d = s.validated_data
        signup_id = secrets.token_urlsafe(32)
        password_hash = make_password(d["password"])   # always, so every case takes about as long
        with transaction.atomic():
            _one_at_a_time(d["email"])
            if not _email_allowed(d["email"]):
                return Response(TOO_MANY_EMAILS, status=status.HTTP_429_TOO_MANY_REQUESTS)
            user = find_parent(d["email"])
            if user is None:
                row, code = EmailSignInCode.issue(
                    d["email"], EmailSignInCode.Purpose.SIGN_UP, signup_id=signup_id,
                    password_hash=password_hash, country=d["country"],
                    marketing_opt_out=d["marketingOptOut"], device_name=d["deviceName"])
        if user is None:
            r = _deliver_code(row, code, d["email"])
        else:
            notice = send_account_exists_email if user.is_active else send_account_closed_email
            r = _send_notice(notice, user.email)
        if r.status_code == 200:
            r.data = {**SENT, "signupId": signup_id}
        return r


class EmailCodeStartView(EmailAuthView):
    """POST /api/v1/auth/email/start/ — Log in, "Email me a code". Emails a code if the email has
    an account, otherwise a note saying there isn't one (never creates one)."""

    purpose = EmailSignInCode.Purpose.LOG_IN

    def post(self, request):
        s = EmailOnlySerializer(data=request.data)
        s.is_valid(raise_exception=True)
        d = s.validated_data
        with transaction.atomic():
            _one_at_a_time(d["email"])
            if not _email_allowed(d["email"]):
                return Response(TOO_MANY_EMAILS, status=status.HTTP_429_TOO_MANY_REQUESTS)
            user = find_parent(d["email"])
            if user is not None and user.is_active:
                row, code = EmailSignInCode.issue(d["email"], self.purpose, device_name=d["deviceName"])
        if user is None:
            return _send_notice(send_no_account_email, d["email"])
        if not user.is_active:
            return _send_notice(send_account_closed_email, user.email)
        return _deliver_code(row, code, user.email)   # to the account's own address


class PasswordResetStartView(EmailCodeStartView):
    """POST /api/v1/auth/password/reset/ — Forgot password. Emails a code if the email has an
    account, otherwise a note saying there isn't one."""

    purpose = EmailSignInCode.Purpose.RESET


def _use_code(email: str, code: str, purpose: str, signup_id: str = "") -> EmailSignInCode | None:
    """The code row `code` opens, or None. Call inside a transaction, after _one_at_a_time(email)
    and locking the account if there is one (find_parent(lock=True)).
    Log in and reset: the newest sent code of that purpose. Sign up: the one for this `signup_id`.
    A wrong code counts as a guess; five retire it."""
    rows = EmailSignInCode.objects.select_for_update().filter(
        email=email, purpose=purpose, used_at__isnull=True, sent_at__isnull=False)
    if purpose == EmailSignInCode.Purpose.SIGN_UP:
        rows = rows.filter(signup_hash=EmailSignInCode.hash_signup_id(signup_id))
    row = rows.order_by("-created", "-pk").first()
    if row is None or not row.usable:
        return None
    if not row.code_matches(code):
        row.wrong_guess()
        return None
    return row


def _signed_in(user, device_name, created=None):
    """The answer for a successful sign-in. Call inside the transaction that checked the sign-in."""
    _, key = AuthToken.issue(user, device_name)
    body = {"token": key, "account": account_payload(user)}
    if created is None:
        return Response(body)
    body["created"] = created
    return Response(body, status=status.HTTP_201_CREATED if created else status.HTTP_200_OK)


class EmailCodeVerifyView(EmailAuthView):
    """POST /api/v1/auth/email/verify/ — Log in with the emailed code (email + 6 digits). Only log-in
    codes work here, so this never creates an account."""

    def post(self, request):
        s = EmailCodeVerifySerializer(data=request.data)
        s.is_valid(raise_exception=True)
        d = s.validated_data
        with transaction.atomic():
            _one_at_a_time(d["email"])
            user = find_parent(d["email"], lock=True)
            if user is None or not user.is_active:
                return Response(CODE_REFUSED, status=status.HTTP_400_BAD_REQUEST)
            row = _use_code(d["email"], d["code"], EmailSignInCode.Purpose.LOG_IN)
            if row is None:
                return Response(CODE_REFUSED, status=status.HTTP_400_BAD_REQUEST)
            row.use()
            return _signed_in(user, row.device_name, created=False)


class SignUpConfirmView(EmailAuthView):
    """POST /api/v1/auth/email/signup/confirm/ — email, the emailed code and the `signupId` from
    /auth/email/signup/. Creates the account with the password chosen on this phone."""

    def post(self, request):
        s = SignUpConfirmSerializer(data=request.data)
        s.is_valid(raise_exception=True)
        d = s.validated_data
        with transaction.atomic():
            _one_at_a_time(d["email"])
            user = find_parent(d["email"], lock=True)   # made meanwhile with Apple or Google?
            row = _use_code(d["email"], d["code"], EmailSignInCode.Purpose.SIGN_UP, d["signupId"])
            if row is None:
                return Response(CODE_REFUSED, status=status.HTTP_400_BAD_REQUEST)
            password_hash = row.password_hash
            row.use()
            created = False
            if user is None:
                try:
                    with transaction.atomic():
                        user = create_parent(row.email, None, row.country, row.marketing_opt_out)
                        user.password = password_hash
                        user.save(update_fields=["password"])
                    created = True
                except IntegrityError:
                    user = find_parent(row.email, lock=True)   # made a moment ago
            # Other sign-ups for this email can't be used any more: the account exists now.
            EmailSignInCode.objects.filter(email=row.email, purpose=EmailSignInCode.Purpose.SIGN_UP,
                                           used_at__isnull=True).update(used_at=timezone.now(), password_hash="")
            # An account made meanwhile (with Apple or Google): the code proved the email, so sign
            # in to it; its password is left as it is.
            if user is None or not user.is_active:
                return Response(CODE_REFUSED, status=status.HTTP_400_BAD_REQUEST)
            return _signed_in(user, row.device_name, created=created)


class SignInView(EmailAuthView):
    """POST /api/v1/auth/signin/ — Log in with email and password. The same answer for a wrong
    password and an unknown email; after ten tries for one email in 15 minutes, a wait.

    Each try is counted before the password is checked, so tries at the same moment can't get past
    the limit; a successful one clears the count. The check runs with the account locked, so a
    password reset can't land between checking the old password and signing in with it."""

    def post(self, request):
        s = SignInSerializer(data=request.data)
        s.is_valid(raise_exception=True)
        d = s.validated_data
        attempts_key = _password_failures_key(d["email"])
        with transaction.atomic():
            _one_at_a_time(d["email"])   # known and unknown emails wait alike
            if AuthCounter.bump(attempts_key, PASSWORD_FAILURE_WINDOW) > MAX_PASSWORD_FAILURES:
                return Response(TOO_MANY_TRIES, status=status.HTTP_429_TOO_MANY_REQUESTS)
            user = find_parent(d["email"], lock=True)
            if user is None:
                make_password(d["password"])   # the same work as a real check, so the answer takes as long
                ok = False
            else:
                ok = user.check_password(d["password"]) and user.is_active   # may update an old hash, under the lock
            if not ok:
                return Response(WRONG_LOGIN, status=status.HTTP_400_BAD_REQUEST)
            AuthCounter.clear(attempts_key)
            return _signed_in(user, d["deviceName"])


class PasswordResetConfirmView(EmailAuthView):
    """POST /api/v1/auth/password/reset/confirm/ — the emailed code and a new password. Sets it,
    signs out every other device (a reset may mean someone else had the old password), and signs
    this device in. Also how an account made with Apple, Google or a code gets a password."""

    def post(self, request):
        s = PasswordResetSerializer(data=request.data)
        s.is_valid(raise_exception=True)
        d = s.validated_data
        with transaction.atomic():
            _one_at_a_time(d["email"])
            user = find_parent(d["email"], lock=True)
            if user is None or not user.is_active:
                return Response(CODE_REFUSED, status=status.HTTP_400_BAD_REQUEST)
            row = _use_code(d["email"], d["code"], EmailSignInCode.Purpose.RESET)
            if row is None:
                return Response(CODE_REFUSED, status=status.HTTP_400_BAD_REQUEST)
            row.use()
            user.set_password(d["password"])
            user.save(update_fields=["password"])
            AuthToken.objects.filter(user=user).delete()
            EmailSignInCode.retire_all(row.email)
            AuthCounter.clear(_password_failures_key(row.email))
            return _signed_in(user, d["deviceName"])


class SignOutView(APIView):
    """POST /api/v1/auth/signout/ — deletes this device's token; other devices stay signed in."""

    permission_classes = [permissions.IsAuthenticated]

    def post(self, request):
        if isinstance(request.auth, AuthToken):
            request.auth.delete()
        return Response(status=status.HTTP_204_NO_CONTENT)


class MeView(APIView):
    """GET /api/v1/auth/me/ — the signed-in parent; 401 if the token is missing or dead."""

    permission_classes = [permissions.IsAuthenticated]

    def get(self, request):
        return Response(account_payload(request.user))


# --- Apple in-app purchases ---------------------------------------------------------------

class ApplePurchaseView(APIView):
    """POST /api/v1/purchases/apple/ — the app sends a signed StoreKit transaction after a purchase,
    renewal, restore or sign-in. The server checks Apple's signature, records the subscription and
    links it to the signed-in account. One subscription can be used by several accounts (plan doc,
    "Account and subscription model"); each of them is Premium while it's active.

    A purchase made while signed in to a Beemoo account carries that account's tag
    (`appAccountToken`, signed by Apple). A new subscription is also linked to the tagged account,
    so it stays Premium even if the proof first reaches the server from another account's device.
    """

    permission_classes = [permissions.IsAuthenticated]
    throttle_classes = [ScopedRateThrottle]
    throttle_scope = "auth"

    def post(self, request):
        s = AppleTransactionSerializer(data=request.data)
        s.is_valid(raise_exception=True)
        try:
            environment, t = verify_signed_transaction(s.validated_data["signedTransaction"])
        except AppleNotConfigured:
            return Response({"detail": "The server isn't set up for App Store purchases yet.", "code": "not_configured"},
                            status=status.HTTP_503_SERVICE_UNAVAILABLE)
        except AppleProofError:
            return Response({"detail": "Apple's proof couldn't be checked.", "code": "invalid_apple_proof"},
                            status=status.HTTP_400_BAD_REQUEST)

        with transaction.atomic():
            sub = (AppleSubscription.objects.select_for_update()
                   .filter(environment=environment, original_transaction_id=t.originalTransactionId).first())
            is_new = sub is None
            if is_new:
                sub = AppleSubscription(environment=environment, original_transaction_id=t.originalTransactionId)
            apply_transaction(sub, t)
            sub.save()
            if is_new:
                tagged = AppAccountToken.owner_of(getattr(t, "appAccountToken", None))
                if tagged is not None and tagged != request.user:
                    sub.link(tagged)
            sub.link(request.user)   # last, so the signed-in account counts as the most recent
        return Response({"premium": premium_payload(request.user)})


class AppleSubscriptionAccountView(APIView):
    """POST /api/v1/purchases/apple/account/ — "does this subscription already have a Beemoo
    account?" Asked by a device whose Apple ID pays and where nobody is signed in, before it shows
    the account screens (plan doc, rule 3, the pointer screen). Needs Apple's signed proof of the
    subscription, not a sign-in, and answers only with the masked email of the account that used
    it most recently, or null.
    """

    permission_classes = [permissions.AllowAny]
    throttle_classes = [ScopedRateThrottle]
    throttle_scope = "auth"

    def post(self, request):
        s = AppleTransactionSerializer(data=request.data)
        s.is_valid(raise_exception=True)
        try:
            environment, t = verify_signed_transaction(s.validated_data["signedTransaction"])
        except AppleNotConfigured:
            return Response({"detail": "The server isn't set up for App Store purchases yet.", "code": "not_configured"},
                            status=status.HTTP_503_SERVICE_UNAVAILABLE)
        except AppleProofError:
            return Response({"detail": "Apple's proof couldn't be checked.", "code": "invalid_apple_proof"},
                            status=status.HTTP_400_BAD_REQUEST)
        link = (SubscriptionLink.objects.select_related("user")
                .filter(subscription__environment=environment,
                        subscription__original_transaction_id=t.originalTransactionId)
                .exclude(user__email="").order_by("-last_used", "-pk").first())
        return Response({"account": mask_email(link.user.email) if link else None})


# Notification types after which no grace period applies any more (paid again, ended, refunded).
GRACE_ENDS = {"DID_RENEW", "SUBSCRIBED", "EXPIRED", "GRACE_PERIOD_EXPIRED", "REFUND", "REVOKE"}


class AppleNotificationView(APIView):
    """POST /api/v1/purchases/apple/notifications/ — App Store Server Notifications (version 2).

    Apple calls this whenever a subscription changes (renewal, cancellation running out, billing
    problem, refund, ...), so the server knows without waiting for the app to open. Nothing is
    trusted until Apple's signature is checked. A subscription not recorded yet is filed under the
    Beemoo account whose purchase tag it carries; with no known tag it's skipped (the app sends it
    when it next opens). Any 2xx tells Apple to stop retrying.
    """

    authentication_classes = []
    permission_classes = [permissions.AllowAny]

    def post(self, request):
        signed = request.data.get("signedPayload") if hasattr(request.data, "get") else None
        if not isinstance(signed, str) or not signed:
            return Response({"code": "no_payload"}, status=status.HTTP_400_BAD_REQUEST)
        try:
            environment, n, t, renewal = verify_notification(signed)
        except AppleNotConfigured:
            return Response({"code": "not_configured"}, status=status.HTTP_503_SERVICE_UNAVAILABLE)
        except AppleProofError as e:
            if e.code == "environment_not_allowed":
                return Response({"result": "ignored_environment"})   # not for this server: don't retry
            logger.warning("Refused an App Store notification: %s", e.code)
            return Response({"code": "invalid_apple_proof"}, status=status.HTTP_400_BAD_REQUEST)

        kind, subtype = n.rawNotificationType, n.rawSubtype
        if t is None:
            return Response({"result": "nothing_to_update", "type": kind})
        with transaction.atomic():
            sub = (AppleSubscription.objects.select_for_update()
                   .filter(environment=environment, original_transaction_id=t.originalTransactionId).first())
            owner = None
            if sub is None:
                owner = AppAccountToken.owner_of(getattr(t, "appAccountToken", None))
                if owner is None:
                    return Response({"result": "unknown_subscription", "type": kind})
                sub = AppleSubscription(environment=environment, original_transaction_id=t.originalTransactionId)
            apply_transaction(sub, t)
            if kind == "DID_FAIL_TO_RENEW" and subtype == "GRACE_PERIOD" and renewal is not None:
                sub.grace_expires_at = from_ms(getattr(renewal, "gracePeriodExpiresDate", None))
            elif kind in GRACE_ENDS:
                sub.grace_expires_at = None
            sub.save()
            if owner is not None:
                sub.link(owner)
        return Response({"result": "updated", "type": kind})


class AppleSignInView(APIView):
    """POST /api/v1/auth/apple/ — Sign in with Apple: the identity token and the raw nonce.

    Signs into the account this Apple ID used before. The first time: if a Beemoo account
    already has the same (Apple-verified) email, the Apple ID is added to it; otherwise a new
    account is created with that email (which may be an Apple "Hide My Email" address).
    """

    permission_classes = [permissions.AllowAny]
    authentication_classes = []
    throttle_classes = [ScopedRateThrottle]
    throttle_scope = "auth"

    def post(self, request):
        s = AppleSignInSerializer(data=request.data)
        s.is_valid(raise_exception=True)
        d = s.validated_data
        try:
            who = verify_apple_identity_token(d["identityToken"], d["nonce"])
        except SocialTokenError as e:
            body = {"detail": "Apple sign-in couldn't be checked. Try again.", "code": "apple_token_refused"}
            if settings.DEBUG:
                body["reason"] = str(e)
            return Response(body, status=status.HTTP_400_BAD_REQUEST)
        response = finish_identity_sign_in(SignInIdentity.Provider.APPLE, who, d)
        if response.status_code in (200, 201) and d["authorizationCode"]:
            # Kept so it can be revoked if the parent deletes their account. Never blocks sign-in.
            refresh = apple_siwa.exchange_code(d["authorizationCode"])
            if refresh:
                SignInIdentity.objects.filter(provider=SignInIdentity.Provider.APPLE,
                                              subject=who.subject).update(apple_refresh_token=refresh)
        return response


class GoogleSignInView(APIView):
    """POST /api/v1/auth/google/ — "Continue with Google": Google's ID token and the raw nonce.
    Same rules as Sign in with Apple (same account if the Google email matches one)."""

    permission_classes = [permissions.AllowAny]
    authentication_classes = []
    throttle_classes = [ScopedRateThrottle]
    throttle_scope = "auth"

    def post(self, request):
        s = GoogleSignInSerializer(data=request.data)
        s.is_valid(raise_exception=True)
        d = s.validated_data
        try:
            who = verify_google_id_token(d["idToken"], d["nonce"])
        except SocialNotConfigured:
            return Response({"detail": "Google sign-in isn't set up yet.", "code": "not_configured"},
                            status=status.HTTP_503_SERVICE_UNAVAILABLE)
        except SocialTokenError as e:
            body = {"detail": "Google sign-in couldn't be checked. Try again.", "code": "google_token_refused"}
            if settings.DEBUG:
                body["reason"] = str(e)
            return Response(body, status=status.HTTP_400_BAD_REQUEST)
        if not (who.email and who.email_verified):
            return Response(NO_GOOGLE_EMAIL, status=status.HTTP_400_BAD_REQUEST)
        return finish_identity_sign_in(SignInIdentity.Provider.GOOGLE, who, d)


NO_GOOGLE_EMAIL = {"detail": "Your Google account didn't share a verified email. Use email sign-in instead.",
                   "code": "no_email"}
NO_EMAIL = {"detail": "Your Apple ID didn't share an email address. Use email sign-in instead.", "code": "no_email"}
ACCOUNT_CLOSED = {"detail": "This account is closed.", "code": "account_closed"}
EMAIL_RESERVED = {"detail": "This email can't be used for a Beemoo account. Try a different one.",
                  "code": "email_reserved"}


def finish_identity_sign_in(provider, who, d):
    """Signs in (or creates) the parent for a checked Apple/Google identity."""
    created = False
    with transaction.atomic():
        identity = (SignInIdentity.objects.select_for_update().select_related("user")
                    .filter(provider=provider, subject=who.subject).first())
        if identity is not None:
            user = identity.user
            identity.email = who.email or identity.email
            identity.is_private_email = who.is_private_email
            identity.save(update_fields=["email", "is_private_email", "last_used"])
        else:
            if not who.email or not who.email_verified:
                return Response(NO_EMAIL, status=status.HTTP_400_BAD_REQUEST)
            email = normalize_email(who.email)
            if not valid_email(email):
                return Response(NO_EMAIL, status=status.HTTP_400_BAD_REQUEST)
            user = find_parent(email)
            if user is None:
                try:
                    with transaction.atomic():
                        user = create_parent(email, None, d["country"], d["marketingOptOut"])
                    created = True
                except IntegrityError:
                    user = find_parent(email)
                    if user is None:   # the email is a staff login's username: not for the app
                        return Response(EMAIL_RESERVED, status=status.HTTP_400_BAD_REQUEST)
            try:
                with transaction.atomic():
                    SignInIdentity.objects.create(user=user, provider=provider, subject=who.subject,
                                                  email=who.email, is_private_email=who.is_private_email)
            except IntegrityError:
                # The same Apple ID signing in twice at once: use the one that won.
                user = SignInIdentity.objects.get(provider=provider, subject=who.subject).user
    if not user.is_active:
        return Response(ACCOUNT_CLOSED, status=status.HTTP_403_FORBIDDEN)
    _, key = AuthToken.issue(user, d["deviceName"])
    return Response({"token": key, "account": account_payload(user), "created": created},
                    status=status.HTTP_201_CREATED if created else status.HTTP_200_OK)


class DeleteAccountView(APIView):
    """POST /api/v1/auth/delete-account/ {"confirm": true} — "Delete my account" (Apple 5.1.1(v)).

    Needs a sign-in made in the last 5 minutes (403 `reauthentication_required` otherwise).
    Deletes the signed-in parent's account and everything saved under it: every child with their
    progress and practice attempts, the parent profile and email preferences, sign-ins on every
    device, linked Apple/Google sign-ins (revoking Sign in with Apple with Apple first) and the
    account's links to its subscriptions. Our record of a subscription (Apple's
    transaction number, product and dates) is kept with no account attached, as the privacy policy
    says. The subscription itself is Apple's and keeps running until the parent cancels it.
    """

    permission_classes = [permissions.IsAuthenticated]

    # Deleting is permanent, so it needs a sign-in made just now on this device (plan doc, rule 9):
    # the app signs the parent in again with Apple, Google or an email code, then retries.
    FRESH_SIGN_IN = timedelta(minutes=5)

    def post(self, request):
        DeleteAccountSerializer(data=request.data).is_valid(raise_exception=True)
        token = request.auth
        if not isinstance(token, AuthToken) or timezone.now() - token.created > self.FRESH_SIGN_IN:
            return Response({"detail": "Sign in again to delete your account.",
                             "code": "reauthentication_required"}, status=status.HTTP_403_FORBIDDEN)
        user = request.user
        for identity in user.sign_in_identities.filter(provider=SignInIdentity.Provider.APPLE):
            if identity.apple_refresh_token and not apple_siwa.revoke(identity.apple_refresh_token):
                # Still delete: the parent asked for it. Apple drops the link on its side when
                # the token can no longer be used; logged so it can be retried by hand.
                logger.warning("Couldn't revoke Sign in with Apple for user %s", user.pk)
        with transaction.atomic():
            # The email's turn, then the account row, then its codes: the same order as sign-in.
            _one_at_a_time(user.username)
            user = User.objects.select_for_update().filter(pk=user.pk).first()
            if user is None or not AuthToken.objects.filter(pk=token.pk).exists():
                # Deleted by another request a moment ago, or this sign-in was ended meanwhile
                # (a password reset): nothing left for this request to do.
                return Response(status=status.HTTP_204_NO_CONTENT) if user is None else Response(
                    {"detail": "Sign in again to delete your account.", "code": "reauthentication_required"},
                    status=status.HTTP_403_FORBIDDEN)
            for email in {user.username, user.email.strip().lower()} - {""}:
                EmailSignInCode.objects.filter(email__iexact=email).delete()
                AuthCounter.objects.filter(key__in=[_emails_key(email), _password_failures_key(email)]).delete()
            # Children, progress, attempts, tokens, profile, identities and the links to
            # subscriptions. The subscription records stay, no longer tied to this account.
            user.delete()
        return Response(status=status.HTTP_204_NO_CONTENT)
