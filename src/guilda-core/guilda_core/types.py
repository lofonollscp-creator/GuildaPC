# SPDX-License-Identifier: Apache-2.0
"""Provider-neutral messages, tool specifications and stream events."""

from __future__ import annotations

from dataclasses import dataclass, field
from typing import Any, Literal

# ---------------------------------------------------------------------------- content blocks


@dataclass(frozen=True)
class Text:
    text: str


@dataclass(frozen=True)
class ToolUse:
    id: str
    name: str
    input: dict[str, Any]


@dataclass(frozen=True)
class ToolResult:
    tool_use_id: str
    content: str
    is_error: bool = False


@dataclass(frozen=True)
class Attachment:
    """A file the user attached. ``media_type`` is ``text/plain`` (``data`` is UTF-8) or an image type.
    The daemon read it from a path the UI sent; its content is untrusted (spec 10.1)."""

    name: str
    media_type: str
    data: bytes = field(repr=False)

    @property
    def is_image(self) -> bool:
        return self.media_type.startswith("image/")


Block = Text | ToolUse | ToolResult | Attachment


@dataclass
class Message:
    """One conversation turn.

    ``native`` keeps the provider's own content for assistant turns (for Claude: thinking blocks with
    their signatures). It is replayed unchanged when the same provider continues the conversation.
    """

    role: Literal["user", "assistant"]
    content: list[Block]
    provider: str | None = None
    native: list[dict[str, Any]] | None = None

    @property
    def text(self) -> str:
        return "".join(b.text for b in self.content if isinstance(b, Text))

    @property
    def tool_uses(self) -> list[ToolUse]:
        return [b for b in self.content if isinstance(b, ToolUse)]


@dataclass(frozen=True)
class ToolSpec:
    """A tool as the model sees it. Names match ``^[a-zA-Z0-9_-]{1,64}$`` (no dots)."""

    name: str
    description: str
    input_schema: dict[str, Any]


# ---------------------------------------------------------------------------- requests


@dataclass
class ChatRequest:
    model: str
    messages: list[Message]
    system: str = ""
    tools: list[ToolSpec] = field(default_factory=list)
    max_tokens: int = 16000


@dataclass(frozen=True)
class Capabilities:
    tools: bool = True
    vision: bool = False
    streaming: bool = True
    json_mode: bool = False
    context_window: int | None = None


@dataclass(frozen=True)
class ModelInfo:
    id: str
    display_name: str = ""


# ---------------------------------------------------------------------------- events

StopReason = Literal["end_turn", "tool_use", "max_tokens", "refusal", "error", "other"]


@dataclass
class Usage:
    """Tokens of one or more calls. ``input_tokens`` is the input that was neither read from nor written to
    the prompt cache, so the four counts never overlap and each one has its own price."""

    input_tokens: int = 0
    output_tokens: int = 0
    cache_read_tokens: int = 0
    cache_write_tokens: int = 0

    def add(self, other: Usage) -> None:
        self.input_tokens += other.input_tokens
        self.output_tokens += other.output_tokens
        self.cache_read_tokens += other.cache_read_tokens
        self.cache_write_tokens += other.cache_write_tokens


@dataclass(frozen=True)
class TextDelta:
    text: str


@dataclass(frozen=True)
class Completed:
    """Last event of one model call: the whole assistant message and why it stopped."""

    message: Message
    stop_reason: StopReason
    usage: Usage
    detail: str = ""


@dataclass(frozen=True)
class ToolStarted:
    call: ToolUse
    decision: str


@dataclass(frozen=True)
class ToolFinished:
    call: ToolUse
    result: ToolResult


@dataclass(frozen=True)
class ProviderSwitched:
    """The session moved to the next provider of the fallback chain before any text was shown."""

    from_provider: str
    to_provider: str
    to_model: str
    reason: str


Event = TextDelta | Completed | ToolStarted | ToolFinished | ProviderSwitched


class ProviderError(Exception):
    """A provider call failed in a way the user should see (bad key, unknown model, network)."""

    def __init__(self, provider: str, message: str, *, status: int | None = None) -> None:
        super().__init__(f"{provider}: {message}")
        self.provider = provider
        self.status = status
