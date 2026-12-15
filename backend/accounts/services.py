"""Creating parent accounts, shared by password sign-up and email-code sign-up."""
from django.contrib.auth import get_user_model
from django.db import transaction

from .models import ParentProfile

User = get_user_model()


def find_parent(email: str):
    return User.objects.filter(username__iexact=email).first() or User.objects.filter(email__iexact=email).first()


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
