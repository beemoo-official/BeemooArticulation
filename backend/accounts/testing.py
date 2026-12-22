"""Shared test helpers: a stand-in for Apple's certificate chain (so the real signature checks in
Apple's App Store Server Library run in every test), and a signed-in parent with a child."""
import datetime
import uuid

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.x509.oid import NameOID
from django.contrib.auth import get_user_model
from django.core.cache import cache
from django.test import TestCase, override_settings
from rest_framework.test import APIClient

from accounts import apple_account
from accounts.models import AuthToken

User = get_user_model()
BUNDLE = "beemoo.BeemooArticulation"
APPLE_LEAF_OID = x509.ObjectIdentifier("1.2.840.113635.100.6.11.1")
APPLE_INTERMEDIATE_OID = x509.ObjectIdentifier("1.2.840.113635.100.6.2.1")


def _cert(subject, issuer_name, key, issuer_key, *, ca, extra_oid=None, issuer_cert=None):
    now = datetime.datetime.now(datetime.timezone.utc)
    b = (x509.CertificateBuilder()
         .subject_name(x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, subject)]))
         .issuer_name(x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, issuer_name)]))
         .public_key(key.public_key())
         .serial_number(x509.random_serial_number())
         .not_valid_before(now - datetime.timedelta(days=1))
         .not_valid_after(now + datetime.timedelta(days=365))
         .add_extension(x509.BasicConstraints(ca=ca, path_length=None), critical=True)
         .add_extension(x509.KeyUsage(digital_signature=not ca, content_commitment=False, key_encipherment=False,
                                      data_encipherment=False, key_agreement=False, key_cert_sign=ca,
                                      crl_sign=ca, encipher_only=False, decipher_only=False), critical=True)
         .add_extension(x509.SubjectKeyIdentifier.from_public_key(key.public_key()), critical=False))
    if issuer_cert is not None:
        b = b.add_extension(x509.AuthorityKeyIdentifier.from_issuer_public_key(issuer_key.public_key()), critical=False)
    if extra_oid is not None:
        b = b.add_extension(x509.UnrecognizedExtension(extra_oid, b"\x05\x00"), critical=False)
    return b.sign(issuer_key, hashes.SHA256())


class FakeApple:
    """A root, intermediate and leaf shaped like Apple's, used to sign test transactions."""

    def __init__(self):
        self.root_key = ec.generate_private_key(ec.SECP256R1())
        self.root = _cert("Test Root", "Test Root", self.root_key, self.root_key, ca=True)
        inter_key = ec.generate_private_key(ec.SECP256R1())
        self.inter = _cert("Test WWDR", "Test Root", inter_key, self.root_key, ca=True,
                           extra_oid=APPLE_INTERMEDIATE_OID, issuer_cert=self.root)
        self.leaf_key = ec.generate_private_key(ec.SECP256R1())
        self.leaf = _cert("Test StoreKit", "Test WWDR", self.leaf_key, inter_key, ca=False,
                          extra_oid=APPLE_LEAF_OID, issuer_cert=self.inter)

    @property
    def root_der(self):
        return self.root.public_bytes(serialization.Encoding.DER)


FAKE = FakeApple()


def trial(n):
    return {"clientTrialId": str(uuid.UUID(int=n)), "activityId": "s-sound-level-1", "level": 1, "screenId": n,
            "targetWord": "sun", "stimulusType": "word", "firstAttemptOutcome": "correct", "attempts": 1,
            "timestamp": "2026-12-15T20:00:00Z"}


@override_settings(APPLE_ROOT_CERTIFICATES=[FAKE.root_der], APPLE_BUNDLE_ID=BUNDLE, APPLE_ONLINE_CHECKS=False,
                   APPLE_ALLOWED_ENVIRONMENTS=["Production", "Sandbox"], APPLE_APP_APPLE_ID=None)
class AccountTestCase(TestCase):
    """A Beemoo account signed in on a test client, and a family set up under it."""

    def setUp(self):
        cache.clear()
        apple_account.apple_root_certificates.cache_clear()
        self.cid = str(uuid.uuid4())

    def tearDown(self):
        apple_account.apple_root_certificates.cache_clear()

    def as_token(self, token):
        c = APIClient()
        c.credentials(HTTP_AUTHORIZATION=f"Token {token}")
        return c

    def real_account(self, email="mom@example.com"):
        user = User.objects.create_user(username=email, email=email, password="Sunny-Snake-42")
        _, key = AuthToken.issue(user)
        return user, self.as_token(key)

    def subscribed_family(self, c):
        """The signed-in account records a subscription and saves a child with progress and two attempts."""
        from accounts.tests_purchases import signed_transaction
        c.post("/api/v1/purchases/apple/", {"signedTransaction": signed_transaction()}, format="json")
        c.post("/api/v1/children/import/", {
            "child": {"clientId": self.cid, "name": "Leo", "focusAreas": ["clear-speech"]},
            "progress": [{"sound": "s", "highestUnlockedLevel": 3, "levelAccuracy": {"1": 0.9},
                          "levelTrialCounts": {"1": 20}}],
            "trials": [trial(1), trial(2)]}, format="json")
