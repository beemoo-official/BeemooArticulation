"""Checking Apple's signed proof of App Store purchases and server notifications.

The app sends StoreKit's signed transactions as-is (a purchase, renewal or restore), and Apple
sends App Store Server Notifications. Nothing in them is trusted until the signature is checked.

Signature checking uses Apple's own App Store Server Library against Apple Root CA - G3
(`accounts/apple/AppleRootCA-G3.cer`, downloaded from apple.com/certificateauthority).
"""
from functools import lru_cache
from pathlib import Path

from django.conf import settings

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


def _unverified(signed: str) -> dict:
    import jwt
    try:
        return jwt.decode(signed, options={"verify_signature": False})
    except Exception:
        raise AppleProofError("unreadable")


def _verifier(signed: str, environment_field: str):
    """Reads the environment the data claims, checks it's allowed here, and returns
    (environment name, a verifier for it). Nothing is trusted until the verifier has checked it."""
    return _verifier_for(_unverified(signed).get(environment_field))


def _verifier_for(env_name):
    from appstoreserverlibrary.models.Environment import Environment
    from appstoreserverlibrary.signed_data_verifier import SignedDataVerifier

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


def verify_notification(signed: str):
    """Checks an App Store Server Notification (version 2) and returns
    (environment, notification, its transaction or None, its renewal info or None), or raises.
    The transaction and renewal info inside are signed by Apple too and checked the same way."""
    from appstoreserverlibrary.signed_data_verifier import VerificationException

    claimed = _unverified(signed)
    section = claimed.get("data") or claimed.get("summary") or {}
    env_name, verifier = _verifier_for(section.get("environment") if isinstance(section, dict) else None)
    try:
        notification = verifier.verify_and_decode_notification(signed)
        data = notification.data
        transaction = (verifier.verify_and_decode_signed_transaction(data.signedTransactionInfo)
                       if data and data.signedTransactionInfo else None)
        renewal = (verifier.verify_and_decode_renewal_info(data.signedRenewalInfo)
                   if data and data.signedRenewalInfo else None)
    except VerificationException as e:
        raise AppleProofError(f"verification_failed:{e.status.name}")
    if transaction is not None and (not transaction.originalTransactionId or not transaction.productId):
        raise AppleProofError("incomplete_transaction")
    return env_name, notification, transaction, renewal
