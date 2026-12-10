# SPDX-License-Identifier: Apache-2.0
"""Undo journal for T1 changes: the previous state of each file a tool wrote."""

from __future__ import annotations

import json
import os
import shutil
import sys
import uuid
from datetime import UTC, datetime
from pathlib import Path
from typing import Any


def default_journal_dir() -> Path:
    if sys.platform == "win32":
        base = Path(os.environ.get("LOCALAPPDATA", str(Path.home() / "AppData" / "Local")))
        return base / "GuildaOS" / "undo"
    return Path.home() / ".local" / "state" / "guildaos" / "undo"


class UndoJournal:
    def __init__(self, root: Path | None = None) -> None:
        self.root = root or default_journal_dir()

    def record_file(self, path: Path, tool: str) -> str:
        """Save what ``path`` looks like now (or that it does not exist) before a tool changes it."""
        # A sequence number first: entries sort in the order they were made, even within one second.
        sequence = len(list(self.root.glob("*/entry.json"))) + 1 if self.root.is_dir() else 1
        entry_id = f"{sequence:06d}-{datetime.now(UTC):%Y%m%dT%H%M%S}-{uuid.uuid4().hex[:6]}"
        folder = self.root / entry_id
        folder.mkdir(parents=True)
        existed = path.is_file()
        if existed:
            shutil.copy2(path, folder / "before")
        entry = {"id": entry_id, "tool": tool, "path": str(path), "existed": existed,
                 "createdUtc": datetime.now(UTC).isoformat(), "undone": False}
        (folder / "entry.json").write_text(json.dumps(entry, indent=2), encoding="utf-8")
        return entry_id

    def entries(self) -> list[dict[str, Any]]:
        if not self.root.is_dir():
            return []
        found = []
        for f in sorted(self.root.glob("*/entry.json")):
            found.append(json.loads(f.read_text(encoding="utf-8")))
        return found

    def undo(self, entry_id: str | None = None) -> dict[str, Any]:
        """Restore one entry (the latest not yet undone by default)."""
        pending = [e for e in self.entries() if not e["undone"]]
        if entry_id:
            pending = [e for e in pending if e["id"] == entry_id]
        if not pending:
            raise LookupError("Nothing to undo." if not entry_id else f"No pending undo entry '{entry_id}'.")
        entry = pending[-1]
        folder = self.root / entry["id"]
        target = Path(entry["path"])
        if entry["existed"]:
            shutil.copy2(folder / "before", target)
        elif target.exists():
            target.unlink()
        entry["undone"] = True
        entry["undoneUtc"] = datetime.now(UTC).isoformat()
        (folder / "entry.json").write_text(json.dumps(entry, indent=2), encoding="utf-8")
        return entry
