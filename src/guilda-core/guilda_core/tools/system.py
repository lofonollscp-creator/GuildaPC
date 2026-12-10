# SPDX-License-Identifier: Apache-2.0
"""T2 system tools: they only ask GuildaPrivSvc, which validates, asks the user again and journals.

Each change runs as plan -> approval -> apply. The plan shown for approval is bound to the apply by its hash,
so what runs is what was approved; if the system changed in between, the service answers "conflict".
"""

from __future__ import annotations

import json
from typing import Any

from guilda_core.privsvc import PrivSvcClient, PrivSvcError, format_plan
from guilda_core.tools.base import RiskTier, Tool, ToolError

START_TYPES = ["automatic", "automatic_delayed", "manual", "disabled"]
VALUE_TYPES = ["string", "expand_string", "dword", "qword", "multi_string"]


def service_operation(args: dict[str, Any]) -> dict[str, Any]:
    action = args["action"]
    if action == "set_start":
        if "start_type" not in args:
            raise ToolError("start_type is required for set_start")
        return {"kind": "service.set_start", "name": args["name"], "start_type": args["start_type"]}
    if "start_type" in args:
        raise ToolError("start_type is only for set_start")
    return {"kind": f"service.{action}", "name": args["name"]}


def registry_operation(args: dict[str, Any]) -> dict[str, Any]:
    op: dict[str, Any] = {"path": args["path"], "value_name": args["value_name"]}
    if args["action"] == "delete":
        if any(k in args for k in ("value_type", "data", "lines")):
            raise ToolError("delete takes only path and value_name")
        return {"kind": "registry.delete_value", **op}
    if "value_type" not in args:
        raise ToolError("value_type is required for set")
    op.update(kind="registry.set", value_type=args["value_type"])
    if args["value_type"] == "multi_string":
        if "lines" not in args or "data" in args:
            raise ToolError("multi_string takes lines (a list of strings), not data")
        if not all(isinstance(line, str) for line in args["lines"]):
            raise ToolError("lines must be strings")
        op["lines"] = args["lines"]
    else:
        if "data" not in args or "lines" in args:
            raise ToolError("data is required (numbers as decimal or 0x hex)")
        op["data"] = args["data"]
    return op


def winget_operation(args: dict[str, Any]) -> dict[str, Any]:
    op: dict[str, Any] = {"kind": f"winget.{args['action']}", "package_id": args["package_id"]}
    if "version" in args:
        if args["action"] != "install":
            raise ToolError("version is only for install")
        op["version"] = args["version"]
    return op


class SystemTools:
    """Builds the T2 tools around one client; remembers the plan each approval was given for."""

    def __init__(self, client: PrivSvcClient) -> None:
        self.client = client
        self._approved: dict[str, str] = {}

    @staticmethod
    def _key(op: dict[str, Any]) -> str:
        return json.dumps(op, sort_keys=True)

    def preview(self, op: dict[str, Any]) -> str:
        """Ask the service for the plan; its text is what the user approves."""
        try:
            plan = self.client.plan(op)
        except PrivSvcError as exc:
            raise ToolError(f"GuildaPrivSvc refused: {exc}") from exc
        self._approved[self._key(op)] = plan["hash"]
        return format_plan(plan)

    def apply(self, op: dict[str, Any]) -> str:
        plan_hash = self._approved.pop(self._key(op), None)
        if plan_hash is None:
            raise ToolError("this change was not previewed and approved")
        try:
            response = self.client.apply(op, plan_hash)
        except PrivSvcError as exc:
            if exc.code == "declined":
                raise ToolError("the user said no in the GuildaPrivSvc confirmation") from exc
            raise ToolError(f"GuildaPrivSvc: {exc}") from exc
        plan = response.get("plan") or {}
        if plan.get("no_change"):
            return "nothing changed: the system was already like that"
        entry = response.get("entry_id")
        return f"done. Journal entry {entry}; the user can revert it with 'guilda undo --system {entry}'"

    def journal(self, _: dict[str, Any]) -> str:
        try:
            entries = self.client.journal()
        except PrivSvcError as exc:
            raise ToolError(str(exc)) from exc
        if not entries:
            return "no system changes recorded"
        return "\n".join(f"{e['id']}  {e['status']:<8} {e['at']}  {e['user']}  {e['summary']}" for e in entries)

    def _tool(self, name: str, description: str, schema: dict[str, Any],
              build: Any) -> Tool:
        def run(args: dict[str, Any]) -> str:
            return self.apply(build(args))

        def preview(args: dict[str, Any]) -> str:
            return self.preview(build(args))

        return Tool(name, description, schema, RiskTier.T2, True, run, needs_privileges=True, preview=preview)

    def tools(self) -> list[Tool]:
        return [
            self._tool(
                "system_service",
                "Start or stop a Windows service, or change how it starts. Protected services (Defender, firewall,"
                " Windows Update, ...) may only be started. The user approves the plan here and again in a"
                " Windows dialog; undo with 'guilda undo --system'.",
                {"type": "object", "properties": {
                    "name": {"type": "string", "description": "Service name (not the display name), e.g. Spooler"},
                    "action": {"type": "string", "enum": ["start", "stop", "set_start"]},
                    "start_type": {"type": "string", "enum": START_TYPES}},
                 "required": ["name", "action"], "additionalProperties": False},
                service_operation,
            ),
            self._tool(
                "system_policy",
                "Set or delete a machine policy value under HKLM\\SOFTWARE\\Policies (browsers, Office, ...)."
                " Security policies (Defender, firewall, updates, SmartScreen, ...) are refused.",
                {"type": "object", "properties": {
                    "path": {"type": "string", "description": "e.g. HKLM\\SOFTWARE\\Policies\\Google\\Chrome"},
                    "value_name": {"type": "string"},
                    "action": {"type": "string", "enum": ["set", "delete"]},
                    "value_type": {"type": "string", "enum": VALUE_TYPES},
                    "data": {"type": "string", "description": "Text, or a number in decimal or 0x hex"},
                    "lines": {"type": "array", "items": {"type": "string"}, "description": "For multi_string"}},
                 "required": ["path", "value_name", "action"], "additionalProperties": False},
                registry_operation,
            ),
            self._tool(
                "system_package",
                "Install (for all users) or uninstall an application with winget, by its exact winget id.",
                {"type": "object", "properties": {
                    "package_id": {"type": "string", "description": "Exact winget id, e.g. VideoLAN.VLC"},
                    "action": {"type": "string", "enum": ["install", "uninstall"]},
                    "version": {"type": "string"}},
                 "required": ["package_id", "action"], "additionalProperties": False},
                winget_operation,
            ),
            Tool(
                "system_changes", "List the recent system changes made through GuildaPrivSvc and their status.",
                {"type": "object", "properties": {}, "additionalProperties": False},
                RiskTier.T0, True, self.journal, needs_privileges=True,
            ),
        ]
