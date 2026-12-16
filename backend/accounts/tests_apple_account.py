"""Tests for keeping a family's data under their Apple account (no Beemoo account needed).

A stand-in certificate chain built here plays the part of Apple's, so the real signature checks
in Apple's App Store Server Library run on every test.
"""
import base64
import datetime
import time
import uuid

import jwt
from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.x509.oid import NameOID
from django.contrib.auth import get_user_model
from django.core.cache import cache
from django.utils import timezone
from django.test import TestCase, override_settings
from rest_framework.test import APIClient

from accounts import apple_account
from accounts.models import AppleAccount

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
    """A root, intermediate and leaf shaped like Apple's, and a way to sign AppTransactions."""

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

    def sign(self, app_transaction_id="7050000000000001", environment="Sandbox", bundle=BUNDLE, **extra):
        payload = {"receiptType": environment, "bundleId": bundle, "appTransactionId": app_transaction_id,
                   "applicationVersion": "1", "originalApplicationVersion": "1",
                   "receiptCreationDate": int(time.time() * 1000), "originalPurchaseDate": int(time.time() * 1000),
                   "signedDate": int(time.time() * 1000), **extra}
        x5c = [base64.b64encode(c.public_bytes(serialization.Encoding.DER)).decode()
               for c in (self.leaf, self.inter, self.root)]
        return jwt.encode(payload, self.leaf_key, algorithm="ES256", headers={"x5c": x5c})


FAKE = FakeApple()


@override_settings(APPLE_ROOT_CERTIFICATES=[FAKE.root_der], APPLE_BUNDLE_ID=BUNDLE, APPLE_ONLINE_CHECKS=False,
                   APPLE_ALLOWED_ENVIRONMENTS=["Production", "Sandbox"], APPLE_APP_APPLE_ID=None)
class AppleAccountTestCase(TestCase):
    def setUp(self):
        cache.clear()
        apple_account.apple_root_certificates.cache_clear()
        self.c = APIClient()

    def tearDown(self):
        apple_account.apple_root_certificates.cache_clear()

    def sign_in(self, signed, device="iPhone"):
        return self.c.post("/api/v1/auth/apple-account/", {"appTransaction": signed, "deviceName": device},
                           format="json")

    def as_token(self, token):
        c = APIClient()
        c.credentials(HTTP_AUTHORIZATION=f"Token {token}")
        return c

    def subscribe(self, token, original="2000000000000001", **extra):
        """Records a subscription for this sign-in (the server keeps a family's data only with one)."""
        from accounts.tests_purchases import signed_transaction
        r = self.as_token(token).post("/api/v1/purchases/apple/",
                                      {"signedTransaction": signed_transaction(original=original, **extra)},
                                      format="json")
        self.assertEqual(r.status_code, 200, r.content)


class SignInTests(AppleAccountTestCase):
    def test_first_time_creates_and_signs_in(self):
        r = self.sign_in(FAKE.sign())
        self.assertEqual(r.status_code, 201, r.content)
        self.assertTrue(r.data["created"])
        self.assertEqual(r.data["account"]["type"], "appleAccount")
        me = self.as_token(r.data["token"]).get("/api/v1/auth/me/")
        self.assertEqual((me.status_code, me.data["type"]), (200, "appleAccount"))
        hidden = AppleAccount.objects.get().user
        self.assertEqual(hidden.email, "")
        self.assertFalse(hidden.has_usable_password())

    def test_new_phone_same_apple_account_gets_the_same_data(self):
        first = self.sign_in(FAKE.sign(), device="old iPhone").data["token"]
        self.subscribe(first)
        self.as_token(first).post("/api/v1/children/", {"name": "Leo"}, format="json")
        again = self.sign_in(FAKE.sign(), device="new iPhone")
        self.assertEqual(again.status_code, 200, again.content)
        self.assertFalse(again.data["created"])
        kids = self.as_token(again.data["token"]).get("/api/v1/children/").data
        self.assertEqual([k["name"] for k in kids], ["Leo"])
        self.assertEqual(AppleAccount.objects.count(), 1)

    def test_different_apple_accounts_never_see_each_other(self):
        a = self.sign_in(FAKE.sign("1111")).data["token"]
        b = self.sign_in(FAKE.sign("2222")).data["token"]
        self.subscribe(a)
        self.subscribe(b, original="2000000000000002")
        self.assertEqual(self.as_token(a).post("/api/v1/children/", {"name": "Leo"}, format="json").status_code, 201)
        self.assertEqual(self.as_token(b).get("/api/v1/children/").data, [])

    def test_children_import_works_for_an_apple_account(self):
        token = self.sign_in(FAKE.sign()).data["token"]
        self.subscribe(token)
        body = {"child": {"clientId": str(uuid.uuid4()), "name": "Mia", "focusAreas": ["clear-speech"]},
                "progress": [{"sound": "s", "highestUnlockedLevel": 2}], "trials": []}
        r = self.as_token(token).post("/api/v1/children/import/", body, format="json")
        self.assertEqual(r.status_code, 201, r.content)

    def test_sandbox_and_production_are_kept_apart(self):
        with self.settings(APPLE_APP_APPLE_ID=123456789):
            self.sign_in(FAKE.sign("3333", environment="Sandbox"))
            self.sign_in(FAKE.sign("3333", environment="Production", appAppleId=123456789))
        self.assertEqual(AppleAccount.objects.count(), 2)


