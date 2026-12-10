# SPDX-License-Identifier: Apache-2.0
"""The daemon against the protocol conformance vectors (src/guilda-core/protocol/conformance) and the schema.

The same vectors are read by the UIs' own tests (src/guilda-ui/winui/tests), so a server and its clients
agree on every message. Each vector scripts a provider and lists client lines and the server lines
expected back; see protocol/README.md for the placeholders.
"""

from __future__ import annotations

import asyncio
import json
from collections.abc import AsyncIterator
from pathlib import Path
from typing import Any

import pytest
from jsonschema import Draft202012Validator

from guilda_core import attachments
from guilda_core.history import HistoryStore, PlainProtector
from guilda_core.policy import Approver, Policy
from guilda_core.rpc import encode
from guilda_core.server import Connection, Hub
from guilda_core.session import Session
from guilda_core.tools.base import RiskTier, Tool, ToolRegistry
from guilda_core.types import (
    Attachment,
    Capabilities,
    ChatRequest,
    Completed,
    Event,
    Message,
    ModelInfo,
    ProviderError,
    Text,
    TextDelta,
    ToolUse,
    Usage,
)
from guilda_core.undo import UndoJournal

PROTOCOL = Path(__file__).resolve().parents[1] / "protocol"
SCHEMA = json.loads((PROTOCOL / "guilda-core.schema.json").read_text(encoding="utf-8"))
VECTORS = sorted((PROTOCOL / "conformance").glob("*.json"))


def validator(name: str) -> Draft202012Validator:
    return Draft202012Validator({**SCHEMA, "$ref": f"#/$defs/{name}"})


# ---------------------------------------------------------------------------- harness


class VectorProvider:
    """Plays the vector's script: one entry per model call; ``hold`` waits until cancelled."""

    name = "scripted"
    capabilities = Capabilities()

    def __init__(self, script: list[dict[str, Any]]) -> None:
        self.script = list(script)

    async def chat(self, request: ChatRequest) -> AsyncIterator[Event]:
        turn = self.script.pop(0)
        if turn.get("hold"):
            await asyncio.Event().wait()
        blocks: list[Text | ToolUse] = []
        if turn.get("echo_attachments"):  # repeat what the model received, so a vector can check it
            last = request.messages[-1]
            echo = "\n".join(attachments.as_text(b) for b in last.content if isinstance(b, Attachment))
            blocks.append(Text(echo))
            yield TextDelta(echo)
        for raw in turn["blocks"]:
            if "text" in raw:
                blocks.append(Text(raw["text"]))
                yield TextDelta(raw["text"])
            else:
                use = raw["tool_use"]
                blocks.append(ToolUse(use["id"], use["name"], use["input"]))
        yield Completed(Message("assistant", list(blocks), provider=self.name), turn["stop"], Usage(10, 5, 2))

    async def count_tokens(self, request: ChatRequest) -> int:
        return 1

    async def list_models(self) -> list[ModelInfo]:
        return []


SCHEMA_VALUE = {"type": "object", "properties": {"value": {"type": "string"}}, "required": ["value"]}


def demo_tools() -> ToolRegistry:
    return ToolRegistry([
        Tool("demo_read", "Read a demo value.", SCHEMA_VALUE, RiskTier.T0, True, lambda a: f"read: {a['value']}"),
        # T1 without undo: the cautious policy asks for it.
        Tool("demo_change", "Change a demo value.", SCHEMA_VALUE, RiskTier.T1, False,
             lambda a: f"changed: {a['value']}"),
    ])


def make_hub(tmp: Path, script: list[dict[str, Any]]) -> Hub:
    def factory(provider: str | None, model: str | None, approver: Approver) -> Session:
        if provider == "missing":
            raise ProviderError("missing", "no API key stored")
        return Session(VectorProvider(script), model or "scripted-1", tools=demo_tools(), policy=Policy(),
                       approver=approver)

    def describe() -> dict[str, Any]:
        return {"providers": [{"name": "scripted", "model": "scripted-1", "default": True}], "privileged": False,
                "ui": {"frontend": "winui", "hotkey": "Ctrl+Alt+Space"}}

    return Hub(factory=factory, describe=describe, history=HistoryStore(tmp / "history", PlainProtector()),
               undo=UndoJournal(tmp / "undo"), privsvc=None, cost=lambda _: "~0.0000 USD", approval_timeout=5)


class QueueChannel:
    def __init__(self) -> None:
        self.inbox: asyncio.Queue[bytes] = asyncio.Queue()
        self.outbox: asyncio.Queue[bytes] = asyncio.Queue()
        self.closed = False

    async def readline(self) -> bytes:
        return await self.inbox.get()

    async def write(self, data: bytes) -> None:
        await self.outbox.put(data)

    async def close(self) -> None:
        self.closed = True


FIXTURES = Path(__file__).resolve().parents[1] / "protocol" / "conformance" / "fixtures"


def substitute(value: Any, saved: dict[str, Any]) -> Any:
    if isinstance(value, str) and value.startswith("${") and value.endswith("}"):
        return saved[value[2:-1]]
    if isinstance(value, str) and value.startswith("$fixture:"):
        return str(FIXTURES / value[len("$fixture:"):])
    if isinstance(value, dict):
        return {k: substitute(v, saved) for k, v in value.items()}
    if isinstance(value, list):
        return [substitute(v, saved) for v in value]
    return value


