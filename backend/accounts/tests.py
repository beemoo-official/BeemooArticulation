"""Tests for parent sign-up, sign-in, sign-out and "who's signed in" (plan step 9; sign-up goes through
the emailed confirmation code since roadmap 2, step L1)."""
import re

from django.contrib.auth import get_user_model
from django.core import mail
from django.core.cache import cache
from django.test import TestCase, override_settings
from rest_framework.test import APIClient

from accounts.models import AuthToken, ParentProfile
from catalog.models import Activity, Umbrella

User = get_user_model()
GOOD_PASSWORD = "Sunny-Snake-42"


class AuthTestCase(TestCase):
    def setUp(self):
        cache.clear()  # throttling counts live in the cache
        self.client = APIClient()

    def signup(self, **extra):
        """Sign up and enter the emailed code. Returns the code step's answer, or the sign-up
        step's when no code was sent (refused, or the email already has an account)."""
        data = {"email": "parent@example.com", "password": GOOD_PASSWORD, "country": "US"}
        data.update(extra)
        sent = mail.outbox[-1] if mail.outbox else None
        r = self.client.post("/api/v1/auth/email/signup/", data, format="json")
        if r.status_code != 200 or not mail.outbox or mail.outbox[-1] is sent:
            return r
        found = re.search(r"\b(\d{3}) (\d{3})\b", mail.outbox[-1].body)
        if not found:
            return r
        return self.client.post("/api/v1/auth/email/signup/confirm/",
                                {"email": data["email"].strip().lower(), "code": found.group(1) + found.group(2),
                                 "signupId": r.data["signupId"]}, format="json")

    def signin(self, email="parent@example.com", password=GOOD_PASSWORD, **extra):
        return self.client.post("/api/v1/auth/signin/", {"email": email, "password": password, **extra}, format="json")

    def me(self, token=None):
        c = APIClient()
        if token:
            c.credentials(HTTP_AUTHORIZATION=f"Token {token}")
        return c.get("/api/v1/auth/me/")


class SignUpTests(AuthTestCase):
    def test_sign_up_creates_account_and_signs_in(self):
        r = self.signup(deviceName="Anthony's iPhone")
        self.assertEqual(r.status_code, 201, r.content)
        self.assertTrue(r.data["token"])
        self.assertEqual(r.data["account"]["email"], "parent@example.com")
        self.assertEqual(self.me(r.data["token"]).status_code, 200)
        self.assertEqual(AuthToken.objects.get().device_name, "Anthony's iPhone")

    def test_email_is_lowercased_and_trimmed(self):
        r = self.signup(email="  Parent@Example.COM ")
        self.assertEqual(r.status_code, 201, r.content)
        self.assertEqual(User.objects.get().email, "parent@example.com")

    def test_duplicate_email_gets_the_owner_a_note_not_a_second_account(self):
        self.signup()
        r = self.signup(email="PARENT@example.com")
        self.assertEqual(r.status_code, 200)       # the same answer as for a new email
        self.assertNotIn("token", r.data)
        self.assertEqual(mail.outbox[-1].subject, "You already have a Beemoo account")
        self.assertEqual(User.objects.count(), 1)

    def test_bad_email_refused(self):
        self.assertEqual(self.signup(email="not-an-email").status_code, 400)

    def test_weak_passwords_refused(self):
        for pw in ["short1", "password123", "12345678901", "parent@example.com"]:
            r = self.signup(password=pw)
            self.assertEqual(r.status_code, 400, pw)
            self.assertIn("password", r.data, pw)
        self.assertEqual(User.objects.count(), 0)

    def test_password_is_not_stored_in_plain_text(self):
        self.signup()
        stored = User.objects.get().password
        self.assertNotIn(GOOD_PASSWORD, stored)
        self.assertTrue(stored.startswith(("pbkdf2_", "argon2", "bcrypt", "scrypt")))

    def test_token_is_stored_only_as_a_hash(self):
        key = self.signup().data["token"]
        self.assertFalse(AuthToken.objects.filter(key_hash=key).exists())
        self.assertTrue(AuthToken.objects.filter(key_hash=AuthToken.hash_key(key)).exists())

    def test_bad_country_code_refused(self):
        self.assertEqual(self.signup(country="USA").status_code, 400)


