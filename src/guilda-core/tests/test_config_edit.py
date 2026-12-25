# SPDX-License-Identifier: Apache-2.0
"""config.set_string: the one-key editor behind `guilda ui set`."""

from __future__ import annotations

import tomllib
from pathlib import Path

import pytest

from guilda_core.config import ConfigError, load_config, set_string


def test_creates_the_file_and_the_table(tmp_path: Path) -> None:
    path = tmp_path / "GuildaOS" / "core.toml"
    set_string(path, "ui", "frontend", "tauri")
    assert path.read_text(encoding="utf-8") == '[ui]\nfrontend = "tauri"\n'
    assert load_config((path,)).ui["frontend"] == "tauri"


def test_keeps_everything_else_as_written(tmp_path: Path) -> None:
    path = tmp_path / "core.toml"
    original = (
        "# my settings\n[assistant]\nprovider = \"gemini\"  # cheaper\n\n"
        "[ui]\nhotkey = \"Ctrl+Alt+G\"\nfrontend = \"winui\" # was\n\n[cost]\ncurrency = \"EUR\"\nrate = 0.86\n"
    )
    path.write_text(original, encoding="utf-8")
    set_string(path, "ui", "frontend", "tauri")
    text = path.read_text(encoding="utf-8")
    assert text == original.replace('frontend = "winui" # was', 'frontend = "tauri"')
    data = tomllib.loads(text)
    assert data["ui"] == {"hotkey": "Ctrl+Alt+G", "frontend": "tauri"}
    assert data["cost"]["rate"] == 0.86


def test_adds_the_key_to_an_existing_table(tmp_path: Path) -> None:
    path = tmp_path / "core.toml"
    path.write_text('[ui]\nhotkey = "Ctrl+Alt+G"\n[cost]\ncurrency = "EUR"\n', encoding="utf-8")
    set_string(path, "ui", "frontend", "tauri")
    assert tomllib.loads(path.read_text(encoding="utf-8"))["ui"]["frontend"] == "tauri"
    assert "frontend" not in tomllib.loads(path.read_text(encoding="utf-8"))["cost"]


def test_appends_a_table_after_other_content(tmp_path: Path) -> None:
    path = tmp_path / "core.toml"
    path.write_text('[assistant]\nprovider = "gemini"', encoding="utf-8")
    set_string(path, "ui", "frontend", "winui")
    assert path.read_text(encoding="utf-8") == '[assistant]\nprovider = "gemini"\n\n[ui]\nfrontend = "winui"\n'


@pytest.mark.parametrize("text", ['ui = { frontend = "winui" }\n', 'ui.frontend = "winui"\n'])
def test_refuses_layouts_it_does_not_edit(tmp_path: Path, text: str) -> None:
    path = tmp_path / "core.toml"
    path.write_text(text, encoding="utf-8")
    with pytest.raises(ConfigError, match="by hand"):
        set_string(path, "ui", "frontend", "tauri")
    assert path.read_text(encoding="utf-8") == text


def test_refuses_a_broken_file(tmp_path: Path) -> None:
    path = tmp_path / "core.toml"
    path.write_text("[ui\n", encoding="utf-8")
    with pytest.raises(ConfigError):
        set_string(path, "ui", "frontend", "tauri")


def test_refuses_an_edit_that_would_break_the_file(tmp_path: Path) -> None:
    # A multi-line string that looks like the table header: the edit lands inside it, and the check
    # after the edit notices.
    path = tmp_path / "core.toml"
    text = '[assistant]\nsystem_prompt = """\n[ui]\n"""\n'
    path.write_text(text, encoding="utf-8")
    with pytest.raises(ConfigError, match="by hand"):
        set_string(path, "ui", "frontend", "tauri")
    assert path.read_text(encoding="utf-8") == text


def test_a_failed_write_leaves_no_temporary_file(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    path = tmp_path / "core.toml"

    def fail(src: str, dst: str) -> None:
        raise OSError("disk full")

    monkeypatch.setattr("guilda_core.config.os.replace", fail)
    with pytest.raises(OSError):
        set_string(path, "ui", "frontend", "tauri")
    assert list(tmp_path.iterdir()) == []


def test_sets_a_key_in_a_dotted_table(tmp_path: Path) -> None:
    path = tmp_path / "core.toml"
    path.write_text('[providers.anthropic]\nmodel = "x"\n', encoding="utf-8")
    set_string(path, "providers.ollama", "model", "llama3.1:8b")
    set_string(path, "providers.ollama", "model", "gemma4:e2b")
    data = tomllib.loads(path.read_text(encoding="utf-8"))
    assert data["providers"]["ollama"]["model"] == "gemma4:e2b"
    assert data["providers"]["anthropic"]["model"] == "x"
    assert path.read_text(encoding="utf-8").count("[providers.ollama]") == 1


def test_refuses_a_dotted_table_written_inline(tmp_path: Path) -> None:
    path = tmp_path / "core.toml"
    path.write_text('[providers]\nollama = { model = "x" }\n', encoding="utf-8")
    with pytest.raises(ConfigError):
        set_string(path, "providers.ollama", "model", "y")
