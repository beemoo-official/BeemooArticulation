"""Emails about signing in: a 6-digit code (log in, confirm a new account, reset the password),
or a short notice when no code can be sent. Locally they're printed to the server log
(`docker compose logs -f backend`); on AWS they go out through SendGrid.

Code only, no sign-in link: a link needs Universal Links, which the app doesn't have yet.
The code never goes in the subject (subjects show on lock screens and in notification previews).
"""
from django.conf import settings
from django.core.mail import EmailMultiAlternatives
from django.utils.html import escape

from .models import EmailSignInCode

NAVY = "#16305B"
GREY = "#5b6b85"
STYLE = f"font-family:-apple-system,Helvetica,Arial,sans-serif;color:{NAVY};max-width:480px"

# For each purpose: subject, the line above the code, the line below it.
CODE_EMAILS = {
    EmailSignInCode.Purpose.LOG_IN: (
        "Your Beemoo sign-in code",
        "Your Beemoo sign-in code is",
        "Type it into the Beemoo app to sign in.",
    ),
    EmailSignInCode.Purpose.SIGN_UP: (
        "Confirm your email for Beemoo",
        "Your code to confirm your email is",
        "Type it into the Beemoo app to finish creating your account.",
    ),
    EmailSignInCode.Purpose.RESET: (
        "Reset your Beemoo password",
        "Your code to reset your password is",
        "Type it into the Beemoo app, then choose a new password.",
    ),
}


def _send(to: str, subject: str, paragraphs: list[str], code: str | None = None) -> None:
    text_parts, html_parts = [], []
    for i, p in enumerate(paragraphs):
        text_parts.append(p)
        html_parts.append(f"<p>{escape(p)}</p>")
        if i == 0 and code:
            text_parts.append(code)
            html_parts.append(f'<p style="font-size:32px;font-weight:800;letter-spacing:6px;margin:8px 0 20px">'
                              f"{escape(code)}</p>")
    text = "\n\n".join(text_parts) + "\n"
    html = f'<div style="{STYLE}">' + "".join(html_parts) + "</div>"
    msg = EmailMultiAlternatives(subject, text, settings.DEFAULT_FROM_EMAIL, [to])
    msg.attach_alternative(html, "text/html")
    if msg.send() != 1:   # some mail backends report a failure this way instead of raising
        raise OSError("The email wasn't sent.")


def send_code_email(email: str, code: str, purpose: str) -> None:
    subject, above, below = CODE_EMAILS[purpose]
    minutes = EmailSignInCode.LIFETIME_MINUTES
    _send(email, subject, [
        above,
        below,
        f"The code works once and expires in {minutes} minutes. "
        "If you didn't ask for this, you can ignore this email.",
    ], code=f"{code[:3]} {code[3:]}")


def send_no_account_email(email: str) -> None:
    """Someone asked to log in (or reset a password) with an email that has no Beemoo account."""
    _send(email, "Signing in to Beemoo", [
        "Someone asked to sign in to Beemoo with this email address, but there's no Beemoo "
        "account for it.",
        "If you created your account with Apple or Google, sign in with that instead. "
        "To make a new account, open Beemoo and tap Create your account.",
        "If this wasn't you, you can ignore this email.",
    ])


def send_account_exists_email(email: str) -> None:
    """Someone tried to create an account with an email that already has one."""
    _send(email, "You already have a Beemoo account", [
        "Someone tried to create a Beemoo account with this email address, but you already "
        "have one.",
        "Open Beemoo and log in. If you've forgotten your password, tap Forgot password.",
        "If this wasn't you, you can ignore this email.",
    ])


def send_account_closed_email(email: str) -> None:
    """Someone asked for a code (or tried to sign up) with the email of a closed account."""
    _send(email, "Your Beemoo account is closed", [
        "Someone asked to sign in to Beemoo with this email address, but its Beemoo account "
        "is closed.",
        "If you think this is a mistake, reply to this email and we'll help.",
        "If this wasn't you, you can ignore this email.",
    ])
