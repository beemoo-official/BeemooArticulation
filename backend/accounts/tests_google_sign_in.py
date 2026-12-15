"""Continue with Google: ID tokens signed by a stand-in for Google's key, checked like Google's."""
import hashlib
import time
from unittest import mock

import jwt
from cryptography.hazmat.primitives.asymmetric import rsa
from django.contrib.auth import get_user_model
from django.core.cache import cache
from django.test import override_settings
from rest_framework.test import APITestCase

from .models import SignInIdentity
from .services import create_parent
from .tests_sign_in_with_apple import APPLE_KEY, apple_token

User = get_user_model()
CLIENT = "1234-test.apps.googleusercontent.com"
NONCE = "a-random-nonce-made-by-the-app-456"
URL = "/api/v1/auth/google/"

GOOGLE_KEY = rsa.generate_private_key(public_exponent=65537, key_size=2048)
OTHER_KEY = rsa.generate_private_key(public_exponent=65537, key_size=2048)


def google_token(sub="1098765", email="dad@gmail.com", *, key=GOOGLE_KEY, aud=CLIENT,
                 iss="https://accounts.google.com", nonce=NONCE, exp_in=600, email_verified=True):
    now = int(time.time())
    claims = {"iss": iss, "aud": aud, "azp": aud, "sub": sub, "iat": now, "exp": now + exp_in,
              "nonce": hashlib.sha256(nonce.encode()).hexdigest()}
    if email is not None:
        claims |= {"email": email, "email_verified": email_verified}
    return jwt.encode(claims, key, algorithm="RS256", headers={"kid": "G"})


def keys(token, url):
    return (GOOGLE_KEY if "google" in url else APPLE_KEY).public_key()


@override_settings(GOOGLE_CLIENT_IDS=[CLIENT], APPLE_BUNDLE_ID="beemoo.BeemooArticulation")
@mock.patch("accounts.social._signing_key", keys)
class GoogleSignInTests(APITestCase):
    def setUp(self):
        cache.clear()

    def post(self, token, nonce=NONCE, **extra):
        return self.client.post(URL, {"idToken": token, "nonce": nonce, **extra}, format="json")

    def test_first_sign_in_creates_an_account(self):
        r = self.post(google_token(), country="US")
        self.assertEqual(r.status_code, 201, r.content)
        self.assertEqual(r.data["account"]["email"], "dad@gmail.com")
        identity = SignInIdentity.objects.get()
        self.assertEqual((identity.provider, identity.subject), ("google", "1098765"))

    def test_signing_in_again_uses_the_same_account(self):
        self.post(google_token())
        r = self.post(google_token())
        self.assertEqual(r.status_code, 200)
        self.assertFalse(r.data["created"])
        self.assertEqual(User.objects.count(), 1)

    def test_existing_email_account_gets_google_added(self):
        user = create_parent("dad@gmail.com", None, "US", False)
        r = self.post(google_token(email="Dad@Gmail.com"))
        self.assertEqual(r.status_code, 200)
        self.assertEqual(SignInIdentity.objects.get().user, user)

    def test_apple_and_google_with_the_same_email_share_one_account(self):
        self.client.post("/api/v1/auth/apple/", {"identityToken": apple_token(email="dad@gmail.com",
                                                                               nonce=NONCE), "nonce": NONCE},
                         format="json")
        r = self.post(google_token())
        self.assertEqual(r.status_code, 200, r.content)
        self.assertEqual(User.objects.count(), 1)
        self.assertEqual(SignInIdentity.objects.filter(user=User.objects.get()).count(), 2)

    def test_old_style_issuer_is_accepted(self):
        self.assertEqual(self.post(google_token(iss="accounts.google.com")).status_code, 201)

    def test_bad_tokens_are_refused(self):
        cases = {
            "signed by someone else": google_token(key=OTHER_KEY),
            "another app's client id": google_token(aud="999-other.apps.googleusercontent.com"),
            "not from Google": google_token(iss="https://evil.example.com"),
            "expired": google_token(exp_in=-3600),
            "nonce doesn't match": google_token(nonce="some-other-nonce-value-0000"),
            "an Apple token": apple_token(nonce=NONCE),
        }
        for name, token in cases.items():
            with self.subTest(name):
                r = self.post(token)
                self.assertEqual(r.status_code, 400, name)
                self.assertEqual(r.data["code"], "google_token_refused", name)
        self.assertEqual(User.objects.count(), 0)

    def test_unverified_or_missing_email_is_refused(self):
        for token in (google_token(email_verified=False), google_token(email=None)):
            r = self.post(token)
            self.assertEqual(r.data["code"], "no_email")
        self.assertEqual(User.objects.count(), 0)

    @override_settings(GOOGLE_CLIENT_IDS=[])
    def test_not_set_up_yet(self):
        r = self.post(google_token())
        self.assertEqual(r.status_code, 503)
        self.assertEqual(r.data["code"], "not_configured")
