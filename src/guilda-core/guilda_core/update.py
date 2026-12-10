# SPDX-License-Identifier: Apache-2.0
"""'guilda update' (W10, ADR-0019): GitHub Releases as the package feed.

The flow:

1. read what is installed (%ProgramFiles%\\GuildaOS\\install.json);
2. ask GitHub for the releases and pick the newest one that is newer, skipping pre-releases unless
   asked for or one is installed;
3. download the bundle and SHA256SUMS and check the hash; when the GitHub CLI is there, also verify
   the build attestation (required if update.require_attestation is set);
4. hand the zip and its hash to Update-GuildaOS.ps1 in Program Files, elevated.

Step 4 is the user's UAC prompt. The elevated script copies the zip into an admin-only folder and
checks the hash again before anything runs, so a file swapped in the user's download folder is
never installed.
"""

from __future__ import annotations

import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import urllib.parse
import urllib.request
import zipfile
from collections.abc import Callable
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

from guilda_core import __version__

_SEMVER = re.compile(r"^(\d{1,4})\.(\d{1,4})\.(\d{1,5})(?:-(alpha|beta|rc)\.([1-9]\d{0,2}))?$")
_PEP440 = re.compile(r"^(\d{1,4})\.(\d{1,4})\.(\d{1,5})(?:(a|b|rc)([1-9]\d{0,2}))?$")
_STAGES = {"alpha": 0, "beta": 1, "rc": 2}
_SHA256 = re.compile(r"^[0-9a-f]{64}$")
# Hosts a release download may come from or be redirected to (GitHub's API and its release storage).
ALLOWED_HOSTS = frozenset({"api.github.com", "github.com", "objects.githubusercontent.com",
                           "release-assets.githubusercontent.com"})
MAX_BUNDLE_BYTES = 1024 * 1024 * 1024


class UpdateError(RuntimeError):
    """An update that cannot go on; the message says why and what to do."""


def version_key(version: str) -> tuple[int, int, int, int, int]:
    """Sort key: 1.0.0-alpha.1 < 1.0.0-beta.1 < 1.0.0-rc.1 < 1.0.0."""
    m = _SEMVER.match(version)
    if not m:
        raise UpdateError(f"not a GuildaOS version: {version!r}")
    major, minor, patch, stage, n = m.groups()
    return int(major), int(minor), int(patch), _STAGES[stage] if stage else 3, int(n) if n else 0


def is_prerelease(version: str) -> bool:
    return version_key(version)[3] < 3


def from_pep440(version: str) -> str:
    """1.0.0rc1 -> 1.0.0-rc.1 (the Python packages carry the PEP 440 form)."""
    m = _PEP440.match(version)
    if not m:
        raise UpdateError(f"not a GuildaOS package version: {version!r}")
    major, minor, patch, stage, n = m.groups()
    core = f"{major}.{minor}.{patch}"
    if not stage:
        return core
    label = {"a": "alpha", "b": "beta", "rc": "rc"}[stage]
    return f"{core}-{label}.{n}"


@dataclass(frozen=True)
class Installed:
    version: str
    components: list[str] = field(default_factory=list)
    by_installer: bool = False


@dataclass(frozen=True)
class Release:
    tag: str
    version: str
    prerelease: bool
    notes: str
    url: str
    zip_name: str
    zip_url: str
    sums_url: str


def program_files_dir() -> Path:
    return Path(os.environ.get("PROGRAMFILES") or r"C:\Program Files")


def installed(program_files: Path | None = None) -> Installed:
    """What Install-GuildaOS.ps1 recorded; else the running package's own version (a developer install)."""
    root = program_files if program_files is not None else program_files_dir()
    state = root / "GuildaOS" / "install.json"
    try:
        data = json.loads(state.read_text(encoding="utf-8-sig"))
        version = str(data["version"])
        version_key(version)
        components = [str(c) for c in data.get("components", [])]
        return Installed(version, components, by_installer=True)
    except (OSError, ValueError, KeyError, TypeError, UpdateError):
        return Installed(from_pep440(__version__))


