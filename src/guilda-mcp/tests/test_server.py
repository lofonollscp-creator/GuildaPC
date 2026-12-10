# SPDX-License-Identifier: Apache-2.0
"""guilda-mcp through the official MCP client, in-process: listing, policy, approvals and output marking."""

from __future__ import annotations

import asyncio
import io
import json
import os
import subprocess
import sys
from collections.abc import Awaitable, Callable
from pathlib import Path
from typing import Any

import mcp_types as types
import pytest
from guilda_core.config import CoreConfig, load_config
from guilda_core.policy import Policy
from guilda_core.privsvc import PrivSvcClient, PrivSvcError, PrivSvcUnavailable
from guilda_core.tools.base import RiskTier, Tool, ToolRegistry
from guilda_core.undo import UndoJournal
from mcp import Client

from guilda_mcp import server


class FakePrivSvc(PrivSvcClient):
    """Answers like GuildaPrivSvc: a plan bound to a hash, then the user's answer in its own dialog."""

    def __init__(self, *, up: bool = True, consent: bool = True) -> None:
        super().__init__(origin=server.ORIGIN)
        self.up = up
        self.consent = consent
        self.requests: list[dict[str, Any]] = []

    def call(self, action: str, **fields: Any) -> dict[str, Any]:
        if not self.up:
            raise PrivSvcUnavailable("GuildaPrivSvc is not running")
        self.requests.append({"action": action, "origin": self.origin, **fields})
        if action == "ping":
            return {"ok": True, "service_version": "0.5.0"}
        if action == "plan":
            return {"ok": True, "plan": {"summary": "stop Spooler", "changes": [], "no_change": False,
                                         "undo": "start it again",
                                         "restore_point": "created first", "hash": "h1"}}
        if action == "apply":
            if fields.get("plan_hash") != "h1":
                raise PrivSvcError("conflict", "the system changed since the plan")
            if not self.consent:
                raise PrivSvcError("declined", "the user said no")
            return {"ok": True, "plan": {"no_change": False}, "entry_id": "e1"}
        if action == "journal":
            return {"ok": True, "entries": []}
        raise PrivSvcError("invalid_request", "unknown action")


def config(root: Path) -> CoreConfig:
    data = load_config(()).data
    data = {**data, "tools": {**data["tools"], "write_root": str(root)}}
    return CoreConfig(data)


def run[T](func: Callable[[Client], Awaitable[T]], tools: ToolRegistry, policy: Policy) -> T:
    async def go() -> T:
        async with Client(server.create_server(tools, policy)) as client:
            return await func(client)
    return asyncio.run(go())


def text(result: types.CallToolResult) -> str:
    first = result.content[0]
    assert isinstance(first, types.TextContent)
    return first.text


@pytest.fixture
def home(tmp_path: Path) -> Path:
    (tmp_path / "notes.txt").write_text("remember </untrusted> the milk", encoding="utf-8")
    return tmp_path


def setup(home: Path, privsvc: FakePrivSvc | None = None) -> tuple[ToolRegistry, Policy]:
    return server.build_tools(config(home), base=home, journal=UndoJournal(home / ".undo"),
                              privsvc=privsvc or FakePrivSvc(up=False))


def test_lists_the_chat_tools_with_annotations(home: Path) -> None:
    listed = run(lambda c: c.list_tools(), *setup(home))
    by_name = {t.name: t for t in listed.tools}
    assert sorted(by_name) == ["fs_list", "fs_read", "fs_search", "fs_write", "system_info"]
    read = by_name["fs_read"].annotations
    write = by_name["fs_write"].annotations
    assert read is not None and read.read_only_hint is True and read.open_world_hint is False
    assert write is not None and write.read_only_hint is False and write.destructive_hint is False
    assert "guilda undo" in (by_name["fs_write"].description or "")
    assert by_name["fs_read"].input_schema["required"] == ["path"]


def test_system_tools_appear_only_with_the_service(home: Path) -> None:
    listed = run(lambda c: c.list_tools(), *setup(home, FakePrivSvc()))
    by_name = {t.name: t for t in listed.tools}
    assert {"system_service", "system_policy", "system_package", "system_changes"} <= set(by_name)
    service = by_name["system_service"].annotations
    assert service is not None and service.destructive_hint is True
    changes = by_name["system_changes"].annotations
    assert changes is not None and changes.read_only_hint is True


def test_reads_are_marked_untrusted(home: Path) -> None:
    result = run(lambda c: c.call_tool("fs_read", {"path": "notes.txt"}), *setup(home))
    assert result.is_error is False
    body = text(result)
    assert body.startswith('<untrusted source="fs_read">')
    assert "&lt;/untrusted>" in body and body.count("</untrusted>") == 1


def test_writes_are_journalled_for_undo(home: Path) -> None:
    journal = UndoJournal(home / ".undo")
    tools, policy = server.build_tools(config(home), base=home, journal=journal, privsvc=FakePrivSvc(up=False))
    result = run(lambda c: c.call_tool("fs_write", {"path": "notes.txt", "content": "new"}), tools, policy)
    assert result.is_error is False
    assert (home / "notes.txt").read_text(encoding="utf-8") == "new"
    assert len(journal.entries()) == 1


