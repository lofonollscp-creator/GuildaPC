# SPDX-License-Identifier: Apache-2.0
"""The user's local package repository (W9, ADR-0018): %USERPROFILE%\\guildaos-local.

Everything the assistant changes about GuildaOS itself lives here, as local packages under ``packages/``
(see provisioning/local/Guilda.LocalPackage.psm1 for the format). Every change is one git commit, and
undo is ``git revert``, so the history keeps both the change and its reversal.

The assistant only writes inside a package and only the files a package may hold; it never touches
``.git``. Nothing here applies a package to the system: that is GuildaPrivSvc's ``overlay.apply`` (T2).
Git runs with hooks turned off, so a file in the repository can never make git run code.
"""

from __future__ import annotations

import base64
import contextlib
import difflib
import hashlib
import json
import os
import re
import subprocess
import sys
from collections.abc import Callable
from dataclasses import dataclass
from pathlib import Path
from typing import Any

NAME_PATTERN = re.compile(r"^Guilda\.Local\.[A-Z][A-Za-z0-9]{1,39}$")
DATA_EXTENSIONS = {".txt", ".md", ".json", ".xml", ".toml", ".yaml", ".yml", ".ini", ".cfg", ".css", ".png", ".jpg",
                   ".jpeg", ".bmp", ".ico", ".svg"}
DATA_PATH = re.compile(r"^files/[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)*$")
COMMIT_PATTERN = re.compile(r"^[0-9a-f]{7,40}$")
# The same limits as Test-GuildaLocalPackage: a package travels inline to GuildaPrivSvc.
MAX_FILE_BYTES = 256 * 1024
MAX_TOTAL_BYTES = 512 * 1024
MAX_FILES = 64
AUTHOR = ("GuildaOS assistant", "assistant@guildaos.invalid")


class LocalRepoError(ValueError):
    """A refused or failed request, reported to the model or the user as text."""


# git arguments (after the fixed options) -> stdout. Raises LocalRepoError on failure.
GitRunner = Callable[[Path, list[str]], str]
# package folder -> the validator's JSON report (Name, Version, Ok, Problems, Files, HasModule).
Validator = Callable[[Path], dict[str, Any]]


def default_repo_root() -> Path:
    return Path.home() / "guildaos-local"


def default_validator_script() -> Path:
    if sys.platform == "win32":
        base = Path(os.environ.get("PROGRAMDATA", r"C:\ProgramData"))
        return base / "GuildaOS" / "layer" / "provisioning" / "local" / "Test-GuildaLocalPackage.ps1"
    return Path("/opt/guildaos/provisioning/local/Test-GuildaLocalPackage.ps1")


def run_git(root: Path, args: list[str]) -> str:
    """Run git in ``root`` with hooks, signing and fsmonitor off; never through a shell."""
    command = ["git", "-C", str(root), "-c", "core.hooksPath=", "-c", "core.fsmonitor=false",
               "-c", "commit.gpgsign=false", "-c", f"user.name={AUTHOR[0]}", "-c", f"user.email={AUTHOR[1]}", *args]
    try:
        done = subprocess.run(command, capture_output=True, text=True, encoding="utf-8",  # noqa: S603 (no shell)
                              timeout=60, check=False)
    except FileNotFoundError as exc:
        raise LocalRepoError("git is not installed (winget install Git.Git)") from exc
    except subprocess.TimeoutExpired as exc:
        raise LocalRepoError(f"git {args[0]} took too long") from exc
    if done.returncode != 0:
        raise LocalRepoError(f"git {args[0]} failed: {(done.stderr or done.stdout).strip()[:500]}")
    return done.stdout


