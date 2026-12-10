# SPDX-License-Identifier: Apache-2.0
"""Approximate cost of a session from token counts and a price table.

Prices are USD per million tokens. The built-in table only holds prices taken from the provider's own
documentation (source and date below); anything else is priced by the owner in core.toml under
``[pricing."<model id>"]``. A model without a price is reported as unpriced, never guessed. Local models
(Ollama) cost nothing per token.
"""

from __future__ import annotations

from dataclasses import dataclass, field
from typing import Any

from guilda_core.types import Usage

PRICES_VERIFIED_ON = "2026-11-03"
PRICES_SOURCE = "Anthropic API documentation (platform.claude.com/docs/en/about-claude/pricing), first-party API rates"

FREE_PROVIDERS = frozenset({"ollama"})


@dataclass(frozen=True)
class Price:
    """USD per million tokens. Missing cache prices fall back to the input price (an upper bound)."""

    input: float
    output: float
    cache_read: float | None = None
    cache_write: float | None = None

    def cost(self, usage: Usage) -> float:
        read = self.input if self.cache_read is None else self.cache_read
        write = self.input if self.cache_write is None else self.cache_write
        total = (usage.input_tokens * self.input + usage.output_tokens * self.output
                 + usage.cache_read_tokens * read + usage.cache_write_tokens * write)
        return total / 1_000_000


# Cache writes are the 5-minute TTL rate (1.25x input), the only TTL guilda-core requests. Models with
# prompt-length tiers (Claude Haiku 5.5) are left out on purpose: one flat price would be wrong.
BUILTIN: dict[str, Price] = {
    "claude-fable-5-2": Price(8.00, 40.00, cache_read=0.20, cache_write=10.00),
    "claude-opus-5-5": Price(4.00, 20.00, cache_read=0.20, cache_write=5.00),
    "claude-sonnet-5-5": Price(2.00, 10.00, cache_read=0.10, cache_write=2.50),
}

_FREE = Price(0.0, 0.0, 0.0, 0.0)


def parse_price(model: str, raw: Any) -> Price:
    """A ``[pricing."<model>"]`` table from core.toml; raises ValueError with the key at fault."""
    if not isinstance(raw, dict):
        raise ValueError(f"pricing.{model} must be a table")
    unknown = set(raw) - {"input", "output", "cache_read", "cache_write"}
    if unknown:
        raise ValueError(f"pricing.{model}: unknown keys {', '.join(sorted(unknown))}")
    values: dict[str, float] = {}
    for key, value in raw.items():
        if isinstance(value, bool) or not isinstance(value, int | float) or value < 0:
            raise ValueError(f"pricing.{model}.{key} must be a number >= 0 (USD per million tokens)")
        values[key] = float(value)
    if "input" not in values or "output" not in values:
        raise ValueError(f"pricing.{model} needs at least input and output")
    return Price(values["input"], values["output"], values.get("cache_read"), values.get("cache_write"))


def price_for(provider: str, model: str, overrides: dict[str, Price] | None = None) -> Price | None:
    if provider in FREE_PROVIDERS:
        return _FREE
    if overrides and model in overrides:
        return overrides[model]
    return BUILTIN.get(model)


@dataclass
class Spend:
    """What a session has cost so far, in USD, and which models could not be priced."""

    usd: float = 0.0
    unpriced: set[str] = field(default_factory=set)

    def add(self, provider: str, model: str, usage: Usage, overrides: dict[str, Price] | None = None) -> None:
        price = price_for(provider, model, overrides)
        if price is None:
            self.unpriced.add(f"{provider}/{model}")
        else:
            self.usd += price.cost(usage)


def format_spend(spend: Spend, currency: str = "USD", rate: float = 1.0) -> str:
    """``~0.0123 EUR``; ``unknown`` when nothing could be priced; a note when part of it is missing."""
    if spend.unpriced and spend.usd == 0:
        return f"cost unknown (no price for {', '.join(sorted(spend.unpriced))})"
    text = f"~{spend.usd * rate:.4f} {currency}"
    if spend.unpriced:
        text += f" + unpriced {', '.join(sorted(spend.unpriced))}"
    return text
