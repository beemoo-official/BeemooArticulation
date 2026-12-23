"""Email accounts (roadmap 2, steps L1, L2, L6, L10, L11): sign up with a password and a code that
confirms the email; log in with the password or an emailed code; forgot password. Every endpoint
that emails something answers the same whatever the email; the email says what happened."""
import re
import threading
import time
from datetime import timedelta
from unittest import mock

from django.contrib.auth import get_user_model
from django.contrib.auth.hashers import make_password
from django.core import mail
from django.core.cache import cache
from django.db import connection, transaction
from django.db.migrations.executor import MigrationExecutor
from unittest import skipUnless

from django.test import TestCase, TransactionTestCase
from django.utils import timezone
from rest_framework.test import APIClient

from accounts import views
from accounts.models import AuthCounter, AuthToken, EmailSignInCode, ParentProfile, SignInIdentity
from accounts.services import create_parent
from accounts.social import VerifiedIdentity

User = get_user_model()
PASSWORD = "Sunny-Snake-42"
SENT = {"sent": True, "expiresInMinutes": 15}


def make_parent(email="parent@example.com", password=PASSWORD):
    user = create_parent(email, None, "US", False)
    if password:
        user.set_password(password)
        user.save()
    return user


class EmailAccountTestCase(TestCase):
    def setUp(self):
        cache.clear()   # the per-address request limit lives in the cache
        self.c = APIClient()

    def post(self, path, **data):
        return self.c.post(f"/api/v1/auth/{path}", data, format="json")

    def signup(self, email="parent@example.com", password=PASSWORD, **extra):
        return self.post("email/signup/", email=email, password=password, **extra)

    def confirm(self, code, signup_id, email="parent@example.com"):
        return self.post("email/signup/confirm/", email=email, code=code, signupId=signup_id)

    def start(self, email="parent@example.com", **extra):
        return self.post("email/start/", email=email, **extra)

    def verify(self, code, email="parent@example.com"):
        return self.post("email/verify/", email=email, code=code)

    def signin(self, email="parent@example.com", password=PASSWORD):
        return self.post("signin/", email=email, password=password)

    def reset(self, email="parent@example.com"):
        return self.post("password/reset/", email=email)

    def reset_confirm(self, code, password="Brand-New-Pass-77", email="parent@example.com"):
        return self.post("password/reset/confirm/", email=email, code=code, password=password)

    def last_code(self):
        found = re.search(r"\b(\d{3}) (\d{3})\b", mail.outbox[-1].body)
        return found.group(1) + found.group(2) if found else None

    def me(self, token):
        c = APIClient()
        c.credentials(HTTP_AUTHORIZATION=f"Token {token}")
        return c.get("/api/v1/auth/me/")

    @staticmethod
    def other(code):
        return "000000" if code != "000000" else "111111"

    @staticmethod
    def answer(r):
        """The parts of a 'we've sent it' answer a stranger could compare (not the random id)."""
        return r.status_code, {k: v for k, v in r.data.items() if k != "signupId"}


