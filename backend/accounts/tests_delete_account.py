"""Tests for "Delete my account" and keeping Sign in with Apple's refresh token to revoke."""
import tempfile
from pathlib import Path
from unittest import mock

from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric import ec
from django.contrib.auth import get_user_model
from django.test import override_settings
from django.utils import timezone
from rest_framework.test import APIClient

from accounts import apple_siwa
from accounts.models import (AppleAccount, AppleSubscription, AuthToken, EmailSignInCode, ParentProfile,
                             SignInIdentity)
from accounts.tests_linking import LinkHelpers
from accounts.tests_sign_in_with_apple import APPLE_KEY, NONCE, apple_token
from children.models import Child, SoundProgress, Trial

User = get_user_model()

# A stand-in for the team's Sign in with Apple key (.p8), written to a temporary file.
SIWA_KEY = ec.generate_private_key(ec.SECP256R1())
SIWA_KEY_FILE = Path(tempfile.mkdtemp()) / "AuthKey_TEST123456.p8"
SIWA_KEY_FILE.write_bytes(SIWA_KEY.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
                                                 serialization.NoEncryption()))
WITH_KEY = override_settings(APPLE_SIWA_KEY_ID="TEST123456", APPLE_TEAM_ID="HN3CBVDN9U",
                             APPLE_SIWA_PRIVATE_KEY_PATH=str(SIWA_KEY_FILE))


class FakeAppleResponse:
    def __init__(self, status, body=None):
        self.status_code, self._body, self.text = status, body or {}, ""

    def json(self):
        return self._body


class DeleteAccountTests(LinkHelpers):
    """Reuses LinkTests' helpers (a subscription family, a real account, linking)."""

    def delete(self, c, confirm=True):
        return c.post("/api/v1/auth/delete-account/", {"confirm": confirm}, format="json")

    def test_deletes_the_account_and_everything_under_it(self):
        self.apple_family()
        mom, c = self.real_account()
        ParentProfile.objects.create(user=mom, country="US")
        self.link(c)                                   # family's child, attempts, subscription → mom
        AuthToken.issue(mom, "iPad")                   # signed in on a second device too
        EmailSignInCode.objects.create(email="mom@example.com", code_hash="x", salt="y", link_hash="z",
                                       expires_at=timezone.now())
        SignInIdentity.objects.create(user=mom, provider="google", subject="g1", email="mom@example.com")
        self.assertEqual(Trial.objects.count(), 2)

        r = self.delete(c)
        self.assertEqual(r.status_code, 204, r.content)
        self.assertFalse(User.objects.filter(pk=mom.pk).exists())
        for model in (Child, SoundProgress, Trial, AuthToken, ParentProfile, SignInIdentity,
                      AppleAccount, AppleSubscription, EmailSignInCode):
            self.assertFalse(model.objects.exists(), model.__name__)
        self.assertEqual(c.get("/api/v1/auth/me/").status_code, 401)

    def test_other_families_are_untouched(self):
        mom, c = self.real_account()
        dad, _ = self.real_account("dad@example.com")
        Child.objects.create(user=dad, name="Mia")
        self.delete(c)
        self.assertTrue(User.objects.filter(pk=dad.pk).exists())
        self.assertEqual(Child.objects.get().name, "Mia")

    def test_needs_confirm_and_a_sign_in(self):
        mom, c = self.real_account()
        self.assertEqual(self.delete(c, confirm=False).status_code, 400)
        self.assertEqual(APIClient().post("/api/v1/auth/delete-account/", {"confirm": True},
                                          format="json").status_code, 401)
        self.assertTrue(User.objects.filter(pk=mom.pk).exists())

    def test_subscription_storage_has_no_account_to_delete(self):
        token = self.apple_family()
        r = self.delete(self.as_token(token))
        self.assertEqual(r.status_code, 400)
        self.assertEqual(r.data["code"], "not_an_account")
        self.assertEqual(Trial.objects.count(), 2)

    def test_subscriber_coming_back_starts_fresh_and_relinks(self):
        """After deleting, the same Apple ID gets new, empty storage and its subscription back."""
        self.apple_family()
        mom, c = self.real_account()
        self.link(c)
        self.delete(c)
        token = APIClient().post("/api/v1/auth/apple-account/", {"appTransaction": self.FAKE_SIGN("7001")},
                                 format="json").data["token"]
        fresh = self.as_token(token)
        self.assertEqual(fresh.get("/api/v1/children/").data, [])
        from accounts.tests_purchases import signed_transaction
        r = fresh.post("/api/v1/purchases/apple/", {"signedTransaction": signed_transaction()}, format="json")
        self.assertIn(r.status_code, (200, 201), r.content)
        self.assertEqual(AppleSubscription.objects.count(), 1)

    @staticmethod
    def FAKE_SIGN(app_id):
        from accounts.tests_apple_account import FAKE
        return FAKE.sign(app_id)

    @WITH_KEY
    def test_sign_in_with_apple_is_revoked_with_apple(self):
        mom, c = self.real_account()
        SignInIdentity.objects.create(user=mom, provider="apple", subject="001.a", apple_refresh_token="rt-123")
        with mock.patch("accounts.apple_siwa.requests.post", return_value=FakeAppleResponse(200)) as post:
            self.assertEqual(self.delete(c).status_code, 204)
        url, kwargs = post.call_args.args[0], post.call_args.kwargs
        self.assertEqual(url, apple_siwa.REVOKE_URL)
        self.assertEqual(kwargs["data"]["token"], "rt-123")
        self.assertEqual(kwargs["data"]["token_type_hint"], "refresh_token")
        self.assertEqual(kwargs["data"]["client_id"], "beemoo.BeemooArticulation")
        self.assertFalse(User.objects.filter(pk=mom.pk).exists())

    @WITH_KEY
    def test_account_is_deleted_even_if_apple_cant_be_reached(self):
        mom, c = self.real_account()
        SignInIdentity.objects.create(user=mom, provider="apple", subject="001.a", apple_refresh_token="rt-123")
        with mock.patch("accounts.apple_siwa.requests.post", return_value=FakeAppleResponse(500)):
            self.assertEqual(self.delete(c).status_code, 204)
        self.assertFalse(User.objects.filter(pk=mom.pk).exists())


