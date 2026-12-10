# SPDX-License-Identifier: Apache-2.0
"""Wire config, credentials, provider, tools and policy into a Session."""

from __future__ import annotations

from pathlib import Path

from guilda_core import credentials
from guilda_core.config import CoreConfig
from guilda_core.policy import Approver, Policy
from guilda_core.providers.base import Provider, create_provider
from guilda_core.session import Session
from guilda_core.tools.base import ToolRegistry
from guilda_core.tools.builtin import builtin_tools
from guilda_core.types import ProviderError
from guilda_core.undo import UndoJournal


def open_provider(config: CoreConfig, name: str | None = None) -> Provider:
    provider_config = config.provider(name or config.default_provider)
    return create_provider(provider_config, credentials.get_api_key(provider_config.name))


def create_session(config: CoreConfig, *, provider: str | None = None, model: str | None = None,
                   approver: Approver | None = None, journal: UndoJournal | None = None,
                   base: Path | None = None) -> Session:
    name = provider or config.default_provider
    provider_config = config.provider(name)
    chosen = model or provider_config.model
    if not chosen:
        raise ProviderError(name, f"no model set: pass --model or set providers.{name}.model in core.toml "
                                  f"('guilda models -p {name}' lists them)")
    tools = ToolRegistry(builtin_tools(write_root=config.write_root, journal=journal or UndoJournal(), base=base))
    return Session(
        open_provider(config, name),
        chosen,
        tools=tools,
        policy=Policy(config.autonomy),
        approver=approver,
        system=config.system_prompt,
        max_tokens=provider_config.max_tokens,
        max_tool_rounds=config.max_tool_rounds,
    )