def pick_release(releases: list[dict[str, Any]], current: str, include_prereleases: bool) -> Release | None:
    """The newest usable release newer than `current`, or None. Drafts and malformed releases are skipped."""
    best: Release | None = None
    allow_pre = include_prereleases or is_prerelease(current)
    for r in releases:
        if r.get("draft"):
            continue
        tag = str(r.get("tag_name", ""))
        version = tag[1:] if tag.startswith("v") else ""
        try:
            key = version_key(version)
        except UpdateError:
            continue
        if is_prerelease(version) and not allow_pre:
            continue
        if key <= version_key(current):
            continue
        assets = {str(a.get("name")): str(a.get("browser_download_url")) for a in r.get("assets", []) or []}
        zip_name = f"GuildaOS-{version}-win-x64.zip"
        if zip_name not in assets or "SHA256SUMS" not in assets:
            continue
        candidate = Release(tag, version, bool(r.get("prerelease")), str(r.get("body") or ""),
                            str(r.get("html_url", "")), zip_name, assets[zip_name], assets["SHA256SUMS"])
        if best is None or key > version_key(best.version):
            best = candidate
    return best


def parse_sha256sums(text: str) -> dict[str, str]:
    """'<sha256>  <name>' lines (sha256sum format) as {name: sha256}."""
    sums: dict[str, str] = {}
    for line in text.splitlines():
        line = line.strip()
        if not line:
            continue
        parts = line.split(maxsplit=1)
        if len(parts) != 2 or not _SHA256.match(parts[0].lower()):
            raise UpdateError(f"SHA256SUMS has a line that is not '<sha256>  <file>': {line!r}")
        sums[parts[1].lstrip("*").strip()] = parts[0].lower()
    return sums


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for block in iter(lambda: f.read(1024 * 1024), b""):
            h.update(block)
    return h.hexdigest()


def check_url(url: str) -> str:
    parts = urllib.parse.urlsplit(url)
    if parts.scheme != "https" or parts.hostname not in ALLOWED_HOSTS:
        raise UpdateError(f"refusing to download from {url!r}: only https from GitHub")
    return url


class _CheckedRedirect(urllib.request.HTTPRedirectHandler):
    """Every redirect is checked before it is followed: https, GitHub hosts only."""

    def redirect_request(self, req: urllib.request.Request, fp: Any, code: int, msg: str, headers: Any,
                         newurl: str) -> urllib.request.Request | None:
        check_url(newurl)
        return super().redirect_request(req, fp, code, msg, headers, newurl)


class Http:
    """The two calls the updater makes; tests replace it."""

    user_agent = "GuildaOS-updater"

    def __init__(self) -> None:
        # Only https, and no file:, ftp: or data: handlers to fall back on.
        self._opener = urllib.request.build_opener(_CheckedRedirect())

    def _open(self, url: str, accept: str, timeout: int) -> Any:
        request = urllib.request.Request(check_url(url), headers={  # noqa: S310 (https and host checked)
            "Accept": accept, "User-Agent": self.user_agent, "X-GitHub-Api-Version": "2022-11-28"})
        return self._opener.open(request, timeout=timeout)

    def get_json(self, url: str) -> Any:
        with self._open(url, "application/vnd.github+json", 30) as response:
            return json.loads(response.read().decode("utf-8"))

    def download(self, url: str, dest: Path) -> None:
        with self._open(url, "application/octet-stream", 60) as response, dest.open("wb") as out:
            total = 0
            for block in iter(lambda: response.read(1024 * 1024), b""):
                total += len(block)
                if total > MAX_BUNDLE_BYTES:
                    raise UpdateError("the download is larger than any GuildaOS bundle can be")
                out.write(block)


