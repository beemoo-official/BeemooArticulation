"""Tests for recording Apple subscriptions from signed StoreKit transactions."""
import base64
import time

import jwt
from cryptography.hazmat.primitives import serialization
from django.contrib.auth import get_user_model
from django.core.cache import cache
from django.test import TestCase, override_settings
from rest_framework.test import APIClient

from accounts import apple_account
from accounts.models import AppleSubscription, AuthToken
from accounts.tests_apple_account import BUNDLE, FAKE, FakeApple

User = get_user_model()
DAY_MS = 24 * 3600 * 1000


def signed_transaction(fake=FAKE, original="2000000000000001", product="beemoo.premium.monthly",
                       expires_in_days=7, environment="Sandbox", bundle=BUNDLE, **extra):
    now = int(time.time() * 1000)
    payload = {"environment": environment, "bundleId": bundle, "originalTransactionId": original,
               "transactionId": str(int(original) + 1), "productId": product,
               "purchaseDate": now, "originalPurchaseDate": now, "signedDate": now,
               "expiresDate": now + expires_in_days * DAY_MS, "type": "Auto-Renewable Subscription",
               "inAppOwnershipType": "PURCHASED", "quantity": 1, **extra}
    x5c = [base64.b64encode(c.public_bytes(serialization.Encoding.DER)).decode()
           for c in (fake.leaf, fake.inter, fake.root)]
    return jwt.encode(payload, fake.leaf_key, algorithm="ES256", headers={"x5c": x5c})


@override_settings(APPLE_ROOT_CERTIFICATES=[FAKE.root_der], APPLE_BUNDLE_ID=BUNDLE, APPLE_ONLINE_CHECKS=False,
                   APPLE_ALLOWED_ENVIRONMENTS=["Production", "Sandbox"], APPLE_APP_APPLE_ID=None)
class PurchaseTests(TestCase):
    def setUp(self):
        cache.clear()
        apple_account.apple_root_certificates.cache_clear()

    def tearDown(self):
        apple_account.apple_root_certificates.cache_clear()

    def client_for(self, email):
        user = User.objects.create_user(username=email, email=email, password="Sunny-Snake-42")
        _, key = AuthToken.issue(user)
        c = APIClient()
        c.credentials(HTTP_AUTHORIZATION=f"Token {key}")
        return user, c

    def post(self, c, signed):
        return c.post("/api/v1/purchases/apple/", {"signedTransaction": signed}, format="json")

    def test_purchase_is_recorded_and_shows_in_account(self):
        user, c = self.client_for("mom@example.com")
        r = self.post(c, signed_transaction())
        self.assertEqual(r.status_code, 200, r.content)
        self.assertTrue(r.data["premium"]["active"])
        self.assertEqual(r.data["premium"]["productId"], "beemoo.premium.monthly")
        me = c.get("/api/v1/auth/me/").data
        self.assertTrue(me["premium"]["active"])

    def test_sending_again_or_a_renewal_doesnt_duplicate(self):
        user, c = self.client_for("mom@example.com")
        self.post(c, signed_transaction(expires_in_days=7))
        self.post(c, signed_transaction(expires_in_days=7))
        self.post(c, signed_transaction(expires_in_days=37))   # next month's renewal
        self.post(c, signed_transaction(expires_in_days=7))    # an older one arriving late
        self.assertEqual(AppleSubscription.objects.count(), 1)
        sub = AppleSubscription.objects.get()
        self.assertGreater((sub.expires_at.timestamp() - time.time()) / 86400, 30)

    def test_expired_and_refunded_are_not_active(self):
        _, c = self.client_for("a@example.com")
        self.assertFalse(self.post(c, signed_transaction(expires_in_days=-1)).data["premium"]["active"])
        _, c2 = self.client_for("b@example.com")
        refunded = signed_transaction(original="2000000000000009", revocationDate=int(time.time() * 1000))
        self.assertFalse(self.post(c2, refunded).data["premium"]["active"])

    def test_one_subscription_belongs_to_one_account(self):
        _, mom = self.client_for("mom@example.com")
        _, other = self.client_for("other@example.com")
        self.post(mom, signed_transaction())
        r = self.post(other, signed_transaction())
        self.assertEqual((r.status_code, r.data["code"]), (409, "subscription_linked_elsewhere"))
        self.assertEqual(r.data["linkedAccount"], "m•••@example.com")
        self.assertEqual(AppleSubscription.objects.get().user.email, "mom@example.com")

    def test_needs_sign_in(self):
        r = APIClient().post("/api/v1/purchases/apple/", {"signedTransaction": signed_transaction()}, format="json")
        self.assertEqual(r.status_code, 401)

    def test_forged_or_foreign_transactions_refused(self):
        _, c = self.client_for("mom@example.com")
        for bad in [signed_transaction(fake=FakeApple()),            # not signed by "Apple"
                    signed_transaction(bundle="com.example.other"),   # another app
                    "garbage"]:
            r = self.post(c, bad)
            self.assertEqual((r.status_code, r.data["code"]), (400, "invalid_apple_proof"))
        header, _, sig = signed_transaction().split(".")
        tampered = f"{header}.{signed_transaction(product='beemoo.premium.yearly').split('.')[1]}.{sig}"
        self.assertEqual(self.post(c, tampered).status_code, 400)
        self.assertEqual(AppleSubscription.objects.count(), 0)

    def test_production_needs_the_app_id(self):
        _, c = self.client_for("mom@example.com")
        r = self.post(c, signed_transaction(environment="Production"))
        self.assertEqual((r.status_code, r.data["code"]), (503, "not_configured"))


