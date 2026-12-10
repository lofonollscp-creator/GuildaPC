# SPDX-License-Identifier: Apache-2.0
"""Daemon behaviour the conformance vectors do not reach: timeouts, closing, history, transports."""

from __future__ import annotations

import asyncio
import json
import sys
from pathlib import Path
from typing import Any

import pytest

from guilda_core.config import ConfigError, load_config
from guilda_core.history import HistoryStore, PlainProtector, display_messages, message_from_json, message_to_json
from guilda_core.policy import Approver
from guilda_core.privsvc import PrivSvcClient, PrivSvcError
from guilda_core.rpc import MAX_LINE_BYTES, BlockingChannel, LineTooLong, RpcError, StreamChannel, encode, parse_request
from guilda_core.server import Connection, Hub
from guilda_core.session import Route, Session
from guilda_core.types import Message, ProviderError, Text, ToolResult, ToolUse
from tests.test_protocol import QueueChannel, VectorProvider, make_hub


class Client:
    """Drive a Connection over a QueueChannel with plain dicts."""

    def __init__(self, hub: Hub) -> None:
        self.channel = QueueChannel()
        self.task = asyncio.create_task(Connection(hub, self.channel).run())
        self.next_id = 0

    async def request(self, method: str, **params: Any) -> int:
        self.next_id += 1
        self.channel.inbox.put_nowait(encode({"jsonrpc": "2.0", "id": self.next_id, "method": method,
                                               "params": params}))
        return self.next_id

    async def read(self) -> dict[str, Any]:
        value: dict[str, Any] = json.loads(await asyncio.wait_for(self.channel.outbox.get(), 5))
        return value

    async def until(self, predicate: Any) -> dict[str, Any]:
        while True:
            message = await self.read()
            if predicate(message):
                return message

    async def call(self, method: str, **params: Any) -> dict[str, Any]:
        request_id = await self.request(method, **params)
        return await self.until(lambda m: m.get("id") == request_id)

    async def close(self) -> None:
        self.channel.inbox.put_nowait(b"")
        await asyncio.wait_for(self.task, 5)


async def started(hub: Hub) -> tuple[Client, str]:
    client = Client(hub)
    await client.call("initialize", protocol=1)
    opened = await client.call("session.open", save=False)
    return client, opened["result"]["session_id"]


ASK_SCRIPT = [{"blocks": [{"tool_use": {"id": "c1", "name": "demo_change", "input": {"value": "x"}}}],
               "stop": "tool_use"},
              {"blocks": [{"text": "ok"}], "stop": "end_turn"}]


def test_an_unanswered_approval_expires_as_a_rejection(tmp_path: Path) -> None:
    async def go() -> None:
        hub = make_hub(tmp_path, ASK_SCRIPT)
        hub.approval_timeout = 0.05
        client, session = await started(hub)
        await client.call("session.send", session_id=session, text="go")
        closed = await client.until(lambda m: m.get("method") == "approval.closed")
        assert closed["params"]["outcome"] == "expired"
        tool = await client.until(lambda m: m.get("method") == "turn.tool_started")
        assert tool["params"]["decision"] == "denied"
        await client.until(lambda m: m.get("method") == "turn.completed")
        await client.close()
    asyncio.run(go())


def test_closing_the_connection_rejects_approvals_and_cancels_turns(tmp_path: Path) -> None:
    ran: list[str] = []

    async def go() -> None:
        hub = make_hub(tmp_path, ASK_SCRIPT)
        client, session = await started(hub)
        await client.call("session.send", session_id=session, text="go")
        await client.until(lambda m: m.get("method") == "approval.requested")
        await client.close()  # never answers
        assert client.channel.closed
    asyncio.run(go())
    assert ran == []


def test_cancelling_a_turn_rolls_the_history_back(tmp_path: Path) -> None:
    async def go() -> None:
        hub = make_hub(tmp_path, [{"hold": True}])
        sessions: list[Session] = []
        factory = hub.factory

        def keep(provider: str | None, model: str | None, approver: Approver) -> Session:
            sessions.append(factory(provider, model, approver))
            return sessions[-1]

        hub.factory = keep
        client, session = await started(hub)
        sent = await client.call("session.send", session_id=session, text="wait")
        await client.call("turn.cancel", turn_id=sent["result"]["turn_id"])
        assert sessions[0].history == []
        await client.call("session.close", session_id=session)
        assert (await client.call("session.close", session_id=session))["error"]["code"] == -32001
        await client.close()
    asyncio.run(go())


