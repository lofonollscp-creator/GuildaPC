# SPDX-License-Identifier: Apache-2.0
"""W11 performance tools (ADR-0022): run the installed Invoke-GuildaPerformance.ps1.

The script lives in the admin-only GuildaOS layer (%ProgramFiles%\\GuildaOS, or the copy an ISO carried), so
neither the assistant nor a user process can change what it does. Arguments go to pwsh as a list (no shell),
and values that pwsh could read as a parameter name (a leading '-') are refused.
"""

from __future__ import annotations

import json
import os
import re
import subprocess
import sys
from collections.abc import Callable
from pathlib import Path
from typing import Any

SCRIPT_RELATIVE = Path("provisioning") / "performance" / "Invoke-GuildaPerformance.ps1"
_SAFE_VALUE = re.compile(r"^[^\x00-\x1f\-][^\x00-\x1f]{0,199}$")

Runner = Callable[..., subprocess.CompletedProcess[str]]


class PerformanceError(Exception):
    """The performance script is missing, refused the request or failed."""


def script_candidates() -> list[Path]:
    """Where GuildaOS installs the script: the installer's copy first, then the ISO's layer."""
    if sys.platform == "win32":
        program_files = Path(os.environ.get("PROGRAMFILES", r"C:\Program Files"))
        program_data = Path(os.environ.get("PROGRAMDATA", r"C:\ProgramData"))
        return [program_files / "GuildaOS" / SCRIPT_RELATIVE, program_data / "GuildaOS" / "layer" / SCRIPT_RELATIVE]
    return [Path("/opt/guildaos") / SCRIPT_RELATIVE]


def default_script() -> Path:
    for candidate in script_candidates():
        if candidate.is_file():
            return candidate
    return script_candidates()[0]


def check_value(value: str, what: str) -> str:
    if not _SAFE_VALUE.match(value):
        raise PerformanceError(f"{what} must be 1-200 characters, without control characters or a leading '-'")
    return value


def command(script: Path, args: list[str]) -> list[str]:
    return ["pwsh", "-NoLogo", "-NoProfile", "-NonInteractive", "-File", str(script), *args]


class Performance:
    """Runs one command of the script: interactively (CLI) or as JSON (assistant tools)."""

    def __init__(self, script: Path | None = None, runner: Runner = subprocess.run) -> None:
        self.script = script or default_script()
        self.runner = runner

    def available(self) -> bool:
        return self.script.is_file()

    def _require(self) -> None:
        if not self.available():
            raise PerformanceError(f"the GuildaOS performance tools are not installed ({self.script} is missing)")

    def run(self, args: list[str], *, timeout: int = 900) -> int:
        """Run with the terminal attached (output goes straight to the user); return the exit code."""
        self._require()
        try:
            done = self.runner(command(self.script, args), check=False, timeout=timeout)
        except FileNotFoundError as exc:
            raise PerformanceError("PowerShell 7 (pwsh) is not installed") from exc
        return int(done.returncode)

    def json(self, args: list[str], *, timeout: int = 180) -> Any:
        """Run with -Json and return the parsed output; errors become PerformanceError."""
        self._require()
        try:
            done = self.runner(command(self.script, [*args, "-Json"]), capture_output=True, text=True,
                               encoding="utf-8", check=False, timeout=timeout)
        except FileNotFoundError as exc:
            raise PerformanceError("PowerShell 7 (pwsh) is not installed") from exc
        except subprocess.TimeoutExpired as exc:
            raise PerformanceError("the performance script took too long") from exc
        if done.returncode != 0:
            message = (done.stderr or done.stdout or "").strip().splitlines()
            raise PerformanceError(message[-1][:500] if message else f"exit code {done.returncode}")
        text = (done.stdout or "").strip()
        if not text:
            return None
        try:
            return json.loads(text)
        except json.JSONDecodeError as exc:
            raise PerformanceError("the performance script did not answer in JSON") from exc


def as_list(value: Any) -> list[Any]:
    """PowerShell writes a one-item array as a bare object."""
    if value is None:
        return []
    return value if isinstance(value, list) else [value]


def format_checks(checks: Any) -> str:
    rows = [f"[{c.get('Status', '?')}] {c.get('Title', c.get('Id', '?'))}: {c.get('Detail', '')}"
            + (f" (command: {c['Command']})" if c.get("Command") else "")
            for c in as_list(checks) if isinstance(c, dict)]
    return "\n".join(rows) if rows else "nothing to report"


def format_startup(items: Any) -> str:
    rows = []
    for i in as_list(items):
        if not isinstance(i, dict):
            continue
        state = "on " if i.get("Enabled") else "off"
        tags = []
        if i.get("Protected"):
            tags.append("Windows Security, never changed")
        elif i.get("Scope") == "Machine":
            tags.append("all users, needs an elevated PowerShell")
        rows.append(f"{state}  {i.get('Name')}  ({i.get('Location')})" + (f"  [{'; '.join(tags)}]" if tags else ""))
    return "\n".join(rows) if rows else "no startup apps"
