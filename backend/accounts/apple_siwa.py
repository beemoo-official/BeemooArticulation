"""Sign in with Apple's server side: the refresh token and revoking it.

At sign-in the app also sends Apple's one-time authorization code; we swap it with Apple for a
refresh token (https://appleid.apple.com/auth/token). When the parent deletes their Beemoo account,
we revoke that token (https://appleid.apple.com/auth/revoke), which Apple requires; Beemoo then
disappears from "Sign in with Apple" in the parent's Apple Account settings.

Both calls authenticate with a short-lived "client secret": a JWT signed with the team's Sign in
with Apple key (.p8). Without the key everything here quietly does nothing.
"""
import logging
import time
from pathlib import Path

import jwt
import requests
from django.conf import settings

log = logging.getLogger(__name__)

TOKEN_URL = "https://appleid.apple.com/auth/token"
REVOKE_URL = "https://appleid.apple.com/auth/revoke"


def _private_key() -> str | None:
    injected = getattr(settings, "APPLE_SIWA_PRIVATE_KEY", "")
    if injected:
        # On AWS the secret starts as a placeholder until deploy.sh stores the real key.
        return injected if "PRIVATE KEY" in injected else None
    path = settings.APPLE_SIWA_PRIVATE_KEY_PATH
    if not path:
        return None
    try:
        return Path(path).read_text()
    except OSError:
        log.warning("Sign in with Apple key file not readable: %s", path)
        return None


def configured() -> bool:
    return bool(settings.APPLE_SIWA_KEY_ID and settings.APPLE_TEAM_ID and _private_key())


def client_secret() -> str:
    now = int(time.time())
    return jwt.encode(
        {"iss": settings.APPLE_TEAM_ID, "iat": now, "exp": now + 300,
         "aud": "https://appleid.apple.com", "sub": settings.APPLE_BUNDLE_ID},
        _private_key(), algorithm="ES256", headers={"kid": settings.APPLE_SIWA_KEY_ID},
    )


def exchange_code(code: str) -> str:
    """The refresh token for the app's one-time code, or "" if that isn't possible."""
    if not code or not configured():
        return ""
    try:
        r = requests.post(TOKEN_URL, timeout=10, data={
            "client_id": settings.APPLE_BUNDLE_ID, "client_secret": client_secret(),
            "code": code, "grant_type": "authorization_code",
        })
    except requests.RequestException as e:
        log.warning("Sign in with Apple token exchange failed: %s", e)
        return ""
    if r.status_code != 200:
        log.warning("Sign in with Apple token exchange refused: %s %s", r.status_code, r.text[:200])
        return ""
    return r.json().get("refresh_token", "")


def revoke(refresh_token: str) -> bool:
    """True if Apple confirmed the revoke (or there was nothing to revoke)."""
    if not refresh_token:
        return True
    if not configured():
        return False
    try:
        r = requests.post(REVOKE_URL, timeout=10, data={
            "client_id": settings.APPLE_BUNDLE_ID, "client_secret": client_secret(),
            "token": refresh_token, "token_type_hint": "refresh_token",
        })
    except requests.RequestException as e:
        log.warning("Sign in with Apple revoke failed: %s", e)
        return False
    if r.status_code != 200:
        log.warning("Sign in with Apple revoke refused: %s %s", r.status_code, r.text[:200])
    return r.status_code == 200
