# SPDX-License-Identifier: Apache-2.0
"""GuildaPrivSvc client and the T2 system tools, against an in-memory service using the real framing."""

from __future__ import annotations

import base64
import hashlib
import io
import json
import shutil
import struct
import sys
from pathlib import Path
from typing import Any

import pytest

from guilda_core.app import create_session
from guilda_core.config import load_config
from guilda_core.localrepo import LocalRepo
from guilda_core.policy import Decision, Policy
from guilda_core.privsvc import (
    MAX_MESSAGE_BYTES,
    PrivSvcClient,
    PrivSvcError,
    PrivSvcUnavailable,
    _open_pipe,
    encode_frame,
    format_build,
    format_plan,
    read_frame,
)
from guilda_core.session import Session
from guilda_core.tools.base import RiskTier, Tool, ToolError, ToolRegistry
from guilda_core.tools.system import (
    SystemTools,
    overlay_operation,
    rebuild_operation,
    registry_operation,
    service_operation,
    winget_operation,
)
from guilda_core.types import Text, ToolFinished, ToolStarted, ToolUse
from guilda_core.undo import UndoJournal
from tests.test_core import ScriptedProvider, run


class FakeService:
    """Answers like GuildaPrivSvc: plans bound to a hash, consent, a journal and undo."""

    def __init__(self) -> None:
        self.state: dict[str, str] = {}
        self.journal: list[dict[str, Any]] = []
        self.requests: list[dict[str, Any]] = []
        self.consent = True
        self.down = False
        self.build: dict[str, Any] = {"state": "idle"}

    def _plan(self, op: dict[str, Any]) -> dict[str, Any]:
        if op.get("value_name") == "SmartScreenEnabled":
            raise PrivSvcError("denied", "values about SmartScreen are protected")
        target = json.dumps({k: v for k, v in op.items() if k != "data"}, sort_keys=True)
        before = self.state.get(target, "(not set)")
        after = str(op.get("data", op["kind"]))
        digest = hashlib.sha256(f"{json.dumps(op, sort_keys=True)}|{before}".encode()).hexdigest()
        return {"summary": f"{op['kind']} {op.get('name') or op.get('value_name') or op.get('package_id')}",
                "changes": [] if before == after else [{"target": target, "before": before, "after": after}],
                "no_change": before == after, "undo": "put it back",
                "restore_point": "a restore point will be created first",
                "hash": digest, "_target": target, "_after": after}

    def handle(self, request: dict[str, Any]) -> dict[str, Any]:
        self.requests.append(request)
        base = {"v": 1, "id": request["id"]}
        try:
            action = request["action"]
            if action == "ping":
                return {**base, "ok": True, "service_version": "0.5.0"}
            if action == "plan":
                plan = self._plan(request["operation"])
                return {**base, "ok": True, "plan": {k: v for k, v in plan.items() if not k.startswith("_")}}
            if action == "apply":
                plan = self._plan(request["operation"])
                if plan["hash"] != request.get("plan_hash"):
                    raise PrivSvcError("conflict", "the system changed since the plan")
                public = {k: v for k, v in plan.items() if not k.startswith("_")}
                if plan["no_change"]:
                    return {**base, "ok": True, "plan": public}
                if not self.consent:
                    raise PrivSvcError("declined", "the user said no")
                entry_id = f"20261210-090000-{len(self.journal) + 1:05d}-abcdef"
                self.journal.insert(0, {"id": entry_id, "at": "2026-12-10T09:00:00+00:00", "user": r"PC\ana",
                                        "summary": plan["summary"], "status": "applied",
                                        "_target": plan["_target"], "_before": plan["changes"][0]["before"]})
                self.state[plan["_target"]] = plan["_after"]
                return {**base, "ok": True, "plan": public, "entry_id": entry_id}
            if action == "build_status":
                return {**base, "ok": True, "build": self.build}
            if action == "build_cancel":
                self.build = {**self.build, "message": "cancelling…"}
                return {**base, "ok": True, "build": self.build}
            if action == "journal":
                return {**base, "ok": True,
                        "entries": [{k: v for k, v in e.items() if not k.startswith("_")} for e in self.journal]}
            if action == "undo":
                entry = next((e for e in self.journal if e["id"] == request.get("entry_id")), None)
                if entry is None:
                    raise PrivSvcError("not_found", "no such entry")
                if entry["status"] != "applied":
                    raise PrivSvcError("conflict", "already undone")
                self.state[entry["_target"]] = entry["_before"]
                entry["status"] = "undone"
                return {**base, "ok": True, "entry_id": entry["id"]}
            raise PrivSvcError("invalid_request", "unknown action")
        except PrivSvcError as exc:
            return {**base, "ok": False, "error": exc.code, "message": exc.message}

    def opener(self) -> Pipe:
        if self.down:
            raise PrivSvcUnavailable("GuildaPrivSvc is not running")
        return Pipe(self)


