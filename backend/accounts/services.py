"""Creating parent accounts, shared by password sign-up and email-code sign-up."""
from django.contrib.auth import get_user_model
from django.db import transaction

from .models import ParentProfile
from .serializers import normalize_email

User = get_user_model()


def parents():
    """Accounts the app may sign in to. Staff and admin users are never parents."""
    return User.objects.filter(is_staff=False, is_superuser=False)


def find_parent(email: str, lock: bool = False):
    """The parent account for `email` (already trimmed and lowercased), if any.

    An exact match on the username, which every parent account has set to its lowercased email
    (create_parent). Exact rather than case-insensitive in the database: some different addresses
    count as equal under Unicode case-folding, and a code must never go to an address other than
    the account's own. `lock`: lock the account's row (inside a transaction). Lock the account
    before any of its codes, everywhere, so two requests can't wait on each other.
    """
    rows = parents().filter(username=email)
    if lock:
        rows = rows.select_for_update()
    user = rows.first()
    if user is not None and normalize_email(user.email) != email:
        return None   # username and email disagree (only possible by hand in the admin): no match
    return user


@transaction.atomic
def create_parent(email: str, password: str | None, country: str, marketing_opt_out: bool):
    """Creates the user and their profile. No password (email-code sign-up) means the account
    can only be signed into by email code until the parent sets one.

    Marketing emails: in the US, signing up agrees to them (the sign-up screen says so);
    everywhere else, including an unknown country, they're on unless the opt-out box was ticked.
    """
    user = User.objects.create_user(username=email, email=email, password=password)
    if password is None:
        user.set_unusable_password()
        user.save(update_fields=["password"])
    ParentProfile.objects.create(
        user=user,
        country=country,
        marketing_basis=(ParentProfile.MarketingBasis.US_NOTICE if country == "US"
                         else ParentProfile.MarketingBasis.OPT_OUT_BOX),
        marketing_emails=not marketing_opt_out,
    )
    return user