def pwsh_validator(script: Path, analyzer: str = "IfAvailable") -> Validator:
    """Run Test-GuildaLocalPackage.ps1 -Json; it only parses the package, never runs it."""

    def validate(folder: Path) -> dict[str, Any]:
        if not script.is_file():
            raise LocalRepoError(f"the package checker is missing: {script}")
        command = ["pwsh", "-NoLogo", "-NoProfile", "-NonInteractive", "-File", str(script),
                   "-Path", str(folder), "-Analyzer", analyzer, "-Json"]
        try:
            done = subprocess.run(command, capture_output=True, text=True, encoding="utf-8",  # noqa: S603 (no shell)
                                  timeout=120, check=False)
        except FileNotFoundError as exc:
            raise LocalRepoError("PowerShell 7 (pwsh) is not installed") from exc
        except subprocess.TimeoutExpired as exc:
            raise LocalRepoError("the package check took too long") from exc
        try:
            report: dict[str, Any] = json.loads(done.stdout.strip().splitlines()[-1])
        except (IndexError, json.JSONDecodeError) as exc:
            raise LocalRepoError(f"the package checker failed: {(done.stderr or done.stdout).strip()[:500]}") from exc
        return report

    return validate


def check_name(name: str) -> str:
    if not NAME_PATTERN.match(name):
        raise LocalRepoError(f"'{name}' is not a local package name: use Guilda.Local.<Name>,"
                             " e.g. Guilda.Local.MyTools")
    return name


def file_kind(name: str, rel: str) -> str:
    """'module' for the package's module files, 'data' for anything else it may hold; refuses the rest."""
    if rel in (f"{name}.psm1", f"{name}.psd1"):
        return "module"
    if rel in ("package.psd1", "README.md"):
        return "data"
    if DATA_PATH.match(rel) and ".." not in rel.split("/") and Path(rel).suffix.lower() in DATA_EXTENSIONS:
        return "data"
    raise LocalRepoError(
        f"'{rel}' is not allowed in a local package: package.psd1, {name}.psm1, {name}.psd1, README.md,"
        f" or data under files/ ({', '.join(sorted(DATA_EXTENSIONS))})")