class Pipe(io.RawIOBase):
    """One connection: collects the request frame, then serves the response frame."""

    def __init__(self, service: FakeService) -> None:
        self.service = service
        self.sent = b""
        self.reply = io.BytesIO()

    def writable(self) -> bool:
        return True

    def readable(self) -> bool:
        return True

    def write(self, data: Any) -> int:
        self.sent += bytes(data)
        request = read_frame(io.BytesIO(self.sent))
        self.reply = io.BytesIO(encode_frame(self.service.handle(request)))
        return len(data)

    def read(self, size: int = -1) -> bytes:
        return self.reply.read(min(size, 3))  # short reads, as from a real pipe


@pytest.fixture
def service() -> FakeService:
    return FakeService()


@pytest.fixture
def client(service: FakeService) -> PrivSvcClient:
    return PrivSvcClient(service.opener, origin="test")  # type: ignore[arg-type]


POLICY = {"path": r"HKLM\SOFTWARE\Policies\Google\Chrome", "value_name": "HomepageLocation",
          "action": "set", "value_type": "string", "data": "https://example.org"}

# ------------------------------------------------------------------------------------------ protocol


def test_frames_round_trip_and_limits() -> None:
    frame = encode_frame({"v": 1, "action": "ping", "origin": "ñ"})
    assert struct.unpack("<i", frame[:4])[0] == len(frame) - 4
    assert read_frame(io.BytesIO(frame))["origin"] == "ñ"
    with pytest.raises(PrivSvcError):
        encode_frame({"data": "x" * MAX_MESSAGE_BYTES})
    with pytest.raises(PrivSvcError):
        read_frame(io.BytesIO(struct.pack("<i", 0)))
    with pytest.raises(PrivSvcError):
        read_frame(io.BytesIO(struct.pack("<i", MAX_MESSAGE_BYTES + 1)))
    with pytest.raises(PrivSvcUnavailable):
        read_frame(io.BytesIO(struct.pack("<i", 10) + b"{}"))
    with pytest.raises(PrivSvcError):
        read_frame(io.BytesIO(encode_frame([1, 2])))  # type: ignore[arg-type]


def test_client_sends_version_origin_and_no_identity(client: PrivSvcClient, service: FakeService) -> None:
    assert client.ping() == "0.5.0"
    assert client.available()
    sent = service.requests[0]
    assert sent["v"] == 1 and sent["origin"] == "test" and sent["action"] == "ping"
    assert not {"user", "sid", "session"} & set(sent)


def test_errors_carry_the_service_code(client: PrivSvcClient) -> None:
    with pytest.raises(PrivSvcError) as err:
        client.call("sudo")
    assert err.value.code == "invalid_request"


def test_unavailable_service(service: FakeService, client: PrivSvcClient) -> None:
    service.down = True
    assert not client.available()


@pytest.mark.skipif(sys.platform == "win32", reason="the real pipe is only absent off Windows")
def test_no_pipe_off_windows() -> None:
    with pytest.raises(PrivSvcUnavailable):
        _open_pipe()
    assert not PrivSvcClient().available()


