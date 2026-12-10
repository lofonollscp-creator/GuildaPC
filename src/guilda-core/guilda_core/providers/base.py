# SPDX-License-Identifier: Apache-2.0
"""Provider interface and the entry-point registry."""

from __future__ import annotations

import json
from collections.abc import AsyncIterator, Callable
from importlib.metadata import entry_points
from typing import Any, Protocol, runtime_checkable

from guilda_core.config import ProviderConfig
from guilda_core.types import Capabilities, ChatRequest, Event, ModelInfo

ENTRY_POINT_GROUP = "guilda_core.providers"


@runtime_checkable
class Provider(Protocol):
    name: str
    capabilities: Capabilities

    def chat(self, request: ChatRequest) -> AsyncIterator[Event]:
        """Stream TextDelta events and end with exactly one Completed event."""
        ...

    async def count_tokens(self, request: ChatRequest) -> int: ...

    async def list_models(self) -> list[ModelInfo]: ...


ProviderFactory = Callable[[ProviderConfig, str | None], Provider]


def available_providers() -> dict[str, ProviderFactory]:
    """Providers registered under the ``guilda_core.providers`` entry-point group."""
    found: dict[str, ProviderFactory] = {}
    for ep in entry_points(group=ENTRY_POINT_GROUP):
        found[ep.name] = ep.load()
    return found


def create_provider(config: ProviderConfig, api_key: str | None) -> Provider:
    factories = available_providers()
    if config.name not in factories:
        raise KeyError(f"Unknown provider '{config.name}'. Available: {', '.join(sorted(factories))}")
    return factories[config.name](config, api_key)


def estimate_tokens(request: ChatRequest) -> int:
    """Rough count (4 characters per token) for providers without a token-counting endpoint."""
    size = len(request.system)
    for message in request.messages:
        for block in message.content:
            size += len(json.dumps(block.__dict__, default=str))
    for tool in request.tools:
        size += len(tool.name) + len(tool.description) + len(json.dumps(tool.input_schema))
    return max(1, size // 4)


def parse_arguments(raw: Any) -> dict[str, Any]:
    """Tool arguments arrive as a JSON string (OpenAI, Mistral) or already parsed."""
    if isinstance(raw, dict):
        return raw
    if not raw:
        return {}
    try:
        value = json.loads(raw)
    except (TypeError, json.JSONDecodeError):
        return {"__invalid_json__": str(raw)}
    return value if isinstance(value, dict) else {"__invalid_json__": str(raw)}