@dataclass
class LocalRepo:
    root: Path
    git: GitRunner = run_git
    validator: Validator | None = None

    @property
    def packages(self) -> Path:
        return self.root / "packages"

    def exists(self) -> bool:
        return (self.root / ".git").is_dir()

    def init(self) -> bool:
        """Create the repository if needed; True when it was created now."""
        if self.exists():
            return False
        self.packages.mkdir(parents=True, exist_ok=True)
        (self.root / "README.md").write_text(
            "# GuildaOS local packages\n\nYour own changes to GuildaOS, one folder per package under packages/."
            " Every change is a git commit; undo with 'guilda local undo'.\n", encoding="utf-8")
        # Files are kept byte for byte: the hashes GuildaPrivSvc checks are of exactly what was written.
        (self.root / ".gitattributes").write_text("* -text\n", encoding="utf-8")
        self.git(self.root, ["init", "-q", "-b", "main"])
        self.git(self.root, ["add", "-A"])
        self.git(self.root, ["commit", "-q", "--no-verify", "-m", "Create the local package repository"])
        return True

    def _require(self) -> None:
        if not self.exists():
            raise LocalRepoError(f"there is no local package repository at {self.root}: run 'guilda local init'")

    def path_of(self, name: str, rel: str = "") -> Path:
        """The real path of a package file; refuses anything that leaves the package or goes through a link."""
        check_name(name)
        folder = self.packages / name
        if not rel:
            return folder
        file_kind(name, rel)
        target = folder.joinpath(*rel.split("/"))
        current = self.root
        for part in target.relative_to(self.root).parts:
            current = current / part
            if current.is_symlink() or (current.exists() and _is_reparse_point(current)):
                raise LocalRepoError(f"{current} is a link or junction; local packages may not contain links")
        if not target.resolve(strict=False).is_relative_to(self.packages.resolve()):
            raise LocalRepoError(f"'{rel}' leaves the package")
        return target

    # ------------------------------------------------------------------ reads
    def list_packages(self) -> list[dict[str, Any]]:
        self._require()
        found = []
        for folder in sorted(p for p in self.packages.iterdir() if p.is_dir() and NAME_PATTERN.match(p.name)):
            files = sorted(str(f.relative_to(folder)).replace("\\", "/") for f in folder.rglob("*") if f.is_file())
            found.append({"name": folder.name, "files": files})
        return found

    def read(self, name: str, rel: str, limit: int = 200_000) -> str:
        self._require()
        target = self.path_of(name, rel)
        if not target.is_file():
            raise LocalRepoError(f"{name}/{rel} does not exist")
        data = target.read_bytes()
        if b"\x00" in data[:8192]:
            return f"{name}/{rel} is a binary file of {len(data)} bytes"
        text = data[:limit].decode("utf-8", errors="replace")
        return text + (f"\n[truncated at {limit} bytes]" if len(data) > limit else "")

    def history(self, limit: int = 20) -> list[dict[str, str]]:
        self._require()
        out = self.git(self.root, ["log", f"-n{limit}", "--format=%H%x09%aI%x09%an%x09%s"])
        rows = []
        for line in out.splitlines():
            commit, when, author, subject = [*line.split("\t", 3), "", "", ""][:4]
            rows.append({"commit": commit, "at": when, "author": author, "subject": subject})
        return rows

    def diff(self, name: str, rel: str, content: str) -> str:
        """A short before/after description of a write, for approval prompts."""
        target = self.path_of(name, rel)
        if not target.is_file():
            return f"new file {name}/{rel} ({len(content.encode('utf-8'))} bytes)"
        before = target.read_text(encoding="utf-8", errors="replace").splitlines()
        lines = list(difflib.unified_diff(before, content.splitlines(), f"a/{rel}", f"b/{rel}", lineterm="", n=2))
        shown = "\n".join(lines[:200])
        return shown + ("\n[diff truncated]" if len(lines) > 200 else "") if lines else "no change"

    # ------------------------------------------------------------------ changes (one commit each)
    def _commit(self, paths: list[Path], message: str) -> str:
        rels = [str(p.relative_to(self.root)).replace("\\", "/") for p in paths]
        self.git(self.root, ["add", "-A", "--", *rels])
        status = self.git(self.root, ["status", "--porcelain", "--", *rels])
        if not status.strip():
            return ""
        self.git(self.root, ["commit", "-q", "--no-verify", "-m", message, "--", *rels])
        return self.git(self.root, ["rev-parse", "HEAD"]).strip()

    def write(self, name: str, rel: str, content: str, reason: str = "") -> str:
        """Create or replace one text file and commit it. Returns the commit (empty: nothing changed)."""
        self._require()
        data = content.encode("utf-8")
        if len(data) > MAX_FILE_BYTES:
            raise LocalRepoError(f"{rel} would be larger than {MAX_FILE_BYTES // 1024} KiB")
        target = self.path_of(name, rel)
        target.parent.mkdir(parents=True, exist_ok=True)
        if target.is_dir():
            raise LocalRepoError(f"{name}/{rel} is a folder")
        verb = "update" if target.exists() else "add"
        target.write_bytes(data)
        subject = f"{name}: {verb} {rel}"
        return self._commit([target], subject + (f"\n\n{reason[:500]}" if reason else ""))

    def delete(self, name: str, rel: str = "", reason: str = "") -> str:
        """Delete one file, or the whole package when ``rel`` is empty, and commit."""
        self._require()
        target = self.path_of(name, rel)
        if rel:
            if not target.is_file():
                raise LocalRepoError(f"{name}/{rel} does not exist")
            target.unlink()
        else:
            if not target.is_dir():
                raise LocalRepoError(f"package {name} does not exist")
            for f in sorted(target.rglob("*"), reverse=True):
                f.unlink() if f.is_file() else f.rmdir()
            target.rmdir()
        what = f"delete {rel}" if rel else "delete the package"
        return self._commit([target], f"{name}: {what}" + (f"\n\n{reason[:500]}" if reason else ""))

    def touched(self, commit: str) -> list[str]:
        """Files a commit changed (repository paths)."""
        self._require()
        if not COMMIT_PATTERN.match(commit):
            raise LocalRepoError("a commit is 7 to 40 lowercase hex characters")
        out = self.git(self.root, ["show", "--name-only", "--format=", commit])
        return [line for line in out.splitlines() if line]

    def undo(self, commit: str) -> str:
        """Revert one commit (a new commit that reverses it). Returns the new commit."""
        self._require()
        files = self.touched(commit)
        parents = self.git(self.root, ["rev-list", "--parents", "-n1", commit]).split()
        if len(parents) != 2:
            raise LocalRepoError("only ordinary commits can be undone (not the first commit or a merge)")
        if any(not f.startswith("packages/") for f in files):
            raise LocalRepoError("that commit changes files outside packages/; revert it by hand")
        try:
            self.git(self.root, ["revert", "--no-edit", commit])
        except LocalRepoError as exc:
            with contextlib.suppress(LocalRepoError):
                self.git(self.root, ["revert", "--abort"])
            raise LocalRepoError(f"could not undo {commit[:12]}: a later change touches the same lines"
                                 f" ({exc})") from exc
        return self.git(self.root, ["rev-parse", "HEAD"]).strip()

    # ------------------------------------------------------------------ checks and packaging
    def validate(self, name: str) -> dict[str, Any]:
        self._require()
        folder = self.path_of(name)
        if not folder.is_dir():
            raise LocalRepoError(f"package {name} does not exist")
        if self.validator is None:
            raise LocalRepoError("no package checker is configured")
        return self.validator(folder)

    def package(self, name: str) -> dict[str, Any]:
        """The package as GuildaPrivSvc's overlay.apply takes it: checked, committed, files inline."""
        report = self.validate(name)
        if not report.get("Ok"):
            problems = "\n - ".join(str(p) for p in report.get("Problems") or [])
            raise LocalRepoError(f"{name} is not valid, fix it first:\n - {problems}")
        folder = self.path_of(name)
        dirty = self.git(self.root, ["status", "--porcelain", "--", str(folder.relative_to(self.root))])
        if dirty.strip():
            raise LocalRepoError(f"{name} has changes that are not committed; commit or undo them first")
        files: list[dict[str, str]] = []
        total = 0
        for f in sorted(folder.rglob("*")):
            if not f.is_file():
                continue
            rel = str(f.relative_to(folder)).replace("\\", "/")
            file_kind(name, rel)
            data = f.read_bytes()
            total += len(data)
            files.append({"path": rel, "sha256": hashlib.sha256(data).hexdigest(),
                          "data": base64.b64encode(data).decode("ascii")})
        if len(files) > MAX_FILES or total > MAX_TOTAL_BYTES:
            raise LocalRepoError(f"{name} is too large to apply ({len(files)} files, {total} bytes)")
        commit = self.git(self.root, ["log", "-n1", "--format=%H", "--", str(folder.relative_to(self.root))]).strip()
        return {"package": name, "version": str(report.get("Version") or ""), "commit": commit, "files": files}