def test_format_plan() -> None:
    text = format_plan({"summary": "S", "no_change": True, "changes": [{"target": "t", "before": "a", "after": "b"}],
                        "undo": "u", "restore_point": "r"})
    assert text.splitlines() == ["S", "  nothing to change: the system is already like that", "  t: a -> b",
                                 "  undo: u", "  restore point: r"]

# ------------------------------------------------------------------------------------------ operations


def test_operations_are_built_exactly() -> None:
    assert service_operation({"name": "Spooler", "action": "stop"}) == {"kind": "service.stop", "name": "Spooler"}
    assert service_operation({"name": "S", "action": "set_start", "start_type": "manual"}) == {
        "kind": "service.set_start", "name": "S", "start_type": "manual"}
    assert registry_operation(POLICY)["kind"] == "registry.set"
    assert registry_operation({"path": "p", "value_name": "v", "action": "delete"}) == {
        "kind": "registry.delete_value", "path": "p", "value_name": "v"}
    assert registry_operation({"path": "p", "value_name": "v", "action": "set", "value_type": "multi_string",
                               "lines": ["a"]})["lines"] == ["a"]
    assert winget_operation({"package_id": "A.B", "action": "install", "version": "1"}) == {
        "kind": "winget.install", "package_id": "A.B", "version": "1"}


@pytest.mark.parametrize(("build", "args"), [
    (service_operation, {"name": "S", "action": "set_start"}),
    (service_operation, {"name": "S", "action": "stop", "start_type": "manual"}),
    (registry_operation, {"path": "p", "value_name": "v", "action": "delete", "data": "1"}),
    (registry_operation, {"path": "p", "value_name": "v", "action": "set"}),
    (registry_operation, {"path": "p", "value_name": "v", "action": "set", "value_type": "dword"}),
    (registry_operation, {"path": "p", "value_name": "v", "action": "set", "value_type": "dword", "data": "1",
                          "lines": []}),
    (registry_operation, {"path": "p", "value_name": "v", "action": "set", "value_type": "multi_string",
                          "data": "x"}),
    (registry_operation, {"path": "p", "value_name": "v", "action": "set", "value_type": "multi_string",
                          "lines": [1]}),
    (winget_operation, {"package_id": "A.B", "action": "uninstall", "version": "1"}),
])
def test_inconsistent_arguments_are_refused_before_the_service(build: Any, args: dict[str, Any]) -> None:
    with pytest.raises(ToolError):
        build(args)

# ------------------------------------------------------------------------------------------ tools


def test_apply_uses_the_hash_of_the_approved_plan(client: PrivSvcClient, service: FakeService) -> None:
    tools = SystemTools(client)
    op = registry_operation(POLICY)
    with pytest.raises(ToolError, match="not previewed"):
        tools.apply(op)
    text = tools.preview(op)
    assert "(not set) -> https://example.org" in text
    approved_hash = service._plan(op)["hash"]
    result = tools.apply(op)
    assert "guilda undo --system 20261210-090000-00001-abcdef" in result
    applied = service.requests[-1]
    assert applied["action"] == "apply" and applied["plan_hash"] == approved_hash
    with pytest.raises(ToolError, match="not previewed"):
        tools.apply(op)  # an approval is used once


def test_a_change_after_approval_is_a_conflict(client: PrivSvcClient, service: FakeService) -> None:
    tools = SystemTools(client)
    op = registry_operation(POLICY)
    tools.preview(op)
    service.state[service._plan(op)["_target"]] = "changed meanwhile"
    with pytest.raises(ToolError, match="conflict"):
        tools.apply(op)


def test_declined_refused_and_unchanged(client: PrivSvcClient, service: FakeService) -> None:
    tools = SystemTools(client)
    op = registry_operation(POLICY)
    service.consent = False
    tools.preview(op)
    with pytest.raises(ToolError, match="said no"):
        tools.apply(op)
    with pytest.raises(ToolError, match="refused"):
        tools.preview(registry_operation({**POLICY, "value_name": "SmartScreenEnabled"}))
    service.consent = True
    tools.preview(op)
    tools.apply(op)
    tools.preview(op)
    assert tools.apply(op).startswith("nothing changed")


