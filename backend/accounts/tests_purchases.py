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
from accounts.testing import BUNDLE, FAKE, FakeApple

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

    def test_a_second_account_restoring_is_linked_too(self):
        mom_user, mom = self.client_for("mom@example.com")
        other_user, other = self.client_for("other@example.com")
        self.post(mom, signed_transaction())
        r = self.post(other, signed_transaction())
        self.assertEqual(r.status_code, 200, r.content)
        self.assertTrue(r.data["premium"]["active"])
        sub = AppleSubscription.objects.get()
        self.assertEqual(set(sub.accounts.all()), {mom_user, other_user})
        self.assertEqual(sub.most_recent_account(), other_user)
        self.assertTrue(mom.get("/api/v1/auth/me/").data["premium"]["active"])

    def test_a_refund_ends_premium_for_every_linked_account(self):
        _, mom = self.client_for("mom@example.com")
        _, dad = self.client_for("dad@example.com")
        self.post(mom, signed_transaction())
        self.post(dad, signed_transaction())
        self.post(dad, signed_transaction(revocationDate=int(time.time() * 1000), signedDate=int(time.time() * 1000) + 1))
        self.assertFalse(mom.get("/api/v1/auth/me/").data["premium"]["active"])
        self.assertFalse(dad.get("/api/v1/auth/me/").data["premium"]["active"])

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

    def test_tagged_purchase_goes_to_the_tagged_account(self):
        mom_user, mom = self.client_for("mom@example.com")
        r = self.post(mom, signed_transaction(appAccountToken=self.tag(mom)))
        self.assertEqual(r.status_code, 200, r.content)
        self.assertEqual(list(AppleSubscription.objects.get().accounts.all()), [mom_user])

    def test_tagged_purchase_sent_by_someone_else_links_both(self):
        mom_user, mom = self.client_for("mom@example.com")
        dad_user, dad = self.client_for("dad@example.com")
        r = self.post(dad, signed_transaction(appAccountToken=self.tag(mom)))
        self.assertEqual(r.status_code, 200, r.content)
        sub = AppleSubscription.objects.get()
        self.assertEqual(set(sub.accounts.all()), {mom_user, dad_user})
        self.assertEqual(sub.most_recent_account(), dad_user)
        self.assertTrue(mom.get("/api/v1/auth/me/").data["premium"]["active"])
        self.assertTrue(dad.get("/api/v1/auth/me/").data["premium"]["active"])

    def test_unknown_or_malformed_tag_goes_to_the_sender(self):
        mom_user, mom = self.client_for("mom@example.com")
        self.post(mom, signed_transaction(original="2000000000000011",
                                          appAccountToken="00000000-0000-4000-8000-000000000000"))
        self.post(mom, signed_transaction(original="2000000000000021", appAccountToken="not-a-uuid"))
        self.assertEqual(AppleSubscription.objects.filter(accounts=mom_user).count(), 2)

    def test_a_tag_on_a_later_renewal_doesnt_move_anything(self):
        mom_user, mom = self.client_for("mom@example.com")
        dad_user, dad = self.client_for("dad@example.com")
        self.post(mom, signed_transaction())
        r = self.post(dad, signed_transaction(expires_in_days=37, appAccountToken=self.tag(dad)))
        self.assertEqual(r.status_code, 200)
        self.assertEqual(set(AppleSubscription.objects.get().accounts.all()), {mom_user, dad_user})

    def test_deleting_the_account_removes_its_tag(self):
        from accounts.models import AppAccountToken
        user, c = self.client_for("mom@example.com")
        self.tag(c)
        user.delete()
        self.assertFalse(AppAccountToken.objects.exists())


class SubscriptionLinkTests(TestCase):
    """One subscription, many accounts (roadmap R1): links, Premium through any link, and what
    deleting an account leaves behind."""

    def make(self, *emails, original="2000000000000001", expires_in_days=7):
        from datetime import timedelta
        from django.utils import timezone
        sub = AppleSubscription.objects.create(environment="Sandbox", original_transaction_id=original,
                                               product_id="beemoo.premium.yearly",
                                               expires_at=timezone.now() + timedelta(days=expires_in_days))
        users = [User.objects.create_user(username=e, email=e, password="Sunny-Snake-42") for e in emails]
        for u in users:
            sub.link(u)
        return sub, users

    def test_every_linked_account_is_premium(self):
        from accounts.serializers import premium_payload
        sub, (mom, dad) = self.make("mom@example.com", "dad@example.com")
        stranger = User.objects.create_user(username="x@example.com", email="x@example.com")
        self.assertTrue(premium_payload(mom)["active"])
        self.assertTrue(premium_payload(dad)["active"])
        self.assertFalse(premium_payload(stranger)["active"])

    def test_lapsed_subscription_ends_premium_for_every_account(self):
        from accounts.serializers import premium_payload
        _, users = self.make("mom@example.com", "dad@example.com", expires_in_days=-1)
        self.assertFalse(any(premium_payload(u)["active"] for u in users))

    def test_linking_twice_keeps_one_link_and_marks_it_used(self):
        from accounts.models import SubscriptionLink
        sub, (mom, dad) = self.make("mom@example.com", "dad@example.com")
        self.assertEqual(sub.most_recent_account(), dad)
        sub.link(mom)
        self.assertEqual(SubscriptionLink.objects.count(), 2)
        self.assertEqual(sub.most_recent_account(), mom)

    def test_deleting_one_account_keeps_the_subscription_for_the_other(self):
        sub, (mom, dad) = self.make("mom@example.com", "dad@example.com")
        _, key = AuthToken.issue(mom)
        c = APIClient()
        c.credentials(HTTP_AUTHORIZATION=f"Token {key}")
        self.assertEqual(c.post("/api/v1/auth/delete-account/", {"confirm": True}, format="json").status_code, 204)
        self.assertEqual(list(AppleSubscription.objects.get().accounts.all()), [dad])

    def test_deleting_the_last_account_keeps_the_record_with_no_account(self):
        self.make("mom@example.com")
        mom = User.objects.get(email="mom@example.com")
        _, key = AuthToken.issue(mom)
        c = APIClient()
        c.credentials(HTTP_AUTHORIZATION=f"Token {key}")
        c.post("/api/v1/auth/delete-account/", {"confirm": True}, format="json")
        sub = AppleSubscription.objects.get()
        self.assertFalse(sub.links.exists())
        self.assertIsNone(sub.most_recent_account())


