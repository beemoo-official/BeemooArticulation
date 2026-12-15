"""Sign in with Apple: tokens signed by a stand-in for Apple's key, checked like Apple's."""
import hashlib
import time
from unittest import mock

import jwt
from cryptography.hazmat.primitives.asymmetric import rsa
from django.contrib.auth import get_user_model
from django.core.cache import cache
from django.test import override_settings
from rest_framework.test import APITestCase

from children.models import Child

from .models import ParentProfile, SignInIdentity
from .services import create_parent
from .social import APPLE_ISSUER

User = get_user_model()
BUNDLE = "beemoo.BeemooArticulation"
NONCE = "a-random-nonce-made-by-the-app-123"
URL = "/api/v1/auth/apple/"

APPLE_KEY = rsa.generate_private_key(public_exponent=65537, key_size=2048)
OTHER_KEY = rsa.generate_private_key(public_exponent=65537, key_size=2048)


def apple_token(sub="001234.abcd", email="mom@example.com", *, key=APPLE_KEY, aud=BUNDLE, iss=APPLE_ISSUER,
                nonce=NONCE, exp_in=600, email_verified="true", private="false"):
    now = int(time.time())
    claims = {"iss": iss, "aud": aud, "sub": sub, "iat": now, "exp": now + exp_in,
              "nonce": hashlib.sha256(nonce.encode()).hexdigest(), "nonce_supported": True}
    if email is not None:
        claims |= {"email": email, "email_verified": email_verified, "is_private_email": private}
    return jwt.encode(claims, key, algorithm="RS256", headers={"kid": "TEST"})


@override_settings(APPLE_BUNDLE_ID=BUNDLE)
@mock.patch("accounts.social._signing_key", lambda token, url: APPLE_KEY.public_key())
class SignInWithAppleTests(APITestCase):
    def setUp(self):
        cache.clear()  # rate limits

    def post(self, token, nonce=NONCE, **extra):
        return self.client.post(URL, {"identityToken": token, "nonce": nonce, "deviceName": "Test iPhone", **extra},
                                format="json")

    def test_first_sign_in_creates_an_account(self):
        r = self.post(apple_token(), country="GB", marketingOptOut=True)
        self.assertEqual(r.status_code, 201, r.content)
        self.assertTrue(r.data["created"])
        self.assertEqual(r.data["account"]["email"], "mom@example.com")
        user = User.objects.get(email="mom@example.com")
        self.assertFalse(user.has_usable_password())
        self.assertEqual(SignInIdentity.objects.get(user=user).subject, "001234.abcd")
        profile = ParentProfile.objects.get(user=user)
        self.assertEqual(profile.country, "GB")
        self.assertFalse(profile.marketing_emails)
        me = self.client.get("/api/v1/auth/me/", HTTP_AUTHORIZATION=f"Token {r.data['token']}")
        self.assertEqual(me.status_code, 200)

    def test_signing_in_again_uses_the_same_account_even_without_email(self):
        first = self.post(apple_token())
        again = self.post(apple_token(email=None))
        self.assertEqual(again.status_code, 200, again.content)
        self.assertFalse(again.data["created"])
        self.assertEqual(again.data["account"]["email"], first.data["account"]["email"])
        self.assertEqual(User.objects.count(), 1)

    def test_existing_email_account_gets_the_apple_id_added(self):
        user = create_parent("mom@example.com", None, "US", False)
        Child.objects.create(user=user, name="Leo")
        r = self.post(apple_token(email="Mom@Example.com"))
        self.assertEqual(r.status_code, 200, r.content)
        self.assertFalse(r.data["created"])
        self.assertEqual(SignInIdentity.objects.get().user, user)
        self.assertEqual(User.objects.count(), 1)

    def test_hide_my_email_makes_its_own_account(self):
        r = self.post(apple_token(email="x7k2@privaterelay.appleid.com", private="true"))
        self.assertEqual(r.status_code, 201)
        self.assertTrue(SignInIdentity.objects.get().is_private_email)

    def test_no_email_the_first_time_is_refused(self):
        r = self.post(apple_token(email=None))
        self.assertEqual(r.status_code, 400)
        self.assertEqual(r.data["code"], "no_email")
        self.assertEqual(User.objects.count(), 0)

    def test_unverified_email_is_refused(self):
        r = self.post(apple_token(email_verified="false"))
        self.assertEqual(r.data["code"], "no_email")

    def test_bad_tokens_are_refused(self):
        cases = {
            "signed by someone else": apple_token(key=OTHER_KEY),
            "another app": apple_token(aud="com.someone.else"),
            "not from Apple": apple_token(iss="https://evil.example.com"),
            "expired": apple_token(exp_in=-3600),
            "nonce doesn't match": apple_token(nonce="some-other-nonce-value-0000"),
        }
        for name, token in cases.items():
            with self.subTest(name):
                r = self.post(token)
                self.assertEqual(r.status_code, 400, name)
                self.assertEqual(r.data["code"], "apple_token_refused", name)
        self.assertEqual(User.objects.count(), 0)

    def test_garbage_token_is_refused(self):
        r = self.post("not.a.jwt")
        self.assertEqual(r.status_code, 400)

    def test_closed_account_is_refused(self):
        self.post(apple_token())
        User.objects.update(is_active=False)
        r = self.post(apple_token())
        self.assertEqual(r.status_code, 403)
        self.assertEqual(r.data["code"], "account_closed")

    def test_two_apple_ids_with_different_emails_are_two_accounts(self):
        self.post(apple_token(sub="A", email="a@example.com"))
        self.post(apple_token(sub="B", email="b@example.com"))
        self.assertEqual(User.objects.count(), 2)