class SignUpTests(EmailAccountTestCase):
    def test_account_is_created_only_when_the_code_is_entered(self):
        r = self.signup(email=" Parent@Example.com ", country="GB", marketingOptOut=True, deviceName="iPad")
        self.assertEqual(self.answer(r), (200, SENT))
        self.assertGreater(len(r.data["signupId"]), 30)
        self.assertEqual(User.objects.count(), 0)
        m = mail.outbox[-1]
        self.assertEqual((m.to, m.subject), (["parent@example.com"], "Confirm your email for Beemoo"))
        r = self.confirm(self.last_code(), r.data["signupId"])
        self.assertEqual(r.status_code, 201, r.content)
        self.assertTrue(r.data["created"])
        self.assertEqual(self.me(r.data["token"]).data["email"], "parent@example.com")
        self.assertTrue(User.objects.get().check_password(PASSWORD))
        p = ParentProfile.objects.get()
        self.assertEqual((p.country, p.marketing_emails, p.marketing_basis), ("GB", False, "opt_out_box"))
        self.assertEqual(AuthToken.objects.get().device_name, "iPad")

    def test_the_new_password_then_logs_in(self):
        r = self.signup()
        self.confirm(self.last_code(), r.data["signupId"])
        self.assertEqual(self.signin().status_code, 200)

    def test_the_code_needs_this_phones_signup_id(self):
        self.signup()
        r = self.confirm(self.last_code(), "made-up-id")
        self.assertEqual((r.status_code, r.data["code"]), (400, "invalid_code"))
        self.assertEqual(User.objects.count(), 0)

    def test_someone_elses_sign_up_for_the_same_email_cant_set_the_password(self):
        mine = self.signup().data["signupId"]
        my_code = self.last_code()
        self.signup(password="Strangers-Pass-99")   # someone else, a moment later
        their_code = self.last_code()
        if their_code != my_code:   # the parent types the newest code by mistake: refused
            self.assertEqual(self.confirm(their_code, mine).status_code, 400)
        self.assertEqual(self.confirm(my_code, mine).status_code, 201)
        user = User.objects.get()
        self.assertTrue(user.check_password(PASSWORD))
        self.assertFalse(user.check_password("Strangers-Pass-99"))

    def test_a_sign_up_code_never_works_on_the_log_in_screen(self):
        self.signup()
        r = self.verify(self.last_code())
        self.assertEqual(r.status_code, 400)
        self.assertEqual(User.objects.count(), 0)

    def test_the_password_waits_only_as_a_hash_and_is_cleared_once_used(self):
        r = self.signup()
        row = EmailSignInCode.objects.get()
        self.assertNotIn(PASSWORD, row.password_hash)
        self.assertTrue(row.password_hash.startswith(("pbkdf2_", "argon2", "bcrypt", "scrypt")))
        self.assertNotIn(r.data["signupId"], row.signup_hash)
        self.confirm(self.last_code(), r.data["signupId"])
        self.assertEqual(EmailSignInCode.objects.get().password_hash, "")

    def test_five_wrong_codes_also_forget_the_waiting_password(self):
        r = self.signup()
        code = self.last_code()
        for _ in range(5):
            self.confirm(self.other(code), r.data["signupId"])
        self.assertEqual(EmailSignInCode.objects.get().password_hash, "")
        self.assertEqual(self.confirm(code, r.data["signupId"]).status_code, 400)

    def test_existing_email_gets_a_note_and_the_same_answer(self):
        make_parent()
        r = self.signup(password="Other-Pass-123")
        self.assertEqual(self.answer(r), (200, SENT))
        self.assertIn("signupId", r.data)   # looks like a real sign-up
        self.assertEqual(mail.outbox[-1].subject, "You already have a Beemoo account")
        self.assertIsNone(self.last_code())
        self.assertEqual(EmailSignInCode.objects.count(), 0)
        self.assertTrue(User.objects.get().check_password(PASSWORD))   # nothing changed

    def test_every_kind_of_email_costs_the_same_password_hashing(self):
        make_parent(email="known@example.com")
        User.objects.create_user(username="gone@example.com", email="gone@example.com", is_active=False)
        for email in ["new@example.com", "known@example.com", "gone@example.com"]:
            with mock.patch("accounts.views.make_password", wraps=make_password) as hashed:
                self.signup(email=email)
            self.assertEqual(hashed.call_count, 1, email)

    def test_weak_passwords_refused_before_anything_is_sent(self):
        for pw in ["short1", "password123", "12345678901", "parent@example.com", " " * 12]:
            r = self.signup(password=pw)
            self.assertEqual(r.status_code, 400, pw)
            self.assertIn("password", r.data, pw)
        self.assertEqual((len(mail.outbox), User.objects.count()), (0, 0))

    def test_us_sign_up_uses_the_us_notice(self):
        r = self.signup(country="US")
        self.confirm(self.last_code(), r.data["signupId"])
        self.assertEqual(ParentProfile.objects.get().marketing_basis, "us_notice")

    def test_closed_account_gets_a_closed_notice_and_the_same_answer(self):
        User.objects.create_user(username="gone@example.com", email="gone@example.com", is_active=False)
        r = self.signup(email="gone@example.com")
        self.assertEqual(self.answer(r), (200, SENT))
        self.assertEqual(mail.outbox[-1].subject, "Your Beemoo account is closed")

    def test_account_made_meanwhile_with_google_signs_in_and_keeps_no_password(self):
        r = self.signup()
        code = self.last_code()
        google = make_parent(password=None)
        SignInIdentity.objects.create(user=google, provider="google", subject="g1", email="parent@example.com")
        r = self.confirm(code, r.data["signupId"])
        self.assertEqual(r.status_code, 200, r.content)
        self.assertFalse(r.data["created"])
        self.assertEqual(User.objects.count(), 1)
        self.assertFalse(User.objects.get().has_usable_password())   # the waiting password isn't applied

    def test_expired_sign_up_code_refused(self):
        r = self.signup()
        EmailSignInCode.objects.update(expires_at=timezone.now() - timedelta(seconds=1))
        self.assertEqual(self.confirm(self.last_code(), r.data["signupId"]).status_code, 400)

    def test_confirming_with_different_capitals_and_spaces_works(self):
        r = self.signup()
        r = self.confirm(self.last_code(), r.data["signupId"], email="  PARENT@Example.COM ")
        self.assertEqual(r.status_code, 201, r.content)

    def test_once_one_sign_up_succeeds_the_others_stop_working(self):
        mine = self.signup().data["signupId"]
        my_code = self.last_code()
        other = self.signup(password="Other-Pass-123").data["signupId"]
        other_code = self.last_code()
        self.assertEqual(self.confirm(my_code, mine).status_code, 201)
        self.assertEqual(self.confirm(other_code, other).status_code, 400)

    def test_sign_up_code_works_only_once(self):
        r = self.signup()
        code = self.last_code()
        self.assertEqual(self.confirm(code, r.data["signupId"]).status_code, 201)
        self.assertEqual(self.confirm(code, r.data["signupId"]).status_code, 400)


