# SPDX-License-Identifier: Apache-2.0
"""Pentest scope: the targets the user declares they may test, with a written authorisation (W8, ADR-0017).

Every change is a line appended to ``scope.jsonl``. Each line carries the SHA-256 of the previous one, so
an edited or deleted line breaks the chain and :meth:`ScopeStore.verify` reports it. The current scope is
what replaying the log gives. Nothing here touches the network: it records what the user says, and future
tools can refuse targets outside it.
"""

from __future__ import annotations

import getpass
import hashlib
import ipaddress
import json
import os
import re
import socket
import sys
import uuid
from collections.abc import Sequence
from dataclasses import dataclass
from datetime import UTC, datetime, timedelta
from pathlib import Path
from typing import Any

MIN_NOTE = 20
MAX_NOTE = 2000
MAX_DAYS = 90
MIN_PREFIX = {4: 16, 6: 48}
GENESIS = "0" * 64
_HOST = re.compile(r"^(?=.{1,253}$)([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)(\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)*$")


class ScopeError(ValueError):
    """A target, note or log that cannot be accepted."""


def default_scope_dir() -> Path:
    if sys.platform == "win32":
        base = Path(os.environ.get("LOCALAPPDATA", str(Path.home() / "AppData" / "Local")))
        return base / "GuildaOS" / "scope"
    return Path.home() / ".local" / "state" / "guildaos" / "scope"


def normalise_target(text: str) -> str:
    """An IP address or network (``10.0.0.0/24``) or one exact host name; returns its canonical form."""
    value = text.strip().lower().rstrip(".")
    if not value:
        raise ScopeError("empty target")
    if any(ch in value for ch in "/:") or value.replace(".", "").isdigit():
        try:
            net = ipaddress.ip_network(value, strict=True)
        except ValueError as exc:
            raise ScopeError(f"{text!r} is not an IP address or network ({exc})") from None
        if net.prefixlen < MIN_PREFIX[net.version]:
            raise ScopeError(f"{text!r} is too wide: IPv{net.version} networks need a /{MIN_PREFIX[net.version]} "
                             "or narrower prefix")
        return str(net)
    if "*" in value:
        raise ScopeError(f"{text!r}: wildcards are not accepted; list each host")
    if not _HOST.match(value) or "." not in value:
        raise ScopeError(f"{text!r} is not a fully qualified host name")
    return value


def _matches(target: str, candidate: str) -> bool:
    try:
        address = ipaddress.ip_address(candidate)
    except ValueError:
        return target == candidate
    if "/" not in target and ":" not in target and not target.replace(".", "").isdigit():
        return False
    return address in ipaddress.ip_network(target)


@dataclass(frozen=True)
class ScopeEntry:
    id: str
    targets: tuple[str, ...]
    note: str
    created_utc: datetime
    expires_utc: datetime
    user: str

    def active(self, now: datetime) -> bool:
        return self.created_utc <= now < self.expires_utc

    def to_json(self) -> dict[str, Any]:
        return {"id": self.id, "targets": list(self.targets), "note": self.note, "user": self.user,
                "createdUtc": self.created_utc.isoformat(), "expiresUtc": self.expires_utc.isoformat()}

    @staticmethod
    def from_json(data: dict[str, Any]) -> ScopeEntry:
        return ScopeEntry(id=str(data["id"]), targets=tuple(data["targets"]), note=str(data["note"]),
                          created_utc=datetime.fromisoformat(data["createdUtc"]),
                          expires_utc=datetime.fromisoformat(data["expiresUtc"]), user=str(data["user"]))


