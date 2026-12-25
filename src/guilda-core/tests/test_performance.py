# SPDX-License-Identifier: Apache-2.0
"""W11 performance tools: the script runner and the assistant tools (pwsh is faked)."""

from __future__ import annotations

import json
import subprocess
from pathlib import Path
from typing import Any

import pytest

from guilda_core.performance import Performance, PerformanceError, check_value, command, format_checks, format_startup
from guilda_core.tools.base import RiskTier, ToolError, validate_input
from guilda_core.tools.performance import PerformanceTools, performance_tools


class FakeRunner:
    def __init__(self, stdout: Any = "", returncode: int = 0, stderr: str = "") -> None:
        self.stdout = stdout if isinstance(stdout, str) else json.dumps(stdout)
        self.returncode = returncode
        self.stderr = stderr
        self.calls: list[list[str]] = []

    def __call__(self, cmd: list[str], **_: Any) -> subprocess.CompletedProcess[str]:
        self.calls.append(cmd)
        return subprocess.CompletedProcess(cmd, self.returncode, self.stdout, self.stderr)


@pytest.fixture
def script(tmp_path: Path) -> Path:
    path = tmp_path / "Invoke-GuildaPerformance.ps1"
    path.write_text("# fake", encoding="utf-8")
    return path


def tools(script: Path, runner: FakeRunner) -> dict[str, Any]:
    return {t.name: t for t in PerformanceTools(Performance(script, runner)).tools()}


def test_command_runs_pwsh_on_the_script_without_a_shell(script: Path) -> None:
    expected = ["pwsh", "-NoLogo", "-NoProfile", "-NonInteractive", "-File", str(script), "health"]
    assert command(script, ["health"]) == expected


def test_json_parses_output_and_reports_failures(script: Path) -> None:
    ok = FakeRunner([{"Id": "boot", "Status": "Ok", "Title": "Boot", "Detail": "20 s"}])
    assert Performance(script, ok).json(["health"])[0]["Id"] == "boot"
    assert ok.calls[0][-2:] == ["health", "-Json"]
    with pytest.raises(PerformanceError, match="No startup app named"):
        Performance(script, FakeRunner("", 1, "line\nNo startup app named 'x'.")).json(["startup"])
    with pytest.raises(PerformanceError, match="JSON"):
        Performance(script, FakeRunner("not json")).json(["health"])


def test_missing_script_is_reported_and_hides_the_tools(tmp_path: Path) -> None:
    perf = Performance(tmp_path / "nope.ps1", FakeRunner())
    assert not perf.available()
    with pytest.raises(PerformanceError, match="not installed"):
        perf.run(["health"])
    assert performance_tools(perf) == []


@pytest.mark.parametrize("value", ["-Json", "", "a\nb", "x" * 201])
def test_check_value_refuses_what_pwsh_could_read_as_a_parameter(value: str) -> None:
    with pytest.raises(PerformanceError):
        check_value(value, "name")


def test_formatters_accept_one_object_or_a_list() -> None:
    check = {"Status": "Warn", "Title": "Disk C:", "Detail": "5 %", "Command": "start ms-settings:storagepolicies"}
    assert format_checks(check) == "[Warn] Disk C:: 5 % (command: start ms-settings:storagepolicies)"
    text = format_startup([{"Name": "Spotify", "Location": "UserRun", "Enabled": False},
                           {"Name": "SecurityHealth", "Location": "MachineRun", "Enabled": True, "Protected": True}])
    assert "off  Spotify  (UserRun)" in text
    assert "never changed" in text