@override_settings(APPLE_BUNDLE_ID="beemoo.BeemooArticulation")
@mock.patch("accounts.social._signing_key", lambda token, url: APPLE_KEY.public_key())
class AppleRefreshTokenTests(LinkHelpers):
    def sign_in(self, code="c-one-time"):
        return APIClient().post("/api/v1/auth/apple/", {"identityToken": apple_token(), "nonce": NONCE,
                                                        "authorizationCode": code}, format="json")

    @WITH_KEY
    def test_code_is_swapped_for_a_refresh_token_with_a_signed_client_secret(self):
        with mock.patch("accounts.apple_siwa.requests.post",
                        return_value=FakeAppleResponse(200, {"refresh_token": "rt-xyz"})) as post:
            r = self.sign_in()
        self.assertEqual(r.status_code, 201, r.content)
        self.assertEqual(SignInIdentity.objects.get().apple_refresh_token, "rt-xyz")
        data = post.call_args.kwargs["data"]
        self.assertEqual(data["grant_type"], "authorization_code")
        self.assertEqual(data["code"], "c-one-time")
        import jwt
        claims = jwt.decode(data["client_secret"], SIWA_KEY.public_key(), algorithms=["ES256"],
                            audience="https://appleid.apple.com")
        self.assertEqual((claims["iss"], claims["sub"]), ("HN3CBVDN9U", "beemoo.BeemooArticulation"))
        self.assertEqual(jwt.get_unverified_header(data["client_secret"])["kid"], "TEST123456")

    def test_without_the_key_sign_in_still_works(self):
        with mock.patch("accounts.apple_siwa.requests.post") as post:
            r = self.sign_in()
        self.assertEqual(r.status_code, 201)
        post.assert_not_called()
        self.assertEqual(SignInIdentity.objects.get().apple_refresh_token, "")

    @WITH_KEY
    def test_apple_refusing_the_code_doesnt_block_sign_in(self):
        with mock.patch("accounts.apple_siwa.requests.post", return_value=FakeAppleResponse(400)):
            r = self.sign_in()
        self.assertEqual(r.status_code, 201)
        self.assertEqual(SignInIdentity.objects.get().apple_refresh_token, "")
