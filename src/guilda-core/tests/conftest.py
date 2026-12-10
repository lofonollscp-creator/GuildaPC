# SPDX-License-Identifier: Apache-2.0
"""Shared fixtures: an in-memory key store and HTTP transports that replay streamed responses.

Provider tests drive the real SDKs (anthropic, openai, mistralai) against ``httpx2.MockTransport``,
so the request each SDK builds and the stream it parses are the real ones; only the network is fake.
"""

from __future__ import annotations

import json
from collections.abc import Callable, Iterator
from typing import Any

import httpx2
import keyring
import pytest
from keyring.backend import KeyringBackend
from keyring.errors import PasswordDeleteError


class MemoryKeyring(KeyringBackend):
    priority = 1

    def __init__(self) -> None:
        super().__init__()  # type: ignore[no-untyped-call]
        self.store: dict[tuple[str, str], str] = {}

    def get_password(self, service: str, username: str) -> str | None:
        return self.store.get((service, username))

    def set_password(self, service: str, username: str, password: str) -> None:
        self.store[(service, username)] = password

    def delete_password(self, service: str, username: str) -> None:
        if (service, username) not in self.store:
            raise PasswordDeleteError("missing")
        del self.store[(service, username)]


@pytest.fixture(autouse=True)
def memory_keyring() -> Iterator[MemoryKeyring]:
    previous = keyring.get_keyring()
    backend = MemoryKeyring()
    keyring.set_keyring(backend)
    yield backend
    keyring.set_keyring(previous)


def sse(events: list[tuple[str | None, Any]]) -> bytes:
    """Server-sent events; a ``None`` event name writes only the data line (OpenAI/Mistral style)."""
    out = []
    for name, data in events:
        payload = data if isinstance(data, str) else json.dumps(data)
        out.append((f"event: {name}\n" if name else "") + f"data: {payload}\n\n")
    return "".join(out).encode()


class Recorder:
    """Replays one canned response per request and keeps every request for assertions."""

    def __init__(self, responses: list[bytes]) -> None:
        self.responses = list(responses)
        self.requests: list[httpx2.Request] = []

    def handler(self, request: httpx2.Request) -> httpx2.Response:
        self.requests.append(request)
        if not self.responses:
            return httpx2.Response(500, json={"error": {"type": "api_error", "message": "no more responses"}})
        body = self.responses.pop(0)
        if body.startswith(b"{"):
            return httpx2.Response(200, content=body, headers={"content-type": "application/json"})
        return httpx2.Response(200, content=body, headers={"content-type": "text/event-stream"})

    def json(self, index: int) -> dict[str, Any]:
        value: dict[str, Any] = json.loads(self.requests[index].content)
        return value

    @property
    def transport(self) -> httpx2.MockTransport:
        return httpx2.MockTransport(self.handler)


@pytest.fixture
def recorder() -> Callable[[list[bytes]], Recorder]:
    return Recorder