class LogInWithCodeTests(EmailAccountTestCase):
    def test_existing_account_gets_a_code_and_signs_in(self):
        make_parent()
        r = self.start(email="PARENT@example.com ")
        self.assertEqual((r.status_code, r.data), (200, SENT))
        self.assertEqual(mail.outbox[-1].subject, "Your Beemoo sign-in code")
        r = self.verify(self.last_code())
        self.assertEqual(r.status_code, 200, r.content)
        self.assertFalse(r.data["created"])
        self.assertTrue(User.objects.get().check_password(PASSWORD))   # password untouched

    def test_unknown_email_gets_a_note_never_an_account(self):
        r = self.start(email="new@example.com")
        self.assertEqual((r.status_code, r.data), (200, SENT))
        m = mail.outbox[-1]
        self.assertEqual((m.to, m.subject), (["new@example.com"], "Signing in to Beemoo"))
        self.assertIsNone(self.last_code())
        self.assertEqual(self.verify("123456", email="new@example.com").status_code, 400)
        self.assertEqual(User.objects.count(), 0)

    def test_same_answer_and_one_email_for_known_unknown_and_closed(self):
        make_parent(email="known@example.com")
        User.objects.create_user(username="gone@example.com", email="gone@example.com", is_active=False)
        answers = [self.start(email=e) for e in ["known@example.com", "new@example.com", "gone@example.com"]]
        self.assertEqual({(a.status_code, tuple(a.data.items())) for a in answers}, {(200, tuple(SENT.items()))})
        self.assertEqual(len(mail.outbox), 3)
        self.assertEqual(mail.outbox[-1].subject, "Your Beemoo account is closed")

    def test_staff_accounts_are_not_reachable(self):
        User.objects.create_user(username="admin@example.com", email="admin@example.com",
                                 password=PASSWORD, is_staff=True)
        self.start(email="admin@example.com")
        self.assertEqual(mail.outbox[-1].subject, "Signing in to Beemoo")   # treated as no account
        self.assertEqual(self.signin(email="admin@example.com").status_code, 400)
        self.reset(email="admin@example.com")
        self.assertEqual(mail.outbox[-1].subject, "Signing in to Beemoo")

    def test_code_works_only_once(self):
        make_parent()
        self.start()
        code = self.last_code()
        self.assertEqual(self.verify(code).status_code, 200)
        self.assertEqual(self.verify(code).status_code, 400)

    def test_wrong_code_counts_and_five_retire_it(self):
        make_parent()
        self.start()
        code = self.last_code()
        r = self.verify(self.other(code))
        self.assertEqual((r.status_code, r.data["code"]), (400, "invalid_code"))
        for _ in range(4):
            self.verify(self.other(code))
        self.assertEqual(self.verify(code).status_code, 400)

    def test_expired_code_refused(self):
        make_parent()
        self.start()
        EmailSignInCode.objects.update(expires_at=timezone.now() - timedelta(seconds=1))
        self.assertEqual(self.verify(self.last_code()).status_code, 400)

    def test_asking_again_retires_the_older_code(self):
        make_parent()
        self.start()
        old = self.last_code()
        self.start()
        new = self.last_code()
        if old != new:
            self.assertEqual(self.verify(old).status_code, 400)
        self.assertEqual(self.verify(new).status_code, 200)

    def test_code_for_one_email_doesnt_work_for_another(self):
        make_parent(email="a@example.com")
        make_parent(email="b@example.com")
        self.start(email="a@example.com")
        self.assertEqual(self.verify(self.last_code(), email="b@example.com").status_code, 400)

    def test_badly_formed_code_refused(self):
        self.assertEqual(self.verify("12ab56").status_code, 400)
        self.assertEqual(self.verify("12345").status_code, 400)

    def test_reset_code_doesnt_sign_in_and_login_code_doesnt_reset(self):
        make_parent()
        self.reset()
        self.assertEqual(self.verify(self.last_code()).status_code, 400)
        self.start()
        self.assertEqual(self.reset_confirm(self.last_code()).status_code, 400)

    def test_asking_for_a_log_in_code_leaves_a_reset_code_working(self):
        make_parent()
        self.reset()
        reset_code = self.last_code()
        self.start()
        self.assertEqual(self.reset_confirm(reset_code).status_code, 200)