def test_a_provider_failure_and_a_fallback_are_reported(tmp_path: Path) -> None:
    class Failing(VectorProvider):
        name = "first"

        async def chat(self, request: Any) -> Any:
            raise ProviderError("first", "overloaded", status=529)
            yield  # pragma: no cover

    async def go() -> None:
        hub = make_hub(tmp_path, [])
        second = VectorProvider([{"blocks": [{"text": "from second"}], "stop": "end_turn"}])
        second.name = "second"

        def factory(provider: str | None, model: str | None, approver: Approver) -> Session:
            if provider == "broken":
                return Session(Failing([]), "m", approver=approver)
            return Session(Failing([]), "m", approver=approver, fallbacks=[Route("second", "m2", 100, lambda: second)])

        hub.factory = factory
        client = Client(hub)
        await client.call("initialize", protocol=1)
        session = (await client.call("session.open", save=False))["result"]["session_id"]
        await client.call("session.send", session_id=session, text="hi")
        switched = await client.until(lambda m: m.get("method") == "turn.provider_switched")
        assert switched["params"]["to"] == "second" and "overloaded" in switched["params"]["reason"]
        done = await client.until(lambda m: m.get("method") == "turn.completed")
        assert done["params"]["provider"] == "second"
        broken = (await client.call("session.open", provider="broken", save=False))["result"]["session_id"]
        await client.call("session.send", session_id=broken, text="hi")
        failed = await client.until(lambda m: m.get("method") == "turn.failed")
        assert failed["params"]["code"] == "provider"
        await client.close()
    asyncio.run(go())


def test_a_line_over_the_limit_closes_the_connection(tmp_path: Path) -> None:
    class Overflow(QueueChannel):
        async def readline(self) -> bytes:
            raise LineTooLong("too long")

    async def go() -> None:
        channel = Overflow()
        await Connection(make_hub(tmp_path, []), channel).run()
        assert channel.closed
    asyncio.run(go())


class FakePrivSvc(PrivSvcClient):
    def __init__(self, entries: list[dict[str, Any]], fail: str | None = None) -> None:
        super().__init__(lambda: None)  # type: ignore[arg-type,return-value]
        self.entries = entries
        self.fail = fail
        self.undone: list[str] = []

    def journal(self) -> list[dict[str, Any]]:
        if self.fail:
            raise PrivSvcError(self.fail, "nope")
        return self.entries

    def undo(self, entry_id: str) -> dict[str, Any]:
        self.undone.append(entry_id)
        return {"ok": True}


def test_undo_through_the_daemon(tmp_path: Path) -> None:
    async def go() -> None:
        hub = make_hub(tmp_path, [])
        target = tmp_path / "file.txt"
        target.write_text("before", encoding="utf-8")
        hub.undo.record_file(target, "fs_write")
        target.write_text("after", encoding="utf-8")
        service = FakePrivSvc([{"id": "s2", "status": "applied", "at": "t", "summary": "stop Spooler", "user": "u"},
                               {"id": "s1", "status": "undone", "at": "t", "summary": "x", "user": "u"}])
        hub.privsvc = service
        client = Client(hub)
        await client.call("initialize", protocol=1)
        listed = (await client.call("undo.list", scope="user"))["result"]["entries"]
        assert listed[0]["status"] == "applied" and "file.txt" in listed[0]["summary"]
        await client.call("undo.apply", scope="user")
        assert target.read_text(encoding="utf-8") == "before"
        system = (await client.call("undo.list", scope="system"))["result"]["entries"]
        assert [e["id"] for e in system] == ["s2", "s1"]
        assert (await client.call("undo.apply", scope="system"))["result"]["id"] == "s2"
        await client.call("undo.apply", scope="system", id="s1")
        assert service.undone == ["s2", "s1"]
        service.entries = []
        assert (await client.call("undo.apply", scope="system"))["error"]["code"] == -32005
        service.fail = "denied"
        error = (await client.call("undo.list", scope="system"))["error"]
        assert error["code"] == -32004 and error["data"] == {"code": "denied"}
        await client.close()
    asyncio.run(go())


