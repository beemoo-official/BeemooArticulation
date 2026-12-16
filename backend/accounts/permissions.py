"""Who may save a child's data on the server."""
from rest_framework import permissions
from rest_framework.exceptions import PermissionDenied

from .linking import is_hidden


class CanStoreChildData(permissions.BasePermission):
    """Families with no Beemoo account are kept under their Apple account only while they have a
    subscription (plan doc, "Accounts and where progress is kept"). So for them, saving needs an
    active subscription recorded on the server. Reading and deleting their own data always work,
    and Beemoo accounts aren't affected."""

    def has_permission(self, request, view):
        if request.method in permissions.SAFE_METHODS or request.method == "DELETE":
            return True
        user = request.user
        if not user or not user.is_authenticated or not is_hidden(user):
            return True
        if any(s.active for s in user.apple_subscriptions.all()):
            return True
        raise PermissionDenied({"detail": "Saving progress without a Beemoo account needs an active subscription.",
                                "code": "subscription_required"})
