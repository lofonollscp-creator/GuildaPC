# SPDX-License-Identifier: Apache-2.0
"""Provider fallback, cost estimates and their configuration."""

from __future__ import annotations

import asyncio
from collections.abc import AsyncIterator
from pathlib import Path

import pytest

from guilda_core import credentials
from guilda_core.app import create_session
from guilda_core.config import ConfigError, load_config
from guilda_core.pricing import BUILTIN, Price, Spend, format_spend, price_for
from guilda_core.session import Route, Session, should_fall_back
from guilda_core.types import (
    Capabilities,
    ChatRequest,
    Completed,
    Event,
    Message,
    ModelInfo,
    ProviderError,
    ProviderSwitched,
    Text,
    TextDelta,
    Usage,
)


class Flaky:
    """Fails with the queued errors (``"text"`` first shows some text), then answers."""

    capabilities = Capabilities()

    def __init__(self, name: str, failures: list[tuple[int | None, bool]] | None = None) -> None:
        self.name = name
        self.failures = list(failures or [])
        self.calls = 0

    async def chat(self, request: ChatRequest) -> AsyncIterator[Event]:
        self.calls += 1
        if self.failures:
            status, after_text = self.failures.pop(0)
            if after_text:
                yield TextDelta("partial ")
            raise ProviderError(self.name, "boom", status=status)
        yield TextDelta(f"{self.name} says hi")
        yield Completed(Message("assistant", [Text("hi")], provider=self.name), "end_turn",
                        Usage(1_000_000, 100_000, cache_read_tokens=500_000, cache_write_tokens=0))

    async def count_tokens(self, request: ChatRequest) -> int:
        return 1

    async def list_models(self) -> list[ModelInfo]:
        return []


def route(provider: Flaky, model: str) -> Route:
    return Route(provider.name, model, 1000, lambda: provider)


def run(session: Session, text: str) -> list[Event]:
    async def go() -> list[Event]:
        return [e async for e in session.send(text)]
    return asyncio.run(go())


def test_switches_before_anything_is_shown_and_stays_for_the_message() -> None:
    first, second = Flaky("anthropic", [(429, False)]), Flaky("openai")
    session = Session(first, "claude-sonnet-5-5", fallbacks=[route(second, "gpt-x")])
    events = run(session, "hello")
    switched = [e for e in events if isinstance(e, ProviderSwitched)]
    assert switched == [ProviderSwitched("anthropic", "openai", "gpt-x", "anthropic: boom")]
    assert session.model == "gpt-x" and session.provider is second
    assert session.history[-1].provider == "openai"
    # The next message tries the preferred provider again.
    run(session, "again")
    assert first.calls == 2 and second.calls == 1 and session.provider is first


@pytest.mark.parametrize(("status", "falls_back"), [(None, True), (401, True), (404, True), (429, True),
                                                    (500, True), (529, True), (400, False), (413, False)])
def test_which_errors_fall_back(status: int | None, falls_back: bool) -> None:
    assert should_fall_back(ProviderError("x", "y", status=status)) is falls_back


def test_no_fall_back_after_text_or_for_a_bad_request_or_at_the_end_of_the_chain() -> None:
    cases: list[list[tuple[int | None, bool]]] = [[(500, True)], [(400, False)]]
    for failures in cases:
        session = Session(Flaky("a", failures), "m", fallbacks=[route(Flaky("b"), "m2")])
        with pytest.raises(ProviderError):
            run(session, "x")
    last = Session(Flaky("a", [(503, False)]), "m", fallbacks=[route(Flaky("b", [(503, False)]), "m2")])
    with pytest.raises(ProviderError, match="b: boom"):
        run(last, "x")


def test_a_fallback_without_a_key_is_skipped() -> None:
    def no_key() -> Flaky:
        raise ProviderError("openai", "no API key")
    third = Flaky("mistral")
    session = Session(Flaky("a", [(503, False)]), "m",
                      fallbacks=[Route("openai", "gpt", 10, no_key), route(third, "mistral-x")])
    events = run(session, "x")
    assert [(e.from_provider, e.to_provider) for e in events if isinstance(e, ProviderSwitched)] == [
        ("a", "openai"), ("openai", "mistral")]
    assert session.provider is third


