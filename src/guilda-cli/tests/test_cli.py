# SPDX-License-Identifier: GPL-3.0-or-later
"""The ``guilda`` command with a scripted provider and an in-memory key store."""

from __future__ import annotations

import io
from collections.abc import AsyncIterator, Iterator
from pathlib import Path

import keyring
import pytest
from guilda_core.config import load_config
from guilda_core.session import Session
from guilda_core.types import Capabilities, ChatRequest, Completed, Event, Message, ModelInfo, Text, TextDelta, Usage
from keyring.backend import KeyringBackend

import guilda_cli.main as cli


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
        self.store.pop((service, username))


class Echo:
    name = "echo"
    capabilities = Capabilities()

    async def chat(self, request: ChatRequest) -> AsyncIterator[Event]:
        yield TextDelta("echo: " + request.messages[-1].text)
        yield Completed(Message("assistant", [Text("echo")]), "end_turn", Usage(3, 2))

    async def count_tokens(self, request: ChatRequest) -> int:
        return 1

    async def list_models(self) -> list[ModelInfo]:
        return [ModelInfo("echo-1", "Echo One")]


@pytest.fixture(autouse=True)
def isolated(monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> Iterator[MemoryKeyring]:
    previous = keyring.get_keyring()
    backend = MemoryKeyring()
    keyring.set_keyring(backend)
    monkeypatch.setattr(cli, "load_config", lambda: load_config(()))
    yield backend
    keyring.set_keyring(previous)


def call(*argv: str) -> tuple[int, str]:
    out = io.StringIO()
    return cli.main(list(argv), out=out), out.getvalue()


def test_providers_lists_every_provider_and_key_status(isolated: MemoryKeyring) -> None:
    isolated.store[("GuildaOS", "provider:openai")] = "sk"
    code, text = call("providers")
    assert code == 0
    lines = {line.split()[0]: line for line in text.splitlines()}
    assert set(lines) >= {"anthropic", "openai", "mistral", "openrouter", "ollama", "compatible"}
    assert "claude-sonnet-5-5" in lines["anthropic"] and "(default)" in lines["anthropic"]
    assert "key stored" in lines["openai"] and "no key" in lines["mistral"]
    assert "no key needed" in lines["ollama"]


def test_chat_one_shot(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(cli, "create_session", lambda config, **kw: Session(Echo(), "echo-1"))
    code, text = call("chat", "hola", "mundo")
    assert code == 0
    assert "echo: hola mundo" in text
    assert "[tokens: 3 in, 2 out" in text


def test_key_set_and_status(monkeypatch: pytest.MonkeyPatch, isolated: MemoryKeyring) -> None:
    monkeypatch.setattr("getpass.getpass", lambda prompt: "sk-secret")
    assert call("key", "set", "mistral")[0] == 0
    assert isolated.store[("GuildaOS", "provider:mistral")] == "sk-secret"
    assert call("key", "status", "mistral")[1] == "stored\n"
    assert call("key", "delete", "mistral")[1] == "Deleted.\n"


def test_errors_are_short_messages(capsys: pytest.CaptureFixture[str]) -> None:
    code, _ = call("chat", "-p", "openai", "hi")
    assert code == 2
    assert "guilda: openai: no model set" in capsys.readouterr().err
