# SPDX-License-Identifier: Apache-2.0
"""'guilda update' (W10): picking a release, checking the download and building the elevated command."""

from __future__ import annotations

import hashlib
import io
import json
import urllib.request
import zipfile
from pathlib import Path
from typing import Any

import pytest

from guilda_core import __version__, update
from guilda_core.update import Downloaded, Http, Release, UpdateError


def test_versions_sort_with_prereleases_before_the_release() -> None:
    order = ["0.9.9", "1.0.0-alpha.1", "1.0.0-alpha.2", "1.0.0-beta.1", "1.0.0-rc.1", "1.0.0-rc.2", "1.0.0", "1.0.1",
             "1.10.0"]
    assert sorted(reversed(order), key=update.version_key) == order
    assert update.is_prerelease("1.0.0-rc.1")
    assert not update.is_prerelease("1.0.0")
    for bad in ("1.0", "v1.0.0", "1.0.0-rc1", "1.0.0-rc.0", "1.0.0+x", ""):
        with pytest.raises(UpdateError):
            update.version_key(bad)


@pytest.mark.parametrize(("pep", "semver"), [("1.0.0rc1", "1.0.0-rc.1"), ("1.2.3a4", "1.2.3-alpha.4"),
                                             ("1.2.3b5", "1.2.3-beta.5"), ("2.0.0", "2.0.0")])
def test_pep440_versions_map_back(pep: str, semver: str) -> None:
    assert update.from_pep440(pep) == semver


def test_installed_reads_the_installer_record_or_falls_back(tmp_path: Path) -> None:
    fallback = update.installed(tmp_path)
    assert not fallback.by_installer
    assert fallback.version == update.from_pep440(__version__)
    (tmp_path / "GuildaOS").mkdir()
    record = {"version": "1.0.0-rc.1", "components": ["Layer", "Runtime", "Shell"]}
    (tmp_path / "GuildaOS" / "install.json").write_text(json.dumps(record), encoding="utf-8-sig")
    got = update.installed(tmp_path)
    assert got.by_installer
    assert (got.version, got.components) == ("1.0.0-rc.1", ["Layer", "Runtime", "Shell"])
    (tmp_path / "GuildaOS" / "install.json").write_text('{"version": "latest"}', encoding="utf-8")
    assert not update.installed(tmp_path).by_installer


def _release(version: str, *, draft: bool = False, assets: bool = True) -> dict[str, Any]:
    names = [f"GuildaOS-{version}-win-x64.zip", "SHA256SUMS"] if assets else ["notes.txt"]
    return {"tag_name": f"v{version}", "draft": draft, "prerelease": update.is_prerelease(version),
            "body": f"notes {version}", "html_url": f"https://github.com/o/r/releases/tag/v{version}",
            "assets": [{"name": n, "browser_download_url": f"https://github.com/o/r/releases/download/v{version}/{n}"}
                       for n in names]}


def test_the_newest_newer_release_is_picked() -> None:
    releases = [_release("1.0.0"), _release("1.1.0-rc.1"), _release("1.0.1"), _release("0.9.0"),
                _release("1.2.0", draft=True), _release("1.3.0", assets=False),
                {"tag_name": "nightly", "assets": []}]
    best = update.pick_release(releases, "1.0.0", include_prereleases=False)
    assert best is not None and best.version == "1.0.1"
    assert best.zip_name == "GuildaOS-1.0.1-win-x64.zip"
    assert best.sums_url.endswith("/SHA256SUMS")
    # Pre-releases when asked, or when one is installed.
    assert getattr(update.pick_release(releases, "1.0.0", include_prereleases=True), "version", None) == "1.1.0-rc.1"
    installed_rc = update.pick_release(releases, "1.0.0-rc.1", include_prereleases=False)
    assert getattr(installed_rc, "version", None) == "1.1.0-rc.1"
    assert update.pick_release(releases, "1.1.0-rc.1", include_prereleases=False) is None
    assert update.pick_release([], "1.0.0", include_prereleases=True) is None


def test_sha256sums_are_parsed_strictly() -> None:
    sha = "a" * 64
    assert update.parse_sha256sums(f"{sha}  GuildaOS-1.0.0-win-x64.zip\n\n{'B' * 64} *other.zip\n") == {
        "GuildaOS-1.0.0-win-x64.zip": sha, "other.zip": "b" * 64}
    with pytest.raises(UpdateError):
        update.parse_sha256sums("not-a-hash  file.zip")


@pytest.mark.parametrize("url", ["http://github.com/x", "https://evil.example.com/x", "file:///c:/x",
                                 "https://github.com.evil.example/x", "ftp://github.com/x"])
def test_only_https_github_urls_are_used(url: str) -> None:
    with pytest.raises(UpdateError):
        update.check_url(url)
    update.check_url("https://github.com/o/r/releases/download/v1.0.0/SHA256SUMS")
    update.check_url("https://release-assets.githubusercontent.com/x")


def test_redirects_are_checked_before_they_are_followed() -> None:
    handler = update._CheckedRedirect()
    req = urllib.request.Request("https://github.com/x")
    with pytest.raises(UpdateError):
        handler.redirect_request(req, None, 302, "Found", {}, "https://evil.example.com/payload")
    assert handler.redirect_request(req, None, 302, "Found", {}, "https://objects.githubusercontent.com/y") is not None


def _bundle_zip(version: str, top: str | None = None) -> bytes:
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w") as z:
        z.writestr(f"{top or f'GuildaOS-{version}-win-x64'}/manifest.json", "{}")
    return buf.getvalue()


