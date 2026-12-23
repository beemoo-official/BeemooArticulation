import unicodedata

from django.contrib.auth import get_user_model
from django.contrib.auth.password_validation import validate_password
from django.core.exceptions import ValidationError as DjangoValidationError
from django.core.validators import EmailValidator
from rest_framework import serializers

User = get_user_model()

# Django's username column is 150 characters; real emails are far shorter.
MAX_EMAIL_LENGTH = 150


def normalize_email(value: str) -> str:
    """The one form of an email used everywhere: account usernames, codes, counters, look-ups.
    NFKC first, because that's what Django does to usernames (so the two always agree)."""
    return unicodedata.normalize("NFKC", value).strip().lower()


def valid_email(email: str) -> bool:
    """Still a usable address after normalize_email (which can lengthen it, e.g. "ﬁ" → "fi")."""
    try:
        EmailValidator()(email)
    except DjangoValidationError:
        return False
    return len(email) <= MAX_EMAIL_LENGTH


def canonical_email(value: str) -> str:
    """For serializers: normalize, then check the result again."""
    email = normalize_email(value)
    if not valid_email(email):
        raise serializers.ValidationError("Enter a valid email address.")
    return email


def check_password_rules(password: str, email: str):
    """Django's password rules (settings.AUTH_PASSWORD_VALIDATORS): at least 8 characters, not a
    common password, not all numbers, not too close to the email."""
    if not password.strip():
        raise serializers.ValidationError({"password": ["Your password can't be only spaces."]},
                                          code="weak_password")
    try:
        validate_password(password, user=User(username=email, email=email))
    except DjangoValidationError as e:
        raise serializers.ValidationError({"password": list(e.messages)}, code="weak_password")


class EmailSignUpSerializer(serializers.Serializer):
    """Create an account with email and password. Whether the email already has an account is
    never said here (that would tell strangers who uses Beemoo): views.py emails the owner instead."""
    email = serializers.EmailField(max_length=MAX_EMAIL_LENGTH)
    password = serializers.CharField(write_only=True, trim_whitespace=False, max_length=128)
    # App Store country, e.g. "US". Optional: unknown countries get the opt-out-box rule.
    country = serializers.CharField(max_length=2, required=False, allow_blank=True, default="")
    # True when the parent ticked "I'd rather not get emails" (shown outside the US).
    marketingOptOut = serializers.BooleanField(required=False, default=False)
    deviceName = serializers.CharField(max_length=64, required=False, allow_blank=True, default="")

    def validate_email(self, value):
        return canonical_email(value)

    def validate_country(self, value):
        return clean_country(value)

    def validate(self, attrs):
        check_password_rules(attrs["password"], attrs["email"])
        return attrs


def clean_country(value: str) -> str:
    value = value.strip().upper()
    if value and (len(value) != 2 or not value.isalpha()):
        raise serializers.ValidationError("Use a two-letter country code.")
    return value


class EmailOnlySerializer(serializers.Serializer):
    """Log in with a code, or Forgot password: just the email (and the device's name)."""
    email = serializers.EmailField(max_length=MAX_EMAIL_LENGTH)
    deviceName = serializers.CharField(max_length=64, required=False, allow_blank=True, default="")

    def validate_email(self, value):
        return canonical_email(value)


class AppleSignInSerializer(serializers.Serializer):
    identityToken = serializers.CharField(max_length=8000)
    nonce = serializers.CharField(min_length=16, max_length=128)
    # Apple's one-time code (Sign in with Apple only): swapped for a refresh token we can revoke later.
    authorizationCode = serializers.CharField(max_length=2000, required=False, allow_blank=True, default="")
    country = serializers.CharField(max_length=2, required=False, allow_blank=True, default="")
    marketingOptOut = serializers.BooleanField(required=False, default=False)
    deviceName = serializers.CharField(max_length=64, required=False, allow_blank=True, default="")

    def validate_country(self, value):
        return value.upper()


class GoogleSignInSerializer(AppleSignInSerializer):
    identityToken = None
    authorizationCode = None
    idToken = serializers.CharField(max_length=8000)


class EmailCodeVerifySerializer(serializers.Serializer):
    email = serializers.CharField(max_length=254)
    code = serializers.CharField(max_length=12)

    def validate_email(self, value):
        return canonical_email(value)

    def validate_code(self, value):
        digits = "".join(ch for ch in value if not ch.isspace())  # accept "123 456"
        if len(digits) != 6 or not digits.isdigit():
            raise serializers.ValidationError("Enter the 6-digit code.")
        return digits


class SignUpConfirmSerializer(EmailCodeVerifySerializer):
    """Sign up, second step: the emailed code and the id the first step gave this phone."""
    signupId = serializers.CharField(max_length=100)


class PasswordResetSerializer(EmailCodeVerifySerializer):
    """Forgot password, second step: the emailed code and the new password."""
    password = serializers.CharField(write_only=True, trim_whitespace=False, max_length=128)
    deviceName = serializers.CharField(max_length=64, required=False, allow_blank=True, default="")

    def validate(self, attrs):
        check_password_rules(attrs["password"], attrs["email"])
        return attrs


class SignInSerializer(serializers.Serializer):
    email = serializers.CharField(max_length=254)
    password = serializers.CharField(write_only=True, trim_whitespace=False, max_length=128)
    deviceName = serializers.CharField(max_length=64, required=False, allow_blank=True, default="")

    def validate_email(self, value):
        return canonical_email(value)


class AppleTransactionSerializer(serializers.Serializer):
    # StoreKit's Transaction exactly as the App Store signed it (its jwsRepresentation).
    signedTransaction = serializers.CharField(max_length=20000)


def premium_payload(user):
    """The user's best current Apple subscription, or inactive."""
    subs = list(user.apple_subscriptions.all()) if user.pk else []
    active = [s for s in subs if s.active]
    best = max(active or subs, key=lambda s: s.expires_at or s.updated, default=None)
    return {
        "active": bool(active),
        "productId": best.product_id if best else None,
        "expiresAt": best.expires_at if best else None,
    }


def mask_email(email: str) -> str:
    """a•••@gmail.com — enough for a parent to recognise their own address."""
    name, _, domain = email.partition("@")
    return f"{name[:1]}•••@{domain}" if domain else "•••"


def account_payload(user):
    from .models import AppAccountToken
    profile = getattr(user, "parent_profile", None)
    return {
        "type": "account",
        "email": user.email,
        "marketingEmails": bool(profile and profile.marketing_emails),
        "country": profile.country if profile else "",
        "dateJoined": user.date_joined,
        "premium": premium_payload(user),
        # Handed to Apple with each purchase so it comes back signed inside the transaction.
        "appAccountToken": str(AppAccountToken.for_user(user).token),
    }


class DeleteAccountSerializer(serializers.Serializer):
    confirm = serializers.BooleanField()

    def validate_confirm(self, value):
        if value is not True:
            raise serializers.ValidationError("Send confirm: true to delete the account.")
        return value
