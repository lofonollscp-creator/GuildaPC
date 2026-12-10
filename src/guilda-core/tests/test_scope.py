# SPDX-License-Identifier: Apache-2.0
"""Pentest scope store: targets, notes, expiry and the hash-chained log."""

from __future__ import annotations

import json
from datetime import UTC, datetime, timedelta
from pathlib import Path

import pytest

from guilda_core.scope import GENESIS, ScopeError, ScopeStore, normalise_target

NOTE = "Written permission from the lab owner (me), lab VMs only."
NOW = datetime(2026, 12, 10, 12, 0, tzinfo=UTC)


@pytest.mark.parametrize(("text", "expected"), [
    ("10.66.66.0/24", "10.66.66.0/24"),
    ("10.66.66.20", "10.66.66.20/32"),
    ("172.16.0.0/16", "172.16.0.0/16"),
    ("fd00:66::/64", "fd00:66::/64"),
    ("Juice.Lab.Example.", "juice.lab.example"),
])
def test_targets_are_normalised(text: str, expected: str) -> None:
    assert normalise_target(text) == expected


@pytest.mark.parametrize(("text", "why"), [
    ("0.0.0.0/0", "too wide"),
    ("10.0.0.0/8", "too wide"),
    ("2001:db8::/32", "too wide"),
    ("10.66.66.1/24", "not an IP"),       # host bits set: say what you mean
    ("1.2.3", "not an IP"),
    ("*.example.com", "wildcards"),
    ("localhost", "fully qualified"),
    ("bad_host.example", "fully qualified"),
    ("example.com; rm -rf /", "not an IP"),
    ("example.com;reboot", "fully qualified"),
    ("", "empty"),
])
def test_bad_targets_are_refused(text: str, why: str) -> None:
    with pytest.raises(ScopeError, match=why):
        normalise_target(text)


def test_add_list_check_and_expiry(tmp_path: Path) -> None:
    store = ScopeStore(tmp_path)
    entry = store.add(["10.66.66.0/24", "juice.lab.example", "10.66.66.0/24"], NOTE, days=2, now=NOW)
    assert entry.targets == ("10.66.66.0/24", "juice.lab.example")
    assert store.covers("10.66.66.20", NOW) == entry
    assert store.covers("JUICE.lab.example.", NOW) == entry
    assert store.covers("10.66.67.1", NOW) is None
    assert store.covers("lab.example", NOW) is None          # no implicit subdomains or parents
    assert store.covers("10.66.66.20", NOW + timedelta(days=2)) is None
    assert store.active(NOW + timedelta(days=3)) == []
    assert store.entries() == [entry]                        # expired entries are still listed with --all


def test_note_and_days_are_checked(tmp_path: Path) -> None:
    store = ScopeStore(tmp_path)
    with pytest.raises(ScopeError, match="authorisation note"):
        store.add(["10.66.66.0/24"], "   ok   ")
    with pytest.raises(ScopeError, match="days"):
        store.add(["10.66.66.0/24"], NOTE, days=365)
    with pytest.raises(ScopeError, match="at least one"):
        store.add([], NOTE)
    assert store.records() == []                             # refused adds leave no trace


def test_remove_and_clear_are_logged_not_erased(tmp_path: Path) -> None:
    store = ScopeStore(tmp_path)
    a = store.add(["10.66.66.0/24"], NOTE, now=NOW)
    store.add(["juice.lab.example"], NOTE, now=NOW)
    assert store.remove(a.id) == a
    with pytest.raises(LookupError):
        store.remove(a.id)
    assert store.clear() == 1
    assert store.entries() == []
    assert [r["op"] for r in store.records()] == ["add", "add", "remove", "clear"]
    assert all(r["user"] and r["host"] for r in store.records())
    assert store.verify() == []


def test_the_chain_detects_edits_and_deletions(tmp_path: Path) -> None:
    store = ScopeStore(tmp_path)
    for target in ("10.66.66.0/24", "10.66.67.0/24", "10.66.68.0/24"):
        store.add([target], NOTE, now=NOW)
    lines = store.path.read_text(encoding="utf-8").splitlines()
    assert json.loads(lines[0])["prev"] == GENESIS

    edited = json.loads(lines[0])
    edited["entry"]["targets"] = ["10.0.0.0/16"]
    store.path.write_text("\n".join([json.dumps(edited, sort_keys=True), *lines[1:]]) + "\n", encoding="utf-8")
    assert store.verify() == ["line 2: chain broken (a line before it was changed or removed)"]

    store.path.write_text("\n".join([lines[0], lines[2]]) + "\n", encoding="utf-8")
    assert store.verify() == ["line 2: chain broken (a line before it was changed or removed)"]

    store.path.write_text("\n".join(lines) + "\n", encoding="utf-8")
    assert store.verify() == []
