# SPDX-License-Identifier: Apache-2.0
"""Self-modification tools (W9, ADR-0018): the assistant edits local packages in the user's git repository.

Reads are T0. Writing package data (package.psd1, README.md, files/...) is T1: committed, undone with
``git revert``. Writing or deleting the package's PowerShell module is T1 too but always asked, whatever
the autonomy profile, because the module loads from the repository at the next Import-Module. Applying a
package to the machine is GuildaPrivSvc's ``overlay.apply`` (T2), never these tools.
"""

from __future__ import annotations

import json
from typing import Any

from guilda_core.localrepo import LocalRepo, LocalRepoError, check_name, file_kind
from guilda_core.tools.base import RiskTier, Tool, ToolError

NAME_PROP = {"type": "string", "description": "Package name, Guilda.Local.<Name> (e.g. Guilda.Local.MyTools)"}
PATH_PROP = {"type": "string", "description": "File inside the package: package.psd1, README.md, files/<name>,"
                                              " or Guilda.Local.<Name>.psm1/.psd1 for the module"}
REASON_PROP = {"type": "string", "description": "Why: becomes the commit message body"}


def _guard(fn: Any) -> Any:
    def run(args: dict[str, Any]) -> str:
        try:
            return str(fn(args))
        except LocalRepoError as exc:
            raise ToolError(str(exc)) from exc
    return run


