# SPDX-License-Identifier: Apache-2.0
"""core.toml: system file (%ProgramData%) overridden by the user file (%APPDATA%)."""

from __future__ import annotations

import json
import os
import re
import sys
import tempfile
import tomllib
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

from guilda_core.pricing import Price, parse_price

DEFAULTS: dict[str, Any] = {
    "assistant": {
        "provider": "anthropic",
        "max_tool_rounds": 8,
        "autonomy": "cautious",
        "system_prompt": "",
        # Providers tried, in order, when the chosen one fails before answering (down, rate-limited, no key).
        # Empty by default: a fallback sends the conversation to another company, so the owner opts in.
        "fallback": [],
    },
    "cost": {
        # Prices are in USD; to show another currency set it and the USD -> currency rate, e.g.
        # currency = "EUR", rate = 0.86. GuildaOS never looks exchange rates up online.
        "currency": "USD",
    },
    # [pricing."<model id>"] input/output/cache_read/cache_write in USD per million tokens, for models the
    # built-in table (guilda_core/pricing.py) does not cover or to override it.
    "pricing": {},
    "ui": {
        # The chat window the tray opens (ADR-0003); "tauri" arrives with milestone W6b.
        "frontend": "winui",
        # Global shortcut that opens the chat; modifiers Ctrl, Alt, Shift, Win plus one key.
        "hotkey": "Ctrl+Alt+Space",
    },
    "history": {
        # Keep conversations (DPAPI-encrypted on Windows) so the app can show and resume them.
        "enabled": True,
    },
    "tools": {
        # T1 writes are confined to this folder; empty = the user's profile folder.
        "write_root": "",
    },
    "local": {
        # W9 (ADR-0018): the git repository of local packages; empty = %USERPROFILE%\guildaos-local.
        "repo": "",
        # Test-GuildaLocalPackage.ps1; empty = the copy GuildaOS installs under %ProgramData%\GuildaOS\layer.
        "validator": "",
    },
    "update": {
        # W10 (ADR-0019): where 'guilda update' looks for releases (GitHub owner/name).
        "repo": "lofonollscp-creator/GuildaPC",
        # Offer pre-releases (release candidates). They are always offered while one is installed.
        "prerelease": False,
        # Refuse an update whose build attestation the GitHub CLI cannot verify (needs 'gh' installed).
        "require_attestation": False,
    },
    "providers": {
        # Owner's choice (ADR-0012). The other providers have no default model on purpose.
        "anthropic": {"model": "claude-sonnet-5-5", "effort": "medium", "max_tokens": 16000, "fallbacks": True},
        "openai": {"max_tokens": 16000},
        "openrouter": {"base_url": "https://openrouter.ai/api/v1", "max_tokens": 16000},
        "ollama": {"base_url": "http://localhost:11434/v1", "max_tokens": 8192},
        "compatible": {"max_tokens": 8192},
        "mistral": {"max_tokens": 16000},
        "gemini": {"max_tokens": 16000},
    },
}

AUTONOMY_PROFILES = ("cautious", "balanced", "autonomous", "free-admin")
UI_FRONTENDS = ("winui", "tauri")
# One or more modifiers, then a letter, digit, F1-F24 or a named key. The UI checks it again when it
# registers the shortcut, and refuses combinations Windows reserves.
HOTKEY_KEY = re.compile(r"^([A-Za-z0-9]|F([1-9]|1[013-9]|2[0-4])|Space|Enter|Tab|Insert|Home|End|PageUp|PageDown)$")


def valid_hotkey(text: str) -> bool:
    """The same rule as the shell's parser: Ctrl and/or Alt, optional Shift, and one key.

    The Windows key and F12 are refused because Windows reserves them.
    """
    *mods, key = text.split("+")
    upper = [m.upper() for m in mods]
    return (bool(mods) and len(set(upper)) == len(upper) and set(upper) <= {"CTRL", "ALT", "SHIFT"}
            and bool({"CTRL", "ALT"} & set(upper)) and HOTKEY_KEY.match(key) is not None)


class ConfigError(ValueError):
    pass


@dataclass(frozen=True)
class ProviderConfig:
    name: str
    model: str | None
    max_tokens: int
    options: dict[str, Any] = field(default_factory=dict)