class ScopeStore:
    def __init__(self, root: Path | None = None) -> None:
        self.root = root or default_scope_dir()
        self.path = self.root / "scope.jsonl"

    # --- log -------------------------------------------------------------------------------------------

    def records(self) -> list[dict[str, Any]]:
        if not self.path.is_file():
            return []
        return [json.loads(line) for line in self.path.read_text(encoding="utf-8").splitlines() if line.strip()]

    def verify(self) -> list[str]:
        """Problems found in the log's hash chain (empty when intact)."""
        problems: list[str] = []
        previous = GENESIS
        if not self.path.is_file():
            return problems
        for number, line in enumerate(self.path.read_text(encoding="utf-8").splitlines(), start=1):
            if not line.strip():
                continue
            try:
                record = json.loads(line)
            except json.JSONDecodeError:
                problems.append(f"line {number}: not JSON")
                previous = hashlib.sha256(line.encode()).hexdigest()
                continue
            if record.get("prev") != previous:
                problems.append(f"line {number}: chain broken (a line before it was changed or removed)")
            previous = hashlib.sha256(line.encode()).hexdigest()
        return problems

    def _append(self, op: str, **fields: Any) -> dict[str, Any]:
        self.root.mkdir(parents=True, exist_ok=True)
        previous = GENESIS
        if self.path.is_file():
            lines = [line for line in self.path.read_text(encoding="utf-8").splitlines() if line.strip()]
            if lines:
                previous = hashlib.sha256(lines[-1].encode()).hexdigest()
        record = {"op": op, "at": datetime.now(UTC).isoformat(), "user": _user(), "host": socket.gethostname(),
                  "prev": previous, **fields}
        with self.path.open("a", encoding="utf-8", newline="\n") as f:
            f.write(json.dumps(record, ensure_ascii=False, sort_keys=True) + "\n")
        return record

    # --- scope -----------------------------------------------------------------------------------------

    def entries(self) -> list[ScopeEntry]:
        """Entries not removed or cleared, expired ones included."""
        current: dict[str, ScopeEntry] = {}
        for record in self.records():
            if record["op"] == "add":
                entry = ScopeEntry.from_json(record["entry"])
                current[entry.id] = entry
            elif record["op"] == "remove":
                current.pop(record["id"], None)
            elif record["op"] == "clear":
                current.clear()
        return list(current.values())

    def active(self, now: datetime | None = None) -> list[ScopeEntry]:
        moment = now or datetime.now(UTC)
        return [e for e in self.entries() if e.active(moment)]

    def add(self, targets: Sequence[str], note: str, days: int = 7, now: datetime | None = None) -> ScopeEntry:
        if not targets:
            raise ScopeError("give at least one target")
        canonical = tuple(dict.fromkeys(normalise_target(t) for t in targets))
        text = " ".join(note.split())
        if len(text) < MIN_NOTE:
            raise ScopeError(f"the authorisation note must say who allowed the test and how "
                             f"(at least {MIN_NOTE} characters)")
        if len(text) > MAX_NOTE:
            raise ScopeError(f"the authorisation note is longer than {MAX_NOTE} characters")
        if not 1 <= days <= MAX_DAYS:
            raise ScopeError(f"days must be between 1 and {MAX_DAYS}")
        created = now or datetime.now(UTC)
        entry = ScopeEntry(id=uuid.uuid4().hex[:8], targets=canonical, note=text, created_utc=created,
                           expires_utc=created + timedelta(days=days), user=_user())
        self._append("add", entry=entry.to_json())
        return entry

    def remove(self, entry_id: str) -> ScopeEntry:
        for entry in self.entries():
            if entry.id == entry_id:
                self._append("remove", id=entry_id)
                return entry
        raise LookupError(f"no scope entry {entry_id!r}")

    def clear(self) -> int:
        count = len(self.entries())
        self._append("clear")
        return count

    def covers(self, target: str, now: datetime | None = None) -> ScopeEntry | None:
        """The active entry that covers ``target`` (an IP address or host name), if any."""
        value = target.strip().lower().rstrip(".")
        for entry in self.active(now):
            if any(_matches(t, value) for t in entry.targets):
                return entry
        return None


def _user() -> str:
    try:
        return getpass.getuser()
    except (KeyError, OSError):
        return "unknown"
