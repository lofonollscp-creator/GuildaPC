# SPDX-License-Identifier: Apache-2.0
"""Wire config, credentials, provider, tools and policy into a Session."""

from __future__ import annotations

from pathlib import Path

from guilda_core import credentials
from guilda_core.config import CoreConfig
from guilda_core.localrepo import LocalRepo, default_repo_root, default_validator_script, pwsh_validator
from guilda_core.policy import Approver, Policy
from guilda_core.privsvc import PrivSvcClient
from guilda_core.providers.base import Provider, create_provider
from guilda_core.session import Route, Session
from guilda_core.tools.base import ToolRegistry
from guilda_core.tools.builtin import builtin_tools
from guilda_core.tools.local import LocalTools
from guilda_core.tools.performance import performance_tools
from guilda_core.tools.system import SystemTools
from guilda_core.types import ProviderError
from guilda_core.undo import UndoJournal


def open_provider(config: CoreConfig, name: str | None = None) -> Provider:
    provider_config = config.provider(name or config.default_provider)
    return create_provider(provider_config, credentials.get_api_key(provider_config.name))


def open_local_repo(config: CoreConfig) -> LocalRepo:
    """The user's local package repository (W9), with the installed package checker."""
    return LocalRepo(config.local_repo or default_repo_root(),
                     validator=pwsh_validator(config.local_validator or default_validator_script()))


def _route(config: CoreConfig, name: str, model: str | None = None) -> Route | None:
    provider_config = config.provider(name)
    chosen = model or provider_config.model
    if not chosen:
        return None
    return Route(name, chosen, provider_config.max_tokens, lambda: open_provider(config, name))


def create_session(config: CoreConfig, *, provider: str | None = None, model: str | None = None,
                   approver: Approver | None = None, journal: UndoJournal | None = None,
                   base: Path | None = None, fallback: bool = True,
                   privsvc: PrivSvcClient | None = None, with_tools: bool = True) -> Session:
    name = provider or config.default_provider
    primary = _route(config, name, model)
    if primary is None:
        raise ProviderError(name, f"no model set: pass --model or set providers.{name}.model in core.toml "
                                  f"('guilda models -p {name}' lists them)")
    fallbacks: list[Route] = []
    if fallback:
        for other in config.fallback:
            route = None if other == name else _route(config, other)
            if route is None and other != name:
                raise ProviderError(other, f"is in assistant.fallback but has no model: set providers.{other}.model")
            if route is not None:
                fallbacks.append(route)
    # Without tools (``guilda suggest``) the model can only answer: nothing it says is run.
    tools = ToolRegistry(builtin_tools(write_root=config.write_root, journal=journal or UndoJournal(), base=base)
                         if with_tools else [])
    # W11: health, startup apps, gaming advice and the game session, when the GuildaOS layer is installed.
    if with_tools:
        for tool in performance_tools():
            tools.add(tool)
    # Self-modification tools exist once the user created the repository ('guilda local init').
    local = open_local_repo(config)
    if with_tools and local.exists():
        for tool in LocalTools(local).tools():
            tools.add(tool)
    # System tools only exist when GuildaPrivSvc answers; otherwise the model never sees them.
    client = privsvc or PrivSvcClient(origin="guilda chat")
    privileged = with_tools and client.available()
    if privileged:
        for tool in SystemTools(client, local).tools():
            tools.add(tool)
    # The first route that opens (the others are opened only when needed). A chosen provider without a
    # key is skipped in favour of the chain, and the session says so.
    routes = [primary, *fallbacks]
    skipped: list[str] = []
    for index, route in enumerate(routes):
        try:
            opened = route.open()
        except ProviderError as exc:
            if index + 1 == len(routes):
                raise
            skipped.append(str(exc))
            continue
        session = Session(
            opened,
            route.model,
            tools=tools,
            policy=Policy(config.autonomy, privileged_service=privileged),
            approver=approver,
            system=config.system_prompt,
            max_tokens=route.max_tokens,
            max_tool_rounds=config.max_tool_rounds,
            fallbacks=routes[index + 1:],
            prices=config.prices,
        )
        session.notices.extend(skipped)
        return session
    raise AssertionError("unreachable: the last route either opens or raises")
