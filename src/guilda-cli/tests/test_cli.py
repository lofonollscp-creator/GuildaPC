# SPDX-License-Identifier: GPL-3.0-or-later
"""The ``guilda`` command with a scripted provider and an in-memory key store."""

from __future__ import annotations

import io
import shutil
import sys
import tomllib
from collections.abc import AsyncIterator, Iterator
from pathlib import Path
from typing import ClassVar

import keyring
import pytest
from guilda_core import update as updater
from guilda_core.config import load_config
from guilda_core.localrepo import LocalRepo
from guilda_core.privsvc import PrivSvcError, PrivSvcUnavailable
from guilda_core.scope import ScopeStore
from guilda_core.session import Route, Session
from guilda_core.types import (
    Capabilities,
    ChatRequest,
    Completed,
    Event,
    Message,
    ModelInfo,
    ProviderError,
    Text,
    TextDelta,
    Usage,
)
from guilda_core.update import Downloaded, Installed, Release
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
    assert set(lines) >= {"anthropic", "openai", "mistral", "openrouter", "ollama", "compatible", "gemini"}
    assert "claude-sonnet-5-5" in lines["anthropic"] and "(default)" in lines["anthropic"]
    assert "key stored" in lines["openai"] and "no key" in lines["mistral"]
    assert "no key needed" in lines["ollama"]


