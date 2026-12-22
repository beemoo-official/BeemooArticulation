"""Removes storage for families without a Beemoo account (roadmap R4). Every subscriber now has an
account, so the hidden "Apple-account" users go, with the children, progress, attempts and
sign-ins kept under them, and so does the table that mapped Apple accounts to users. Records of
subscriptions stay, no longer linked to anyone (as when an account is deleted).

Before launch these users only exist from testing. The removal can't be undone.
"""
from django.db import migrations

HIDDEN_USER_PREFIX = "apple:"


def delete_hidden_users(apps, schema_editor):
    User = apps.get_model("auth", "User")
    User.objects.filter(username__startswith=HIDDEN_USER_PREFIX, email="").delete()


class Migration(migrations.Migration):

    dependencies = [
        ("accounts", "0010_subscription_links"),
        ("children", "0002_child_profile_and_sound_progress"),
    ]

    operations = [
        migrations.RunPython(delete_hidden_users, migrations.RunPython.noop),
        migrations.DeleteModel(name="AppleAccount"),
    ]