def write_config(tmp_path: Path, text: str) -> Path:
    path = tmp_path / "core.toml"
    path.write_text(text, encoding="utf-8")
    return path


def test_create_session_builds_the_chain_and_skips_a_primary_without_key(tmp_path: Path) -> None:
    config = load_config((write_config(tmp_path, """
[assistant]
provider = "mistral"
fallback = ["openai", "ollama"]
[providers.mistral]
model = "mistral-x"
[providers.openai]
model = "gpt-x"
[providers.ollama]
model = "llama-x"
"""),))
    credentials.set_api_key("openai", "sk-test")
    session = create_session(config, base=tmp_path)  # no mistral key stored
    assert session.provider.name == "openai" and session.model == "gpt-x"
    assert [r.name for r in session.routes] == ["openai", "ollama"]
    assert session.notices and "mistral" in session.notices[0]
    alone = create_session(config, base=tmp_path, provider="openai", fallback=False)
    assert [r.name for r in alone.routes] == ["openai"]


def test_a_fallback_needs_a_model(tmp_path: Path) -> None:
    config = load_config((write_config(tmp_path, '[assistant]\nfallback = ["mistral"]\n'),))
    credentials.set_api_key("anthropic", "sk-ant-test")
    with pytest.raises(ProviderError, match=r"providers\.mistral\.model"):
        create_session(config, base=tmp_path)


def test_cost_counts_each_kind_of_token_at_its_price() -> None:
    usage = Usage(1_000_000, 100_000, cache_read_tokens=500_000, cache_write_tokens=200_000)
    assert BUILTIN["claude-sonnet-5-5"].cost(usage) == pytest.approx(2.0 + 1.0 + 0.05 + 0.5)
    # Without cache prices the input price is used: never under-estimated.
    assert Price(1.0, 2.0).cost(usage) == pytest.approx(1.0 + 0.2 + 0.5 + 0.2)
    assert price_for("ollama", "anything") == Price(0, 0, 0, 0)
    assert price_for("openai", "gpt-x") is None
    assert price_for("openai", "gpt-x", {"gpt-x": Price(1, 2)}) == Price(1, 2)


def test_session_spend_and_its_text() -> None:
    session = Session(Flaky("anthropic", [(529, False)]), "claude-sonnet-5-5",
                      fallbacks=[route(Flaky("openai"), "gpt-x")])
    run(session, "x")
    assert session.spend.unpriced == {"openai/gpt-x"}
    assert format_spend(session.spend).startswith("cost unknown")
    priced = Session(Flaky("anthropic"), "claude-sonnet-5-5")
    run(priced, "x")
    assert priced.spend.usd == pytest.approx(2.0 + 1.0 + 0.05)
    assert format_spend(priced.spend, "EUR", 0.5) == "~1.5250 EUR"
    mixed = Spend(1.0, {"openai/gpt-x"})
    assert format_spend(mixed) == "~1.0000 USD + unpriced openai/gpt-x"


def test_cost_and_fallback_configuration(tmp_path: Path) -> None:
    good = load_config((write_config(tmp_path, """
[assistant]
fallback = ["openai"]
[cost]
currency = "EUR"
rate = 0.86
[pricing."gpt-x"]
input = 1.25
output = 10
cache_read = 0.125
"""),))
    assert good.fallback == ["openai"] and good.currency == "EUR" and good.currency_rate == 0.86
    assert good.prices == {"gpt-x": Price(1.25, 10.0, 0.125, None)}
    assert load_config(()).fallback == [] and load_config(()).currency == "USD"
    for text, message in [
        ('[assistant]\nfallback = "openai"\n', "fallback must be a list"),
        ('[assistant]\nfallback = ["openai", "openai"]\n', "twice"),
        ('[cost]\ncurrency = "EUR"\n', "set cost.rate"),
        ('[cost]\ncurrency = "euro"\nrate = 1\n', "three-letter"),
        ('[cost]\nrate = 0\n', "cost.rate"),
        ('[pricing."m"]\ninput = 1\n', "at least input and output"),
        ('[pricing."m"]\ninput = -1\noutput = 1\n', "number >= 0"),
        ('[pricing."m"]\ninput = 1\noutput = 1\nper_call = 2\n', "unknown keys"),
    ]:
        with pytest.raises(ConfigError, match=message):
            load_config((write_config(tmp_path, text),))
