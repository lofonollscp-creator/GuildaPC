# SPDX-License-Identifier: Apache-2.0
"""Local package repository and self-modification tools (W9, ADR-0018), against a real git."""

from __future__ import annotations

import asyncio
import base64
import hashlib
import os
import shutil
import sys
from pathlib import Path
from typing import Any

import pytest

from guilda_core.localrepo import LocalRepo, LocalRepoError, file_kind, pwsh_validator, run_git
from guilda_core.policy import Decision, Policy
from guilda_core.runner import run_tool
from guilda_core.tools.base import Tool, ToolRegistry
from guilda_core.tools.local import LocalTools
from guilda_core.types import ToolUse

pytestmark = pytest.mark.skipif(shutil.which("git") is None, reason="git is not installed")

NAME = "Guilda.Local.MyTools"
PACKAGE = f"@{{ Name = '{NAME}'; Version = '1.0.0'; Description = 'test' }}\n"
REPO_ROOT = Path(__file__).resolve().parents[3]


def ok_validator(folder: Path) -> dict[str, Any]:
    return {"Name": folder.name, "Version": "1.0.0", "Ok": True, "Problems": [], "HasModule": False}


@pytest.fixture
def repo(tmp_path: Path) -> LocalRepo:
    r = LocalRepo(tmp_path / "guildaos-local", validator=ok_validator)
    assert r.init()
    return r


def commits(repo: LocalRepo) -> int:
    return len(repo.history(200))


def test_init_creates_a_repository_once(repo: LocalRepo) -> None:
    assert repo.exists()
    assert repo.packages.is_dir()
    assert not repo.init()
    assert commits(repo) == 1
    assert repo.history()[0]["author"] == "GuildaOS assistant"


@pytest.mark.parametrize(("rel", "kind"), [
    ("package.psd1", "data"), ("README.md", "data"), ("files/a.json", "data"), ("files/sub/b.png", "data"),
    (f"{NAME}.psm1", "module"), (f"{NAME}.psd1", "module"),
])
def test_file_kinds(rel: str, kind: str) -> None:
    assert file_kind(NAME, rel) == kind


@pytest.mark.parametrize("rel", [
    "run.ps1", "files/run.ps1", "files/tool.exe", "files/../package.psd1", "../x/package.psd1",
    "files/a b.txt", "Guilda.Local.Other.psm1", ".git/config", "files/", "/etc/passwd", "files\\a.txt",
])
def test_refused_paths(repo: LocalRepo, rel: str) -> None:
    with pytest.raises(LocalRepoError):
        repo.path_of(NAME, rel)


def test_refused_names(repo: LocalRepo) -> None:
    for name in ("..", "Guilda.Local.x", "Guilda.Provision", "Guilda.Local.My/Tools"):
        with pytest.raises(LocalRepoError):
            repo.path_of(name, "package.psd1")


def test_write_commits_each_change_and_undo_reverts_it(repo: LocalRepo) -> None:
    first = repo.write(NAME, "package.psd1", PACKAGE, "start a package")
    assert len(first) == 40
    second = repo.write(NAME, "package.psd1", PACKAGE.replace("1.0.0", "1.1.0"))
    assert repo.write(NAME, "package.psd1", PACKAGE.replace("1.0.0", "1.1.0")) == ""  # no change, no commit
    assert commits(repo) == 3
    assert repo.history()[0]["subject"] == f"{NAME}: update package.psd1"

    reverted = repo.undo(second[:12])
    assert reverted != second
    assert (repo.packages / NAME / "package.psd1").read_text(encoding="utf-8") == PACKAGE
    assert repo.history()[0]["subject"].startswith("Revert")
    repo.undo(reverted)  # undoing the undo brings the change back
    assert "1.1.0" in (repo.packages / NAME / "package.psd1").read_text(encoding="utf-8")


def test_undo_refuses_the_first_commit_bad_ids_and_conflicts(repo: LocalRepo) -> None:
    root = repo.history()[0]["commit"]
    with pytest.raises(LocalRepoError, match="ordinary commits"):
        repo.undo(root)
    for bad in ("HEAD", "--all", "zzzzzzz", "abc"):
        with pytest.raises(LocalRepoError):
            repo.undo(bad)
    first = repo.write(NAME, "package.psd1", PACKAGE)
    repo.write(NAME, "package.psd1", PACKAGE.replace("test", "changed later"))
    with pytest.raises(LocalRepoError, match="could not undo"):
        repo.undo(first)
    assert repo.git(repo.root, ["status", "--porcelain"]).strip() == ""  # the failed revert was aborted