def latest(config_update: dict[str, Any], current: Installed, http: Http) -> Release | None:
    repo = str(config_update["repo"])
    releases = http.get_json(f"https://api.github.com/repos/{repo}/releases?per_page=30")
    if not isinstance(releases, list):
        raise UpdateError("GitHub did not answer with a list of releases")
    return pick_release(releases, current.version, bool(config_update["prerelease"]))


def verify_attestation(zip_path: Path, repo: str, gh: str | None) -> bool | None:
    """True/False from 'gh attestation verify'; None when the GitHub CLI is not installed."""
    if not gh:
        return None
    done = subprocess.run([gh, "attestation", "verify", str(zip_path), "--repo", repo],  # noqa: S603 (no shell)
                          capture_output=True, text=True, timeout=120, check=False)
    return done.returncode == 0


@dataclass(frozen=True)
class Downloaded:
    zip_path: Path
    sha256: str
    attested: bool | None


def download(release: Release, workdir: Path, http: Http, repo: str, require_attestation: bool,
             gh: str | None = None) -> Downloaded:
    """Downloads the bundle and SHA256SUMS into workdir and checks them. Nothing is unpacked here."""
    workdir.mkdir(parents=True, exist_ok=True)
    sums_path = workdir / "SHA256SUMS"
    http.download(release.sums_url, sums_path)
    sums = parse_sha256sums(sums_path.read_text(encoding="utf-8"))
    expected = sums.get(release.zip_name)
    if not expected:
        raise UpdateError(f"SHA256SUMS of {release.tag} does not list {release.zip_name}")
    zip_path = workdir / release.zip_name
    http.download(release.zip_url, zip_path)
    actual = sha256_file(zip_path)
    if actual != expected:
        zip_path.unlink(missing_ok=True)
        raise UpdateError(f"{release.zip_name} does not match SHA256SUMS (got {actual}); it was deleted")
    attested = verify_attestation(zip_path, repo, gh if gh is not None else shutil.which("gh"))
    if attested is False:
        zip_path.unlink(missing_ok=True)
        raise UpdateError(f"the build attestation of {release.zip_name} did not verify; it was deleted")
    if attested is None and require_attestation:
        raise UpdateError("update.require_attestation is set, but the GitHub CLI (gh) is not installed to verify it")
    with zipfile.ZipFile(zip_path) as z:
        top = {n.split("/", 1)[0] for n in z.namelist()}
        if top != {release.zip_name.removesuffix(".zip")}:
            raise UpdateError(f"{release.zip_name} does not hold a single GuildaOS-{release.version}-win-x64 folder")
    return Downloaded(zip_path, actual, attested)


def updater_command(program_files: Path, downloaded: Downloaded, version: str, components: list[str]) -> list[str]:
    """The elevated command: pwsh running the installed Update-GuildaOS.ps1 with the zip and its hash."""
    pwsh = program_files / "PowerShell" / "7" / "pwsh.exe"
    script = program_files / "GuildaOS" / "Update-GuildaOS.ps1"
    command = [str(pwsh), "-NoProfile", "-File", str(script), "-Zip", str(downloaded.zip_path),
               "-Sha256", downloaded.sha256, "-Version", version]
    if components:
        command += ["-Components", ",".join(components)]
    return command


def run_elevated(command: list[str], runas: Callable[[str, str], int] | None = None) -> None:
    """Starts the command through UAC (ShellExecute 'runas'); the user confirms or cancels there."""
    if runas is None:
        if sys.platform != "win32":
            raise UpdateError("updates install on Windows")
        import ctypes

        def runas(file: str, params: str) -> int:
            return int(ctypes.windll.shell32.ShellExecuteW(None, "runas", file, params, None, 1))

    params = subprocess.list2cmdline(command[1:])
    if runas(command[0], params) <= 32:
        raise UpdateError("the update was not started (cancelled at the Windows prompt, or pwsh was not found)")


def default_workdir() -> Path:
    base = os.environ.get("LOCALAPPDATA") or str(Path.home() / ".cache")
    return Path(base) / "GuildaOS" / "updates"