@override_settings(APPLE_ROOT_CERTIFICATES=[FAKE.root_der], APPLE_BUNDLE_ID=BUNDLE, APPLE_ONLINE_CHECKS=False,
                   APPLE_ALLOWED_ENVIRONMENTS=["Production", "Sandbox"], APPLE_APP_APPLE_ID=None)
class SubscriptionAccountCheckTests(TestCase):
    """POST /purchases/apple/account/ — which account uses this subscription (roadmap R3)."""

    setUp = PurchaseTests.setUp
    tearDown = PurchaseTests.tearDown
    client_for = PurchaseTests.client_for
    post = PurchaseTests.post

    def ask(self, signed, client=None):
        return (client or APIClient()).post("/api/v1/purchases/apple/account/",
                                            {"signedTransaction": signed}, format="json")

    def test_no_account_yet(self):
        r = self.ask(signed_transaction())
        self.assertEqual((r.status_code, r.data), (200, {"account": None}))

    def test_names_the_account_masked_without_a_sign_in(self):
        _, mom = self.client_for("mom@example.com")
        self.post(mom, signed_transaction())
        r = self.ask(signed_transaction())
        self.assertEqual((r.status_code, r.data), (200, {"account": "m•••@example.com"}))

    def test_names_the_most_recently_used_account(self):
        _, mom = self.client_for("mom@example.com")
        _, dad = self.client_for("dad@example.com")
        self.post(mom, signed_transaction())
        self.post(dad, signed_transaction())
        self.assertEqual(self.ask(signed_transaction()).data["account"], "d•••@example.com")
        self.post(mom, signed_transaction())
        self.assertEqual(self.ask(signed_transaction()).data["account"], "m•••@example.com")

    def test_accounts_without_an_email_are_skipped(self):
        _, mom = self.client_for("mom@example.com")
        self.post(mom, signed_transaction())
        no_email = User.objects.create_user(username="no-email")
        _, key = AuthToken.issue(no_email)
        c = APIClient()
        c.credentials(HTTP_AUTHORIZATION=f"Token {key}")
        self.post(c, signed_transaction())
        self.assertEqual(self.ask(signed_transaction()).data["account"], "m•••@example.com")

    def test_another_subscription_says_nothing_about_this_one(self):
        _, mom = self.client_for("mom@example.com")
        self.post(mom, signed_transaction())
        self.assertIsNone(self.ask(signed_transaction(original="2000000000000777")).data["account"])

    def test_after_the_account_is_deleted_nobody_is_named(self):
        _, mom = self.client_for("mom@example.com")
        self.post(mom, signed_transaction())
        mom.post("/api/v1/auth/delete-account/", {"confirm": True}, format="json")
        self.assertIsNone(self.ask(signed_transaction()).data["account"])

    def test_forged_proof_is_refused_and_reveals_nothing(self):
        _, mom = self.client_for("mom@example.com")
        self.post(mom, signed_transaction())
        r = self.ask(signed_transaction(fake=FakeApple()))
        self.assertEqual((r.status_code, r.data["code"]), (400, "invalid_apple_proof"))
        self.assertNotIn("account", r.data)
        self.assertEqual(self.ask("garbage").status_code, 400)

    def test_is_rate_limited(self):
        codes = [self.ask(signed_transaction()).status_code for _ in range(12)]
        self.assertIn(429, codes)
        self.assertEqual(codes[0], 200)


class NoAccountStorageRemovedTests(TestCase):
    """Roadmap R4: there is no storage without a Beemoo account any more."""

    def test_old_apple_account_addresses_are_gone(self):
        for url in ("/api/v1/auth/apple-account/", "/api/v1/auth/apple-account/link/"):
            self.assertEqual(APIClient().post(url, {}, format="json").status_code, 404, url)

    def test_an_account_saves_without_a_subscription(self):
        user = User.objects.create_user(username="mom@example.com", email="mom@example.com", password="Sunny-Snake-42")
        _, key = AuthToken.issue(user)
        c = APIClient()
        c.credentials(HTTP_AUTHORIZATION=f"Token {key}")
        r = c.post("/api/v1/children/", {"clientId": "6f1c2d3e-0000-4000-8000-000000000001", "name": "Leo"},
                   format="json")
        self.assertEqual(r.status_code, 201, r.content)