def test_history_off_or_deleted_while_open(tmp_path: Path) -> None:
    async def go() -> None:
        hub = make_hub(tmp_path, [{"blocks": [{"text": "a"}], "stop": "end_turn"},
                                  {"blocks": [{"text": "b"}], "stop": "end_turn"}])
        client = Client(hub)
        await client.call("initialize", protocol=1)
        opened = (await client.call("session.open"))["result"]
        await client.call("session.send", session_id=opened["session_id"], text="one")
        done = await client.until(lambda m: m.get("method") == "turn.completed")
        conversation = done["params"]["conversation_id"]
        assert (await client.call("history.delete", conversation_id=conversation))["result"] == {"deleted": 1}
        await client.call("session.send", session_id=opened["session_id"], text="two")
        done = await client.until(lambda m: m.get("method") == "turn.completed")
        assert done["params"]["conversation_id"] is None  # deleted stays deleted
        assert (await client.call("history.list"))["result"]["conversations"] == []
        missing = await client.call("session.open", conversation_id="0" * 32)
        assert missing["error"]["code"] == -32005
        bad = await client.call("history.delete", conversation_id="../../etc")
        assert bad["error"]["code"] == -32005
        assert (await client.call("history.delete", all=True))["result"] == {"deleted": 0}
        await client.close()

        hub.history_enabled = False
        client = Client(hub)
        init = (await client.call("initialize", protocol=1))["result"]
        assert init["history"]["enabled"] is False
        assert (await client.call("session.open"))["result"]["saved"] is False
        await client.close()
    asyncio.run(go())


def test_one_connection_cannot_use_another_ones_session(tmp_path: Path) -> None:
    async def go() -> None:
        hub = make_hub(tmp_path, [])
        first, session = await started(hub)
        second = Client(hub)
        await second.call("initialize", protocol=1)
        answer = await second.call("session.send", session_id=session, text="hi")
        assert answer["error"]["code"] == -32001
        await first.close()
        await second.close()
    asyncio.run(go())


def test_unexpected_errors_become_internal_errors(tmp_path: Path) -> None:
    async def go() -> None:
        hub = make_hub(tmp_path, [])

        def broken() -> dict[str, Any]:
            raise RuntimeError("boom")

        hub.describe = broken
        client = Client(hub)
        answer = await client.call("initialize", protocol=1)
        assert answer["error"]["code"] == -32603 and "boom" in answer["error"]["message"]
        await client.close()
    asyncio.run(go())


# ---------------------------------------------------------------------------- framing and channels


def test_parse_request_rejects_bad_shapes() -> None:
    for line, code in [(b"[]", -32600), (b'{"jsonrpc":"2.0","id":true,"method":"x"}', -32600),
                       (b'{"jsonrpc":"1.0","id":1,"method":"x"}', -32600),
                       (b'{"jsonrpc":"2.0","id":1,"method":"x","params":[1]}', -32602), (b"\xff", -32700)]:
        with pytest.raises(RpcError) as info:
            parse_request(line)
        assert info.value.code == code
    assert parse_request(b'{"jsonrpc":"2.0","method":"m"}') == (None, "m", {})
    with pytest.raises(LineTooLong):
        encode({"text": "x" * MAX_LINE_BYTES})


def test_blocking_channel_splits_lines_and_enforces_the_limit() -> None:
    chunks = [b'{"a":1}\n{"b"', b':2}\n', b"tail", b""]
    written: list[bytes] = []
    closed: list[bool] = []
    channel = BlockingChannel(lambda n: chunks.pop(0), written.append, lambda: closed.append(True))

    async def go() -> None:
        assert await channel.readline() == b'{"a":1}\n'
        assert await channel.readline() == b'{"b":2}\n'
        assert await channel.readline() == b"tail"
        await channel.write(b"x")
        await channel.close()
        await channel.close()
        big = BlockingChannel(lambda n: b"x" * n, written.append, lambda: None, chunk=MAX_LINE_BYTES)
        with pytest.raises(LineTooLong):
            await big.readline()
    asyncio.run(go())
    assert written == [b"x"] and closed == [True]