class LogInWithPasswordTests(EmailAccountTestCase):
    def setUp(self):
        super().setUp()
        make_parent()

    def test_right_password_signs_in(self):
        r = self.signin(email="PARENT@example.com ")
        self.assertEqual(r.status_code, 200, r.content)
        self.assertEqual(self.me(r.data["token"]).data["email"], "parent@example.com")

    def test_wrong_password_and_unknown_email_look_the_same(self):
        wrong, unknown = self.signin(password="Wrong-Password-99"), self.signin(email="nobody@example.com")
        self.assertEqual((wrong.status_code, wrong.data), (400, {"detail": "That email or password isn't right.",
                                                                 "code": "invalid_credentials"}))
        self.assertEqual((unknown.status_code, unknown.data), (wrong.status_code, wrong.data))

    def test_accounts_without_a_password_cant_use_one(self):
        make_parent(email="apple@example.com", password=None)
        self.assertEqual(self.signin(email="apple@example.com", password="").status_code, 400)
        self.assertEqual(self.signin(email="apple@example.com", password="!").status_code, 400)

    def test_inactive_account_refused(self):
        User.objects.update(is_active=False)
        self.assertEqual(self.signin().status_code, 400)

    def test_very_long_password_refused_without_checking(self):
        self.assertEqual(self.signin(password="x" * 129).status_code, 400)

    def test_ten_wrong_tries_for_one_email_mean_a_wait(self):
        for i in range(10):
            cache.clear()   # as if from different addresses (the per-address limit is in the cache)
            self.signin(password=f"Guess-{i}-xx")
        cache.clear()
        r = self.signin()   # even the right password waits
        self.assertEqual((r.status_code, r.data["code"]), (429, "too_many_tries"))

    def test_a_success_clears_the_count(self):
        for i in range(5):
            self.signin(password=f"Guess-{i}-xx")
        self.assertEqual(self.signin().status_code, 200)
        self.assertEqual(AuthCounter.current(views._password_failures_key("parent@example.com")), 0)

    def test_a_very_long_email_is_just_a_wrong_login(self):
        long_email = "a" * 200 + "@example.com"   # longer than any account's; no database error
        self.assertEqual(self.signin(email=long_email).status_code, 400)
        self.assertEqual(self.start(email=long_email).status_code, 400)

    def test_counter_keys_never_hold_the_email(self):
        self.signin(password="Wrong-Password-99")
        self.start()
        for key in AuthCounter.objects.values_list("key", flat=True):
            self.assertNotIn("parent", key)


class ForgotPasswordTests(EmailAccountTestCase):
    def test_reset_sets_a_new_password_and_signs_out_other_devices(self):
        user = make_parent()
        old_token = self.signin().data["token"]
        r = self.reset()
        self.assertEqual((r.status_code, r.data), (200, SENT))
        self.assertEqual(mail.outbox[-1].subject, "Reset your Beemoo password")
        r = self.reset_confirm(self.last_code())
        self.assertEqual(r.status_code, 200, r.content)
        self.assertEqual(self.me(r.data["token"]).status_code, 200)
        self.assertEqual(self.me(old_token).status_code, 401)
        user.refresh_from_db()
        self.assertTrue(user.check_password("Brand-New-Pass-77"))
        self.assertEqual(self.signin().status_code, 400)
        self.assertEqual(self.signin(password="Brand-New-Pass-77").status_code, 200)

    def test_reset_also_cancels_other_open_codes(self):
        make_parent()
        self.start()
        login_code = self.last_code()
        self.reset()
        self.assertEqual(self.reset_confirm(self.last_code()).status_code, 200)
        self.assertEqual(self.verify(login_code).status_code, 400)

    def test_an_apple_or_google_account_can_get_a_password(self):
        make_parent(password=None)
        self.reset()
        self.assertEqual(self.reset_confirm(self.last_code()).status_code, 200)
        self.assertEqual(self.signin(password="Brand-New-Pass-77").status_code, 200)

    def test_unknown_email_gets_a_note_and_the_same_answer(self):
        r = self.reset(email="new@example.com")
        self.assertEqual((r.status_code, r.data), (200, SENT))
        self.assertEqual(mail.outbox[-1].subject, "Signing in to Beemoo")

    def test_weak_new_password_refused_and_the_code_still_works(self):
        make_parent()
        self.reset()
        code = self.last_code()
        self.assertEqual(self.reset_confirm(code, password="short1").status_code, 400)
        self.assertEqual(self.reset_confirm(code).status_code, 200)

    def test_wrong_code_refused_and_five_retire_it(self):
        make_parent()
        self.reset()
        code = self.last_code()
        for _ in range(5):
            self.assertEqual(self.reset_confirm(self.other(code)).status_code, 400)
        self.assertEqual(self.reset_confirm(code).status_code, 400)
        self.assertTrue(User.objects.get().check_password(PASSWORD))

    def test_expired_reset_code_refused(self):
        make_parent()
        self.reset()
        EmailSignInCode.objects.update(expires_at=timezone.now() - timedelta(seconds=1))
        self.assertEqual(self.reset_confirm(self.last_code()).status_code, 400)