@dataclass(frozen=True)
class CoreConfig:
    data: dict[str, Any]
    sources: tuple[Path, ...] = ()

    @property
    def default_provider(self) -> str:
        return str(self.data["assistant"]["provider"])

    @property
    def max_tool_rounds(self) -> int:
        return int(self.data["assistant"]["max_tool_rounds"])

    @property
    def autonomy(self) -> str:
        return str(self.data["assistant"]["autonomy"])

    @property
    def system_prompt(self) -> str:
        return str(self.data["assistant"]["system_prompt"])

    @property
    def write_root(self) -> Path:
        root = str(self.data["tools"]["write_root"])
        return Path(root).expanduser() if root else Path.home()

    @property
    def fallback(self) -> list[str]:
        return [str(n) for n in self.data["assistant"]["fallback"]]

    @property
    def currency(self) -> str:
        return str(self.data["cost"]["currency"])

    @property
    def currency_rate(self) -> float:
        return float(self.data["cost"].get("rate", 1.0))

    @property
    def prices(self) -> dict[str, Price]:
        return {model: parse_price(model, raw) for model, raw in self.data["pricing"].items()}

    @property
    def ui(self) -> dict[str, str]:
        return {"frontend": str(self.data["ui"]["frontend"]), "hotkey": str(self.data["ui"]["hotkey"])}

    @property
    def history_enabled(self) -> bool:
        return bool(self.data["history"]["enabled"])

    @property
    def local_repo(self) -> Path | None:
        raw = str(self.data["local"]["repo"])
        return Path(raw).expanduser() if raw else None

    @property
    def local_validator(self) -> Path | None:
        raw = str(self.data["local"]["validator"])
        return Path(raw).expanduser() if raw else None

    @property
    def update(self) -> dict[str, Any]:
        return dict(self.data["update"])

    def provider(self, name: str) -> ProviderConfig:
        raw = dict(self.data["providers"].get(name, {}))
        model = raw.pop("model", None)
        max_tokens = int(raw.pop("max_tokens", 16000))
        return ProviderConfig(name=name, model=str(model) if model else None, max_tokens=max_tokens, options=raw)


def default_paths() -> tuple[Path, Path]:
    """(system, user) locations of core.toml."""
    if sys.platform == "win32":
        program_data = Path(os.environ.get("PROGRAMDATA", r"C:\ProgramData"))
        app_data = Path(os.environ.get("APPDATA", str(Path.home() / "AppData" / "Roaming")))
        return program_data / "GuildaOS" / "core.toml", app_data / "GuildaOS" / "core.toml"
    return Path("/etc/guildaos/core.toml"), Path.home() / ".config" / "guildaos" / "core.toml"


def _merge(base: dict[str, Any], override: dict[str, Any]) -> dict[str, Any]:
    out = dict(base)
    for key, value in override.items():
        if isinstance(value, dict) and isinstance(out.get(key), dict):
            out[key] = _merge(out[key], value)
        else:
            out[key] = value
    return out


def _validate(data: dict[str, Any]) -> None:
    assistant = data["assistant"]
    if assistant["autonomy"] not in AUTONOMY_PROFILES:
        raise ConfigError(f"assistant.autonomy must be one of {', '.join(AUTONOMY_PROFILES)}")
    if not isinstance(assistant["max_tool_rounds"], int) or not 1 <= assistant["max_tool_rounds"] <= 50:
        raise ConfigError("assistant.max_tool_rounds must be an integer between 1 and 50")
    fallback = assistant["fallback"]
    if not isinstance(fallback, list) or not all(isinstance(n, str) and n for n in fallback):
        raise ConfigError("assistant.fallback must be a list of provider names")
    if len(set(fallback)) != len(fallback):
        raise ConfigError("assistant.fallback lists a provider twice")
    cost = data["cost"]
    currency = cost.get("currency")
    if not isinstance(currency, str) or len(currency) != 3 or not currency.isalpha() or not currency.isupper():
        raise ConfigError("cost.currency must be a three-letter code such as USD or EUR")
    rate = cost.get("rate")
    if rate is not None and (isinstance(rate, bool) or not isinstance(rate, int | float) or rate <= 0):
        raise ConfigError("cost.rate must be a number > 0 (units of cost.currency per US dollar)")
    if currency != "USD" and rate is None:
        raise ConfigError(f"cost.currency is {currency}: set cost.rate, the {currency} per US dollar you want to use")
    ui = data["ui"]
    if ui["frontend"] not in UI_FRONTENDS:
        raise ConfigError(f"ui.frontend must be one of {', '.join(UI_FRONTENDS)}")
    if not isinstance(ui["hotkey"], str) or not valid_hotkey(ui["hotkey"]):
        raise ConfigError("ui.hotkey must look like Ctrl+Alt+Space:"
                          " Ctrl and/or Alt, optionally Shift, and one key (not the Windows key or F12)")
    if not isinstance(data["history"]["enabled"], bool):
        raise ConfigError("history.enabled must be true or false")
    for key in ("repo", "validator"):
        if not isinstance(data["local"][key], str):
            raise ConfigError(f"local.{key} must be a path (text)")
    update = data["update"]
    repo_pattern = r"[A-Za-z0-9-]{1,39}/[A-Za-z0-9._-]{1,100}"
    if not isinstance(update["repo"], str) or not re.fullmatch(repo_pattern, update["repo"]):
        raise ConfigError("update.repo must be a GitHub repository such as owner/name")
    for key in ("prerelease", "require_attestation"):
        if not isinstance(update[key], bool):
            raise ConfigError(f"update.{key} must be true or false")
    if not isinstance(data["pricing"], dict):
        raise ConfigError("pricing must be a table of models")
    for model, raw in data["pricing"].items():
        try:
            parse_price(model, raw)
        except ValueError as exc:
            raise ConfigError(str(exc)) from exc
    for name, provider in data["providers"].items():
        if not isinstance(provider, dict):
            raise ConfigError(f"providers.{name} must be a table")
        if any(k.lower() in ("api_key", "key", "token", "password", "secret") for k in provider):
            raise ConfigError(f"providers.{name}: API keys never go in core.toml; use 'guilda key set {name}'")