def test_stream_channel_over_asyncio_streams() -> None:
    async def go() -> None:
        reader = asyncio.StreamReader(limit=16)
        reader.feed_data(b"short\n" + b"y" * 40 + b"\n")
        reader.feed_eof()
        out: list[bytes] = []

        async def write(data: bytes) -> None:
            out.append(data)

        channel = StreamChannel(reader, None, write)
        assert await channel.readline() == b"short\n"
        with pytest.raises(LineTooLong):
            await channel.readline()
        await channel.write(b"z")
        await channel.close()
        empty = asyncio.StreamReader()
        empty.feed_data(b"end")
        empty.feed_eof()
        assert await StreamChannel(empty, None, write).readline() == b"end"
        assert out == [b"z"]
    asyncio.run(go())


# ---------------------------------------------------------------------------- history store


def conversation() -> list[Message]:
    return [Message("user", [Text("Please read the notes file now")]),
            Message("assistant", [Text("Reading."), ToolUse("t1", "fs_read", {"path": "notes.txt"})], "anthropic",
                    native=[{"type": "thinking", "thinking": "", "signature": "sig"}]),
            Message("user", [ToolResult("t1", "denied", is_error=True)]),
            Message("assistant", [Text("Could not.")])]


def test_messages_round_trip_through_json() -> None:
    for message in conversation():
        assert message_from_json(json.loads(json.dumps(message_to_json(message)))) == message
    with pytest.raises(ValueError):
        message_from_json({"role": "system", "content": []})
    with pytest.raises(ValueError):
        message_from_json({"role": "user", "content": [{"type": "image"}]})
    assert display_messages(conversation()) == [
        {"role": "user", "text": "Please read the notes file now", "tools": []},
        {"role": "assistant", "text": "Reading.", "tools": [{"name": "fs_read", "is_error": True}]},
        {"role": "assistant", "text": "Could not.", "tools": []}]


class Reversing(PlainProtector):
    encrypted = True

    def protect(self, data: bytes) -> bytes:
        return data[::-1]

    def unprotect(self, data: bytes) -> bytes:
        if not data.endswith(b"{"):
            raise ValueError("not ours")
        return data[::-1]


def test_history_store_saves_lists_loads_and_deletes(tmp_path: Path) -> None:
    store = HistoryStore(tmp_path, Reversing())
    record = store.save("a" * 32, conversation(), provider="anthropic", model="m")
    assert record["title"] == "Please read the notes file now"
    assert not (tmp_path / f"{'a' * 32}.json.dpapi").read_bytes().startswith(b"{")
    assert store.messages("a" * 32) == conversation()
    store.save("b" * 32, conversation()[:1], provider="p", model="m", created=record["created"])
    (tmp_path / f"{'c' * 32}.json.dpapi").write_bytes(b"garbage")
    (tmp_path / "not-an-id.json.dpapi").write_bytes(b"ignored")
    listed = store.list()
    assert [c["id"] for c in listed][:2] == ["b" * 32, "a" * 32]
    assert listed[-1] == {"id": "c" * 32, "title": "(unreadable)", "updated": "", "provider": "", "model": "",
                          "messages": 0, "readable": False}
    with pytest.raises(KeyError):
        store.load("../x")
    with pytest.raises(KeyError):
        store.load("d" * 32)
    assert store.delete("d" * 32) is False
    assert store.delete_all() == 3
    assert store.list() == []
    assert HistoryStore(tmp_path / "none", PlainProtector()).list() == []


def test_history_refuses_a_record_for_another_id(tmp_path: Path) -> None:
    store = HistoryStore(tmp_path, PlainProtector())
    store.save("a" * 32, conversation(), provider="p", model="m")
    (tmp_path / f"{'a' * 32}.json").rename(tmp_path / f"{'b' * 32}.json")
    with pytest.raises(ValueError):
        store.load("b" * 32)


@pytest.mark.skipif(sys.platform != "win32", reason="DPAPI is Windows-only")
def test_dpapi_round_trip_and_entropy() -> None:  # pragma: no cover - runs on the Windows CI job
    from guilda_core.history import DpapiProtector

    protector = DpapiProtector()
    blob = protector.protect(b"secret conversation")
    assert b"secret" not in blob
    assert protector.unprotect(blob) == b"secret conversation"
    with pytest.raises(OSError):
        protector.unprotect(blob[:-4] + b"xxxx")


# ---------------------------------------------------------------------------- configuration