def test_tiers_and_untrusted_outputs(script: Path) -> None:
    t = tools(script, FakeRunner())
    assert {n: t[n].tier for n in t} == {
        "pc_health": RiskTier.T0, "startup_apps": RiskTier.T0, "gaming_advice": RiskTier.T0,
        "startup_app_set": RiskTier.T1, "game_session": RiskTier.T1, "game_session_status": RiskTier.T0,
        "security_audit": RiskTier.T0, "backup_status": RiskTier.T0, "backup_run": RiskTier.T1,
        "app_updates": RiskTier.T0, "network_test": RiskTier.T0, "local_ai_advice": RiskTier.T0}
    assert t["security_audit"].untrusted_output and t["app_updates"].untrusted_output
    assert t["backup_run"].preview is not None
    assert t["pc_health"].untrusted_output and t["startup_apps"].untrusted_output
    assert t["startup_app_set"].preview is not None and t["game_session"].preview is not None


def test_startup_app_set_passes_the_name_as_one_argument(script: Path) -> None:
    runner = FakeRunner({"Name": "Spotify", "Location": "UserRun", "Enabled": False, "Changed": True,
                         "JournalId": "ab12cd34"})
    t = tools(script, runner)
    args = {"name": "Spotify; rm", "enabled": False, "location": "UserRun"}
    assert validate_input(t["startup_app_set"].input_schema, args) == []
    assert "no longer start" in t["startup_app_set"].preview(args)
    result = t["startup_app_set"].handler(args)
    assert "guilda startup undo --id ab12cd34" in result
    assert runner.calls[0][-7:] == ["startup", "disable", "-Name", "Spotify; rm", "-Location", "UserRun", "-Json"]
    with pytest.raises(ToolError):
        t["startup_app_set"].handler({"name": "-Json", "enabled": True})


def test_game_session_and_status(script: Path) -> None:
    runner = FakeRunner({"Active": True, "Closed": ["Teams"]})
    t = tools(script, runner)
    assert validate_input(t["game_session"].input_schema, {"action": "reboot"}) != []
    assert json.loads(t["game_session"].handler({"action": "on"}))["Active"] is True
    assert runner.calls[0][-3:] == ["gamemode", "on", "-Json"]
    assert "power plan" in t["game_session"].preview({"action": "off"})
    t["game_session_status"].handler({})
    assert runner.calls[1][-3:] == ["gamemode", "status", "-Json"]


def test_tool_errors_carry_the_script_message(script: Path) -> None:
    t = tools(script, FakeRunner("", 1, "'SecurityHealth' belongs to Windows Security: GuildaOS never turns it off."))
    with pytest.raises(ToolError, match="never turns it off"):
        t["startup_app_set"].handler({"name": "SecurityHealth", "enabled": False})


def test_w12_tools_call_the_script(script: Path) -> None:
    runner = FakeRunner([{"Id": "Mozilla.Firefox", "Name": "Firefox", "Installed": "1", "Available": "2",
                          "Held": True}])
    t = tools(script, runner)
    assert "Firefox (Mozilla.Firefox): 1 -> 2 [held]" in t["app_updates"].handler({})
    assert runner.calls[-1][-3:] == ["apps", "list", "-Json"]
    t["network_test"].handler({"targets": ["eu.game.example", "1.1.1.1"]})
    assert runner.calls[-1][-5:] == ["net", "ping", "-Target", "eu.game.example,1.1.1.1", "-Json"]
    with pytest.raises(ToolError):
        t["network_test"].handler({"targets": ["a,b"]})
    with pytest.raises(ToolError):
        t["network_test"].handler({"targets": ["-Count"]})
    t["security_audit"].handler({})
    assert runner.calls[-1][-2:] == ["security", "-Json"]


def test_backup_run_reports_each_folder(script: Path) -> None:
    runner = FakeRunner({"Ok": True, "Log": "x.log", "Folders": [{"Name": "Documents", "Status": "Verified"}]})
    t = tools(script, runner)
    assert "nothing is deleted" in t["backup_run"].preview({})
    assert t["backup_run"].handler({}) == "done (Documents: Verified). Log: x.log"
    assert runner.calls[-1][-3:] == ["backup", "run", "-Json"]
