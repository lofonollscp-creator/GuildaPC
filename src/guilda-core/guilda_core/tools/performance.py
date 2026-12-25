# SPDX-License-Identifier: Apache-2.0
"""W11 and W12 tools (ADR-0022, ADR-0023): health, startup apps, gaming advice, the game session, the security
audit, backups, app updates, the network test and local AI advice.

Reads are T0. Turning a startup app off or on, the game session and running a backup are T1: they change only
this user's state (a backup only adds files at its destination) and the user confirms each. Nothing here stops
services or touches Windows' protections. Changing DNS and updating apps need the user at the terminal
('guilda net dns', 'guilda apps update'), so the assistant only reports on them.
"""

from __future__ import annotations

import json
from typing import Any

from guilda_core.performance import (
    Performance,
    PerformanceError,
    as_list,
    check_value,
    format_checks,
    format_startup,
)
from guilda_core.tools.base import RiskTier, Tool, ToolError

LOCATIONS = ["UserRun", "MachineRun", "MachineRun32", "UserFolder", "CommonFolder"]


class PerformanceTools:
    def __init__(self, performance: Performance) -> None:
        self.performance = performance

    def _json(self, args: list[str]) -> Any:
        try:
            return self.performance.json(args)
        except PerformanceError as exc:
            raise ToolError(str(exc)) from exc

    def health(self, _: dict[str, Any]) -> str:
        return format_checks(self._json(["health"]))

    def startup_list(self, _: dict[str, Any]) -> str:
        return format_startup(self._json(["startup", "list"]))

    def gaming(self, _: dict[str, Any]) -> str:
        return format_checks(self._json(["gaming"]))

    @staticmethod
    def _startup_args(args: dict[str, Any]) -> list[str]:
        try:
            name = check_value(str(args["name"]), "name")
        except PerformanceError as exc:
            raise ToolError(str(exc)) from exc
        out = ["startup", "enable" if args["enabled"] else "disable", "-Name", name]
        if "location" in args:
            out += ["-Location", str(args["location"])]
        return out

    def startup_preview(self, args: dict[str, Any]) -> str:
        where = f" ({args['location']})" if "location" in args else ""
        verb = "start with Windows again" if args["enabled"] else "no longer start with Windows (it stays installed)"
        return f"'{args['name']}'{where} will {verb}. Undo: guilda startup undo"

    def startup_set(self, args: dict[str, Any]) -> str:
        result = self._json(self._startup_args(args))
        if not isinstance(result, dict):
            return "nothing changed"
        if not result.get("Changed"):
            return f"'{result.get('Name')}' was already {'on' if result.get('Enabled') else 'off'}"
        return (f"done: '{result.get('Name')}' is {'on' if result.get('Enabled') else 'off'}. "
                f"The user can undo it with 'guilda startup undo --id {result.get('JournalId')}'")

    @staticmethod
    def game_preview(args: dict[str, Any]) -> str:
        if args["action"] == "on":
            return ("Start a game session: High performance power plan if this PC has it, OneDrive paused, and the "
                    "apps listed in gamemode.json asked to close (nothing is killed). Undo: guilda gamemode off")
        return "End the game session: the previous power plan comes back and OneDrive starts again."

    def game_session(self, args: dict[str, Any]) -> str:
        return json.dumps(self._json(["gamemode", str(args["action"])]), ensure_ascii=False)

    def game_status(self, _: dict[str, Any]) -> str:
        return json.dumps(self._json(["gamemode", "status"]), ensure_ascii=False)

    def security(self, _: dict[str, Any]) -> str:
        return format_checks(self._json(["security"]))

    def backup_status(self, _: dict[str, Any]) -> str:
        return json.dumps(self._json(["backup", "status"]), ensure_ascii=False)

    @staticmethod
    def backup_preview(_: dict[str, Any]) -> str:
        return ("Back up the configured folders to the configured destination with robocopy: new and changed files are"
                " copied, nothing is deleted at the destination, then the copy is checked.")

    def backup_run(self, _: dict[str, Any]) -> str:
        result = self._json(["backup", "run"])
        if not isinstance(result, dict):
            return "nothing was copied"
        folders = ", ".join(f"{f.get('Name')}: {f.get('Status')}"
                            for f in as_list(result.get("Folders")) if isinstance(f, dict))
        return f"{'done' if result.get('Ok') else 'failed'} ({folders}). Log: {result.get('Log')}"

    def app_updates(self, _: dict[str, Any]) -> str:
        updates = [u for u in as_list(self._json(["apps", "list"])) if isinstance(u, dict)]
        if not updates:
            return "every winget app is up to date"
        lines = [f"{u.get('Name')} ({u.get('Id')}): {u.get('Installed')} -> {u.get('Available')}"
                 + (" [held]" if u.get("Held") else "") for u in updates]
        return "\n".join(lines) + "\nThe user updates them with 'guilda apps update --all' (or one id)."

    def network(self, args: dict[str, Any]) -> str:
        command = ["net", "ping"]
        targets = [str(t) for t in args.get("targets", [])][:5]
        if targets:
            try:
                checked = [check_value(t, "host") for t in targets]
            except PerformanceError as exc:
                raise ToolError(str(exc)) from exc
            if any("," in t for t in checked):
                raise ToolError("a host cannot contain a comma")
            command += ["-Target", ",".join(checked)]
        return json.dumps(self._json(command), ensure_ascii=False)

    def local_ai(self, _: dict[str, Any]) -> str:
        return json.dumps(self._json(["ai"]), ensure_ascii=False)

    def tools(self) -> list[Tool]:
        empty = {"type": "object", "properties": {}, "additionalProperties": False}
        return [
            Tool("pc_health",
                 "Read-only health report of this PC: boot time and what delayed it, startup apps, memory, disks,"
                 " uptime, pending restart, stability and crashes, power, last update. Each line has advice.",
                 empty, RiskTier.T0, True, self.health, untrusted_output=True),
            Tool("startup_apps", "List the apps that start with Windows, on or off, and where each starts from.",
                 empty, RiskTier.T0, True, self.startup_list, untrusted_output=True),
            Tool("gaming_advice",
                 "Read-only gaming advice for this PC: graphics driver age, the vendor's driver app, memory channels,"
                 " power source, hybrid graphics, memory integrity (explained, never changed) and Game Mode.",
                 empty, RiskTier.T0, True, self.gaming, untrusted_output=True),
            Tool("startup_app_set",
                 "Turn a startup app off (or back on) the way Settings > Apps > Startup does; the app stays"
                 " installed. Use the exact name from startup_apps. Windows Security entries are refused."
                 " Undo: guilda startup undo.",
                 {"type": "object", "properties": {
                     "name": {"type": "string", "description": "Exact name from startup_apps"},
                     "enabled": {"type": "boolean"},
                     "location": {"type": "string", "enum": LOCATIONS,
                                  "description": "Only when the same name starts from several places"}},
                  "required": ["name", "enabled"], "additionalProperties": False},
                 RiskTier.T1, True, self.startup_set, preview=self.startup_preview),
            Tool("game_session",
                 "Start ('on') or end ('off') a GuildaOS game session: High performance power plan, OneDrive paused,"
                 " listed apps closed politely. 'off' restores the power plan and OneDrive.",
                 {"type": "object", "properties": {"action": {"type": "string", "enum": ["on", "off"]}},
                  "required": ["action"], "additionalProperties": False},
                 RiskTier.T1, True, self.game_session, preview=self.game_preview),
            Tool("game_session_status", "Whether a game session is on, and what it changed.",
                 empty, RiskTier.T0, True, self.game_status),
            Tool("security_audit",
                 "Read-only security audit: antivirus and its signatures, firewall, BitLocker, Secure Boot, TPM,"
                 " memory integrity, UAC, SmartScreen, administrator accounts, Remote Desktop, SMB 1.0, guest, updates."
                 " It never changes anything; explain how the user turns a missing protection on. Never suggest"
                 " turning one off.",
                 empty, RiskTier.T0, True, self.security, untrusted_output=True),
            Tool("backup_status", "Where backups go, which folders, and how old the last good backup is.",
                 empty, RiskTier.T0, True, self.backup_status, untrusted_output=True),
            Tool("backup_run",
                 "Run the configured backup now (set up first by the user with 'guilda backup set'). Copies new and"
                 " changed files, never deletes at the destination, and checks the copy.",
                 empty, RiskTier.T1, True, self.backup_run, preview=self.backup_preview, untrusted_output=True),
            Tool("app_updates", "List winget apps with an update available, and which ones the user holds back.",
                 empty, RiskTier.T0, True, self.app_updates, untrusted_output=True),
            Tool("network_test",
                 "Measure latency, jitter and packet loss to the router and public resolvers, or to up to 5 hosts"
                 " (for example a game server), and say whether the PC is on Wi-Fi or cable.",
                 {"type": "object", "properties": {"targets": {"type": "array", "items": {"type": "string"},
                                                                "maxItems": 5}},
                  "additionalProperties": False},
                 RiskTier.T0, True, self.network, untrusted_output=True),
            Tool("local_ai_advice",
                 "Which local Ollama models fit this PC's graphics memory or RAM, so the assistant can run with no API"
                 " key. The user switches with 'guilda ai use <model> --default'.",
                 empty, RiskTier.T0, True, self.local_ai),
        ]


def performance_tools(performance: Performance | None = None) -> list[Tool]:
    """The tools, only when the script is installed; otherwise the model never sees them."""
    perf = performance or Performance()
    return PerformanceTools(perf).tools() if perf.available() else []
