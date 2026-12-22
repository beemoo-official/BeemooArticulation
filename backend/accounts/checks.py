"""Start-up checks for production (Django system checks; `migrate` runs them when the AWS
container starts, so a failed check stops the new server and the old one keeps running)."""
from django.conf import settings
from django.core.checks import Error, register

# Email backends that don't actually send: fine locally, never in production (sign-in codes
# would go nowhere, or into the server log). The in-memory backend isn't listed: Django's test
# runner switches to it (with DEBUG off) while running the tests.
NOT_SENDING = {
    "django.core.mail.backends.console.EmailBackend",
    "django.core.mail.backends.dummy.EmailBackend",
    "django.core.mail.backends.filebased.EmailBackend",
}
SMTP = "django.core.mail.backends.smtp.EmailBackend"


@register()
def email_really_sends(app_configs, **kwargs):
    if settings.DEBUG:
        return []
    mailer = settings.MAILERS.get("default", {})
    backend = mailer.get("BACKEND", "")
    if backend in NOT_SENDING:
        return [Error(
            f"Email backend {backend} doesn't send email; sign-in codes would never reach parents.",
            hint="Set EMAIL_BACKEND to the SMTP backend and EMAIL_HOST_PASSWORD to the SendGrid API key.",
            id="beemoo.E001",
        )]
    if backend == SMTP and mailer.get("OPTIONS", {}).get("password", "") in ("", "not-set"):
        return [Error(
            "The SendGrid API key (EMAIL_HOST_PASSWORD) isn't set.",
            hint="Put the key in the beemoo SendGrid secret in AWS Secrets Manager.",
            id="beemoo.E002",
        )]
    return []
