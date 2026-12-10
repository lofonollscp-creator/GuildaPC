# SPDX-License-Identifier: Apache-2.0
"""Tool definitions, input validation and the registry."""

from __future__ import annotations

import re
from collections.abc import Callable
from dataclasses import dataclass
from enum import IntEnum
from typing import Any

from guilda_core.types import ToolSpec

NAME_PATTERN = re.compile(r"^[a-zA-Z0-9_-]{1,64}$")


class RiskTier(IntEnum):
    """Spec 8.4: T0 read, T1 reversible user change, T2 system change, T3 destructive/critical."""

    T0 = 0
    T1 = 1
    T2 = 2
    T3 = 3


class ToolError(Exception):
    """Expected failure reported back to the model as an error result (bad path, refused file...)."""


@dataclass(frozen=True)
class Tool:
    name: str
    description: str
    input_schema: dict[str, Any]
    tier: RiskTier
    reversible: bool
    handler: Callable[[dict[str, Any]], str]
    needs_privileges: bool = False
    # Output that may contain text written by someone else (files, web): labelled untrusted (spec 10.1).
    untrusted_output: bool = False
    # For changes the user approves: describes exactly what would happen (T2: the service's plan). Called
    # before asking; a ToolError from it refuses the call without asking.
    preview: Callable[[dict[str, Any]], str] | None = None
    # Asked every time, whatever the autonomy profile (W9: code that loads into PowerShell, ADR-0018).
    always_ask: bool = False

    def __post_init__(self) -> None:
        if not NAME_PATTERN.match(self.name):
            raise ValueError(f"Invalid tool name '{self.name}': use letters, digits, '_' or '-'")

    @property
    def spec(self) -> ToolSpec:
        return ToolSpec(self.name, self.description, self.input_schema)


_JSON_TYPES: dict[str, type | tuple[type, ...]] = {
    "string": str,
    "integer": int,
    "number": (int, float),
    "boolean": bool,
    "object": dict,
    "array": list,
}


def validate_input(schema: dict[str, Any], value: Any) -> list[str]:
    """Validate a tool input against the subset of JSON Schema the built-in tools use.

    Inputs stream eagerly from some providers and are untrusted model output, so nothing runs
    unless this returns no errors.
    """
    if not isinstance(value, dict):
        return ["input must be a JSON object"]
    if "__invalid_json__" in value:
        return ["input was not valid JSON"]
    errors: list[str] = []
    props: dict[str, Any] = schema.get("properties", {})
    for key in schema.get("required", []):
        if key not in value:
            errors.append(f"missing required field '{key}'")
    for key, item in value.items():
        if key not in props:
            if schema.get("additionalProperties") is False:
                errors.append(f"unexpected field '{key}'")
            continue
        expected = props[key].get("type")
        python_type = _JSON_TYPES.get(expected) if isinstance(expected, str) else None
        if python_type is None:
            continue
        if (isinstance(item, bool) and expected in ("integer", "number")) or not isinstance(item, python_type):
            errors.append(f"'{key}' must be {expected}")
        elif expected == "integer" and isinstance(item, int):
            low, high = props[key].get("minimum"), props[key].get("maximum")
            if (low is not None and item < low) or (high is not None and item > high):
                errors.append(f"'{key}' must be between {low} and {high}")
        elif expected == "string" and "enum" in props[key] and item not in props[key]["enum"]:
            errors.append(f"'{key}' must be one of {props[key]['enum']}")
    return errors


class ToolRegistry:
    def __init__(self, tools: list[Tool] | None = None) -> None:
        self._tools: dict[str, Tool] = {}
        for tool in tools or []:
            self.add(tool)

    def add(self, tool: Tool) -> None:
        if tool.name in self._tools:
            raise ValueError(f"Duplicate tool '{tool.name}'")
        self._tools[tool.name] = tool

    def get(self, name: str) -> Tool | None:
        return self._tools.get(name)

    def __iter__(self) -> Any:
        return iter(self._tools.values())

    def __len__(self) -> int:
        return len(self._tools)

    @property
    def specs(self) -> list[ToolSpec]:
        # Stable order keeps the prompt-cache prefix stable.
        return [self._tools[n].spec for n in sorted(self._tools)]
