"""Tests for moving Apple-account data into a Beemoo account."""
import uuid

from django.contrib.auth import get_user_model
from django.core.cache import cache
from django.test import TestCase, override_settings
from rest_framework.test import APIClient

from accounts import apple_account
from accounts.models import AppleAccount, AppleSubscription, AuthToken
from accounts.tests_apple_account import BUNDLE, FAKE
from accounts.tests_purchases import signed_transaction
from children.models import Trial

User = get_user_model()


def trial(n):
    return {"clientTrialId": str(uuid.UUID(int=n)), "activityId": "s-sound-level-1", "level": 1, "screenId": n,
            "targetWord": "sun", "stimulusType": "word", "firstAttemptOutcome": "correct", "attempts": 1,
            "timestamp": "2026-12-15T20:00:00Z"}


@override_settings(APPLE_ROOT_CERTIFICATES=[FAKE.root_der], APPLE_BUNDLE_ID=BUNDLE, APPLE_ONLINE_CHECKS=False,
                   APPLE_ALLOWED_ENVIRONMENTS=["Production", "Sandbox"], APPLE_APP_APPLE_ID=None)
class LinkHelpers(TestCase):
    """Setup shared with other test files: a subscription family, a real account, linking."""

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

    def apple_family(self, app_id="7001"):
        """A subscription family with no account: child, progress, attempts and a subscription."""
        token = APIClient().post("/api/v1/auth/apple-account/", {"appTransaction": FAKE.sign(app_id)},
                                 format="json").data["token"]
        c = self.as_token(token)
        # Subscription first: without one, the server doesn't keep a family's data.
        c.post("/api/v1/purchases/apple/", {"signedTransaction": signed_transaction()}, format="json")
        c.post("/api/v1/children/import/", {
            "child": {"clientId": self.cid, "name": "Leo", "focusAreas": ["clear-speech"]},
            "progress": [{"sound": "s", "highestUnlockedLevel": 3, "levelAccuracy": {"1": 0.9},
                          "levelTrialCounts": {"1": 20}}],
            "trials": [trial(1), trial(2)]}, format="json")
        return token

    def real_account(self, email="mom@example.com"):
        user = User.objects.create_user(username=email, email=email, password="Sunny-Snake-42")
        _, key = AuthToken.issue(user)
        return user, self.as_token(key)

    def link(self, c, app_id="7001"):
        return c.post("/api/v1/auth/apple-account/link/", {"appTransaction": FAKE.sign(app_id)}, format="json")



class LinkTests(LinkHelpers):
    def test_apple_data_moves_into_the_account(self):
        old_token = self.apple_family()
        mom, c = self.real_account()
        r = self.link(c)
        self.assertEqual(r.status_code, 200, r.content)
        self.assertTrue(r.data["moved"])
        self.assertTrue(r.data["account"]["premium"]["active"])
        kids = c.get("/api/v1/children/").data
        self.assertEqual([k["name"] for k in kids], ["Leo"])
        self.assertEqual(kids[0]["progress"][0]["highestUnlockedLevel"], 3)
        self.assertEqual(Trial.objects.filter(child__user=mom).count(), 2)
        self.assertEqual(AppleAccount.objects.get().user, mom)
        self.assertEqual(AppleSubscription.objects.get().user, mom)
        self.assertFalse(User.objects.filter(username__startswith="apple:").exists())
        self.assertEqual(self.as_token(old_token).get("/api/v1/auth/me/").status_code, 401)

    def test_accounts_own_children_are_kept_alongside(self):
        self.apple_family()
        mom, c = self.real_account()
        c.post("/api/v1/children/", {"clientId": str(uuid.uuid4()), "name": "Mia"}, format="json")
        self.link(c)
        self.assertEqual(sorted(k["name"] for k in c.get("/api/v1/children/").data), ["Leo", "Mia"])

    def test_after_linking_the_apple_account_asks_to_sign_in(self):
        self.apple_family()
        _, c = self.real_account()
        self.link(c)
        r = APIClient().post("/api/v1/auth/apple-account/", {"appTransaction": FAKE.sign("7001")}, format="json")
        self.assertEqual((r.status_code, r.data["linkedAccount"]), (409, "m•••@example.com"))

    def test_apple_account_already_linked_elsewhere_is_refused(self):
        self.apple_family()
        _, mom = self.real_account("mom@example.com")
        self.link(mom)
        _, dad = self.real_account("dad@example.com")
        r = self.link(dad)
        self.assertEqual((r.status_code, r.data["code"]), (409, "linked_to_account"))
        self.assertEqual(r.data["linkedAccount"], "m•••@example.com")

    def test_linking_twice_or_with_no_apple_data_is_fine(self):
        _, c = self.real_account()
        first = self.link(c, app_id="8001")
        self.assertEqual((first.status_code, first.data["moved"]), (200, False))
        self.assertEqual(self.link(c, app_id="8001").status_code, 200)
        self.assertEqual(AppleAccount.objects.count(), 1)

    def test_hidden_user_cannot_link(self):
        token = self.apple_family()
        r = self.link(self.as_token(token))
        self.assertEqual((r.status_code, r.data["code"]), (400, "not_an_account"))