class EmailSendingTests(EmailAccountTestCase):
    def test_codes_and_notes_dont_carry_the_code_in_the_subject_or_a_link(self):
        make_parent()
        User.objects.create_user(username="gone@example.com", email="gone@example.com", is_active=False)
        self.start()
        self.signup(email="new@example.com")
        self.reset()
        self.start(email="nobody@example.com")
        self.signup()                        # already has an account
        self.start(email="gone@example.com")   # closed
        self.assertEqual(len({m.subject for m in mail.outbox}), 6)   # every kind of email
        for m in mail.outbox:
            self.assertIsNone(re.search(r"\d{3} ?\d{3}", m.subject), m.subject)
            html = m.alternatives[0][0]
            for body in (m.body, html):
                self.assertNotIn("http", body)
                self.assertNotIn("href", body)

    def test_five_emails_an_hour_per_address_whatever_they_are(self):
        answers = [self.start(email="new@example.com").status_code for _ in range(3)]
        answers += [self.reset(email="new@example.com").status_code for _ in range(2)]
        answers.append(self.signup(email="new@example.com").status_code)
        self.assertEqual(answers, [200] * 5 + [429])
        self.assertEqual(len(mail.outbox), 5)

    def test_a_failed_send_keeps_the_last_code_working(self):
        make_parent()
        self.start()
        code = self.last_code()
        with mock.patch("accounts.views.send_code_email", side_effect=OSError("smtp down")):
            r = self.start()
        self.assertEqual((r.status_code, r.data["code"]), (503, "email_failed"))
        self.assertEqual(EmailSignInCode.objects.count(), 1)
        self.assertEqual(self.verify(code).status_code, 200)

    def test_a_failed_send_keeps_the_last_reset_and_sign_up_codes_working(self):
        make_parent(email="known@example.com")
        self.reset(email="known@example.com")
        reset_code = self.last_code()
        first = self.signup()
        signup_code = self.last_code()
        with mock.patch("accounts.views.send_code_email", side_effect=OSError("smtp down")):
            self.assertEqual(self.reset(email="known@example.com").status_code, 503)
            self.assertEqual(self.signup().status_code, 503)
        self.assertEqual(self.reset_confirm(reset_code, email="known@example.com").status_code, 200)
        self.assertEqual(self.confirm(signup_code, first.data["signupId"]).status_code, 201)

    def test_a_send_the_mail_server_quietly_refuses_counts_as_failed(self):
        make_parent()
        self.start()
        code = self.last_code()
        with mock.patch("django.core.mail.EmailMultiAlternatives.send", return_value=0):
            self.assertEqual(self.start().status_code, 503)
        self.assertEqual(self.verify(code).status_code, 200)

    def test_a_code_still_being_sent_doesnt_hide_the_last_one(self):
        make_parent()
        self.start()
        code = self.last_code()
        EmailSignInCode.issue("parent@example.com", EmailSignInCode.Purpose.LOG_IN)   # not sent yet
        self.assertEqual(self.verify(code).status_code, 200)

    def test_two_sends_at_once_leave_the_newer_code_working(self):
        make_parent()
        P = EmailSignInCode.Purpose.LOG_IN
        first, first_code = EmailSignInCode.issue("parent@example.com", P)
        second, second_code = EmailSignInCode.issue("parent@example.com", P)
        second.mark_sent()   # the second email goes out first...
        first.mark_sent()    # ...then the first: it mustn't cancel the second
        self.assertEqual(self.verify(second_code).status_code, 200)

    def test_codes_made_at_the_same_instant_still_have_a_newest(self):
        make_parent()
        P = EmailSignInCode.Purpose.LOG_IN
        first, first_code = EmailSignInCode.issue("parent@example.com", P)
        second, second_code = EmailSignInCode.issue("parent@example.com", P)
        EmailSignInCode.objects.update(created=first.created)
        first.refresh_from_db(), second.refresh_from_db()
        first.mark_sent()
        second.mark_sent()
        self.assertEqual(EmailSignInCode.objects.get(pk=first.pk).used_at is not None, True)
        self.assertEqual(self.verify(second_code).status_code, 200)

    def test_a_code_deleted_while_its_email_was_sending_is_ignored(self):
        make_parent()
        row, _ = EmailSignInCode.issue("parent@example.com", EmailSignInCode.Purpose.LOG_IN)
        EmailSignInCode.objects.filter(pk=row.pk).delete()   # e.g. the account was deleted meanwhile
        row.mark_sent()   # no error
        self.assertFalse(EmailSignInCode.objects.exists())

    def test_old_finished_codes_are_cleared_away(self):
        make_parent()
        self.start()
        EmailSignInCode.objects.update(expires_at=timezone.now() - timedelta(days=2))
        self.start()
        self.assertEqual(EmailSignInCode.objects.count(), 1)


class AuthCounterTests(TestCase):
    """The limits keep the window they started with, on every cache setup (they're in PostgreSQL)."""

    def test_counts_within_the_window_then_starts_again(self):
        self.assertEqual([AuthCounter.bump("k", 3600) for _ in range(3)], [1, 2, 3])
        ends = AuthCounter.objects.get(key="k").window_ends
        self.assertGreater(ends, timezone.now() + timedelta(minutes=59))
        AuthCounter.bump("k", 3600)
        self.assertEqual(AuthCounter.objects.get(key="k").window_ends, ends)   # later counts don't move it
        AuthCounter.objects.update(window_ends=timezone.now() - timedelta(seconds=1))
        self.assertEqual(AuthCounter.current("k"), 0)
        self.assertEqual(AuthCounter.bump("k", 3600), 1)

    def test_still_counting_after_five_minutes(self):
        AuthCounter.bump("k", 3600)
        AuthCounter.objects.update(window_ends=timezone.now() + timedelta(minutes=50))   # 10 min later
        self.assertEqual(AuthCounter.bump("k", 3600), 2)
        self.assertEqual(AuthCounter.current("k"), 2)


