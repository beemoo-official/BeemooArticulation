from datetime import timedelta

import logging

from django.conf import settings
from django.contrib.auth import authenticate, get_user_model
from django.db import IntegrityError, transaction
from django.utils import timezone
from rest_framework import permissions, status
from rest_framework.response import Response
from rest_framework.throttling import ScopedRateThrottle
from rest_framework.views import APIView

from .apple_account import AppleNotConfigured, AppleProofError, verify_notification, verify_signed_transaction
from .subscriptions import apply_transaction, from_ms
from .emails import send_sign_in_email
from .models import (AppAccountToken, AppleSubscription, AuthToken, EmailSignInCode, SignInIdentity,
                     SubscriptionLink)
from .serializers import (
    AppleSignInSerializer,
    DeleteAccountSerializer,
    GoogleSignInSerializer,
    AppleTransactionSerializer,
    EmailCodeStartSerializer,
    EmailCodeVerifySerializer,
    EmailLinkVerifySerializer,
    SignInSerializer,
    SignUpSerializer,
    account_payload,
    mask_email,
    premium_payload,
)
from .services import create_parent, find_parent
from . import apple_siwa
from .social import SocialNotConfigured, SocialTokenError, verify_apple_identity_token, verify_google_id_token

User = get_user_model()


logger = logging.getLogger(__name__)


class SignUpView(APIView):
    """POST /api/v1/auth/signup/ — create a parent account and sign this device in."""

    permission_classes = [permissions.AllowAny]
    authentication_classes = []
    throttle_classes = [ScopedRateThrottle]
    throttle_scope = "auth"

    def post(self, request):
        s = SignUpSerializer(data=request.data)
        s.is_valid(raise_exception=True)
        d = s.validated_data
        try:
            with transaction.atomic():
                user = create_parent(d["email"], d["password"], d["country"], d["marketingOptOut"])
                _, key = AuthToken.issue(user, d["deviceName"])
        except IntegrityError:
            # Two sign-ups with the same email at the same moment: the second loses.
            return Response({"email": ["An account with this email already exists."]},
                            status=status.HTTP_400_BAD_REQUEST)
        return Response({"token": key, "account": account_payload(user)}, status=status.HTTP_201_CREATED)


class SignInView(APIView):
    """POST /api/v1/auth/signin/ — email and password; returns a new token for this device."""

    permission_classes = [permissions.AllowAny]
    authentication_classes = []
    throttle_classes = [ScopedRateThrottle]
    throttle_scope = "auth"

    def post(self, request):
        s = SignInSerializer(data=request.data)
        s.is_valid(raise_exception=True)
        d = s.validated_data
        user = authenticate(request, username=d["email"], password=d["password"])
        if user is None:
            # Same answer for an unknown email and a wrong password, so nobody can use
            # this to find out which emails have accounts.
            return Response({"detail": "Email or password is incorrect.", "code": "invalid_credentials"},
                            status=status.HTTP_400_BAD_REQUEST)
        _, key = AuthToken.issue(user, d["deviceName"])
        return Response({"token": key, "account": account_payload(user)})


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


# --- Email sign-in code and link (plan step 11) -------------------------------------------

MAX_CODES_PER_EMAIL_PER_HOUR = 5
CODE_REFUSED = {"detail": "That code isn't right or has expired. Ask for a new one.", "code": "invalid_code"}