class StorageNeedsSubscriptionTests(AppleAccountTestCase):
    """With no Beemoo account, the server keeps a family's data only while they have a subscription."""

    def family(self):
        return self.sign_in(FAKE.sign()).data["token"]

    def child_body(self):
        return {"child": {"clientId": str(uuid.uuid4()), "name": "Mia", "focusAreas": ["clear-speech"]},
                "progress": [{"sound": "s", "highestUnlockedLevel": 2}], "trials": []}

    def assertNeedsSubscription(self, r):
        self.assertEqual((r.status_code, r.data.get("code")), (403, "subscription_required"), r.content)

    def test_no_subscription_means_nothing_is_saved(self):
        c = self.as_token(self.family())
        self.assertNeedsSubscription(c.post("/api/v1/children/", {"name": "Leo"}, format="json"))
        self.assertNeedsSubscription(c.post("/api/v1/children/import/", self.child_body(), format="json"))
        from children.models import Child
        self.assertFalse(Child.objects.exists())

    def test_expired_or_refunded_subscription_stops_new_saves(self):
        token = self.family()
        self.subscribe(token, expires_in_days=-1)
        self.assertNeedsSubscription(self.as_token(token).post("/api/v1/children/", {"name": "Leo"}, format="json"))
        other = self.sign_in(FAKE.sign("8888")).data["token"]
        import time
        self.subscribe(other, original="2000000000000003", revocationDate=int(time.time() * 1000))
        self.assertNeedsSubscription(self.as_token(other).post("/api/v1/children/", {"name": "Leo"}, format="json"))

    def test_every_kind_of_save_is_checked_but_reading_and_deleting_still_work(self):
        from accounts.models import AppleSubscription
        token = self.family()
        self.subscribe(token)
        c = self.as_token(token)
        kid = c.post("/api/v1/children/", {"name": "Leo"}, format="json").data
        AppleSubscription.objects.update(expires_at=None, revoked_at=timezone.now())   # refunded since
        self.assertNeedsSubscription(c.patch(f"/api/v1/children/{kid['id']}/", {"name": "Leon"}, format="json"))
        self.assertNeedsSubscription(c.post(f"/api/v1/children/{kid['id']}/trials/", {"trials": []}, format="json"))
        self.assertEqual([k["name"] for k in c.get("/api/v1/children/").data], ["Leo"])
        self.assertEqual(c.get(f"/api/v1/children/{kid['id']}/progress/").status_code, 200)
        self.assertEqual(c.delete(f"/api/v1/children/{kid['id']}/").status_code, 204)

    def test_beemoo_accounts_save_without_a_subscription(self):
        from django.contrib.auth import get_user_model
        from accounts.models import AuthToken
        mom = get_user_model().objects.create_user(username="mom@example.com", email="mom@example.com")
        _, key = AuthToken.issue(mom)
        r = self.as_token(key).post("/api/v1/children/", {"name": "Leo"}, format="json")
        self.assertEqual(r.status_code, 201, r.content)


class RefusedProofTests(AppleAccountTestCase):
    def assertRefused(self, r):
        self.assertEqual((r.status_code, r.data.get("code")), (400, "invalid_apple_proof"), r.content)
        self.assertNotIn("token", r.data)
        self.assertEqual(AppleAccount.objects.count(), 0)

    def test_tampered_payload_refused(self):
        header, payload, sig = FAKE.sign("1111").split(".")
        other = FAKE.sign("9999").split(".")[1]
        self.assertRefused(self.sign_in(f"{header}.{other}.{sig}"))

    def test_signed_by_someone_else_refused(self):
        self.assertRefused(self.sign_in(FakeApple().sign()))  # chain doesn't lead to the trusted root

    def test_another_apps_proof_refused(self):
        self.assertRefused(self.sign_in(FAKE.sign(bundle="com.example.other")))

    def test_unsigned_xcode_data_refused_unless_allowed(self):
        unsigned = jwt.encode({"receiptType": "Xcode", "bundleId": BUNDLE, "appTransactionId": "0"},
                              "x" * 32, algorithm="HS256")
        self.assertRefused(self.sign_in(unsigned))
        with self.settings(APPLE_ALLOWED_ENVIRONMENTS=["Sandbox", "Xcode"]):
            self.assertEqual(self.sign_in(unsigned).status_code, 201)

    def test_garbage_and_missing_id_refused(self):
        self.assertRefused(self.sign_in("not-a-jws"))
        self.assertRefused(self.sign_in(FAKE.sign(app_transaction_id=None)))

    def test_production_needs_the_app_id_configured(self):
        r = self.sign_in(FAKE.sign(environment="Production"))
        self.assertEqual((r.status_code, r.data["code"]), (503, "not_configured"))

    def test_production_from_a_different_app_id_refused(self):
        with self.settings(APPLE_APP_APPLE_ID=123456789):
            self.assertRefused(self.sign_in(FAKE.sign(environment="Production", appAppleId=555)))


class LinkedAccountTests(AppleAccountTestCase):
    def test_linked_apple_account_asks_to_sign_in_instead(self):
        self.sign_in(FAKE.sign())
        real = User.objects.create_user(username="anthony@example.com", email="anthony@example.com",
                                        password="Sunny-Snake-42")
        AppleAccount.objects.update(user=real)
        r = self.sign_in(FAKE.sign())
        self.assertEqual((r.status_code, r.data["code"]), (409, "linked_to_account"), r.content)
        self.assertEqual(r.data["linkedAccount"], "a•••@example.com")
        self.assertNotIn("token", r.data)