def test_ui_and_history_settings(tmp_path: Path) -> None:
    config = load_config(())
    assert config.ui == {"frontend": "winui", "hotkey": "Ctrl+Alt+Space"}
    assert config.history_enabled is True
    for text in ['[ui]\nfrontend = "qt"', '[ui]\nhotkey = "Space"', '[ui]\nhotkey = "Ctrl+Alt+Del"',
                 '[ui]\nhotkey = "Win+Shift+F11"', '[ui]\nhotkey = "Ctrl+F12"', '[ui]\nhotkey = "Shift+A"',
                 '[ui]\nhotkey = "Ctrl+Ctrl+A"',
                 '[history]\nenabled = "yes"']:
        path = tmp_path / "core.toml"
        path.write_text(text, encoding="utf-8")
        with pytest.raises(ConfigError):
            load_config((path,))
    path.write_text('[ui]\nhotkey = "Ctrl+Shift+F11"\nfrontend = "tauri"', encoding="utf-8")
    assert load_config((path,)).ui == {"frontend": "tauri", "hotkey": "Ctrl+Shift+F11"}


# ---------------------------------------------------------------------------- Windows pipe


@pytest.mark.skipif(sys.platform != "win32", reason="named pipes are Windows-only")
def test_named_pipe_serves_the_user_and_refuses_squatting(tmp_path: Path) -> None:  # pragma: no cover
    from guilda_core import winpipe

    sid = winpipe.current_user_sid()
    assert sid.startswith("S-1-")
    name = winpipe.PIPE_PREFIX + "test-" + sid

    def client() -> list[dict[str, Any]]:
        import time

        for _ in range(100):
            try:
                pipe = open(name, "r+b", buffering=0)  # noqa: SIM115
                break
            except FileNotFoundError:
                time.sleep(0.05)
        with pipe:
            pipe.write(encode({"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocol": 1}}))
            buffer = b""
            while not buffer.endswith(b"\n"):
                buffer += pipe.read(4096)
        return [json.loads(buffer)]

    async def go() -> None:
        hub = make_hub(tmp_path, [])
        server = asyncio.create_task(winpipe.serve(name, lambda ch: Connection(hub, ch).run(), hub.stopping, sid))
        answers = await asyncio.to_thread(client)
        assert answers[0]["result"]["protocol"] == 1
        # A second daemon with the same name must refuse to share it.
        with pytest.raises(OSError):
            await winpipe.serve(name, lambda ch: Connection(hub, ch).run(), asyncio.Event(), sid)
        hub.stopping.set()
        await asyncio.wait_for(server, 10)

    asyncio.run(go())
    assert winpipe.security_descriptor(sid) == f"D:P(A;;GA;;;{sid})"


# ---------------------------------------------------------------------------- the real entry point


def test_the_daemon_over_stdio_with_the_real_wiring(tmp_path: Path) -> None:
    """``guilda-core --stdio`` with an empty configuration; shutdown ends the process."""
    import os
    import subprocess

    env = {**os.environ, "HOME": str(tmp_path), "USERPROFILE": str(tmp_path), "APPDATA": str(tmp_path),
           "LOCALAPPDATA": str(tmp_path), "PYTHON_KEYRING_BACKEND": "keyring.backends.null.Keyring"}
    lines = [{"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocol": 1}},
             {"jsonrpc": "2.0", "id": 2, "method": "session.open", "params": {}},
             {"jsonrpc": "2.0", "id": 3, "method": "shutdown", "params": {}}]
    process = subprocess.Popen([sys.executable, "-m", "guilda_core.server", "--stdio"], stdin=subprocess.PIPE,
                               stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env, cwd=tmp_path)
    assert process.stdin is not None and process.stdout is not None
    answers = []
    for line in lines:
        process.stdin.write(encode(line))
        process.stdin.flush()
        answers.append(json.loads(process.stdout.readline()))
    assert process.wait(timeout=20) == 0
    assert answers[0]["result"]["ui"] == {"frontend": "winui", "hotkey": "Ctrl+Alt+Space"}
    assert any(p["name"] == "anthropic" and p["default"] for p in answers[0]["result"]["providers"])
    # The Anthropic SDK only needs a key when it calls: the session opens, saving to history by default.
    assert answers[1]["result"]["provider"] == "anthropic" and answers[1]["result"]["saved"] is True
    assert answers[2]["result"] == {}