class EmailCodeStartView(APIView):
    """POST /api/v1/auth/email/start/ — emails a 6-digit code and a sign-in link.

    Answers the same whether or not the email has an account, so it can't be used to find out
    who has one. Verifying the code signs in, or creates the account if there isn't one.
    """

    permission_classes = [permissions.AllowAny]
    authentication_classes = []
    throttle_classes = [ScopedRateThrottle]
    throttle_scope = "auth"

    def post(self, request):
        s = EmailCodeStartSerializer(data=request.data)
        s.is_valid(raise_exception=True)
        d = s.validated_data
        recent = EmailSignInCode.objects.filter(
            email=d["email"], created__gte=timezone.now() - timedelta(hours=1)).count()
        if recent >= MAX_CODES_PER_EMAIL_PER_HOUR:
            return Response({"detail": "Too many codes asked for. Try again in an hour.", "code": "too_many_codes"},
                            status=status.HTTP_429_TOO_MANY_REQUESTS)
        user = find_parent(d["email"])
        if user is not None and not user.is_active:
            # Act as if sent, but send nothing to a closed account.
            return Response({"sent": True, "expiresInMinutes": EmailSignInCode.LIFETIME_MINUTES})
        _, code, link = EmailSignInCode.issue(d["email"], d["country"], d["marketingOptOut"], d["deviceName"])
        send_sign_in_email(d["email"], code, link)
        return Response({"sent": True, "expiresInMinutes": EmailSignInCode.LIFETIME_MINUTES})


def finish_email_sign_in(row: EmailSignInCode):
    """Uses up the code row and signs in (or creates) the parent. Returns the response."""
    row.used_at = timezone.now()
    row.save(update_fields=["used_at"])
    user = find_parent(row.email)
    created = False
    if user is None:
        try:
            with transaction.atomic():
                user = create_parent(row.email, None, row.country, row.marketing_opt_out)
            created = True
        except IntegrityError:
            user = find_parent(row.email)
    if not user.is_active:
        return Response(CODE_REFUSED, status=status.HTTP_400_BAD_REQUEST)
    _, key = AuthToken.issue(user, row.device_name)
    return Response({"token": key, "account": account_payload(user), "created": created},
                    status=status.HTTP_201_CREATED if created else status.HTTP_200_OK)


class EmailCodeVerifyView(APIView):
    """POST /api/v1/auth/email/verify/ — email + 6-digit code. Five wrong tries retire the code."""

    permission_classes = [permissions.AllowAny]
    authentication_classes = []
    throttle_classes = [ScopedRateThrottle]
    throttle_scope = "auth"

    def post(self, request):
        s = EmailCodeVerifySerializer(data=request.data)
        s.is_valid(raise_exception=True)
        d = s.validated_data
        with transaction.atomic():
            row = (EmailSignInCode.objects.select_for_update()
                   .filter(email=d["email"], used_at__isnull=True).order_by("-created").first())
            if row is None or not row.usable:
                return Response(CODE_REFUSED, status=status.HTTP_400_BAD_REQUEST)
            if not row.code_matches(d["code"]):
                row.wrong_guesses += 1
                row.save(update_fields=["wrong_guesses"])
                return Response(CODE_REFUSED, status=status.HTTP_400_BAD_REQUEST)
            return finish_email_sign_in(row)


class EmailLinkVerifyView(APIView):
    """POST /api/v1/auth/email/link/ — the token from the emailed link, sent by the app when the
    link opens it. Works once and within the same 15 minutes as the code (they're one sign-in)."""

    permission_classes = [permissions.AllowAny]
    authentication_classes = []
    throttle_classes = [ScopedRateThrottle]
    throttle_scope = "auth"

    def post(self, request):
        s = EmailLinkVerifySerializer(data=request.data)
        s.is_valid(raise_exception=True)
        with transaction.atomic():
            found = EmailSignInCode.find_by_link(s.validated_data["token"])
            row = EmailSignInCode.objects.select_for_update().filter(pk=found.pk).first() if found else None
            if row is None or not row.usable:
                return Response(CODE_REFUSED, status=status.HTTP_400_BAD_REQUEST)
            return finish_email_sign_in(row)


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
            user = find_parent(who.email)
            if user is None:
                try:
                    with transaction.atomic():
                        user = create_parent(who.email, None, d["country"], d["marketingOptOut"])
                    created = True
                except IntegrityError:
                    user = find_parent(who.email)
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
            if user.email:
                EmailSignInCode.objects.filter(email__iexact=user.email).delete()
            # Children, progress, attempts, tokens, profile, identities and the links to
            # subscriptions. The subscription records stay, no longer tied to this account.
            user.delete()
        return Response(status=status.HTTP_204_NO_CONTENT)
