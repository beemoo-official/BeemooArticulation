"""Tests for signing in or up with an emailed 6-digit code or link (plan step 11)."""
import re
from datetime import timedelta
from urllib.parse import parse_qs, urlparse

from django.contrib.auth import get_user_model
from django.core import mail
from django.core.cache import cache
from django.test import TestCase
from django.utils import timezone
from rest_framework.test import APIClient

from accounts.models import EmailSignInCode, ParentProfile

User = get_user_model()


class EmailCodeTestCase(TestCase):
    def setUp(self):
        cache.clear()
        self.c = APIClient()

    def start(self, email="parent@example.com", **extra):
        return self.c.post("/api/v1/auth/email/start/", {"email": email, **extra}, format="json")

    def verify(self, code, email="parent@example.com"):
        return self.c.post("/api/v1/auth/email/verify/", {"email": email, "code": code}, format="json")

    def link(self, token):
        return self.c.post("/api/v1/auth/email/link/", {"token": token}, format="json")

    def last_code_and_link(self):
        body = mail.outbox[-1].body
        code = re.search(r"code is (\d{3}) (\d{3})", body)
        url = re.search(r"https?://\S+", body).group(0)
        return code.group(1) + code.group(2), parse_qs(urlparse(url).query)["token"][0]

    def me(self, token):
        c = APIClient()
        c.credentials(HTTP_AUTHORIZATION=f"Token {token}")
        return c.get("/api/v1/auth/me/")


class StartTests(EmailCodeTestCase):
    def test_sends_one_email_with_code_and_link(self):
        r = self.start(email=" Parent@Example.com ")
        self.assertEqual(r.status_code, 200, r.content)
        self.assertEqual(r.data, {"sent": True, "expiresInMinutes": 15})
        self.assertEqual(len(mail.outbox), 1)
        m = mail.outbox[0]
        self.assertEqual(m.to, ["parent@example.com"])
        self.assertEqual(m.subject, "Your Beemoo sign-in code")   # no code in the subject
        code, token = self.last_code_and_link()
        self.assertEqual(len(code), 6)
        self.assertTrue(token)
        self.assertEqual(len(m.alternatives), 1)  # an HTML version too

    def test_same_answer_for_known_and_unknown_email(self):
        User.objects.create_user(username="known@example.com", email="known@example.com", password="Sunny-Snake-42")
        known = self.start(email="known@example.com")
        unknown = self.start(email="new@example.com")
        self.assertEqual((known.status_code, known.data), (unknown.status_code, unknown.data))

    def test_code_and_link_are_not_stored_in_plain_text(self):
        self.start()
        code, token = self.last_code_and_link()
        row = EmailSignInCode.objects.get()
        self.assertNotIn(code, (row.code_hash, row.link_hash, row.salt))
        self.assertNotEqual(row.link_hash, token)

    def test_five_codes_an_hour_per_email(self):
        codes = [self.start().status_code for _ in range(6)]
        self.assertEqual(codes, [200] * 5 + [429])
        self.assertEqual(len(mail.outbox), 5)

    def test_closed_account_gets_nothing_but_answer_looks_the_same(self):
        User.objects.create_user(username="gone@example.com", email="gone@example.com", password="x", is_active=False)
        r = self.start(email="gone@example.com")
        self.assertEqual(r.data, {"sent": True, "expiresInMinutes": 15})
        self.assertEqual(len(mail.outbox), 0)

    def test_bad_email_refused(self):
        self.assertEqual(self.start(email="nope").status_code, 400)


