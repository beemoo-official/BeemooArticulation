"""Email accounts with a password (roadmap 2, steps L1, L2, L6, L10, L11).

- Codes get a purpose (log in, sign up, reset password), the sign-up's id and waiting password
  (hashed), and `sent_at`: a code works only once its email has gone out. Codes already open keep
  working for their 15 minutes, as log-in codes.
- The sign-in link column stays for one release, and the new columns have database defaults, so
  the previous server version keeps working while a deploy swaps it out.
- Sign-in limits move from the cache into the database (AuthCounter).
- Rolling back drops all sign-in codes (they last 15 minutes anyway) so the old unique link
  column can return. Rolling back and then forward again would lock passwords set in between:
  those parents would use Forgot password.
- Passwords set through the old /auth/signup/ endpoint were never checked against the email's
  owner. They're locked and those accounts are signed out everywhere. The parent signs in again
  with an emailed code, or sets a new password with Forgot password. Only parent accounts (with a
  parent profile) are touched; staff and admin users are left alone. Apple, Google and email-code
  accounts never had a usable password, so they're unaffected.
"""
from django.contrib.auth.hashers import make_password
from django.db import migrations, models


def lock_unconfirmed_passwords(apps, schema_editor):
    """Locking can't be undone: the old password hashes aren't kept."""
    User = apps.get_model("auth", "User")
    AuthToken = apps.get_model("accounts", "AuthToken")
    parents = User.objects.filter(is_staff=False, is_superuser=False, parent_profile__isnull=False)
    locked = []
    for user in parents.exclude(password="").exclude(password__startswith="!"):  # "!": already unusable
        user.password = make_password(None)
        user.save(update_fields=["password"])
        locked.append(user.pk)
    AuthToken.objects.filter(user_id__in=locked).delete()


def open_codes_already_sent(apps, schema_editor):
    EmailSignInCode = apps.get_model("accounts", "EmailSignInCode")
    EmailSignInCode.objects.filter(sent_at__isnull=True).update(sent_at=models.F("created"))


def forget_codes(apps, schema_editor):
    apps.get_model("accounts", "EmailSignInCode").objects.all().delete()


class Migration(migrations.Migration):

    dependencies = [
        ("accounts", "0011_remove_apple_account_storage"),
    ]

    operations = [
        migrations.CreateModel(
            name="AuthCounter",
            fields=[
                (
                    "key",
                    models.CharField(max_length=100, primary_key=True, serialize=False),
                ),
                ("count", models.PositiveIntegerField(default=0)),
                ("window_ends", models.DateTimeField(db_index=True)),
            ],
        ),
        migrations.AddField(
            model_name="emailsignincode",
            name="password_hash",
            field=models.CharField(
                blank=True, db_default="", default="", max_length=256
            ),
        ),
        migrations.AddField(
            model_name="emailsignincode",
            name="purpose",
            field=models.CharField(
                choices=[
                    ("login", "Log in"),
                    ("signup", "Sign up"),
                    ("reset", "Reset password"),
                ],
                db_default="login",
                default="login",
                max_length=8,
            ),
        ),
        migrations.AddField(
            model_name="emailsignincode",
            name="sent_at",
            field=models.DateTimeField(blank=True, null=True),
        ),
        migrations.AddField(
            model_name="emailsignincode",
            name="signup_hash",
            field=models.CharField(
                blank=True, db_default="", default="", max_length=64
            ),
        ),
        migrations.AlterField(
            model_name="emailsignincode",
            name="expires_at",
            field=models.DateTimeField(db_index=True),
        ),
        migrations.AlterField(
            model_name="emailsignincode",
            name="link_hash",
            field=models.CharField(
                blank=True, db_default="", default="", max_length=64
            ),
        ),
        migrations.RunPython(open_codes_already_sent, forget_codes),
        migrations.RunPython(lock_unconfirmed_passwords, migrations.RunPython.noop),
    ]
