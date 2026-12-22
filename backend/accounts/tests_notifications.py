"""Tests for App Store Server Notifications (version 2): Apple telling the server about changes."""
import base64
import time

import jwt
from cryptography.hazmat.primitives import serialization
from django.contrib.auth import get_user_model
from django.core.cache import cache
from django.test import TestCase, override_settings
from rest_framework.test import APIClient

from accounts import apple_account
from accounts.models import AppAccountToken, AppleSubscription, AuthToken
from accounts.testing import BUNDLE, FAKE, FakeApple
from accounts.tests_purchases import DAY_MS, signed_transaction

User = get_user_model()
URL = "/api/v1/purchases/apple/notifications/"


def _sign(payload, fake=FAKE):
    x5c = [base64.b64encode(c.public_bytes(serialization.Encoding.DER)).decode()
           for c in (fake.leaf, fake.inter, fake.root)]
    return jwt.encode(payload, fake.leaf_key, algorithm="ES256", headers={"x5c": x5c})


def renewal_info(original="2000000000000001", fake=FAKE, **extra):
    now = int(time.time() * 1000)
    return _sign({"originalTransactionId": original, "autoRenewProductId": "beemoo.premium.yearly",
                  "productId": "beemoo.premium.yearly", "autoRenewStatus": 1, "signedDate": now,
                  "environment": "Sandbox", **extra}, fake)


def notification(kind, subtype=None, transaction=None, renewal=None, environment="Sandbox",
                 bundle=BUNDLE, fake=FAKE):
    data = {"environment": environment, "bundleId": bundle, "bundleVersion": "1"}
    if transaction:
        data["signedTransactionInfo"] = transaction
    if renewal:
        data["signedRenewalInfo"] = renewal
    payload = {"notificationType": kind, "notificationUUID": "11111111-2222-4333-8444-555555555555",
               "version": "2.0", "signedDate": int(time.time() * 1000), "data": data}
    if subtype:
        payload["subtype"] = subtype
    return _sign(payload, fake)


@override_settings(APPLE_ROOT_CERTIFICATES=[FAKE.root_der], APPLE_BUNDLE_ID=BUNDLE, APPLE_ONLINE_CHECKS=False,
                   APPLE_ALLOWED_ENVIRONMENTS=["Production", "Sandbox"], APPLE_APP_APPLE_ID=None)
