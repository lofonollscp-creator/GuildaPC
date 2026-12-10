# SPDX-License-Identifier: Apache-2.0
"""Built-in W4 tools: T0 reads and one T1 write with undo."""

from __future__ import annotations

import fnmatch
import itertools
import json
import os
import platform
import shutil
from pathlib import Path
from typing import Any

from guilda_core.tools.base import RiskTier, Tool, ToolError
from guilda_core.undo import UndoJournal

MAX_READ_BYTES = 200_000
MAX_WRITE_BYTES = 1_000_000
MAX_LIST = 500

# Spec 10.2: never send these to a provider, whatever the model asks.
SECRET_NAMES = {
    ".env", ".netrc", "_netrc", ".git-credentials", ".npmrc", ".pypirc", "credentials", "credentials.json",
    "id_rsa", "id_dsa", "id_ecdsa", "id_ed25519", "login data", "cookies", "key3.db", "key4.db", "logins.json",
    "web data", "local state", "wallet.dat",
}
SECRET_SUFFIXES = (".pem", ".key", ".pfx", ".p12", ".kdbx", ".ppk", ".gpg", ".asc")
SECRET_DIRS = {".ssh", ".gnupg", ".aws", ".azure", ".kube", ".docker"}
SECRET_DIR_PAIRS = {("microsoft", "credentials"), ("microsoft", "protect"), ("microsoft", "vault")}


def canonical(raw: str, *, base: Path) -> Path:
    """Resolve a model-supplied path (relative to ``base``), following links and junctions."""
    if not raw or "\x00" in raw:
        raise ToolError("empty or invalid path")
    candidate = Path(raw).expanduser()
    if not candidate.is_absolute():
        candidate = base / candidate
    # Alternate data streams (file.txt:stream) are refused; the drive colon is the only one allowed.
    tail = candidate.parts[1:] if candidate.drive else candidate.parts
    if any(":" in part for part in tail):
        raise ToolError("alternate data streams are not allowed")
    return candidate.resolve(strict=False)


def is_secret(path: Path) -> bool:
    parts = [p.lower() for p in path.parts]
    name = parts[-1] if parts else ""
    if name in SECRET_NAMES or name.startswith(".env.") or name.endswith(SECRET_SUFFIXES):
        return True
    if any(p in SECRET_DIRS for p in parts):
        return True
    return any((a, b) in SECRET_DIR_PAIRS for a, b in itertools.pairwise(parts))


def _fs_read(args: dict[str, Any], base: Path) -> str:
    path = canonical(args["path"], base=base)
    if is_secret(path):
        raise ToolError(f"{path} looks like a secret (keys, tokens, credentials) and is never read")
    if not path.is_file():
        raise ToolError(f"{path} is not a file")
    limit = int(args.get("max_bytes", MAX_READ_BYTES))
    with path.open("rb") as fh:
        data = fh.read(limit + 1)
    if b"\x00" in data[:8192]:
        raise ToolError(f"{path} is a binary file")
    text = data[:limit].decode("utf-8", errors="replace")
    return text + (f"\n[truncated at {limit} bytes]" if len(data) > limit else "")


def _fs_list(args: dict[str, Any], base: Path) -> str:
    path = canonical(args.get("path") or ".", base=base)
    if not path.is_dir():
        raise ToolError(f"{path} is not a folder")
    rows = []
    for i, entry in enumerate(sorted(path.iterdir(), key=lambda p: p.name.lower())):
        if i >= MAX_LIST:
            rows.append(f"... more than {MAX_LIST} entries")
            break
        kind = "dir " if entry.is_dir() else "file"
        size = entry.stat().st_size if entry.is_file() else 0
        rows.append(f"{kind} {size:>12} {entry.name}")
    return f"{path}\n" + "\n".join(rows)


