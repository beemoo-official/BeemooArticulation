"""Keeping a recorded Apple subscription up to date from Apple's signed transactions."""
from datetime import datetime, timezone as dt_tz


def from_ms(ms):
    return datetime.fromtimestamp(ms / 1000, tz=dt_tz.utc) if ms else None


def apply_transaction(sub, t) -> None:
    """Updates `sub` (not saved) from a verified transaction. Renewals arrive in any order, so the
    latest expiry seen is kept; refund status follows the newest transaction Apple signed."""
    expires = from_ms(t.expiresDate)
    if sub.expires_at is None or (expires and expires > sub.expires_at):
        sub.expires_at = expires
        sub.product_id = t.productId
    elif not sub.product_id:
        sub.product_id = t.productId
    signed = getattr(t, "signedDate", None)
    if sub.status_signed_at is None or signed is None or signed >= sub.status_signed_at:
        sub.revoked_at = from_ms(t.revocationDate)
        if signed:
            sub.status_signed_at = signed
    sub.app_transaction_id = getattr(t, "appTransactionId", None) or sub.app_transaction_id
