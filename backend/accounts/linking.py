"""Moving a family's data from their Apple account into their Beemoo account (plan doc, linking rules)."""
from django.db import transaction

from children.models import Child

from .models import AppleAccount, AppleSubscription, AuthToken


@transaction.atomic
def merge_user_into(source, target) -> None:
    """Moves everything `source` (a hidden Apple-account user) owns to `target` (a real account),
    then deletes `source`. A child's app id is unique across all families, so every child simply
    moves over with its progress and practice attempts."""
    Child.objects.filter(user=source).update(user=target)
    AppleSubscription.objects.filter(user=source).update(user=target)
    AuthToken.objects.filter(user=source).delete()
    AppleAccount.objects.filter(user=source).update(user=target)
    source.delete()


def is_hidden(user) -> bool:
    return user.username.startswith(AppleAccount.HIDDEN_USER_PREFIX)