@override_settings(APPLE_ROOT_CERTIFICATES=[FAKE.root_der], APPLE_BUNDLE_ID=BUNDLE, APPLE_ONLINE_CHECKS=False,
                   APPLE_ALLOWED_ENVIRONMENTS=["Production", "Sandbox"], APPLE_APP_APPLE_ID=None)
class PurchaseTagTests(TestCase):
    """A purchase made while signed in to a Beemoo account carries that account's tag
    (Apple's appAccountToken), and the subscription goes to that account."""

    setUp = PurchaseTests.setUp
    tearDown = PurchaseTests.tearDown
    client_for = PurchaseTests.client_for
    post = PurchaseTests.post

    def tag(self, c):
        return c.get("/api/v1/auth/me/").data["appAccountToken"]

    def test_accounts_get_a_lasting_tag(self):
        _, c = self.client_for("mom@example.com")
        first = self.tag(c)
        self.assertEqual(len(first), 36)
        self.assertEqual(self.tag(c), first)
        _, dad = self.client_for("dad@example.com")
        self.assertNotEqual(self.tag(dad), first)

    def test_apple_account_users_get_no_tag(self):
        hidden = User.objects.create_user(username="apple:sandbox:123")
        _, key = AuthToken.issue(hidden)
        c = APIClient()
        c.credentials(HTTP_AUTHORIZATION=f"Token {key}")
        self.assertIsNone(c.get("/api/v1/auth/me/").data["appAccountToken"])

    def test_tagged_purchase_goes_to_the_tagged_account(self):
        mom_user, mom = self.client_for("mom@example.com")
        r = self.post(mom, signed_transaction(appAccountToken=self.tag(mom)))
        self.assertEqual(r.status_code, 200, r.content)
        self.assertEqual(AppleSubscription.objects.get().user, mom_user)

    def test_tagged_purchase_sent_by_someone_else_still_goes_to_the_tagged_account(self):
        mom_user, mom = self.client_for("mom@example.com")
        _, dad = self.client_for("dad@example.com")
        r = self.post(dad, signed_transaction(appAccountToken=self.tag(mom)))
        self.assertEqual(r.status_code, 409, r.content)
        self.assertEqual(r.data["code"], "subscription_linked_elsewhere")
        self.assertEqual(r.data["linkedAccount"], "m•••@example.com")
        self.assertEqual(AppleSubscription.objects.get().user, mom_user)
        self.assertTrue(mom.get("/api/v1/auth/me/").data["premium"]["active"])
        self.assertFalse(dad.get("/api/v1/auth/me/").data["premium"]["active"])

    def test_unknown_or_malformed_tag_goes_to_the_sender(self):
        mom_user, mom = self.client_for("mom@example.com")
        self.post(mom, signed_transaction(original="2000000000000011",
                                          appAccountToken="00000000-0000-4000-8000-000000000000"))
        self.post(mom, signed_transaction(original="2000000000000021", appAccountToken="not-a-uuid"))
        self.assertEqual(AppleSubscription.objects.filter(user=mom_user).count(), 2)

    def test_existing_subscription_is_not_moved_by_a_tag(self):
        mom_user, mom = self.client_for("mom@example.com")
        _, dad = self.client_for("dad@example.com")
        self.post(mom, signed_transaction())
        r = self.post(dad, signed_transaction(expires_in_days=37, appAccountToken=self.tag(dad)))
        self.assertEqual(r.status_code, 409)
        self.assertEqual(AppleSubscription.objects.get().user, mom_user)

    def test_deleting_the_account_removes_its_tag(self):
        from accounts.models import AppAccountToken
        user, c = self.client_for("mom@example.com")
        self.tag(c)
        user.delete()
        self.assertFalse(AppAccountToken.objects.exists())