class EmailFormTests(EmailAccountTestCase):
    def test_lookalike_unicode_forms_become_one_email(self):
        r = self.signup(email="parent@ex\ufb01.com")   # "fi" written as one ligature character
        self.assertEqual(self.confirm(self.last_code(), r.data["signupId"], email="parent@ex\ufb01.com").status_code,
                         201)
        user = User.objects.get()
        self.assertEqual((user.username, user.email), ("parent@exfi.com", "parent@exfi.com"))
        self.assertEqual(self.signin(email="parent@exfi.com").status_code, 200)
        self.assertEqual(self.signin(email="parent@ex\ufb01.com").status_code, 200)

    def test_an_older_account_whose_stored_email_was_never_normalized(self):
        user = make_parent(email="parent@exfi.com")
        User.objects.filter(pk=user.pk).update(email="parent@ex\ufb01.com")
        self.start(email="parent@exfi.com")
        self.assertEqual(mail.outbox[-1].to, ["parent@ex\ufb01.com"])
        self.assertEqual(self.verify(self.last_code(), email="parent@exfi.com").status_code, 200)

    def test_an_email_that_normalizing_makes_too_long_is_refused_cleanly(self):
        email = "a" * (150 - len("@ex\ufb01.com")) + "@ex\ufb01.com"   # 150 characters, 151 once "ﬁ" is "fi"
        self.assertEqual(len(email), 150)
        for r in (self.signup(email=email), self.start(email=email), self.signin(email=email)):
            self.assertEqual(r.status_code, 400)

    def test_a_stored_email_with_capitals_still_gets_and_uses_codes(self):
        user = make_parent()
        User.objects.filter(pk=user.pk).update(email="Parent@Example.com")   # edited by hand in the admin
        self.start()
        self.assertEqual(mail.outbox[-1].to, ["Parent@Example.com"])   # the account's own address
        self.assertEqual(self.verify(self.last_code()).status_code, 200)


class FindParentTests(TestCase):
    def test_a_username_and_email_that_disagree_match_nothing(self):
        from accounts.services import find_parent
        user = make_parent()
        User.objects.filter(pk=user.pk).update(email="someone-else@example.com")   # only possible by hand
        self.assertIsNone(find_parent("parent@example.com"))
        self.assertIsNone(find_parent("someone-else@example.com"))


class StaffEmailSocialSignInTests(EmailAccountTestCase):
    def test_google_email_that_is_a_staff_username_is_refused_cleanly(self):
        User.objects.create_user(username="boss@example.com", email="boss@example.com", is_staff=True)
        who = VerifiedIdentity(subject="g9", email="boss@example.com", email_verified=True, is_private_email=False)
        r = views.finish_identity_sign_in("google", who, {"country": "US", "marketingOptOut": False,
                                                          "deviceName": ""})
        self.assertEqual((r.status_code, r.data["code"]), (400, "email_reserved"))
        self.assertEqual(SignInIdentity.objects.count(), 0)


class LockOldPasswordsMigrationTests(TransactionTestCase):
    """Migration 0012, run for real from 0011: passwords set through the old sign-up are locked and
    those accounts signed out; staff, admins and accounts without a parent profile or a password are
    untouched; an open code keeps working; and rolling back works after new-style codes exist."""

    before = [("accounts", "0011_remove_apple_account_storage")]
    after = [("accounts", "0012_email_accounts_with_passwords")]

    def tearDown(self):
        executor = MigrationExecutor(connection)
        executor.migrate(executor.loader.graph.leaf_nodes())

    def test_who_is_locked_and_signed_out(self):
        executor = MigrationExecutor(connection)
        executor.migrate(self.before)
        old = executor.loader.project_state(self.before).apps
        U, Profile = old.get_model("auth", "User"), old.get_model("accounts", "ParentProfile")
        Token, Code = old.get_model("accounts", "AuthToken"), old.get_model("accounts", "EmailSignInCode")

        def person(email, password, profile=True, tokens=1, **flags):
            u = U.objects.create(username=email, email=email, password=password, **flags)
            if profile:
                Profile.objects.create(user=u, country="US")
            for i in range(tokens):
                Token.objects.create(user=u, key_hash=f"{i}-{email}"[:64], device_name="phone")
            return u

        locked = [person("old@example.com", make_password(PASSWORD), tokens=2),
                  person("closed@example.com", make_password(PASSWORD), is_active=False)]
        kept = [person("code@example.com", make_password(None)),
                person("staff@example.com", make_password(PASSWORD), is_staff=True),
                person("root@example.com", make_password(PASSWORD), is_superuser=True),
                person("noprofile@example.com", make_password(PASSWORD), profile=False)]
        salt = "s" * 32   # code 123456, hashed as the 0011 version did: sha256("<salt>:<code>")
        frozen_hash = "17c640264742739b05d17b7f208e2f8df2d97c82c09040b474a35533a33aac06"
        Code.objects.create(email="code@example.com", code_hash=frozen_hash, salt=salt,
                            link_hash="z", expires_at=timezone.now() + timedelta(minutes=10))

        executor = MigrationExecutor(connection)
        executor.migrate(self.after)
        for u in locked:
            self.assertTrue(User.objects.get(pk=u.pk).password.startswith("!"), u.email)
            self.assertFalse(AuthToken.objects.filter(user_id=u.pk).exists(), u.email)
        for u in kept:
            self.assertEqual(User.objects.get(pk=u.pk).password, u.password, u.email)
            self.assertTrue(AuthToken.objects.filter(user_id=u.pk).exists(), u.email)
        # The code sent before the update still signs in, as a log-in code.
        r = APIClient().post("/api/v1/auth/email/verify/", {"email": "code@example.com", "code": "123456"},
                             format="json")
        self.assertEqual(r.status_code, 200, r.content)

    def test_rolling_back_after_new_codes_exist(self):
        make_parent()
        for _ in range(2):
            row, _ = EmailSignInCode.issue("parent@example.com", EmailSignInCode.Purpose.LOG_IN)
            row.mark_sent()
        executor = MigrationExecutor(connection)
        executor.migrate(self.before)   # no error from the old unique link column