class AppleNotificationTests(TestCase):
    def setUp(self):
        cache.clear()
        apple_account.apple_root_certificates.cache_clear()
        self.apple = APIClient()   # Apple: no sign-in

    def tearDown(self):
        apple_account.apple_root_certificates.cache_clear()

    def subscriber(self, email="mom@example.com", **tx):
        user = User.objects.create_user(username=email, email=email)
        _, key = AuthToken.issue(user)
        c = APIClient()
        c.credentials(HTTP_AUTHORIZATION=f"Token {key}")
        r = c.post("/api/v1/purchases/apple/", {"signedTransaction": signed_transaction(**tx)}, format="json")
        self.assertEqual(r.status_code, 200, r.content)
        return user, c

    def send(self, signed):
        return self.apple.post(URL, {"signedPayload": signed}, format="json")

    def premium(self, c):
        return c.get("/api/v1/auth/me/").data["premium"]["active"]

    def test_renewal_extends_the_subscription(self):
        _, c = self.subscriber(expires_in_days=7)
        r = self.send(notification("DID_RENEW", transaction=signed_transaction(expires_in_days=372)))
        self.assertEqual(r.status_code, 200, r.content)
        self.assertEqual(r.data["result"], "updated")
        days = (AppleSubscription.objects.get().expires_at.timestamp() - time.time()) / 86400
        self.assertGreater(days, 360)
        self.assertTrue(self.premium(c))

    def test_expiry_ends_premium(self):
        # Bought a while ago; Apple's EXPIRED carries the last transaction, which ended yesterday.
        _, c = self.subscriber(expires_in_days=-1)
        self.send(notification("EXPIRED", "VOLUNTARY", transaction=signed_transaction(expires_in_days=-1)))
        self.assertFalse(self.premium(c))

    def test_refund_ends_premium_and_a_reversal_restores_it(self):
        _, c = self.subscriber()
        now = int(time.time() * 1000)
        refunded = signed_transaction(revocationDate=now, revocationReason=0, signedDate=now + 1000)
        self.send(notification("REFUND", transaction=refunded))
        self.assertFalse(self.premium(c))
        reversed_ = signed_transaction(signedDate=now + 2000)
        self.send(notification("REFUND_REVERSED", transaction=reversed_))
        self.assertTrue(self.premium(c))

    def test_an_older_message_arriving_late_cant_undo_a_refund(self):
        _, c = self.subscriber()
        now = int(time.time() * 1000)
        self.send(notification("REFUND", transaction=signed_transaction(revocationDate=now, signedDate=now + 5000)))
        late = signed_transaction(signedDate=now + 1000)
        self.send(notification("DID_RENEW", transaction=late))
        self.assertFalse(self.premium(c))

    def test_billing_grace_period_keeps_premium_until_it_ends(self):
        _, c = self.subscriber()
        AppleSubscription.objects.update(expires_at=None)
        now = int(time.time() * 1000)
        lapsed = signed_transaction(expires_in_days=-1)
        grace = renewal_info(gracePeriodExpiresDate=now + 10 * DAY_MS, isInBillingRetryPeriod=True)
        self.send(notification("DID_FAIL_TO_RENEW", "GRACE_PERIOD", transaction=lapsed, renewal=grace))
        self.assertTrue(self.premium(c))
        self.send(notification("GRACE_PERIOD_EXPIRED", transaction=lapsed))
        self.assertFalse(self.premium(c))

    def test_failed_renewal_without_grace_period_ends_premium(self):
        _, c = self.subscriber()
        AppleSubscription.objects.update(expires_at=None)
        self.send(notification("DID_FAIL_TO_RENEW", transaction=signed_transaction(expires_in_days=-1),
                               renewal=renewal_info(isInBillingRetryPeriod=True)))
        self.assertFalse(self.premium(c))

    def test_unrecorded_subscription_with_a_purchase_tag_goes_to_that_account(self):
        user = User.objects.create_user(username="dad@example.com", email="dad@example.com")
        tag = str(AppAccountToken.for_user(user).token)
        r = self.send(notification("SUBSCRIBED", "INITIAL_BUY",
                                   transaction=signed_transaction(original="2000000000000777", appAccountToken=tag)))
        self.assertEqual(r.data["result"], "updated")
        self.assertEqual(list(AppleSubscription.objects.get().accounts.all()), [user])

    def test_unrecorded_subscription_without_a_tag_is_skipped(self):
        r = self.send(notification("SUBSCRIBED", "INITIAL_BUY", transaction=signed_transaction()))
        self.assertEqual(r.status_code, 200)
        self.assertEqual(r.data["result"], "unknown_subscription")
        self.assertFalse(AppleSubscription.objects.exists())

    def test_test_notification_is_accepted(self):
        r = self.send(notification("TEST"))
        self.assertEqual(r.status_code, 200, r.content)
        self.assertEqual(r.data["result"], "nothing_to_update")

    def test_forged_wrong_app_or_missing_payloads_are_refused(self):
        self.subscriber()
        stranger = FakeApple()
        self.assertEqual(self.send(notification("REFUND", fake=stranger,
                                                transaction=signed_transaction(fake=stranger))).status_code, 400)
        self.assertEqual(self.send(notification("REFUND", bundle="com.someone.else",
                                                transaction=signed_transaction())).status_code, 400)
        # A genuine notification can't smuggle in a forged transaction.
        self.assertEqual(self.send(notification("REFUND", transaction=signed_transaction(
            fake=stranger, revocationDate=int(time.time() * 1000)))).status_code, 400)
        self.assertEqual(self.apple.post(URL, {}, format="json").status_code, 400)
        self.assertEqual(self.send("not-a-jwt").status_code, 400)
        self.assertTrue(AppleSubscription.objects.get().active)

    @override_settings(APPLE_ALLOWED_ENVIRONMENTS=["Production"], APPLE_APP_APPLE_ID=6847874124)
    def test_other_environments_are_acknowledged_but_ignored(self):
        r = self.send(notification("DID_RENEW", transaction=signed_transaction()))
        self.assertEqual(r.status_code, 200)
        self.assertEqual(r.data["result"], "ignored_environment")
