"""Sign in with Apple refresh tokens are encrypted in the database."""
from django.contrib.auth import get_user_model
from django.db import connection
from django.test import TestCase, override_settings

from accounts import encryption
from accounts.models import SignInIdentity

User = get_user_model()


def raw_token(pk):
    with connection.cursor() as c:
        c.execute("SELECT apple_refresh_token FROM accounts_signinidentity WHERE id = %s", [pk])
        return c.fetchone()[0]


class EncryptedTokenTests(TestCase):
    def setUp(self):
        self.mom = User.objects.create_user(username="mom@example.com", email="mom@example.com")

    def identity(self, token):
        return SignInIdentity.objects.create(user=self.mom, provider="apple", subject="001.a",
                                             apple_refresh_token=token)

    def test_stored_encrypted_read_back_plain(self):
        i = self.identity("rt-secret-123")
        stored = raw_token(i.pk)
        self.assertTrue(stored.startswith(encryption.PREFIX))
        self.assertNotIn("rt-secret-123", stored)
        self.assertEqual(SignInIdentity.objects.get(pk=i.pk).apple_refresh_token, "rt-secret-123")

    def test_queryset_update_encrypts_too(self):
        # How sign-in saves the token (views.finish_identity_sign_in).
        i = self.identity("")
        SignInIdentity.objects.filter(pk=i.pk).update(apple_refresh_token="rt-from-update")
        self.assertTrue(raw_token(i.pk).startswith(encryption.PREFIX))
        self.assertEqual(SignInIdentity.objects.get(pk=i.pk).apple_refresh_token, "rt-from-update")

    def test_empty_stays_empty(self):
        i = self.identity("")
        self.assertEqual(raw_token(i.pk), "")

    def test_tokens_from_before_encryption_still_read(self):
        i = self.identity("")
        with connection.cursor() as c:
            c.execute("UPDATE accounts_signinidentity SET apple_refresh_token = %s WHERE id = %s", ["rt-old", i.pk])
        self.assertEqual(SignInIdentity.objects.get(pk=i.pk).apple_refresh_token, "rt-old")

    def test_migration_step_encrypts_old_tokens(self):
        import importlib
        from django.apps import apps
        i = self.identity("")
        with connection.cursor() as c:
            c.execute("UPDATE accounts_signinidentity SET apple_refresh_token = %s WHERE id = %s", ["rt-old", i.pk])
        step = importlib.import_module("accounts.migrations.0009_encrypt_apple_refresh_token")
        step.encrypt_existing(apps, None)
        self.assertTrue(raw_token(i.pk).startswith(encryption.PREFIX))
        self.assertEqual(SignInIdentity.objects.get(pk=i.pk).apple_refresh_token, "rt-old")

    def test_a_new_key_can_replace_the_old_one(self):
        with override_settings(FIELD_ENCRYPTION_KEYS=["old-key"]):
            i = self.identity("rt-rotate")
        with override_settings(FIELD_ENCRYPTION_KEYS=["new-key", "old-key"]):
            self.assertEqual(SignInIdentity.objects.get(pk=i.pk).apple_refresh_token, "rt-rotate")

    def test_wrong_key_gives_nothing_instead_of_crashing(self):
        with override_settings(FIELD_ENCRYPTION_KEYS=["key-a"]):
            i = self.identity("rt-x")
        with override_settings(FIELD_ENCRYPTION_KEYS=["key-b"]), self.assertLogs("accounts.encryption", "ERROR"):
            self.assertEqual(SignInIdentity.objects.get(pk=i.pk).apple_refresh_token, "")