class MarketingConsentTests(AuthTestCase):
    def profile(self):
        return ParentProfile.objects.get()

    def test_us_sign_up_gets_emails_on_the_notice_basis(self):
        self.signup(country="us")
        p = self.profile()
        self.assertEqual(p.country, "US")
        self.assertTrue(p.marketing_emails)
        self.assertEqual(p.marketing_basis, "us_notice")

    def test_outside_us_box_left_unticked_gets_emails(self):
        self.signup(country="GB")
        p = self.profile()
        self.assertTrue(p.marketing_emails)
        self.assertEqual(p.marketing_basis, "opt_out_box")

    def test_outside_us_box_ticked_gets_no_emails(self):
        self.signup(country="DE", marketingOptOut=True)
        p = self.profile()
        self.assertFalse(p.marketing_emails)
        self.assertEqual(p.marketing_basis, "opt_out_box")

    def test_unknown_country_uses_the_opt_out_box_rule(self):
        self.signup(country="")
        self.assertEqual(self.profile().marketing_basis, "opt_out_box")

    def test_consent_shows_in_account(self):
        r = self.signup(country="CA", marketingOptOut=True)
        self.assertFalse(r.data["account"]["marketingEmails"])
        self.assertEqual(r.data["account"]["country"], "CA")


class SignInTests(AuthTestCase):
    def setUp(self):
        super().setUp()
        self.signup()

    def test_sign_in_returns_a_working_token(self):
        r = self.signin(email="PARENT@example.com ")
        self.assertEqual(r.status_code, 200, r.content)
        self.assertEqual(self.me(r.data["token"]).data["email"], "parent@example.com")

    def test_wrong_password_and_unknown_email_look_the_same(self):
        wrong = self.signin(password="Wrong-Password-99")
        unknown = self.signin(email="nobody@example.com")
        self.assertEqual(wrong.status_code, 400)
        self.assertEqual(wrong.status_code, unknown.status_code)
        self.assertEqual(wrong.data, unknown.data)
        self.assertNotIn("token", wrong.data)

    def test_inactive_account_cannot_sign_in(self):
        User.objects.update(is_active=False)
        self.assertEqual(self.signin().status_code, 400)


class SignOutAndMeTests(AuthTestCase):
    def test_sign_out_kills_only_this_devices_token(self):
        phone = self.signup().data["token"]
        ipad = self.signin(deviceName="iPad").data["token"]
        c = APIClient()
        c.credentials(HTTP_AUTHORIZATION=f"Token {phone}")
        self.assertEqual(c.post("/api/v1/auth/signout/").status_code, 204)
        self.assertEqual(self.me(phone).status_code, 401)
        self.assertEqual(self.me(ipad).status_code, 200)

    def test_sign_out_needs_a_token(self):
        self.assertEqual(self.client.post("/api/v1/auth/signout/").status_code, 401)

    def test_me_refuses_missing_and_made_up_tokens(self):
        self.assertEqual(self.me().status_code, 401)
        self.assertEqual(self.me("made-up-token").status_code, 401)

    def test_token_of_deactivated_account_stops_working(self):
        token = self.signup().data["token"]
        User.objects.update(is_active=False)
        self.assertEqual(self.me(token).status_code, 401)


@override_settings(CACHES={"default": {"BACKEND": "django.core.cache.backends.locmem.LocMemCache"}})
class ThrottleTests(AuthTestCase):
    def test_too_many_sign_in_attempts_from_one_address_are_slowed_down(self):
        # A different email each time, so only the per-address limit (10 a minute) can stop the 11th.
        codes = [self.signin(email=f"p{i}@example.com", password=f"Guess-{i}-xx").status_code for i in range(11)]
        self.assertEqual(codes[:10], [400] * 10)
        self.assertEqual(codes[10], 429)
        self.assertIn("throttled", str(self.signin(email="p0@example.com").data["detail"]).lower())


class ExistingEndpointsTests(AuthTestCase):
    """The catalog keeps working without signing in; child data now needs the parent's token (step 10)."""

    def setUp(self):
        super().setUp()
        Umbrella.objects.create(key="clear-speech", title="Clear Speech", desc="d", icon="i.png",
                                tint="#fff", ink="#000", sort_order=0)

    def test_catalog_works_without_a_token(self):
        self.assertEqual(self.client.get("/api/v1/catalog/").status_code, 200)

    def test_catalog_works_with_a_valid_token(self):
        token = self.signup().data["token"]
        c = APIClient()
        c.credentials(HTTP_AUTHORIZATION=f"Token {token}")
        self.assertEqual(c.get("/api/v1/catalog/").status_code, 200)
