# SPDX-License-Identifier: Apache-2.0
"""API keys in the OS credential store (Windows: Credential Manager, protected by DPAPI).

Keys are never written to files or persistent environment variables (spec 8.1).
"""

from __future__ import annotations

import keyring
from keyring.errors import PasswordDeleteError

SERVICE = "GuildaOS"


def _user(provider: str) -> str:
    return f"provider:{provider}"


def get_api_key(provider: str) -> str | None:
    return keyring.get_password(SERVICE, _user(provider))


def set_api_key(provider: str, key: str) -> None:
    key = key.strip()
    if not key or any(c in key for c in "\r\n\x00"):
        raise ValueError("The API key is empty or contains line breaks.")
    keyring.set_password(SERVICE, _user(provider), key)


def delete_api_key(provider: str) -> bool:
    try:
        keyring.delete_password(SERVICE, _user(provider))
    except PasswordDeleteError:
        return False
    return True


def backend_name() -> str:
    backend = keyring.get_keyring()
    return f"{type(backend).__module__}.{type(backend).__name__}"
