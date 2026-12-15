from datetime import timedelta

from django.utils import timezone
from rest_framework import authentication, exceptions

from .models import AuthToken


class DeviceTokenAuthentication(authentication.TokenAuthentication):
    """Reads `Authorization: Token <key>` and finds the matching per-device token."""

    def authenticate_credentials(self, key):
        try:
            token = AuthToken.objects.select_related("user").get(key_hash=AuthToken.hash_key(key))
        except AuthToken.DoesNotExist:
            raise exceptions.AuthenticationFailed("Invalid token.")
        if not token.user.is_active:
            raise exceptions.AuthenticationFailed("User inactive or deleted.")
        # Note when the device was last seen, at most once an hour to keep writes low.
        now = timezone.now()
        if token.last_used is None or now - token.last_used > timedelta(hours=1):
            AuthToken.objects.filter(pk=token.pk).update(last_used=now)
        return (token.user, token)