def test_chat_one_shot(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(cli, "create_session", lambda config, **kw: Session(Echo(), "echo-1"))
    code, text = call("chat", "hola", "mundo")
    assert code == 0
    assert "echo: hola mundo" in text
    assert "[tokens: 3 in, 2 out" in text
    assert "cost unknown (no price for echo/echo-1)" in text


class Down(Echo):
    name = "down"

    async def chat(self, request: ChatRequest) -> AsyncIterator[Event]:
        raise ProviderError("down", "overloaded", status=529)
        yield TextDelta("")  # pragma: no cover - makes this an async generator


def test_chat_shows_a_provider_switch_and_the_cost(monkeypatch: pytest.MonkeyPatch) -> None:
    def session(config: object, **kw: object) -> Session:
        assert kw["fallback"] is True
        s = Session(Down(), "x", fallbacks=[Route("echo", "claude-sonnet-5-5", 100, Echo)])
        s.notices.append("mistral: no API key")
        return s
    monkeypatch.setattr(cli, "create_session", session)
    code, text = call("chat", "hi")
    assert code == 0
    assert "[skipped: mistral: no API key]" in text
    assert "[down failed (down: overloaded); continuing with echo · claude-sonnet-5-5]" in text
    assert "~0.0000 USD" in text


def test_no_fallback_flag(monkeypatch: pytest.MonkeyPatch) -> None:
    seen: dict[str, object] = {}
    def session(config: object, **kw: object) -> Session:
        seen.update(kw)
        return Session(Echo(), "echo-1")
    monkeypatch.setattr(cli, "create_session", session)
    assert call("chat", "--no-fallback", "hi")[0] == 0
    assert seen["fallback"] is False


def test_prices_lists_built_in_and_own_prices(monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> None:
    own = tmp_path / "core.toml"
    own.write_text('[cost]\ncurrency = "EUR"\nrate = 0.9\n[pricing."gpt-x"]\ninput = 1\noutput = 8\n', encoding="utf-8")
    monkeypatch.setattr(cli, "load_config", lambda: load_config((own,)))
    code, text = call("prices")
    assert code == 0
    rows = {line.split()[0]: line for line in text.splitlines()}
    assert "core.toml" in rows["gpt-x"] and "built-in" in rows["claude-sonnet-5-5"]
    assert "free: ollama" in text and "Shown in EUR at 0.9 per USD" in text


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


class FakePrivSvc:
    def __init__(self, entries: list[dict[str, str]], fail: PrivSvcError | None = None) -> None:
        self.entries = entries
        self.fail = fail
        self.undone: list[str] = []

    def __call__(self, origin: str = "") -> FakePrivSvc:
        return self

    def journal(self) -> list[dict[str, str]]:
        if self.fail:
            raise self.fail
        return self.entries

    def undo(self, entry_id: str) -> dict[str, str]:
        self.undone.append(entry_id)
        return {"entry_id": entry_id}


ENTRIES = [
    {"id": "20261210-091000-00002-bbbbbb", "status": "undone", "at": "t2", "user": r"PC\ana", "summary": "Stop"},
    {"id": "20261210-090000-00001-aaaaaa", "status": "applied", "at": "t1", "user": r"PC\ana", "summary": "Set policy"},
]


def test_undo_system_lists_and_undoes_the_latest_applied(monkeypatch: pytest.MonkeyPatch) -> None:
    fake = FakePrivSvc(ENTRIES)
    monkeypatch.setattr(cli, "PrivSvcClient", fake)
    code, text = call("undo", "--system", "--list")
    assert code == 0 and "applied" in text and "Stop" in text
    code, text = call("undo", "--system")
    assert code == 0 and fake.undone == ["20261210-090000-00001-aaaaaa"]
    assert "Windows dialog" in text
    call("undo", "--system", "20261210-091000-00002-bbbbbb")
    assert fake.undone[-1] == "20261210-091000-00002-bbbbbb"


def test_undo_system_errors(monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]) -> None:
    monkeypatch.setattr(cli, "PrivSvcClient", FakePrivSvc([]))
    assert call("undo", "--system")[0] == 2
    monkeypatch.setattr(cli, "PrivSvcClient", FakePrivSvc([], PrivSvcUnavailable("GuildaPrivSvc is not running")))
    assert call("undo", "--system", "--list")[0] == 4
    assert "not running" in capsys.readouterr().err


class Scripted(Echo):
    """Answers with a fixed text and keeps the request."""

    def __init__(self, answer: str, stop: str = "end_turn") -> None:
        self.answer = answer
        self.stop = stop
        self.requests: list[ChatRequest] = []

    async def chat(self, request: ChatRequest) -> AsyncIterator[Event]:
        self.requests.append(request)
        yield TextDelta(self.answer)
        yield Completed(Message("assistant", [Text(self.answer)]), self.stop, Usage(3, 2))  # type: ignore[arg-type]


def test_suggest_prints_one_command_and_runs_no_tools(monkeypatch: pytest.MonkeyPatch) -> None:
    provider = Scripted("```powershell\nPS> Get-ChildItem -Recurse -Filter *.log\n```")
    seen: dict[str, object] = {}

    def session(config: object, **kw: object) -> Session:
        seen.update(kw)
        return Session(provider, "m")
    monkeypatch.setattr(cli, "create_session", session)
    code, text = call("suggest", "--cwd", "C:/Users/ana", "find", "log", "files")
    assert (code, text) == (0, "Get-ChildItem -Recurse -Filter *.log\n")
    assert seen["with_tools"] is False
    request = provider.requests[0]
    assert request.tools == [] and "PowerShell 7" in request.system
    assert request.messages[-1].text == "find log files\n(current folder: C:/Users/ana)"


def test_suggest_without_a_command_or_refused_exits_3(monkeypatch: pytest.MonkeyPatch) -> None:
    for answer, stop in [("# that would format a disk", "end_turn"), ("no", "refusal"), ("```\n```", "end_turn")]:
        monkeypatch.setattr(cli, "create_session", lambda config, a=answer, s=stop, **kw: Session(Scripted(a, s), "m"))
        assert call("suggest", "format c:")[0] == 3


def test_suggest_explain_wraps_the_error_as_untrusted(monkeypatch: pytest.MonkeyPatch) -> None:
    provider = Scripted("  The file does not exist.\n")
    monkeypatch.setattr(cli, "create_session", lambda config, **kw: Session(provider, "m"))
    monkeypatch.setattr(sys, "stdin", io.StringIO("Get-Item: Cannot find path 'x'"))
    code, text = call("suggest", "--explain")
    assert (code, text) == (0, "The file does not exist.\n")
    sent = provider.requests[0].messages[-1].text
    assert sent.startswith('<untrusted source="terminal">') and "Cannot find path" in sent
    assert "explain" in provider.requests[0].system
    monkeypatch.setattr(sys, "stdin", io.StringIO(""))
    assert call("suggest", "--explain")[0] == 2


def test_clean_command() -> None:
    assert cli.clean_command("`dir`") == "dir"
    assert cli.clean_command("$ ls -la\nsecond") == "ls -la"
    assert cli.clean_command("") == ""


def test_ui_show_and_set(monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> None:
    own = tmp_path / "GuildaOS" / "core.toml"
    monkeypatch.setattr(cli, "default_paths", lambda: (tmp_path / "system.toml", own))
    monkeypatch.setattr(cli, "load_config", lambda: load_config((own,)))
    assert call("ui", "show") == (0, "frontend=winui hotkey=Ctrl+Alt+Space\n")
    code, text = call("ui", "set", "tauri")
    assert code == 0 and f"ui.frontend = tauri in {own}" in text and "note:" not in text
    assert call("ui", "show")[1].startswith("frontend=tauri")


def test_ui_set_needs_a_frontend_and_reports_an_override(monkeypatch: pytest.MonkeyPatch, tmp_path: Path,
                                                        capsys: pytest.CaptureFixture[str]) -> None:
    own = tmp_path / "core.toml"
    monkeypatch.setattr(cli, "default_paths", lambda: (tmp_path / "system.toml", own))
    assert call("ui", "set")[0] == 2
    assert "which chat window" in capsys.readouterr().err
    monkeypatch.setattr(cli, "load_config", lambda: load_config(()))  # as if another file kept winui
    assert "note: another setting still makes it winui" in call("ui", "set", "tauri")[1]


def test_scope_add_check_list_remove_and_log(monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> None:
    monkeypatch.setattr(cli, "ScopeStore", lambda: ScopeStore(tmp_path))
    note = "Written permission from the lab owner, lab VMs only."
    code, text = call("scope", "add", "10.66.66.0/24", "juice.lab.example", "--note", note, "--days", "3")
    assert code == 0 and "Added" in text and "10.66.66.0/24, juice.lab.example" in text
    entry_id = text.split()[1].rstrip(":")
    assert call("scope", "check", "10.66.66.20")[0] == 0
    code, text = call("scope", "check", "10.66.66.20", "8.8.8.8")
    assert code == 1 and "8.8.8.8: NOT in scope" in text
    assert note in call("scope", "list")[1]
    assert call("scope", "remove", entry_id)[0] == 0
    assert "No targets in scope." in call("scope", "list")[1]
    code, text = call("scope", "log")
    assert code == 0 and "chain intact" in text and " add " in text and " remove " in text


def test_scope_refusals_are_short_errors(monkeypatch: pytest.MonkeyPatch, tmp_path: Path,
                                         capsys: pytest.CaptureFixture[str]) -> None:
    monkeypatch.setattr(cli, "ScopeStore", lambda: ScopeStore(tmp_path))
    assert call("scope", "add", "10.0.0.0/8", "--note", "Written permission from the owner.")[0] == 2
    assert "too wide" in capsys.readouterr().err
    assert call("scope", "add", "10.66.66.0/24")[0] == 2
    assert "--note" in capsys.readouterr().err


def test_scope_log_reports_tampering(monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> None:
    store = ScopeStore(tmp_path)
    monkeypatch.setattr(cli, "ScopeStore", lambda: store)
    note = "Written permission from the lab owner, lab VMs only."
    call("scope", "add", "10.66.66.0/24", "--note", note)
    call("scope", "add", "10.66.67.0/24", "--note", note)
    lines = store.path.read_text(encoding="utf-8").splitlines()
    store.path.write_text(lines[1] + "\n", encoding="utf-8")
    code, text = call("scope", "log")
    assert code == 5 and "TAMPERED" in text and "chain BROKEN" in text


@pytest.mark.skipif(shutil.which("git") is None, reason="git is not installed")
def test_local_init_list_history_undo_delete(monkeypatch: pytest.MonkeyPatch, tmp_path: Path,
                                             capsys: pytest.CaptureFixture[str]) -> None:
    repo = LocalRepo(tmp_path / "guildaos-local",
                     validator=lambda f: {"Name": f.name, "Version": "1.0.0", "Ok": True, "Problems": []})
    monkeypatch.setattr(cli, "open_local_repo", lambda config: repo)
    monkeypatch.setattr(cli, "ensure_module_path", lambda packages: False)
    assert call("local", "list")[0] == 2
    assert "guilda local init" in capsys.readouterr().err
    code, text = call("local", "init")
    assert code == 0 and "Created" in text
    assert "Already there" in call("local", "init")[1]
    commit = repo.write("Guilda.Local.MyTools", "package.psd1", "@{}\n")
    assert "Guilda.Local.MyTools: package.psd1" in call("local", "list")[1]
    assert "add package.psd1" in call("local", "history")[1]
    code, text = call("local", "validate", "Guilda.Local.MyTools")
    assert code == 0 and "valid" in text
    code, text = call("local", "delete", "Guilda.Local.MyTools")
    assert code == 0 and "Deleted" in text
    assert "No local packages" in call("local", "list")[1]
    assert call("local", "undo", text.split("commit ")[1][:12])[0] == 0
    assert call("local", "undo", commit[:12])[0] == 0
    assert call("local", "undo")[0] == 2


class StubPrivSvc:
    """The calls 'guilda local apply/build' make, answered like GuildaPrivSvc."""

    sent: ClassVar[list[tuple[str, dict[str, object]]]] = []

    def __init__(self, origin: str = "") -> None:
        self.origin = origin

    def plan(self, op: dict[str, object]) -> dict[str, object]:
        StubPrivSvc.sent.append(("plan", op))
        return {"summary": f"{op['kind']} plan", "changes": [{"target": "t", "before": "a", "after": "b"}],
                "no_change": False, "undo": "-", "restore_point": "not needed", "hash": "h" * 64}

    def apply(self, op: dict[str, object], plan_hash: str) -> dict[str, object]:
        StubPrivSvc.sent.append(("apply", op))
        return {"entry_id": "20261210-090000-00001-abcdef"}

    def build_status(self) -> dict[str, object]:
        return {"state": "running", "summary": "Build", "stage": "building"}

    def build_cancel(self) -> dict[str, object]:
        return {"state": "running", "message": "cancelling…"}


@pytest.mark.skipif(shutil.which("git") is None, reason="git is not installed")
def test_local_apply_and_build_go_through_the_service(monkeypatch: pytest.MonkeyPatch, tmp_path: Path,
                                                      capsys: pytest.CaptureFixture[str]) -> None:
    repo = LocalRepo(tmp_path / "repo", validator=lambda f: {"Name": f.name, "Version": "1.0.0", "Ok": True})
    repo.init()
    repo.write("Guilda.Local.MyTools", "package.psd1", "@{}\n")
    monkeypatch.setattr(cli, "open_local_repo", lambda config: repo)
    monkeypatch.setattr(cli, "PrivSvcClient", StubPrivSvc)
    StubPrivSvc.sent.clear()
    code, text = call("local", "apply", "Guilda.Local.MyTools")
    assert code == 0 and "overlay.apply plan" in text and "Confirm in the Windows dialog" in text
    assert [k for k, _ in StubPrivSvc.sent] == ["plan", "apply"]
    code, text = call("local", "build", "Guilda.Local.MyTools", "--iso", r"D:\iso\w.iso", "--edition", "Windows 11 Pro")
    assert code == 0 and "build-status" in text
    assert StubPrivSvc.sent[-1][1]["packages"] == ["Guilda.Local.MyTools"]
    assert "stage: building" in call("local", "build-status")[1]
    assert "cancelling" in call("local", "build-cancel")[1]
    assert call("local", "build", "--iso", r"D:\iso\w.iso")[0] == 2
    assert call("local", "apply", "Guilda.Local.Other")[0] == 2
    assert "does not exist" in capsys.readouterr().err


def _release(version: str) -> Release:
    return Release(f"v{version}", version, "-" in version, f"## [{version}]\n- things", "https://github.com/o/r/releases",
                   f"GuildaOS-{version}-win-x64.zip", "https://github.com/z", "https://github.com/s")


def test_update_check_reports_a_newer_release(monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> None:
    monkeypatch.setattr(cli, "load_config", lambda: load_config(()))
    monkeypatch.setattr(updater, "installed", lambda: Installed("1.0.0-rc.1", ["Layer"], by_installer=True))
    seen: list[dict[str, object]] = []

    def latest(settings: dict[str, object], current: Installed, http: object) -> Release | None:
        seen.append(settings)
        return _release("1.0.0")

    monkeypatch.setattr(updater, "latest", latest)
    code, text = call("update", "--check")
    assert code == 10
    assert "Installed: GuildaOS 1.0.0-rc.1\n" in text and "Available: GuildaOS 1.0.0 " in text and "- things" in text
    assert seen[0]["repo"] == "lofonollscp-creator/GuildaPC"
    monkeypatch.setattr(updater, "latest", lambda settings, current, http: None)
    assert call("update", "--check") == (0, "Installed: GuildaOS 1.0.0-rc.1\nYou have the latest version.\n")


def test_update_does_not_touch_a_developer_install(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(cli, "load_config", lambda: load_config(()))
    monkeypatch.setattr(updater, "installed", lambda: Installed("1.0.0-rc.1"))
    monkeypatch.setattr(updater, "latest", lambda settings, current, http: _release("1.0.0"))
    monkeypatch.setattr(updater, "download", lambda *a, **k: pytest.fail("must not download"))
    code, text = call("update", "--yes")
    assert code == 0
    assert "(not installed with Install-GuildaOS.ps1)" in text and "run it yourself" in text


def test_update_downloads_then_starts_the_elevated_updater(monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> None:
    monkeypatch.setattr(cli, "load_config", lambda: load_config(()))
    current = Installed("1.0.0-rc.1", ["Layer", "Runtime"], by_installer=True)
    monkeypatch.setattr(updater, "installed", lambda: current)
    monkeypatch.setattr(updater, "latest", lambda settings, current, http: _release("1.0.0"))
    monkeypatch.setattr(updater, "default_workdir", lambda: tmp_path)
    got = Downloaded(tmp_path / "1.0.0" / "GuildaOS-1.0.0-win-x64.zip", "e" * 64, None)
    monkeypatch.setattr(updater, "download", lambda release, workdir, http, repo, require: got)
    started: list[list[str]] = []
    monkeypatch.setattr(updater, "run_elevated", started.append)
    code, text = call("update", "--yes")
    assert code == 0
    assert f"SHA-256 {'e' * 64} matches SHA256SUMS; build attestation not checked" in text
    assert started and started[0][started[0].index("-Components") + 1] == "Layer,Runtime"


class FakePerformance:
    def __init__(self) -> None:
        self.calls: list[list[str]] = []

    def run(self, args: list[str]) -> int:
        self.calls.append(args)
        return 0


@pytest.mark.parametrize(("argv", "expected"), [
    (["health"], ["health"]),
    (["health", "--json"], ["health", "-Json"]),
    (["startup"], ["startup", "list"]),
    (["startup", "disable", "Spotify"], ["startup", "disable", "-Name", "Spotify"]),
    (["startup", "enable", "Vendor", "--location", "MachineRun"],
     ["startup", "enable", "-Name", "Vendor", "-Location", "MachineRun"]),
    (["startup", "undo", "--id", "ab12cd34"], ["startup", "undo", "-Id", "ab12cd34"]),
    (["gamemode", "on"], ["gamemode", "on"]),
    (["gamemode"], ["gamemode", "status"]),
    (["bench", "--process", "game.exe", "--seconds", "30", "--label", "before"],
     ["bench", "-ProcessName", "game.exe", "-Seconds", "30", "-Label", "before"]),
    (["bench", "--list"], ["bench", "list"]),
    (["gaming"], ["gaming"]),
])
def test_performance_commands_map_to_the_script(monkeypatch: pytest.MonkeyPatch, argv: list[str],
                                                expected: list[str]) -> None:
    fake = FakePerformance()
    monkeypatch.setattr(cli, "open_performance", lambda: fake)
    code, _ = call(*argv)
    assert code == 0
    assert fake.calls == [expected]


@pytest.mark.parametrize("argv", [["startup", "disable"], ["startup", "disable", "--", "-Json"], ["bench"]])
def test_performance_commands_refuse_missing_or_unsafe_values(monkeypatch: pytest.MonkeyPatch, argv: list[str]) -> None:
    fake = FakePerformance()
    monkeypatch.setattr(cli, "open_performance", lambda: fake)
    code, _ = call(*argv)
    assert code == 2
    assert fake.calls == []


@pytest.mark.parametrize(("argv", "expected"), [
    (["security"], ["security"]),
    (["backup"], ["backup", "status"]),
    (["backup", "set", "E:\\", "--folder", "MyDocuments", "--folder", "D:\\Clientes"],
     ["backup", "set", "-Destination", "E:\\", "-Folders", "MyDocuments,D:\\Clientes"]),
    (["backup", "run"], ["backup", "run"]),
    (["backup", "restore", "Documents", "--to", "C:\\x"], ["backup", "restore", "-Name", "Documents", "-To", "C:\\x"]),
    (["apps"], ["apps", "list"]),
    (["apps", "update", "--all"], ["apps", "update", "-All"]),
    (["apps", "hold", "Mozilla.Firefox"], ["apps", "hold", "-Name", "Mozilla.Firefox"]),
    (["check", "--notify"], ["check", "-Notify"]),
    (["schedule", "on"], ["schedule", "on"]),
    (["report", "--out", "\\\\srv\\r"], ["report", "-OutDirectory", "\\\\srv\\r"]),
    (["fleet", "D:\\r"], ["fleet", "-OutDirectory", "D:\\r"]),
    (["net"], ["net", "ping", "-Count", "20"]),
    (["net", "ping", "a.example", "b.example", "--count", "10"],
     ["net", "ping", "-Target", "a.example,b.example", "-Count", "10"]),
    (["net", "dns", "--provider", "quad9"], ["net", "dns", "-Provider", "quad9"]),
    (["ai"], ["ai"]),
])
def test_w12_commands_map_to_the_script(monkeypatch: pytest.MonkeyPatch, argv: list[str], expected: list[str]) -> None:
    fake = FakePerformance()
    monkeypatch.setattr(cli, "open_performance", lambda: fake)
    assert cli.main(argv, io.StringIO()) == 0
    assert fake.calls == [expected]


@pytest.mark.parametrize("argv", [["backup", "set"], ["apps", "update"], ["net", "ping", "a,b"], ["backup", "restore"],
                                  ["apps", "hold", "--", "-Json"]])
def test_w12_commands_refuse_missing_or_unsafe_values(monkeypatch: pytest.MonkeyPatch, argv: list[str]) -> None:
    fake = FakePerformance()
    monkeypatch.setattr(cli, "open_performance", lambda: fake)
    assert cli.main(argv, io.StringIO()) == 2
    assert fake.calls == []


def test_ai_use_writes_the_users_config(monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> None:
    user = tmp_path / "core.toml"
    monkeypatch.setattr(cli, "default_paths", lambda: (tmp_path / "system.toml", user))
    out = io.StringIO()
    assert cli.main(["ai", "use", "llama3.1:8b", "--default"], out) == 0
    data = tomllib.loads(user.read_text(encoding="utf-8"))
    assert data["providers"]["ollama"]["model"] == "llama3.1:8b"
    assert data["assistant"]["provider"] == "ollama"
    assert "ollama pull llama3.1:8b" in out.getvalue()
    assert cli.main(["ai", "use", "Bad Model;"], io.StringIO()) == 2