def _fs_search(args: dict[str, Any], base: Path) -> str:
    root = canonical(args.get("path") or ".", base=base)
    pattern = str(args["pattern"])
    limit = int(args.get("max_results", 100))
    if not root.is_dir():
        raise ToolError(f"{root} is not a folder")
    hits: list[str] = []
    for current, dirs, files in os.walk(root):
        dirs[:] = sorted(d for d in dirs if d.lower() not in SECRET_DIRS and not d.startswith("$"))
        for f in sorted(files):
            if fnmatch.fnmatch(f.lower(), pattern.lower()):
                hits.append(str(Path(current) / f))
                if len(hits) >= limit:
                    return "\n".join(hits) + f"\n[stopped at {limit} results]"
    return "\n".join(hits) if hits else "no matches"


def _system_info(_: dict[str, Any], base: Path) -> str:
    usage = shutil.disk_usage(base)
    info = {
        "os": platform.system(),
        "release": platform.release(),
        "version": platform.version(),
        "machine": platform.machine(),
        "python": platform.python_version(),
        "cpus": os.cpu_count(),
        "profileDiskFreeGB": round(usage.free / 1024**3, 1),
        "profileDiskTotalGB": round(usage.total / 1024**3, 1),
    }
    return json.dumps(info, indent=2)


def _fs_write(args: dict[str, Any], root: Path, journal: UndoJournal) -> str:
    path = canonical(args["path"], base=root)
    if not path.is_relative_to(root.resolve()):
        raise ToolError(f"{path} is outside {root}; T1 writes stay in your profile folder")
    if is_secret(path):
        raise ToolError(f"{path} looks like a secret file and is never written")
    content = str(args["content"])
    if len(content.encode("utf-8")) > MAX_WRITE_BYTES:
        raise ToolError(f"content is larger than {MAX_WRITE_BYTES} bytes")
    if path.is_dir():
        raise ToolError(f"{path} is a folder")
    if not path.parent.is_dir():
        raise ToolError(f"folder {path.parent} does not exist")
    entry = journal.record_file(path, "fs_write")
    path.write_text(content, encoding="utf-8")
    return f"wrote {len(content)} characters to {path} (undo id {entry})"


def builtin_tools(*, write_root: Path, journal: UndoJournal, base: Path | None = None) -> list[Tool]:
    home = base or Path.home()
    path_prop = {"type": "string", "description": "File or folder path; relative paths start in the user's profile"}
    return [
        Tool(
            "fs_read", "Read a text file (secrets such as keys and .env files are refused).",
            {"type": "object", "properties": {"path": path_prop,
                                              "max_bytes": {"type": "integer", "minimum": 1,
                                                            "maximum": MAX_READ_BYTES}},
             "required": ["path"], "additionalProperties": False},
            RiskTier.T0, True, lambda a: _fs_read(a, home), untrusted_output=True,
        ),
        Tool(
            "fs_list", "List a folder: type, size and name of each entry.",
            {"type": "object", "properties": {"path": path_prop}, "additionalProperties": False},
            RiskTier.T0, True, lambda a: _fs_list(a, home), untrusted_output=True,
        ),
        Tool(
            "fs_search", "Find files whose name matches a wildcard pattern (e.g. *.pdf) under a folder.",
            {"type": "object", "properties": {"path": path_prop, "pattern": {"type": "string"},
                                              "max_results": {"type": "integer", "minimum": 1, "maximum": 1000}},
             "required": ["pattern"], "additionalProperties": False},
            RiskTier.T0, True, lambda a: _fs_search(a, home), untrusted_output=True,
        ),
        Tool(
            "system_info", "Operating system, version, architecture, CPUs and free disk space.",
            {"type": "object", "properties": {}, "additionalProperties": False},
            RiskTier.T0, True, lambda a: _system_info(a, home),
        ),
        Tool(
            "fs_write", "Create or replace a text file in the user's profile folder (undo: 'guilda undo').",
            {"type": "object", "properties": {"path": path_prop, "content": {"type": "string"}},
             "required": ["path", "content"], "additionalProperties": False},
            RiskTier.T1, True, lambda a: _fs_write(a, write_root, journal),
        ),
    ]
