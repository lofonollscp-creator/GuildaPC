# SPDX-License-Identifier: Apache-2.0
"""W11 tools (ADR-0022): the PC's health, startup apps, gaming advice and the game session.

Reads are T0. Turning a startup app off or on, and the game session, are T1: they change only this user's
state, are journaled by the script and are undone with 'guilda startup undo' / 'guilda gamemode off'.
Nothing here stops services or touches Windows' protections; the script refuses Windows Security entries.
"""

from __future__ import annotations

import json
from typing import Any

from guilda_core.performance import Performance, PerformanceError, check_value, format_checks, format_startup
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
        ]


def performance_tools(performance: Performance | None = None) -> list[Tool]:
    """The tools, only when the script is installed; otherwise the model never sees them."""
    perf = performance or Performance()
    return PerformanceTools(perf).tools() if perf.available() else []
