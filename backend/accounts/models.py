"""Parent accounts: marketing-email consent and per-device sign-in tokens.

The parent is Django's built-in User (the Child table already points at it). Their email,
lowercased, is used as the username, so sign-in is by email.
"""
import hashlib
import secrets
import uuid
from datetime import timedelta

from django.conf import settings
from django.db import models
from django.utils import timezone

from .encryption import EncryptedTextField


class ParentProfile(models.Model):
    """What we may email a parent about, and on what basis."""

    class MarketingBasis(models.TextChoices):
        # US: the sign-up screen says signing up means agreeing to emails (ABCmouse-style).
        US_NOTICE = "us_notice", "US notice on sign-up screen"
        # Everywhere else: same notice plus an opt-out box, unticked by default
        # (UK/EU "soft opt-in"). Ticking the box turns marketing emails off.
        OPT_OUT_BOX = "opt_out_box", "Notice with opt-out box"

    user = models.OneToOneField(
        settings.AUTH_USER_MODEL, on_delete=models.CASCADE, related_name="parent_profile"
    )
    # App Store country (ISO 3166 two-letter code) at sign-up; blank if the app didn't know it.
    country = models.CharField(max_length=2, blank=True)
    marketing_emails = models.BooleanField(default=False)
    marketing_basis = models.CharField(max_length=16, choices=MarketingBasis.choices)
    marketing_updated_at = models.DateTimeField(default=timezone.now)
    created = models.DateTimeField(auto_now_add=True)

    def __str__(self):
        return self.user.email


class AuthToken(models.Model):
    """One sign-in token per device, so signing out on the iPad doesn't sign out the iPhone.

    Only a SHA-256 hash of the token is stored; the token itself is shown to the app once,
    when it signs in, and kept in the device's Keychain.
    """

    user = models.ForeignKey(
        settings.AUTH_USER_MODEL, on_delete=models.CASCADE, related_name="auth_tokens"
    )
    key_hash = models.CharField(max_length=64, unique=True)
    device_name = models.CharField(max_length=64, blank=True)
    created = models.DateTimeField(auto_now_add=True)
    last_used = models.DateTimeField(null=True, blank=True)

    @staticmethod
    def hash_key(key: str) -> str:
        return hashlib.sha256(key.encode()).hexdigest()

    @classmethod
    def issue(cls, user, device_name: str = ""):
        """Creates a token for `user` and returns (token row, the plain key to give the app)."""
        key = secrets.token_urlsafe(32)
        token = cls.objects.create(user=user, key_hash=cls.hash_key(key), device_name=device_name[:64])
        return token, key

    def __str__(self):
        return f"{self.user.email} – {self.device_name or 'device'}"


class EmailSignInCode(models.Model):
    """A one-time sign-in sent by email: a 6-digit code (works on any device) and a link.

    Asking for a code works the same whether or not the email has an account; verifying it
    signs the parent in, or creates the account if there wasn't one. Only hashes are stored.
    """

    LIFETIME_MINUTES = 15
    MAX_WRONG_GUESSES = 5

    email = models.EmailField(max_length=150, db_index=True)
    code_hash = models.CharField(max_length=64)
    salt = models.CharField(max_length=32)
    link_hash = models.CharField(max_length=64, unique=True)
    # Choices from the sign-up screen, used only if this creates a new account.
    country = models.CharField(max_length=2, blank=True)
    marketing_opt_out = models.BooleanField(default=False)
    device_name = models.CharField(max_length=64, blank=True)
    created = models.DateTimeField(auto_now_add=True)
    expires_at = models.DateTimeField()
    used_at = models.DateTimeField(null=True, blank=True)
    wrong_guesses = models.PositiveSmallIntegerField(default=0)

    class Meta:
        indexes = [models.Index(fields=["email", "created"])]

    @staticmethod
    def _hash(salt: str, value: str) -> str:
        return hashlib.sha256(f"{salt}:{value}".encode()).hexdigest()

    @classmethod
    def issue(cls, email, country="", marketing_opt_out=False, device_name=""):
        """Creates a code for `email`, retiring any earlier unused ones.
        Returns (row, the 6-digit code, the link token) — the last two go only into the email."""
        now = timezone.now()
        cls.objects.filter(email=email, used_at__isnull=True).update(used_at=now)
        code = f"{secrets.randbelow(10**6):06d}"
        link = secrets.token_urlsafe(32)
        salt = secrets.token_hex(16)
        row = cls.objects.create(
            email=email, code_hash=cls._hash(salt, code), salt=salt,
            link_hash=hashlib.sha256(link.encode()).hexdigest(),
            country=country, marketing_opt_out=marketing_opt_out, device_name=device_name[:64],
            expires_at=now + timedelta(minutes=cls.LIFETIME_MINUTES),
        )
        return row, code, link

    @property
    def usable(self) -> bool:
        return (self.used_at is None and self.expires_at > timezone.now()
                and self.wrong_guesses < self.MAX_WRONG_GUESSES)

    def code_matches(self, code: str) -> bool:
        return secrets.compare_digest(self.code_hash, self._hash(self.salt, code))

    @classmethod
    def find_by_link(cls, link: str):
        return cls.objects.filter(link_hash=hashlib.sha256(link.encode()).hexdigest()).first()

    def __str__(self):
        return f"{self.email} ({'used' if self.used_at else 'open'})"


