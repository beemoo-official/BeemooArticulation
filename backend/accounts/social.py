"""Checking sign-in tokens from Sign in with Apple and Google.

The app gets an "identity token" (a JWT signed by Apple) and sends it here. We check:
  - Apple's signature, with Apple's current public keys (https://appleid.apple.com/auth/keys),
  - issuer https://appleid.apple.com, audience = our bundle id, not expired,
  - the nonce: the app made a random value, gave Apple its SHA-256, and sends us the value
    itself, so a token copied from somewhere else can't be replayed.
"""
import hashlib
import hmac
from dataclasses import dataclass

import jwt
from django.conf import settings

APPLE_ISSUER = "https://appleid.apple.com"
APPLE_KEYS_URL = "https://appleid.apple.com/auth/keys"


class SocialTokenError(Exception):
    """The token isn't valid (bad signature, wrong app, expired, nonce mismatch…)."""


@dataclass
class VerifiedIdentity:
    subject: str
    email: str
    email_verified: bool
    is_private_email: bool


_jwk_clients: dict[str, jwt.PyJWKClient] = {}


def _signing_key(token: str, keys_url: str):
    """The public key that signed `token`, from the provider's key list (cached for an hour)."""
    client = _jwk_clients.get(keys_url)
    if client is None:
        client = _jwk_clients[keys_url] = jwt.PyJWKClient(keys_url, cache_keys=True, lifespan=3600, timeout=10)
    try:
        return client.get_signing_key_from_jwt(token).key
    except jwt.PyJWKClientConnectionError as e:
        raise SocialTokenError("Couldn't reach the sign-in provider to check the token") from e
    except jwt.PyJWKClientError as e:
        raise SocialTokenError("Token signed with an unknown key") from e
    except jwt.InvalidTokenError as e:
        raise SocialTokenError("Not a valid token") from e


def _as_bool(value) -> bool:
    # Apple sends these as true/false or as the strings "true"/"false".
    return value is True or str(value).lower() == "true"


def verify_apple_identity_token(token: str, raw_nonce: str) -> VerifiedIdentity:
    key = _signing_key(token, APPLE_KEYS_URL)
    try:
        claims = jwt.decode(
            token, key, algorithms=["RS256"],
            audience=settings.APPLE_BUNDLE_ID, issuer=APPLE_ISSUER,
            options={"require": ["sub", "iss", "aud", "exp", "iat"]},
            leeway=60,
        )
    except jwt.InvalidTokenError as e:
        raise SocialTokenError(f"Token refused: {e}") from e
    expected_nonce = hashlib.sha256(raw_nonce.encode()).hexdigest()
    if not hmac.compare_digest(str(claims.get("nonce", "")), expected_nonce):
        raise SocialTokenError("Token refused: nonce doesn't match")
    return VerifiedIdentity(
        subject=str(claims["sub"]),
        email=str(claims.get("email") or "").strip().lower(),
        email_verified=_as_bool(claims.get("email_verified")),
        is_private_email=_as_bool(claims.get("is_private_email")),
    )


GOOGLE_ISSUERS = ["https://accounts.google.com", "accounts.google.com"]
GOOGLE_KEYS_URL = "https://www.googleapis.com/oauth2/v3/certs"


class SocialNotConfigured(Exception):
    """GOOGLE_CLIENT_IDS isn't set."""


def verify_google_id_token(token: str, raw_nonce: str) -> VerifiedIdentity:
    """Google's ID token from the app: signed by Google, for our iOS client id, with our nonce."""
    if not settings.GOOGLE_CLIENT_IDS:
        raise SocialNotConfigured("GOOGLE_CLIENT_IDS is not set")
    key = _signing_key(token, GOOGLE_KEYS_URL)
    try:
        claims = jwt.decode(
            token, key, algorithms=["RS256"],
            audience=settings.GOOGLE_CLIENT_IDS, issuer=GOOGLE_ISSUERS,
            options={"require": ["sub", "iss", "aud", "exp", "iat"]},
            leeway=60,
        )
    except jwt.InvalidTokenError as e:
        raise SocialTokenError(f"Token refused: {e}") from e
    # Google puts the nonce in the token as given (the app sends Google the SHA-256 too).
    expected_nonce = hashlib.sha256(raw_nonce.encode()).hexdigest()
    if not hmac.compare_digest(str(claims.get("nonce", "")), expected_nonce):
        raise SocialTokenError("Token refused: nonce doesn't match")
    return VerifiedIdentity(
        subject=str(claims["sub"]),
        email=str(claims.get("email") or "").strip().lower(),
        email_verified=_as_bool(claims.get("email_verified")),
        is_private_email=False,
    )
