"""Encrypting secrets we keep for parents (for now: Sign in with Apple refresh tokens).

The key comes from BEEMOO_FIELD_KEYS (on AWS: Secrets Manager, never the database or git). It may
hold several keys separated by commas: the first encrypts, all of them decrypt, so a key can be
replaced without losing what's stored. Locally, with no key set, one is derived from the
development SECRET_KEY so nothing needs setting up.

Each key is any long random string; it's turned into a Fernet key (AES-128 + HMAC-SHA256) by
hashing, so AWS can generate it like any other secret.
"""
import base64
import hashlib
import logging
from functools import lru_cache

from cryptography.fernet import Fernet, InvalidToken, MultiFernet
from django.conf import settings
from django.db import models

log = logging.getLogger(__name__)

PREFIX = "enc1:"   # marks an encrypted value; anything without it is legacy plain text


def _fernet_key(secret: str) -> bytes:
    return base64.urlsafe_b64encode(hashlib.sha256(secret.encode()).digest())


@lru_cache(maxsize=4)
def _cipher(keys: tuple[str, ...]) -> MultiFernet:
    return MultiFernet([Fernet(_fernet_key(k)) for k in keys])


def cipher() -> MultiFernet:
    return _cipher(tuple(settings.FIELD_ENCRYPTION_KEYS))


def encrypt(plain: str) -> str:
    if not plain or plain.startswith(PREFIX):
        return plain
    return PREFIX + cipher().encrypt(plain.encode()).decode()


def decrypt(stored: str) -> str:
    if not stored or not stored.startswith(PREFIX):
        return stored or ""          # empty, or stored before encryption existed
    try:
        return cipher().decrypt(stored[len(PREFIX):].encode()).decode()
    except InvalidToken:
        log.error("An encrypted value couldn't be decrypted with the configured keys (BEEMOO_FIELD_KEYS).")
        return ""


class EncryptedTextField(models.TextField):
    """A text column that's encrypted in the database and plain text in Python."""

    def from_db_value(self, value, expression, connection):
        return decrypt(value) if value is not None else value

    def to_python(self, value):
        return decrypt(value) if isinstance(value, str) else value

    def get_prep_value(self, value):
        value = super().get_prep_value(value)
        return encrypt(value) if isinstance(value, str) else value