class FakeHttp(Http):
    def __init__(self, files: dict[str, bytes], releases: Any = None) -> None:
        super().__init__()
        self.files = files
        self.releases = releases
        self.urls: list[str] = []

    def get_json(self, url: str) -> Any:
        self.urls.append(url)
        return self.releases

    def download(self, url: str, dest: Path) -> None:
        self.urls.append(url)
        dest.write_bytes(self.files[url.rsplit("/", 1)[1]])


def _rel(version: str = "1.0.1") -> Release:
    picked = update.pick_release([_release(version)], "1.0.0", include_prereleases=True)
    assert picked is not None
    return picked


def test_a_good_download_is_kept(tmp_path: Path) -> None:
    data = _bundle_zip("1.0.1")
    sha = hashlib.sha256(data).hexdigest()
    http = FakeHttp({"GuildaOS-1.0.1-win-x64.zip": data, "SHA256SUMS": f"{sha}  GuildaOS-1.0.1-win-x64.zip\n".encode()})
    got = update.download(_rel(), tmp_path, http, "o/r", require_attestation=False, gh="")
    assert got.sha256 == sha
    assert got.attested is None
    assert got.zip_path.read_bytes() == data


def test_a_download_that_does_not_match_is_deleted(tmp_path: Path) -> None:
    http = FakeHttp({"GuildaOS-1.0.1-win-x64.zip": _bundle_zip("1.0.1"),
                     "SHA256SUMS": f"{'0' * 64}  GuildaOS-1.0.1-win-x64.zip\n".encode()})
    with pytest.raises(UpdateError, match="does not match SHA256SUMS"):
        update.download(_rel(), tmp_path, http, "o/r", require_attestation=False, gh="")
    assert not (tmp_path / "GuildaOS-1.0.1-win-x64.zip").exists()


def test_sums_without_the_bundle_and_odd_zips_are_refused(tmp_path: Path) -> None:
    http = FakeHttp({"SHA256SUMS": f"{'0' * 64}  other.zip\n".encode()})
    with pytest.raises(UpdateError, match="does not list"):
        update.download(_rel(), tmp_path / "a", http, "o/r", require_attestation=False, gh="")
    data = _bundle_zip("1.0.1", top="evil")
    sha = hashlib.sha256(data).hexdigest()
    http = FakeHttp({"GuildaOS-1.0.1-win-x64.zip": data, "SHA256SUMS": f"{sha}  GuildaOS-1.0.1-win-x64.zip\n".encode()})
    with pytest.raises(UpdateError, match="single GuildaOS"):
        update.download(_rel(), tmp_path / "b", http, "o/r", require_attestation=False, gh="")


def test_attestation_is_used_when_gh_exists_and_can_be_required(tmp_path: Path,
                                                                monkeypatch: pytest.MonkeyPatch) -> None:
    data = _bundle_zip("1.0.1")
    sha = hashlib.sha256(data).hexdigest()
    files = {"GuildaOS-1.0.1-win-x64.zip": data, "SHA256SUMS": f"{sha}  GuildaOS-1.0.1-win-x64.zip\n".encode()}
    with pytest.raises(UpdateError, match="require_attestation"):
        update.download(_rel(), tmp_path / "a", FakeHttp(files), "o/r", require_attestation=True, gh="")
    monkeypatch.setattr(update, "verify_attestation", lambda zip_path, repo, gh: False)
    with pytest.raises(UpdateError, match="did not verify"):
        update.download(_rel(), tmp_path / "b", FakeHttp(files), "o/r", require_attestation=False, gh="gh")
    assert not (tmp_path / "b" / "GuildaOS-1.0.1-win-x64.zip").exists()
    monkeypatch.setattr(update, "verify_attestation", lambda zip_path, repo, gh: True)
    assert update.download(_rel(), tmp_path / "c", FakeHttp(files), "o/r", require_attestation=True, gh="gh").attested


def test_latest_asks_the_configured_repository() -> None:
    http = FakeHttp({}, releases=[_release("1.0.1")])
    current = update.Installed("1.0.0")
    got = update.latest({"repo": "o/r", "prerelease": False}, current, http)
    assert got is not None and got.version == "1.0.1"
    assert http.urls == ["https://api.github.com/repos/o/r/releases?per_page=30"]
    with pytest.raises(UpdateError):
        update.latest({"repo": "o/r", "prerelease": False}, current, FakeHttp({}, releases={"message": "Not Found"}))


def test_the_elevated_command_passes_the_hash_and_components() -> None:
    got = Downloaded(Path("C:/Users/a/AppData/Local/GuildaOS/updates/1.0.1/GuildaOS-1.0.1-win-x64.zip"), "f" * 64, None)
    cmd = update.updater_command(Path("C:/Program Files"), got, "1.0.1", ["Layer", "Runtime", "Shell"])
    assert cmd[0].endswith("pwsh.exe")
    assert cmd[cmd.index("-File") + 1].endswith("Update-GuildaOS.ps1")
    assert cmd[cmd.index("-Sha256") + 1] == "f" * 64
    assert cmd[cmd.index("-Version") + 1] == "1.0.1"
    assert cmd[cmd.index("-Components") + 1] == "Layer,Runtime,Shell"
    assert "-Components" not in update.updater_command(Path("C:/P"), got, "1.0.1", [])


def test_run_elevated_reports_a_cancelled_prompt() -> None:
    calls: list[tuple[str, str]] = []

    def ok(file: str, params: str) -> int:
        calls.append((file, params))
        return 42

    update.run_elevated(["C:/pwsh.exe", "-File", "C:/Program Files/GuildaOS/Update-GuildaOS.ps1"], ok)
    assert calls == [("C:/pwsh.exe", '-File "C:/Program Files/GuildaOS/Update-GuildaOS.ps1"')]
    with pytest.raises(UpdateError, match="not started"):
        update.run_elevated(["C:/pwsh.exe"], lambda file, params: 5)