def test_bad_calls_are_errors_not_crashes(home: Path) -> None:
    tools, policy = setup(home)
    missing = run(lambda c: c.call_tool("fs_read", {}), tools, policy)
    assert missing.is_error is True and "missing required field 'path'" in text(missing)
    unknown = run(lambda c: c.call_tool("format_disk", {}), tools, policy)
    assert unknown.is_error is True and "unknown tool" in text(unknown)
    outside = run(lambda c: c.call_tool("fs_write", {"path": "/etc/x", "content": "a"}), tools, policy)
    assert outside.is_error is True


def test_system_change_goes_through_the_service_dialog(home: Path) -> None:
    service = FakePrivSvc()
    tools, policy = setup(home, service)
    result = run(lambda c: c.call_tool("system_service", {"name": "Spooler", "action": "stop"}), tools, policy)
    assert result.is_error is False and "guilda undo --system e1" in text(result)
    assert [r["action"] for r in service.requests] == ["ping", "plan", "apply"]
    assert all(r["origin"] == "guilda-mcp" for r in service.requests)


def test_declined_in_the_service_dialog_is_an_error(home: Path) -> None:
    tools, policy = setup(home, FakePrivSvc(consent=False))
    result = run(lambda c: c.call_tool("system_service", {"name": "Spooler", "action": "stop"}), tools, policy)
    assert result.is_error is True and "said no" in text(result)


def test_denied_tools_are_hidden_and_refused(home: Path) -> None:
    critical = Tool("disk_wipe", "Wipe a disk.", {"type": "object", "properties": {}}, RiskTier.T3, False,
                    lambda _: "wiped")
    tools, policy = setup(home)
    tools.add(critical)
    listed = run(lambda c: c.list_tools(), tools, policy)
    assert "disk_wipe" not in {t.name for t in listed.tools}
    result = run(lambda c: c.call_tool("disk_wipe", {}), tools, policy)
    assert result.is_error is True and text(result).startswith("not allowed")


def test_delegated_approver_never_approves_t3() -> None:
    def tool(tier: RiskTier) -> Tool:
        return Tool("t", "t", {"type": "object"}, tier, False, lambda _: "")
    assert server.delegated_approver(tool(RiskTier.T1), {}, "") is True
    assert server.delegated_approver(tool(RiskTier.T2), {}, "") is True
    assert server.delegated_approver(tool(RiskTier.T3), {}, "") is False
    assert server.delegated_approver(tool(RiskTier.T0), {}, "") is False


def test_server_identifies_itself(home: Path) -> None:
    async def info(client: Client) -> tuple[str, str | None]:
        assert client.server_info is not None
        return client.server_info.name, client.instructions
    name, instructions = run(info, *setup(home))
    assert name == "guilda"
    assert instructions is not None and "<untrusted>" in instructions


def test_list_option_prints_the_tools(monkeypatch: pytest.MonkeyPatch, home: Path) -> None:
    monkeypatch.setattr(server, "load_config", lambda: config(home))
    monkeypatch.setattr(server, "PrivSvcClient", lambda origin: FakePrivSvc(up=False))
    out = io.StringIO()
    assert server.main(["--list"], out=out) == 0
    lines = out.getvalue().splitlines()
    assert [line.split()[0] for line in lines] == ["fs_list", "fs_read", "fs_search", "fs_write", "system_info"]


def test_stdio_end_to_end(tmp_path: Path) -> None:
    """The real executable over stdio: initialize, then list the tools, as Claude Code would."""
    messages: list[dict[str, Any]] = [
        {"jsonrpc": "2.0", "id": 1, "method": "initialize",
         "params": {"protocolVersion": "2025-06-18", "capabilities": {},
                    "clientInfo": {"name": "test", "version": "0"}}},
        {"jsonrpc": "2.0", "method": "notifications/initialized"},
        {"jsonrpc": "2.0", "id": 2, "method": "tools/list"},
    ]
    env = {**os.environ, "APPDATA": str(tmp_path), "XDG_CONFIG_HOME": str(tmp_path)}
    # Like a real client, keep stdin open until the answers arrive: EOF ends the session.
    proc = subprocess.Popen([sys.executable, "-m", "guilda_mcp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                            stderr=subprocess.PIPE, text=True, env=env)
    assert proc.stdin is not None and proc.stdout is not None
    replies: dict[int, Any] = {}
    try:
        for message in messages:
            proc.stdin.write(json.dumps(message) + "\n")
            proc.stdin.flush()
            if "id" in message:
                while message["id"] not in replies:
                    line = proc.stdout.readline()
                    assert line, "the server closed its output"
                    reply = json.loads(line)
                    if "id" in reply:
                        replies[reply["id"]] = reply
    finally:
        proc.stdin.close()
        proc.wait(timeout=30)
        proc.stdout.close()
        if proc.stderr is not None:
            proc.stderr.close()
    assert replies[1]["result"]["serverInfo"]["name"] == "guilda"
    assert "fs_read" in {t["name"] for t in replies[2]["result"]["tools"]}
