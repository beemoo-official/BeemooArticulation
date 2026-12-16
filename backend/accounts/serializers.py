from django.contrib.auth import get_user_model
from django.contrib.auth.password_validation import validate_password
from django.core.exceptions import ValidationError as DjangoValidationError
from rest_framework import serializers

User = get_user_model()

# Django's username column is 150 characters; real emails are far shorter.
MAX_EMAIL_LENGTH = 150


def normalize_email(value: str) -> str:
    return value.strip().lower()


class SignUpSerializer(serializers.Serializer):
    email = serializers.EmailField(max_length=MAX_EMAIL_LENGTH)
    password = serializers.CharField(write_only=True, trim_whitespace=False)
    # App Store country, e.g. "US". Optional: unknown countries get the opt-out-box rule.
    country = serializers.CharField(max_length=2, required=False, allow_blank=True, default="")
    # True when the parent ticked "I'd rather not get emails" (shown outside the US).
    marketingOptOut = serializers.BooleanField(required=False, default=False)
    deviceName = serializers.CharField(max_length=64, required=False, allow_blank=True, default="")

    def validate_email(self, value):
        email = normalize_email(value)
        if User.objects.filter(username__iexact=email).exists() or User.objects.filter(email__iexact=email).exists():
            raise serializers.ValidationError("An account with this email already exists.", code="email_taken")
        return email

    def validate_country(self, value):
        return clean_country(value)

    def validate(self, attrs):
        candidate = User(username=attrs["email"], email=attrs["email"])
        try:
            validate_password(attrs["password"], user=candidate)
        except DjangoValidationError as e:
            raise serializers.ValidationError({"password": list(e.messages)}, code="weak_password")
        return attrs


def clean_country(value: str) -> str:
    value = value.strip().upper()
    if value and (len(value) != 2 or not value.isalpha()):
        raise serializers.ValidationError("Use a two-letter country code.")
    return value


class EmailCodeStartSerializer(serializers.Serializer):
    email = serializers.EmailField(max_length=MAX_EMAIL_LENGTH)
    # Used only if verifying the code creates a new account (same rules as password sign-up).
    country = serializers.CharField(max_length=2, required=False, allow_blank=True, default="")
    marketingOptOut = serializers.BooleanField(required=False, default=False)
    deviceName = serializers.CharField(max_length=64, required=False, allow_blank=True, default="")

    def validate_email(self, value):
        return normalize_email(value)

    def validate_country(self, value):
        return clean_country(value)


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
        return normalize_email(value)

    def validate_code(self, value):
        digits = "".join(ch for ch in value if not ch.isspace())  # accept "123 456"
        if len(digits) != 6 or not digits.isdigit():
            raise serializers.ValidationError("Enter the 6-digit code.")
        return digits


class EmailLinkVerifySerializer(serializers.Serializer):
    token = serializers.CharField(max_length=128)


class SignInSerializer(serializers.Serializer):
    email = serializers.CharField(max_length=254)
    password = serializers.CharField(write_only=True, trim_whitespace=False)
    deviceName = serializers.CharField(max_length=64, required=False, allow_blank=True, default="")

    def validate_email(self, value):
        return normalize_email(value)


class AppleAccountSerializer(serializers.Serializer):
    # StoreKit's AppTransaction, exactly as the App Store signed it (its jwsRepresentation).
    appTransaction = serializers.CharField(max_length=20000)
    deviceName = serializers.CharField(max_length=64, required=False, allow_blank=True, default="")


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
    from .models import AppleAccount
    from .models import AppAccountToken
    profile = getattr(user, "parent_profile", None)
    hidden = user.username.startswith(AppleAccount.HIDDEN_USER_PREFIX)
    return {
        # "account": a Beemoo account with an email. "appleAccount": no Beemoo account yet; the
        # child's data is kept under the parent's Apple account.
        "type": "appleAccount" if hidden else "account",
        "email": user.email,
        "marketingEmails": bool(profile and profile.marketing_emails),
        "country": profile.country if profile else "",
        "dateJoined": user.date_joined,
        "premium": premium_payload(user),
        # Handed to Apple with each purchase so it comes back signed inside the transaction.
        # Only real accounts: an Apple-account family's purchases are already theirs.
        "appAccountToken": None if hidden else str(AppAccountToken.for_user(user).token),
    }


class DeleteAccountSerializer(serializers.Serializer):
    confirm = serializers.BooleanField()

    def validate_confirm(self, value):
        if value is not True:
            raise serializers.ValidationError("Send confirm: true to delete the account.")
        return value