def _is_reparse_point(path: Path) -> bool:
    attrs = getattr(path.lstat(), "st_file_attributes", 0)
    return bool(attrs & 0x400)  # FILE_ATTRIBUTE_REPARSE_POINT


def ensure_module_path(packages: Path) -> bool:
    """Put the packages folder on the user's PSModulePath (HKCU\\Environment); True when it was added.

    Modules then load straight from the repository (owner's choice, ADR-0018). New terminals see it.
    """
    if sys.platform != "win32":
        return False
    import ctypes
    import winreg

    wanted = str(packages)
    with winreg.OpenKey(winreg.HKEY_CURRENT_USER, "Environment", 0, winreg.KEY_READ | winreg.KEY_WRITE) as key:
        try:
            current, kind = winreg.QueryValueEx(key, "PSModulePath")
        except FileNotFoundError:
            current, kind = "", winreg.REG_EXPAND_SZ
        parts = [p for p in str(current).split(";") if p]
        if any(os.path.normcase(p.rstrip("\\")) == os.path.normcase(wanted) for p in parts):
            return False
        winreg.SetValueEx(key, "PSModulePath", 0, kind if kind in (winreg.REG_SZ, winreg.REG_EXPAND_SZ)
                          else winreg.REG_EXPAND_SZ, ";".join([*parts, wanted]))
    # Tell Explorer (and so new terminals) that the environment changed.
    hwnd_broadcast, wm_settingchange, smto_abortifhung = 0xFFFF, 0x001A, 0x0002
    ctypes.windll.user32.SendMessageTimeoutW(hwnd_broadcast, wm_settingchange, 0, "Environment",
                                             smto_abortifhung, 2000, None)
    return True
