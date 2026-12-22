"""The sign-in email. Until SendGrid is connected (plan decision 2), Django prints it to the
server log instead of sending it: `docker compose logs -f backend` shows the code."""
from urllib.parse import urlencode

from django.conf import settings
from django.core.mail import EmailMultiAlternatives
from django.utils.html import escape

from .models import EmailSignInCode


def sign_in_link(link_token: str) -> str:
    return f"{settings.BEEMOO_SIGNIN_LINK_BASE}?{urlencode({'token': link_token})}"


def send_sign_in_email(email: str, code: str, link_token: str) -> None:
    minutes = EmailSignInCode.LIFETIME_MINUTES
    link = sign_in_link(link_token)
    spaced = f"{code[:3]} {code[3:]}"
    text = (
        f"Your Beemoo sign-in code is {spaced}\n\n"
        f"Type it into the Beemoo app, or open this link on the device with the app:\n{link}\n\n"
        f"The code and link work once and expire in {minutes} minutes.\n"
        "If you didn't ask for this, you can ignore this email.\n"
    )
    html = (
        '<div style="font-family:-apple-system,Helvetica,Arial,sans-serif;color:#16305B;max-width:480px">'
        "<p>Your Beemoo sign-in code is</p>"
        f'<p style="font-size:32px;font-weight:800;letter-spacing:6px;margin:8px 0 20px">{escape(spaced)}</p>'
        "<p>Type it into the Beemoo app, or tap the button on the device with the app.</p>"
        f'<p><a href="{escape(link)}" style="display:inline-block;background:#FFD100;color:#16305B;'
        'padding:12px 22px;border-radius:12px;font-weight:800;text-decoration:none">Sign in to Beemoo</a></p>'
        f'<p style="color:#5b6b85;font-size:13px">The code and link work once and expire in {minutes} minutes. '
        "If you didn't ask for this, you can ignore this email.</p></div>"
    )
    # The code stays out of the subject: subjects show on lock screens and in notification previews.
    msg = EmailMultiAlternatives("Your Beemoo sign-in code", text, settings.DEFAULT_FROM_EMAIL, [email])
    msg.attach_alternative(html, "text/html")
    msg.send()
