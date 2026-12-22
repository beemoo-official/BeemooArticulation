"""One subscription, many accounts (roadmap R1): each subscription's single owner becomes a link,
so several Beemoo accounts can use the same Apple subscription."""
import django.db.models.deletion
import django.utils.timezone
from django.conf import settings
from django.db import migrations, models


def owners_to_links(apps, schema_editor):
    AppleSubscription = apps.get_model("accounts", "AppleSubscription")
    SubscriptionLink = apps.get_model("accounts", "SubscriptionLink")
    SubscriptionLink.objects.bulk_create(
        [SubscriptionLink(subscription_id=s.pk, user_id=s.user_id, last_used=s.updated)
         for s in AppleSubscription.objects.exclude(user_id=None)])


def links_to_owners(apps, schema_editor):
    AppleSubscription = apps.get_model("accounts", "AppleSubscription")
    SubscriptionLink = apps.get_model("accounts", "SubscriptionLink")
    for s in AppleSubscription.objects.all():
        link = SubscriptionLink.objects.filter(subscription_id=s.pk).order_by("-last_used", "-pk").first()
        if link is None:
            s.delete()   # the old schema needs an owner
        else:
            s.user_id = link.user_id
            s.save(update_fields=["user"])


class Migration(migrations.Migration):

    dependencies = [
        ("accounts", "0009_encrypt_apple_refresh_token"),
        migrations.swappable_dependency(settings.AUTH_USER_MODEL),
    ]

    operations = [
        migrations.CreateModel(
            name="SubscriptionLink",
            fields=[
                ("id", models.BigAutoField(auto_created=True, primary_key=True, serialize=False, verbose_name="ID")),
                ("created", models.DateTimeField(auto_now_add=True)),
                ("last_used", models.DateTimeField(default=django.utils.timezone.now)),
                ("subscription", models.ForeignKey(on_delete=django.db.models.deletion.CASCADE,
                                                   related_name="links", to="accounts.applesubscription")),
                ("user", models.ForeignKey(on_delete=django.db.models.deletion.CASCADE,
                                           related_name="subscription_links", to=settings.AUTH_USER_MODEL)),
            ],
            options={
                "constraints": [models.UniqueConstraint(fields=("subscription", "user"), name="one_link_per_account")],
            },
        ),
        # The old owner keeps its reverse name free for the new links below.
        migrations.AlterField(
            model_name="applesubscription",
            name="user",
            field=models.ForeignKey(null=True, on_delete=django.db.models.deletion.CASCADE,
                                    related_name="+", to=settings.AUTH_USER_MODEL),
        ),
        migrations.RunPython(owners_to_links, links_to_owners),
        migrations.RemoveField(model_name="applesubscription", name="user"),
        migrations.AddField(
            model_name="applesubscription",
            name="accounts",
            field=models.ManyToManyField(related_name="apple_subscriptions", through="accounts.SubscriptionLink",
                                         to=settings.AUTH_USER_MODEL),
        ),
    ]