class LocalTools:
    def __init__(self, repo: LocalRepo) -> None:
        self.repo = repo

    def _list(self, _: dict[str, Any]) -> str:
        packages = self.repo.list_packages()
        if not packages:
            return f"no local packages yet in {self.repo.packages}"
        return "\n".join(f"{p['name']}: {', '.join(p['files']) or '(empty)'}" for p in packages)

    def _read(self, args: dict[str, Any]) -> str:
        return self.repo.read(args["package"], args["path"])

    def _history(self, args: dict[str, Any]) -> str:
        rows = self.repo.history(int(args.get("limit", 20)))
        return "\n".join(f"{r['commit'][:12]}  {r['at']}  {r['author']}: {r['subject']}" for r in rows) or "no commits"

    def _validate(self, args: dict[str, Any]) -> str:
        report = self.repo.validate(args["package"])
        state = "valid" if report.get("Ok") else "NOT valid"
        lines = [f"{report.get('Name')} {report.get('Version') or '?'}: {state}"]
        lines += [f" - {p}" for p in report.get("Problems") or []]
        return "\n".join(lines)

    def _check_kind(self, args: dict[str, Any], kind: str) -> None:
        name = check_name(args["package"])
        actual = file_kind(name, args["path"])
        if actual != kind:
            other = "local_module_write" if actual == "module" else "local_write"
            what = "module code" if actual == "module" else "package data"
            raise LocalRepoError(f"{args['path']} is {what}: use {other}")

    def _write(self, args: dict[str, Any], kind: str) -> str:
        self._check_kind(args, kind)
        commit = self.repo.write(args["package"], args["path"], str(args["content"]), str(args.get("reason", "")))
        if not commit:
            return "nothing changed: the file already had that content"
        report = ""
        if self.repo.validator is not None:
            try:
                report = "\n" + self._validate(args)
            except LocalRepoError as exc:
                report = f"\n(not checked: {exc})"
        return f"committed {commit[:12]}; undo with local_undo or 'guilda local undo {commit[:12]}'{report}"

    def _preview_write(self, args: dict[str, Any]) -> str:
        try:
            self._check_kind(args, "module")
            return f"Module code change in {args['package']} (loads at the next Import-Module):\n" + \
                self.repo.diff(args["package"], args["path"], str(args["content"]))
        except LocalRepoError as exc:
            raise ToolError(str(exc)) from exc

    def _delete(self, args: dict[str, Any]) -> str:
        name = check_name(args["package"])
        rel = str(args.get("path", ""))
        has_module = any(self.repo.path_of(name, f"{name}.{ext}").exists() for ext in ("psm1", "psd1"))
        if (rel and file_kind(name, rel) == "module") or (not rel and has_module):
            raise LocalRepoError("module code is only changed with approval: use local_undo on the commit that"
                                 " added it, or ask the user to run 'guilda local delete'")
        commit = self.repo.delete(args["package"], rel, str(args.get("reason", "")))
        return f"committed {commit[:12]}; undo with local_undo"

    def _undo(self, args: dict[str, Any]) -> str:
        commit = self.repo.undo(str(args["commit"]))
        return f"reverted {args['commit']} as {commit[:12]} (undo that too to bring the change back)"

    def _preview_undo(self, args: dict[str, Any]) -> str:
        try:
            files = self.repo.touched(str(args["commit"]))
        except LocalRepoError as exc:
            raise ToolError(str(exc)) from exc
        return f"Revert commit {args['commit']}, which changed:\n" + "\n".join(f"  {f}" for f in files)

    def _package(self, args: dict[str, Any]) -> str:
        wire = self.repo.package(args["package"])
        return json.dumps({k: wire[k] for k in ("package", "version", "commit")} |
                          {"files": [{"path": f["path"], "sha256": f["sha256"]} for f in wire["files"]]}, indent=2)

    def tools(self) -> list[Tool]:
        obj = {"type": "object", "additionalProperties": False}
        return [
            Tool("local_list", "List the user's local GuildaOS packages and their files.",
                 {**obj, "properties": {}}, RiskTier.T0, True, _guard(self._list)),
            Tool("local_read", "Read a file of a local package.",
                 {**obj, "properties": {"package": NAME_PROP, "path": PATH_PROP}, "required": ["package", "path"]},
                 RiskTier.T0, True, _guard(self._read), untrusted_output=True),
            Tool("local_history", "Recent commits in the local package repository (every change is one commit).",
                 {**obj, "properties": {"limit": {"type": "integer", "minimum": 1, "maximum": 200}}},
                 RiskTier.T0, True, _guard(self._history), untrusted_output=True),
            Tool("local_validate", "Check a local package (format, settings, forbidden code); nothing is run.",
                 {**obj, "properties": {"package": NAME_PROP}, "required": ["package"]},
                 RiskTier.T0, True, _guard(self._validate)),
            Tool("local_package_summary", "What applying a package would send to the system: version, commit and"
                 " file hashes. Fails if the package is not valid or has uncommitted changes.",
                 {**obj, "properties": {"package": NAME_PROP}, "required": ["package"]},
                 RiskTier.T0, True, _guard(self._package)),
            Tool("local_write", "Create or replace a data file of a local package (package.psd1 settings profile,"
                 " README.md, files/...). Each write is a git commit and is checked; undo with local_undo."
                 " Nothing changes on the system until the user applies the package.",
                 {**obj, "properties": {"package": NAME_PROP, "path": PATH_PROP, "content": {"type": "string"},
                                        "reason": REASON_PROP}, "required": ["package", "path", "content"]},
                 RiskTier.T1, True, _guard(lambda a: self._write(a, "data"))),
            Tool("local_module_write", "Create or replace the PowerShell module of a local package"
                 " (Guilda.Local.<Name>.psm1/.psd1). It loads from the repository at the next Import-Module, so"
                 " the user approves every change. Forbidden: security settings, downloads, Invoke-Expression,"
                 " Add-Type, other interpreters, elevation.",
                 {**obj, "properties": {"package": NAME_PROP, "path": PATH_PROP, "content": {"type": "string"},
                                        "reason": REASON_PROP}, "required": ["package", "path", "content"]},
                 RiskTier.T1, True, _guard(lambda a: self._write(a, "module")), always_ask=True,
                 preview=self._preview_write),
            Tool("local_delete", "Delete a data file of a local package, or (without path) the whole package."
                 " A git commit; undo with local_undo.",
                 {**obj, "properties": {"package": NAME_PROP, "path": PATH_PROP, "reason": REASON_PROP},
                  "required": ["package"]},
                 RiskTier.T1, True, _guard(self._delete)),
            Tool("local_undo", "Undo one commit of the local package repository with git revert (asked: it can"
                 " change module code).",
                 {**obj, "properties": {"commit": {"type": "string", "description": "Commit id from local_history"}},
                  "required": ["commit"]},
                 RiskTier.T1, True, _guard(self._undo), always_ask=True, preview=self._preview_undo),
        ]