@skipUnless(connection.vendor == "postgresql", "row locking needs PostgreSQL")
class ConcurrencyTests(TransactionTestCase):
    """Two requests at the same moment, on separate database connections (PostgreSQL)."""

    def setUp(self):
        cache.clear()
        make_parent()

    @staticmethod
    def together(*calls):
        """Runs each call in its own thread and connection, released at the same moment."""
        start = threading.Barrier(len(calls))
        results, errors = [None] * len(calls), []

        def run(i, call):
            try:
                start.wait()
                results[i] = call()
            except Exception as e:   # pragma: no cover - reported below
                errors.append(e)
            finally:
                connection.close()

        threads = [threading.Thread(target=run, args=(i, c)) for i, c in enumerate(calls)]
        for t in threads:
            t.start()
        for t in threads:
            t.join(30)
        assert not any(t.is_alive() for t in threads), "a request never finished"
        if errors:
            raise errors[0]
        return results

    def post(self, path, ip="127.0.0.1", **data):
        return APIClient(REMOTE_ADDR=ip).post(f"/api/v1/auth/{path}", data, format="json")

    def code_for(self, purpose):
        row, code = EmailSignInCode.issue("parent@example.com", purpose)
        row.mark_sent()
        return code

    def test_reset_and_code_log_in_at_once_never_fail_with_a_server_error(self):
        for _ in range(5):
            login_code = self.code_for(EmailSignInCode.Purpose.LOG_IN)
            reset_code = self.code_for(EmailSignInCode.Purpose.RESET)
            login, reset = self.together(
                lambda: self.post("email/verify/", email="parent@example.com", code=login_code),
                lambda: self.post("password/reset/confirm/", email="parent@example.com", code=reset_code,
                                  password="Brand-New-Pass-77"))
            self.assertIn(login.status_code, (200, 400))
            self.assertEqual(reset.status_code, 200)
            cache.clear()

    def test_a_password_log_in_waits_for_a_reset_and_then_fails(self):
        holding, log_in_sent = threading.Event(), threading.Event()

        def reset_holding_the_turn():
            with transaction.atomic():
                views._one_at_a_time("parent@example.com")
                u = User.objects.select_for_update().get(username="parent@example.com")
                u.set_password("Brand-New-Pass-77")
                u.save()
                holding.set()
                assert log_in_sent.wait(5)
                # Hold on until the log-in is really waiting for the lock.
                for _ in range(100):
                    with connection.cursor() as c:
                        # Live (not a snapshot): someone waiting for this email's turn, held here.
                        c.execute("SELECT count(*) FROM pg_locks w JOIN pg_locks h ON h.locktype = 'advisory' "
                                  "AND h.objid = w.objid AND h.classid = w.classid AND h.granted "
                                  "AND h.pid = pg_backend_pid() WHERE w.locktype = 'advisory' AND NOT w.granted")
                        if c.fetchone()[0]:
                            break
                    time.sleep(0.05)
                else:
                    raise AssertionError("the log-in never waited for the lock")
            return None

        def log_in():
            assert holding.wait(5)
            log_in_sent.set()
            return self.post("signin/", email="parent@example.com", password=PASSWORD)

        _, r = self.together(reset_holding_the_turn, log_in)
        self.assertEqual(r.status_code, 400)
        self.assertEqual(AuthToken.objects.count(), 0)

    def test_tries_at_the_same_moment_cant_get_past_the_limit(self):
        checked = []
        real = User.check_password

        def counting(user, raw):
            checked.append(1)
            return real(user, raw)

        with mock.patch.object(User, "check_password", counting):
            # A different address each, so only the per-email limit can stop them.
            results = self.together(*[
                (lambda i=i: self.post("signin/", ip=f"10.0.0.{i}", email="parent@example.com",
                                       password=f"Guess-{i}-xx"))
                for i in range(14)])
        self.assertEqual(len(checked), 10)
        codes = [r.status_code for r in results]
        self.assertEqual((codes.count(400), codes.count(429)), (10, 4))
        self.assertTrue(all(r.data["code"] == "too_many_tries" for r in results if r.status_code == 429))

    def test_reset_finishing_while_a_new_reset_code_is_sent(self):
        for _ in range(5):
            reset_code = self.code_for(EmailSignInCode.Purpose.RESET)
            fresh, fresh_code = EmailSignInCode.issue("parent@example.com", EmailSignInCode.Purpose.RESET)

            with mock.patch("accounts.views.send_code_email"):   # the real path, minus the mail server
                r, sent = self.together(
                    lambda: self.post("password/reset/confirm/", email="parent@example.com", code=reset_code,
                                      password="Brand-New-Pass-77"),
                    lambda: views._deliver_code(fresh, fresh_code, "parent@example.com"))
            self.assertEqual(sent.status_code, 200)
            fresh.refresh_from_db()
            if r.status_code == 200:
                # The reset finished first and cancelled every open code, the new one included.
                self.assertIsNotNone(fresh.used_at)
            else:
                # The new code went out first and replaced the old one, which is then refused;
                # the new one works.
                self.assertEqual(r.status_code, 400)
                ok = self.post("password/reset/confirm/", email="parent@example.com", code=fresh_code,
                               password="Brand-New-Pass-77")
                self.assertEqual(ok.status_code, 200)
            cache.clear()

    def test_deleting_the_account_while_a_code_is_asked_for(self):
        token = APIClient().post("/api/v1/auth/signin/", {"email": "parent@example.com", "password": PASSWORD},
                                 format="json").data["token"]
        c = APIClient()
        c.credentials(HTTP_AUTHORIZATION=f"Token {token}")
        deleted, asked = self.together(
            lambda: c.post("/api/v1/auth/delete-account/", {"confirm": True}, format="json"),
            lambda: self.post("email/start/", email="parent@example.com"))
        self.assertEqual(deleted.status_code, 204)
        self.assertIn(asked.status_code, (200, 503))
        self.assertFalse(User.objects.exists())
        # No code survives for an email whose account is gone.
        self.assertFalse(EmailSignInCode.objects.filter(used_at__isnull=True, sent_at__isnull=False).exists())

    def test_deleting_the_account_twice_at_once(self):
        token = APIClient().post("/api/v1/auth/signin/", {"email": "parent@example.com", "password": PASSWORD},
                                 format="json").data["token"]

        def delete():
            c = APIClient()
            c.credentials(HTTP_AUTHORIZATION=f"Token {token}")
            return c.post("/api/v1/auth/delete-account/", {"confirm": True}, format="json")

        results = self.together(delete, delete)
        self.assertTrue(all(r.status_code in (204, 401) for r in results), [r.status_code for r in results])
        self.assertIn(204, [r.status_code for r in results])
        self.assertFalse(User.objects.exists())

    def test_a_sign_up_racing_a_confirmation_never_leaves_a_working_code(self):
        for n in range(5):
            email = f"race{n}@example.com"
            c = APIClient()
            r = c.post("/api/v1/auth/email/signup/", {"email": email, "password": PASSWORD}, format="json")
            code = re.search(r"\b(\d{3}) (\d{3})\b", mail.outbox[-1].body).group(0).replace(" ", "")
            confirmed, _ = self.together(
                lambda: self.post("email/signup/confirm/", email=email, code=code, signupId=r.data["signupId"]),
                lambda: self.post("email/signup/", ip="10.1.1.1", email=email, password="Other-Pass-123"))
            self.assertEqual(confirmed.status_code, 201)
            self.assertFalse(EmailSignInCode.objects.filter(email=email, used_at__isnull=True,
                                                            sent_at__isnull=False).exists())
            cache.clear()

    def test_two_sign_ups_confirmed_at_once_make_one_account(self):
        c = APIClient()
        ids, codes = [], []
        for pw in (PASSWORD, "Other-Pass-123"):
            r = c.post("/api/v1/auth/email/signup/", {"email": "new@example.com", "password": pw}, format="json")
            ids.append(r.data["signupId"])
            codes.append(re.search(r"\b(\d{3}) (\d{3})\b", mail.outbox[-1].body).group(0).replace(" ", ""))
        a, b = self.together(*[
            (lambda i=i: self.post("email/signup/confirm/", email="new@example.com", code=codes[i],
                                   signupId=ids[i])) for i in range(2)])
        self.assertEqual(sorted([a.status_code, b.status_code]), [201, 400])
        self.assertEqual(User.objects.filter(username="new@example.com").count(), 1)