class VerifyCodeTests(EmailCodeTestCase):
    def test_new_email_creates_account_and_signs_in(self):
        self.start(country="GB", marketingOptOut=True, deviceName="iPad")
        code, _ = self.last_code_and_link()
        r = self.verify(f"{code[:3]} {code[3:]}")  # spaces are fine
        self.assertEqual(r.status_code, 201, r.content)
        self.assertTrue(r.data["created"])
        self.assertEqual(self.me(r.data["token"]).data["email"], "parent@example.com")
        p = ParentProfile.objects.get()
        self.assertEqual((p.country, p.marketing_emails, p.marketing_basis), ("GB", False, "opt_out_box"))
        self.assertFalse(User.objects.get().has_usable_password())

    def test_existing_account_signs_in_without_changing_it(self):
        u = User.objects.create_user(username="parent@example.com", email="parent@example.com", password="Sunny-Snake-42")
        self.start(country="DE", marketingOptOut=True)
        code, _ = self.last_code_and_link()
        r = self.verify(code)
        self.assertEqual(r.status_code, 200, r.content)
        self.assertFalse(r.data["created"])
        self.assertEqual(User.objects.count(), 1)
        u.refresh_from_db()
        self.assertTrue(u.check_password("Sunny-Snake-42"))  # password still works

    def test_us_email_sign_up_uses_the_us_notice(self):
        self.start(country="US")
        self.verify(self.last_code_and_link()[0])
        self.assertEqual(ParentProfile.objects.get().marketing_basis, "us_notice")

    def test_code_works_only_once(self):
        self.start()
        code, _ = self.last_code_and_link()
        self.assertEqual(self.verify(code).status_code, 201)
        self.assertEqual(self.verify(code).status_code, 400)

    def test_wrong_code_refused(self):
        self.start()
        code, _ = self.last_code_and_link()
        wrong = "000000" if code != "000000" else "111111"
        r = self.verify(wrong)
        self.assertEqual((r.status_code, r.data["code"]), (400, "invalid_code"))
        self.assertEqual(self.verify(code).status_code, 201)  # a miss doesn't burn the right code

    def test_five_wrong_guesses_retire_the_code(self):
        self.start()
        code, _ = self.last_code_and_link()
        wrong = "000000" if code != "000000" else "111111"
        for _ in range(5):
            self.verify(wrong)
        self.assertEqual(self.verify(code).status_code, 400)

    def test_expired_code_refused(self):
        self.start()
        code, _ = self.last_code_and_link()
        EmailSignInCode.objects.update(expires_at=timezone.now() - timedelta(seconds=1))
        self.assertEqual(self.verify(code).status_code, 400)

    def test_asking_again_retires_the_older_code(self):
        self.start()
        old_code, old_token = self.last_code_and_link()
        self.start()
        new_code, _ = self.last_code_and_link()
        if old_code != new_code:
            self.assertEqual(self.verify(old_code).status_code, 400)
        self.assertEqual(self.link(old_token).status_code, 400)
        self.assertEqual(self.verify(new_code).status_code, 201)

    def test_code_for_one_email_doesnt_work_for_another(self):
        self.start(email="a@example.com")
        code_a, _ = self.last_code_and_link()
        self.start(email="b@example.com")
        code_b, _ = self.last_code_and_link()
        self.assertEqual(self.verify(code_a, email="nobody@example.com").status_code, 400)
        if code_a != code_b:
            self.assertEqual(self.verify(code_a, email="b@example.com").status_code, 400)

    def test_badly_formed_code_refused(self):
        self.start()
        self.assertEqual(self.verify("12ab56").status_code, 400)
        self.assertEqual(self.verify("12345").status_code, 400)


class VerifyLinkTests(EmailCodeTestCase):
    def test_link_signs_in_once_and_uses_up_the_code_too(self):
        self.start()
        code, token = self.last_code_and_link()
        r = self.link(token)
        self.assertEqual(r.status_code, 201, r.content)
        self.assertEqual(self.me(r.data["token"]).status_code, 200)
        self.assertEqual(self.link(token).status_code, 400)
        self.assertEqual(self.verify(code).status_code, 400)

    def test_made_up_or_expired_link_refused(self):
        self.assertEqual(self.link("made-up").status_code, 400)
        self.start()
        _, token = self.last_code_and_link()
        EmailSignInCode.objects.update(expires_at=timezone.now() - timedelta(seconds=1))
        self.assertEqual(self.link(token).status_code, 400)