_TABLE_HEADER = re.compile(r"^\s*\[")


def _dotted(data: dict[str, Any], table: str) -> Any:
    """The value of a dotted table name (``providers.ollama``) in parsed TOML, or None."""
    node: Any = data
    for part in table.split("."):
        if not isinstance(node, dict) or part not in node:
            return None
        node = node[part]
    return node


def set_string(path: Path, table: str, key: str, value: str) -> None:
    """Set ``table.key = "value"`` in a TOML file, keeping every other line as written.

    Only the plain layout is edited (a ``[table]`` header with ``key = ...`` lines under it); a table written
    inline or with dotted keys is refused rather than rewritten. The result is parsed again before it
    replaces the file, atomically.
    """
    text = path.read_text(encoding="utf-8") if path.exists() else ""
    try:
        before = tomllib.loads(text)
    except tomllib.TOMLDecodeError as exc:
        raise ConfigError(f"{path}: {exc}") from exc
    lines = text.splitlines()
    header = re.compile(rf"^\s*\[\s*{re.escape(table)}\s*\]\s*(#.*)?$")
    entry = re.compile(rf"^\s*{re.escape(key)}\s*=")
    new_line = f"{key} = {json.dumps(value)}"
    start = next((i for i, line in enumerate(lines) if header.match(line)), None)
    if start is None:
        if _dotted(before, table) is not None:
            raise ConfigError(f"{path}: {table} is written in a form this command does not edit; "
                              f"set {table}.{key} by hand")
        if lines and lines[-1].strip():
            lines.append("")
        lines += [f"[{table}]", new_line]
    else:
        end = next((j for j in range(start + 1, len(lines)) if _TABLE_HEADER.match(lines[j])), len(lines))
        found = next((j for j in range(start + 1, end) if entry.match(lines[j])), None)
        if found is None:
            lines.insert(start + 1, new_line)
        else:
            lines[found] = new_line
    result = "\n".join(lines) + "\n"
    try:
        after = tomllib.loads(result)
    except tomllib.TOMLDecodeError as exc:
        raise ConfigError(f"{path}: the edited file would not be valid TOML ({exc}); "
                          f"set {table}.{key} by hand") from exc
    target = _dotted(after, table)
    if not isinstance(target, dict) or target.get(key) != value:
        raise ConfigError(f"{path}: could not set {table}.{key}; set it by hand")
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=path.parent, prefix=f".{path.name}.", suffix=".tmp")
    try:
        with os.fdopen(fd, "w", encoding="utf-8", newline="\n") as fh:
            fh.write(result)
        os.replace(tmp, path)
    except BaseException:
        Path(tmp).unlink(missing_ok=True)
        raise


def load_config(paths: tuple[Path, ...] | None = None) -> CoreConfig:
    """Load the defaults, then each existing file in order (later files win)."""
    data = DEFAULTS
    used: list[Path] = []
    for path in paths if paths is not None else default_paths():
        if path.is_file():
            with path.open("rb") as fh:
                try:
                    data = _merge(data, tomllib.load(fh))
                except tomllib.TOMLDecodeError as exc:
                    raise ConfigError(f"{path}: {exc}") from exc
            used.append(path)
    _validate(data)
    return CoreConfig(data=data, sources=tuple(used))