class AppleSubscription(models.Model):
    """A Beemoo subscription bought through Apple, as last reported by a verified transaction.

    `original_transaction_id` stays the same through renewals and resubscribing in the same
    subscription group, so it identifies the subscription. Every Beemoo account that has used it
    is linked to it (`SubscriptionLink`), and each of them is Premium while it's active (plan doc,
    "Account and subscription model").
    """

    accounts = models.ManyToManyField(settings.AUTH_USER_MODEL, through="SubscriptionLink",
                                      related_name="apple_subscriptions")
    environment = models.CharField(max_length=16)
    original_transaction_id = models.CharField(max_length=64)
    product_id = models.CharField(max_length=128)
    expires_at = models.DateTimeField(null=True, blank=True)
    revoked_at = models.DateTimeField(null=True, blank=True)
    # Apple is retrying a failed payment and the parent keeps access until then (billing grace period).
    grace_expires_at = models.DateTimeField(null=True, blank=True)
    # Apple's signedDate (ms) of the newest transaction applied, so a late, older one can't undo
    # a refund (or a refund reversal).
    status_signed_at = models.BigIntegerField(null=True, blank=True)
    app_transaction_id = models.CharField(max_length=64, blank=True)
    created = models.DateTimeField(auto_now_add=True)
    updated = models.DateTimeField(auto_now=True)

    class Meta:
        constraints = [models.UniqueConstraint(fields=["environment", "original_transaction_id"],
                                               name="one_row_per_apple_subscription")]

    @property
    def active(self) -> bool:
        if self.revoked_at is not None:
            return False
        if self.expires_at is None:
            return True
        now = timezone.now()
        return self.expires_at > now or (self.grace_expires_at is not None and self.grace_expires_at > now)

    def link(self, user) -> "SubscriptionLink":
        """Links `user` to this subscription, or marks an existing link as just used."""
        row, _ = SubscriptionLink.objects.update_or_create(subscription=self, user=user,
                                                           defaults={"last_used": timezone.now()})
        return row

    def most_recent_account(self):
        """The linked account used most recently, or None."""
        row = self.links.select_related("user").order_by("-last_used", "-pk").first()
        return row.user if row else None

    def __str__(self):
        return f"{self.product_id} ({self.environment}) {self.original_transaction_id}"


class SubscriptionLink(models.Model):
    """One Beemoo account using one Apple subscription. `last_used` is when that account last
    recorded the subscription from a device, so the app can point a parent to the account they
    used most recently."""

    subscription = models.ForeignKey(AppleSubscription, on_delete=models.CASCADE, related_name="links")
    user = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE, related_name="subscription_links")
    created = models.DateTimeField(auto_now_add=True)
    last_used = models.DateTimeField(default=timezone.now)

    class Meta:
        constraints = [models.UniqueConstraint(fields=["subscription", "user"], name="one_link_per_account")]

    def __str__(self):
        return f"{self.user} – {self.subscription}"


class AppAccountToken(models.Model):
    """A Beemoo account's purchase tag: a random UUID the app hands to Apple with each purchase
    (StoreKit's `appAccountToken`). Apple signs it into the transaction, so when a purchase reaches
    the server we know which Beemoo account bought it. Only real accounts get one."""

    user = models.OneToOneField(settings.AUTH_USER_MODEL, on_delete=models.CASCADE,
                                related_name="app_account_token")
    token = models.UUIDField(default=uuid.uuid4, unique=True, editable=False)
    created = models.DateTimeField(auto_now_add=True)

    @classmethod
    def for_user(cls, user) -> "AppAccountToken":
        return cls.objects.get_or_create(user=user)[0]

    @classmethod
    def owner_of(cls, value):
        """The user whose tag this is, or None (missing, malformed or unknown)."""
        try:
            token = uuid.UUID(str(value))
        except (ValueError, TypeError, AttributeError):
            return None
        row = cls.objects.select_related("user").filter(token=token).first()
        return row.user if row else None

    def __str__(self):
        return f"{self.token} – {self.user}"


class SignInIdentity(models.Model):
    """A Sign in with Apple (or, later, Google) identity that signs into a parent account.

    `subject` is the provider's permanent id for the person (Apple's `sub`), which stays the
    same even if they change their email or chose "Hide My Email". One identity per provider
    and subject; one account can have several identities.
    """

    class Provider(models.TextChoices):
        APPLE = "apple", "Sign in with Apple"
        GOOGLE = "google", "Google"

    user = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE, related_name="sign_in_identities")
    provider = models.CharField(max_length=16, choices=Provider.choices)
    subject = models.CharField(max_length=255)
    email = models.EmailField(max_length=254, blank=True)
    is_private_email = models.BooleanField(default=False)
    # Sign in with Apple only: Apple's refresh token, kept so it can be revoked when the parent
    # deletes their account (Apple requires it). Empty if the server key isn't set up.
    # Encrypted in the database (accounts/encryption.py); plain text in Python.
    apple_refresh_token = EncryptedTextField(blank=True, default="")
    created = models.DateTimeField(auto_now_add=True)
    last_used = models.DateTimeField(auto_now=True)

    class Meta:
        constraints = [models.UniqueConstraint(fields=["provider", "subject"], name="unique_identity_per_provider")]

    def __str__(self):
        return f"{self.provider}:{self.subject[:8]}… → {self.user_id}"
