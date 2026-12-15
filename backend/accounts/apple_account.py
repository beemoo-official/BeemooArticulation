"""Checking Apple's signed proof of which Apple account is using the app.

The app reads StoreKit's `AppTransaction` (signed by the App Store) and sends it as-is. Its
`appTransactionId` is one per Apple account per app: the same after reinstalling on any device,
whether or not the parent ever buys anything. We file a subscription family's data under it so it
comes back on a new phone without a Beemoo account (see the plan doc, "Accounts and where progress
is kept").

Signature checking uses Apple's own App Store Server Library against Apple Root CA - G3
(`accounts/apple/AppleRootCA-G3.cer`, downloaded from apple.com/certificateauthority).
"""
from functools import lru_cache
from pathlib import Path

from django.conf import settings

# Apple's library (and PyJWT) are imported inside verify_app_transaction, so the rest of the
# server keeps running even before `docker compose up -d --build` has installed them.

ROOT_CERT_DIR = Path(__file__).resolve().parent / "apple"


class AppleProofError(Exception):
    """The app's proof couldn't be accepted. `code` says why (for logs and tests)."""

    def __init__(self, code: str):
        super().__init__(code)
        self.code = code


class AppleNotConfigured(Exception):
    """The server is missing a setting needed for this environment (e.g. the App Store app id)."""


@lru_cache(maxsize=1)
def apple_root_certificates() -> tuple[bytes, ...]:
    configured = getattr(settings, "APPLE_ROOT_CERTIFICATES", None)
    if configured is not None:
        return tuple(configured)
    return tuple(p.read_bytes() for p in sorted(ROOT_CERT_DIR.glob("*.cer")))


def _verifier(signed: str, environment_field: str):
    """Reads the environment the data claims, checks it's allowed here, and returns
    (environment name, a verifier for it). Nothing is trusted until the verifier has checked it."""
    import jwt
    from appstoreserverlibrary.models.Environment import Environment
    from appstoreserverlibrary.signed_data_verifier import SignedDataVerifier

    try:
        unverified = jwt.decode(signed, options={"verify_signature": False})
    except Exception:
        raise AppleProofError("unreadable")
    env_name = unverified.get(environment_field)
    try:
        environment = Environment(env_name)
    except ValueError:
        raise AppleProofError("unknown_environment")
    if env_name not in settings.APPLE_ALLOWED_ENVIRONMENTS:
        # "Xcode" data isn't signed by Apple at all, so it's only allowed while developing.
        raise AppleProofError("environment_not_allowed")
    if environment == Environment.PRODUCTION and not settings.APPLE_APP_APPLE_ID:
        raise AppleNotConfigured("APPLE_APP_APPLE_ID is needed to accept App Store (Production) data.")
    return env_name, SignedDataVerifier(
        root_certificates=list(apple_root_certificates()),
        enable_online_checks=settings.APPLE_ONLINE_CHECKS,
        environment=environment,
        bundle_id=settings.APPLE_BUNDLE_ID,
        app_apple_id=settings.APPLE_APP_APPLE_ID or None,
    )


def verify_app_transaction(signed: str) -> tuple[str, str]:
    """Returns (environment, appTransactionId) from a signed AppTransaction, or raises."""
    from appstoreserverlibrary.signed_data_verifier import VerificationException

    env_name, verifier = _verifier(signed, "receiptType")
    try:
        decoded = verifier.verify_and_decode_app_transaction(signed)
    except VerificationException as e:
        raise AppleProofError(f"verification_failed:{e.status.name}")
    if not decoded.appTransactionId:
        raise AppleProofError("no_app_transaction_id")
    return env_name, str(decoded.appTransactionId)


def verify_signed_transaction(signed: str):
    """Returns (environment, decoded transaction) from a signed purchase transaction, or raises."""
    from appstoreserverlibrary.signed_data_verifier import VerificationException

    env_name, verifier = _verifier(signed, "environment")
    try:
        decoded = verifier.verify_and_decode_signed_transaction(signed)
    except VerificationException as e:
        raise AppleProofError(f"verification_failed:{e.status.name}")
    if not decoded.originalTransactionId or not decoded.productId:
        raise AppleProofError("incomplete_transaction")
    return env_name, decoded
