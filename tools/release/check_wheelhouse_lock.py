# SPDX-License-Identifier: GPL-3.0-or-later
"""Checks tools/release/wheelhouse/requirements.txt against the pyprojects (ADR-0020).

Every package is pinned with ``==`` and has at least one SHA-256; every direct dependency of guilda-core,
guilda and guilda-mcp is locked at a version its range allows; the header names the target. Exit code 0
when it holds, 1 with the problems otherwise. Used by Pester and by Build-GuildaRelease.ps1.
"""

from __future__ import annotations

import re
import sys
import tomllib
from pathlib import Path

from packaging.requirements import Requirement
from packaging.utils import canonicalize_name
from packaging.version import Version

ROOT = Path(__file__).resolve().parents[2]
PACKAGES = ("guilda-core", "guilda-cli", "guilda-mcp")
OWN = {canonicalize_name(p) for p in PACKAGES}
PIN = re.compile(r"^([A-Za-z0-9][A-Za-z0-9._-]*)==([^\s;\\]+)")
TARGET = re.compile(r"^# target: cpython (3\.\d{1,2}) win_amd64$", re.MULTILINE)


def read_lock(text: str) -> dict[str, tuple[str, int]]:
    """Name -> (version, number of hashes), joining backslash continuations."""
    joined = re.sub(r"\\\s*\n\s*", " ", text)
    locked: dict[str, tuple[str, int]] = {}
    for line in joined.splitlines():
        line = line.split("#", 1)[0].strip()
        if not line:
            continue
        match = PIN.match(line)
        if match is None:
            raise ValueError(f"not pinned with ==: {line[:80]}")
        locked[canonicalize_name(match[1])] = (match[2], line.count("--hash=sha256:"))
    return locked


def problems(root: Path = ROOT) -> tuple[list[str], str | None]:
    lock_path = root / "tools/release/wheelhouse/requirements.txt"
    text = lock_path.read_text(encoding="utf-8")
    found: list[str] = []
    target = TARGET.search(text)
    if target is None:
        found.append("the header has no '# target: cpython 3.N win_amd64' line")
    try:
        locked = read_lock(text)
    except ValueError as exc:
        return [str(exc)], None
    for name, (_, hashes) in sorted(locked.items()):
        if hashes == 0:
            found.append(f"{name}: no --hash=sha256")
        if name in OWN:
            found.append(f"{name}: GuildaOS's own packages are built from the source, not locked")
    for package in PACKAGES:
        project = tomllib.loads((root / "src" / package / "pyproject.toml").read_text(encoding="utf-8"))
        for raw in project["project"].get("dependencies", []):
            req = Requirement(raw)
            name = canonicalize_name(req.name)
            if name in OWN:
                continue
            if name not in locked:
                found.append(f"{package} needs {req}, which is not in the lock")
            elif not req.specifier.contains(Version(locked[name][0]), prereleases=True):
                found.append(f"{package} needs {req}; the lock has {locked[name][0]}")
    return found, target[1] if target else None


def main(argv: list[str]) -> int:
    root = Path(argv[argv.index("--root") + 1]) if "--root" in argv else ROOT
    found, target = problems(root)
    for problem in found:
        print(f"wheelhouse lock: {problem}", file=sys.stderr)
    if not found:
        print(f"wheelhouse lock OK (target cpython {target} win_amd64)")
    return 1 if found else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