def match(expected: Any, actual: Any, saved: dict[str, Any], path: str = "$") -> None:
    """Objects match on the expected keys (servers may add keys); lists and scalars match exactly."""
    if isinstance(expected, str):
        if expected == "$any":
            return
        if expected.startswith("$save:"):
            saved[expected[6:]] = actual
            return
        expected = substitute(expected, saved)
    if isinstance(expected, dict):
        assert isinstance(actual, dict), f"{path}: expected an object, got {actual!r}"
        for key, value in expected.items():
            assert key in actual, f"{path}: missing '{key}' in {actual!r}"
            match(value, actual[key], saved, f"{path}.{key}")
    elif isinstance(expected, list):
        assert isinstance(actual, list) and len(actual) == len(expected), f"{path}: {actual!r} != {expected!r}"
        for index, (e, a) in enumerate(zip(expected, actual, strict=True)):
            match(e, a, saved, f"{path}[{index}]")
    else:
        assert actual == expected, f"{path}: {actual!r} != {expected!r}"


def matches(expected: Any, actual: Any, saved: dict[str, Any]) -> bool:
    trial = dict(saved)
    try:
        match(expected, actual, trial)
    except AssertionError:
        return False
    saved.update(trial)
    return True


def check_schema(message: dict[str, Any], methods: dict[Any, str], *, from_client: bool) -> None:
    if from_client:
        validator("request").validate(message)
        validator(f"{message['method']}.params").validate(message.get("params", {}))
        if "id" in message:
            methods[message["id"]] = message["method"]
    elif "method" in message:
        validator("notification").validate(message)
        assert message["method"] in SCHEMA["x-notifications"]
        validator(f"{message['method']}.params").validate(message["params"])
    else:
        validator("response").validate(message)
        if "result" in message:
            validator(f"{methods[message['id']]}.result").validate(message["result"])


async def run_vector(vector: dict[str, Any], tmp: Path) -> None:
    channel = QueueChannel()
    connection = asyncio.create_task(Connection(make_hub(tmp, vector["script"]), channel).run())
    saved: dict[str, Any] = {}
    methods: dict[Any, str] = {}

    async def next_line() -> dict[str, Any]:
        line = await asyncio.wait_for(channel.outbox.get(), 5)
        assert line.endswith(b"\n") and line.count(b"\n") == 1
        message: dict[str, Any] = json.loads(line)
        check_schema(message, methods, from_client=False)
        return message

    for index, step in enumerate(vector["steps"]):
        where = f"{vector['name']} step {index}"
        if "client" in step:
            message = substitute(step["client"], saved)
            if message.get("method") in SCHEMA["x-requests"]:
                # Steps marked invalid send what the schema forbids, to check the server refuses it too.
                errors = list(validator(f"{message['method']}.params").iter_errors(message.get("params", {})))
                assert bool(errors) == bool(step.get("invalid")), f"{where}: schema says {errors or 'valid'}"
                if not errors:
                    check_schema(message, methods, from_client=True)
            channel.inbox.put_nowait(encode(message))
        elif "client_raw" in step:
            channel.inbox.put_nowait(step["client_raw"].encode() + b"\n")
        elif "server" in step:
            actual = await next_line()
            try:
                match(step["server"], actual, saved)
            except AssertionError as exc:
                raise AssertionError(f"{where}: {exc}") from None
        else:
            pending = list(step["server_unordered"])
            for _ in range(len(pending)):
                actual = await next_line()
                found = next((e for e in pending if matches(e, actual, saved)), None)
                assert found is not None, f"{where}: unexpected {actual!r}"
                pending.remove(found)
    channel.inbox.put_nowait(b"")
    await asyncio.wait_for(connection, 5)
    assert channel.outbox.empty(), f"{vector['name']}: unexpected extra messages"
    assert channel.closed


# ---------------------------------------------------------------------------- tests


def test_the_schema_itself_is_valid() -> None:
    Draft202012Validator.check_schema(SCHEMA)
    for method in SCHEMA["x-requests"]:
        assert f"{method}.params" in SCHEMA["$defs"] and f"{method}.result" in SCHEMA["$defs"], method
    for method in SCHEMA["x-notifications"]:
        assert f"{method}.params" in SCHEMA["$defs"], method


@pytest.mark.parametrize("path", VECTORS, ids=[p.stem for p in VECTORS])
def test_conformance_vector(path: Path, tmp_path: Path) -> None:
    vector = json.loads(path.read_text(encoding="utf-8"))
    assert vector["name"] == path.stem
    asyncio.run(run_vector(vector, tmp_path))


def test_every_method_and_notification_is_exercised_by_some_vector() -> None:
    text = "".join(p.read_text(encoding="utf-8") for p in VECTORS)
    for method in SCHEMA["x-requests"] + SCHEMA["x-notifications"]:
        if method == "turn.provider_switched":
            continue  # needs a failing provider chain; covered by test_server.py
        assert f'"{method}"' in text, f"no vector uses {method}"