def test_undo_refuses_commits_outside_packages(repo: LocalRepo) -> None:
    (repo.root / "notes.txt").write_text("x", encoding="utf-8")
    repo.git(repo.root, ["add", "notes.txt"])
    repo.git(repo.root, ["commit", "-q", "-m", "by hand"])
    with pytest.raises(LocalRepoError, match="outside packages"):
        repo.undo(repo.history()[0]["commit"])


def test_delete_file_and_package(repo: LocalRepo) -> None:
    repo.write(NAME, "package.psd1", PACKAGE)
    repo.write(NAME, "files/a.txt", "a")
    repo.delete(NAME, "files/a.txt")
    assert not (repo.packages / NAME / "files" / "a.txt").exists()
    gone = repo.delete(NAME)
    assert not (repo.packages / NAME).exists()
    repo.undo(gone)
    assert (repo.packages / NAME / "package.psd1").is_file()


def test_git_hooks_never_run(repo: LocalRepo) -> None:
    hook = repo.root / ".git" / "hooks" / "pre-commit"
    marker = repo.root.parent / "hook-ran"
    hook.write_text(f"#!/bin/sh\ntouch '{marker}'\n", encoding="utf-8")
    hook.chmod(0o755)
    repo.write(NAME, "package.psd1", PACKAGE)
    assert not marker.exists()


@pytest.mark.skipif(sys.platform == "win32", reason="symlinks need privileges on Windows")
def test_links_are_refused(repo: LocalRepo, tmp_path: Path) -> None:
    outside = tmp_path / "outside"
    outside.mkdir()
    (repo.packages / NAME).mkdir()
    os.symlink(outside, repo.packages / NAME / "files")
    with pytest.raises(LocalRepoError, match="link"):
        repo.write(NAME, "files/a.txt", "x")
    assert not (outside / "a.txt").exists()


def test_package_wire_form(repo: LocalRepo) -> None:
    repo.write(NAME, "package.psd1", PACKAGE)
    (repo.packages / NAME / "files").mkdir()
    png = repo.packages / NAME / "files" / "logo.png"
    png.write_bytes(b"\x89PNG\r\n\x00\x01")
    repo.git(repo.root, ["add", "-A"])
    repo.git(repo.root, ["commit", "-q", "-m", "logo"])
    wire = repo.package(NAME)
    assert wire["package"] == NAME and wire["version"] == "1.0.0" and len(wire["commit"]) == 40
    assert [f["path"] for f in wire["files"]] == ["files/logo.png", "package.psd1"]
    logo = wire["files"][0]
    assert base64.b64decode(logo["data"]) == png.read_bytes()
    assert logo["sha256"] == hashlib.sha256(png.read_bytes()).hexdigest()


def test_package_refuses_uncommitted_or_invalid(repo: LocalRepo) -> None:
    repo.write(NAME, "package.psd1", PACKAGE)
    (repo.packages / NAME / "package.psd1").write_text(PACKAGE + "# edited\n", encoding="utf-8")
    with pytest.raises(LocalRepoError, match="not committed"):
        repo.package(NAME)
    repo.validator = lambda folder: {"Name": folder.name, "Ok": False, "Problems": ["x.psm1 line 1: forbidden"]}
    with pytest.raises(LocalRepoError, match="not valid"):
        repo.package(NAME)


def test_write_size_limit(repo: LocalRepo) -> None:
    with pytest.raises(LocalRepoError, match="larger than"):
        repo.write(NAME, "files/big.txt", "x" * (256 * 1024 + 1))


def test_missing_repository_is_explained(tmp_path: Path) -> None:
    with pytest.raises(LocalRepoError, match="guilda local init"):
        LocalRepo(tmp_path / "none").list_packages()


def test_git_errors_are_reported(tmp_path: Path) -> None:
    with pytest.raises(LocalRepoError, match="git log failed"):
        run_git(tmp_path, ["log"])


# ---------------------------------------------------------------------- tools and policy
def registry(repo: LocalRepo) -> ToolRegistry:
    return ToolRegistry(LocalTools(repo).tools())


def call(tools: ToolRegistry, policy: Policy, approver: Any, name: str, **args: Any) -> tuple[str, str, bool]:
    started, result = asyncio.run(run_tool(tools, policy, approver, ToolUse("c1", name, args)))
    return started.decision, result.content, result.is_error