def test_journal_tool(client: PrivSvcClient, service: FakeService) -> None:
    tools = SystemTools(client)
    journal = next(t for t in tools.tools() if t.name == "system_changes")
    assert journal.handler({}) == "no system changes recorded"
    tools.preview(registry_operation(POLICY))
    tools.apply(registry_operation(POLICY))
    assert "applied" in journal.handler({})
    service.down = True
    with pytest.raises(ToolError):
        journal.handler({})


def test_tool_shapes(client: PrivSvcClient) -> None:
    tools = {t.name: t for t in SystemTools(client).tools()}
    assert set(tools) == {"system_service", "system_policy", "system_package", "system_changes", "system_iso_rebuild",
                          "system_iso_build_status"}
    reads = {"system_changes", "system_iso_build_status"}
    assert all(t.tier == RiskTier.T2 and t.preview is not None for n, t in tools.items() if n not in reads)
    assert all(tools[n].tier == RiskTier.T0 for n in reads)

# ------------------------------------------------------------------------------------------ session


def _session(client: PrivSvcClient, approver: Any, calls: list[ToolUse]) -> tuple[Session, ScriptedProvider]:
    provider = ScriptedProvider([(list(calls), "tool_use"), ([Text("ok")], "end_turn")])
    registry = ToolRegistry(SystemTools(client).tools())
    return Session(provider, "m", tools=registry, policy=Policy(privileged_service=True), approver=approver), provider


def test_the_user_approves_the_services_plan(client: PrivSvcClient, service: FakeService) -> None:
    seen: list[str] = []

    def approve(tool: Tool, args: dict[str, object], reason: str) -> bool:
        seen.append(reason)
        return True

    session, _ = _session(client, approve, [ToolUse("c1", "system_policy", POLICY)])
    events = run(session, "set my homepage")
    assert "approve the plan" in seen[0] and "restore point" in seen[0] and "https://example.org" in seen[0]
    result = next(e for e in events if isinstance(e, ToolFinished)).result
    assert not result.is_error and "guilda undo --system" in result.content
    assert service.journal[0]["status"] == "applied"


def test_no_approval_means_nothing_is_applied(client: PrivSvcClient, service: FakeService) -> None:
    session, _ = _session(client, lambda *a: False, [ToolUse("c1", "system_policy", POLICY)])
    events = run(session, "x")
    assert next(e for e in events if isinstance(e, ToolStarted)).decision == "denied"
    assert not service.journal and all(r["action"] != "apply" for r in service.requests)


def test_without_an_approver_the_plan_is_not_even_requested(client: PrivSvcClient, service: FakeService) -> None:
    session, _ = _session(client, None, [ToolUse("c1", "system_policy", POLICY)])
    run(session, "x")
    assert service.requests == []


def test_a_refused_plan_is_reported_without_asking(client: PrivSvcClient) -> None:
    asked: list[str] = []
    bad = {**POLICY, "value_name": "SmartScreenEnabled"}

    def approve(tool: Tool, args: dict[str, object], reason: str) -> bool:
        asked.append(reason)
        return True

    session, _ = _session(client, approve, [ToolUse("c1", "system_policy", bad)])
    events = run(session, "x")
    assert not asked
    started = next(e for e in events if isinstance(e, ToolStarted))
    assert started.decision == "refused"


def test_create_session_adds_system_tools_only_when_the_service_answers(
        tmp_path: Path, client: PrivSvcClient, service: FakeService) -> None:
    config = load_config(())
    with_service = create_session(config, provider="ollama", model="m", journal=UndoJournal(tmp_path), privsvc=client)
    assert with_service.tools.get("system_policy") is not None
    assert with_service.policy.evaluate(with_service.tools.get("system_policy")).decision == Decision.ASK  # type: ignore[arg-type]
    service.down = True
    without = create_session(config, provider="ollama", model="m", journal=UndoJournal(tmp_path), privsvc=client)
    assert without.tools.get("system_policy") is None
    assert not without.policy.privileged_service


# ------------------------------------------------------------------------------------------ W9