@pytest.mark.parametrize("autonomy", ["cautious", "balanced", "autonomous", "free-admin"])
def test_module_tools_are_always_asked(repo: LocalRepo, autonomy: str) -> None:
    policy = Policy(autonomy, privileged_service=True)
    tools = registry(repo)
    for name in ("local_module_write", "local_undo"):
        tool = tools.get(name)
        assert isinstance(tool, Tool)
        assert policy.evaluate(tool).decision == Decision.ASK
    for name in ("local_write", "local_delete"):
        tool = tools.get(name)
        assert isinstance(tool, Tool)
        assert policy.evaluate(tool).decision == Decision.ALLOW
    for name in ("local_list", "local_read", "local_history", "local_validate", "local_package_summary"):
        tool = tools.get(name)
        assert isinstance(tool, Tool)
        assert policy.evaluate(tool).decision == Decision.ALLOW


def test_write_tool_commits_and_reports_the_check(repo: LocalRepo) -> None:
    tools, policy = registry(repo), Policy()
    decision, out, error = call(tools, policy, None, "local_write", package=NAME, path="package.psd1",
                                content=PACKAGE, reason="the user asked for it")
    assert decision == "allowed" and not error
    assert "committed" in out and "valid" in out
    _, out, error = call(tools, policy, None, "local_write", package=NAME, path=f"{NAME}.psm1", content="x")
    assert error and "local_module_write" in out
    _, out, error = call(tools, policy, None, "local_read", package=NAME, path="package.psd1")
    assert not error and "<untrusted" in out and "1.0.0" in out


def test_module_write_shows_the_diff_and_needs_a_yes(repo: LocalRepo) -> None:
    tools, policy = registry(repo), Policy("free-admin")
    seen: list[str] = []

    def no(_: Tool, __: dict[str, object], reason: str) -> bool:
        seen.append(reason)
        return False

    args = {"package": NAME, "path": f"{NAME}.psm1", "content": "function Get-Hi { 'hi' }\n"}
    decision, _, error = call(tools, policy, no, "local_module_write", **args)
    assert decision == "denied" and error
    assert "new file" in seen[0] and "Import-Module" in seen[0]
    assert not (repo.packages / NAME / f"{NAME}.psm1").exists()
    decision, _, error = call(tools, policy, None, "local_module_write", **args)
    assert decision == "denied"  # no approver: ASK means no

    decision, out, error = call(tools, policy, lambda *_: True, "local_module_write", **args)
    assert decision == "allowed" and not error and "committed" in out
    args["content"] = "function Get-Hi { 'hello' }\n"
    call(tools, policy, no, "local_module_write", **args)
    assert "-function Get-Hi { 'hi' }" in seen[-1] and "+function Get-Hi { 'hello' }" in seen[-1]


def test_delete_tool_leaves_module_code_alone(repo: LocalRepo) -> None:
    repo.write(NAME, "package.psd1", PACKAGE)
    repo.write(NAME, f"{NAME}.psm1", "function f {}\n")
    tools, policy = registry(repo), Policy()
    for args in ({"package": NAME, "path": f"{NAME}.psm1"}, {"package": NAME}):
        _, out, error = call(tools, policy, None, "local_delete", **args)
        assert error and "module code" in out
    assert (repo.packages / NAME / f"{NAME}.psm1").exists()


def test_undo_tool_previews_the_files(repo: LocalRepo) -> None:
    commit = repo.write(NAME, "package.psd1", PACKAGE)
    tools, policy = registry(repo), Policy()
    seen: list[str] = []

    def yes(_: Tool, __: dict[str, object], reason: str) -> bool:
        seen.append(reason)
        return True

    decision, out, error = call(tools, policy, yes, "local_undo", commit=commit[:12])
    assert decision == "allowed" and not error and "reverted" in out
    assert f"packages/{NAME}/package.psd1" in seen[0]
    assert not (repo.packages / NAME / "package.psd1").exists()


def test_mcp_hides_tools_that_are_always_asked(repo: LocalRepo) -> None:
    mcp = pytest.importorskip("guilda_mcp.server")
    names = {t.name for t in mcp.visible(registry(repo), Policy())}
    assert "local_write" in names
    assert "local_module_write" not in names and "local_undo" not in names
    module_write = registry(repo).get("local_module_write")
    assert module_write is not None and not mcp.delegated_approver(module_write, {}, "")


@pytest.mark.skipif(shutil.which("pwsh") is None, reason="PowerShell 7 is not installed")
def test_the_real_checker_through_pwsh(repo: LocalRepo) -> None:
    repo.validator = pwsh_validator(REPO_ROOT / "provisioning" / "local" / "Test-GuildaLocalPackage.ps1", "Skip")
    repo.write(NAME, "package.psd1", PACKAGE)
    assert repo.validate(NAME)["Ok"] is True
    repo.write(NAME, f"{NAME}.psm1", "Invoke-Expression 'x'\n")
    report = repo.validate(NAME)
    assert report["Ok"] is False
    assert any("forbidden-command" in p for p in report["Problems"])