def test_iso_rebuild_operation_and_build_status(client: PrivSvcClient, service: FakeService) -> None:
    assert rebuild_operation({"source_iso": r"D:\iso\w.iso", "edition": "Windows 11 Pro"}) == {
        "kind": "iso.rebuild", "source_iso": r"D:\iso\w.iso", "edition": "Windows 11 Pro", "packages": []}
    tools = {t.name: t for t in SystemTools(client).tools()}
    assert "system_local_package" not in tools  # no local repository
    assert tools["system_iso_build_status"].handler({}) == "no ISO build has run since the service started"
    service.build = {"state": "running", "summary": "Build a GuildaOS ISO", "stage": "building",
                     "log": [f"line {i}" for i in range(15)]}
    text = tools["system_iso_build_status"].handler({})
    assert "running" in text and "stage: building" in text and "| line 14" in text and "| line 4" not in text
    service.build = {"state": "succeeded", "message": "done", "output_iso": r"C:\out\g.iso"}
    assert "ISO: C:\\out\\g.iso (test it in a VM first)" in format_build(client.build_status())
    assert client.build_cancel()["message"] == "cancelling…"
    service.down = True
    with pytest.raises(ToolError):
        tools["system_iso_build_status"].handler({})


@pytest.mark.skipif(shutil.which("git") is None, reason="git is not installed")
def test_local_package_goes_to_the_overlay_inline(client: PrivSvcClient, service: FakeService, tmp_path: Path) -> None:
    repo = LocalRepo(tmp_path / "repo", validator=lambda f: {"Name": f.name, "Version": "1.2.0", "Ok": True})
    repo.init()
    repo.write("Guilda.Local.MyTools", "package.psd1", "@{}\n")
    op = overlay_operation(repo, {"package": "Guilda.Local.MyTools", "action": "apply"})
    assert op["kind"] == "overlay.apply" and op["version"] == "1.2.0" and len(op["commit"]) == 40
    assert [f["path"] for f in op["files"]] == ["package.psd1"]
    assert overlay_operation(repo, {"package": "Guilda.Local.MyTools", "action": "remove"}) == {
        "kind": "overlay.remove", "package": "Guilda.Local.MyTools"}
    with pytest.raises(ToolError, match="does not exist"):
        overlay_operation(repo, {"package": "Guilda.Local.Other", "action": "apply"})

    tools = {t.name: t for t in SystemTools(client, repo).tools()}
    tool = tools["system_local_package"]
    assert tool.tier == RiskTier.T2
    plan_text = tool.preview({"package": "Guilda.Local.MyTools", "action": "apply"}) if tool.preview else ""
    assert "overlay.apply" in plan_text
    assert "done" in tool.handler({"package": "Guilda.Local.MyTools", "action": "apply"})
    sent = service.requests[-1]["operation"]
    assert sent["files"][0]["data"] == base64.b64encode(b"@{}\n").decode()


def test_frames_allow_a_package_but_not_more() -> None:
    assert MAX_MESSAGE_BYTES == 1024 * 1024
    big = {"data": "x" * (700 * 1024)}
    assert read_frame(io.BytesIO(encode_frame(big))) == big
    with pytest.raises(PrivSvcError):
        encode_frame({"data": "x" * MAX_MESSAGE_BYTES})


def test_a_package_at_every_limit_fits_in_one_frame() -> None:
    # 64 files, 512 KiB in all (the package limits), long paths: base64 plus JSON stays under 1 MiB.
    per_file = 512 * 1024 // 64
    files = []
    for i in range(64):
        data = bytes((i + j) % 256 for j in range(per_file))
        files.append({"path": f"files/{'d' * 80}/{i:02}-{'n' * 60}.json", "sha256": hashlib.sha256(data).hexdigest(),
                      "data": base64.b64encode(data).decode()})
    op = {"kind": "overlay.apply", "package": "Guilda.Local." + "A" * 40, "version": "9999.9999.999999",
          "commit": "f" * 40, "files": files}
    request = {"action": "Plan", "operation": op, "reason": "r" * 500}
    assert len(encode_frame(request)) < MAX_MESSAGE_BYTES
