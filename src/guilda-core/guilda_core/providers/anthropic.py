# SPDX-License-Identifier: Apache-2.0
"""Claude through the official ``anthropic`` SDK (default provider, ADR-0012)."""

from __future__ import annotations

import base64
from collections.abc import AsyncIterator
from typing import Any

import anthropic

from guilda_core import attachments
from guilda_core.config import ProviderConfig
from guilda_core.types import (
    Attachment,
    Block,
    Capabilities,
    ChatRequest,
    Completed,
    Event,
    Message,
    ModelInfo,
    ProviderError,
    StopReason,
    Text,
    TextDelta,
    ToolUse,
    Usage,
)

FALLBACK_BETA = "server-side-fallback-2026-07-01"
EFFORTS = ("low", "medium", "high", "xhigh", "max")
_STOP: dict[str, StopReason] = {
    "end_turn": "end_turn",
    "tool_use": "tool_use",
    "max_tokens": "max_tokens",
    "refusal": "refusal",
    "stop_sequence": "end_turn",
    "pause_turn": "other",
}


def to_api_messages(messages: list[Message]) -> list[dict[str, Any]]:
    out: list[dict[str, Any]] = []
    for m in messages:
        if m.role == "assistant" and m.provider == AnthropicProvider.name and m.native is not None:
            # Thinking blocks must be sent back exactly as they were received.
            out.append({"role": "assistant", "content": m.native})
            continue
        blocks: list[dict[str, Any]] = []
        for b in m.content:
            if isinstance(b, Text):
                if b.text:
                    blocks.append({"type": "text", "text": b.text})
            elif isinstance(b, ToolUse):
                blocks.append({"type": "tool_use", "id": b.id, "name": b.name, "input": b.input})
            elif isinstance(b, Attachment):
                blocks.append({"type": "text", "text": attachments.as_text(b, images=True)})
                if b.is_image:
                    blocks.append({"type": "image", "source": {"type": "base64", "media_type": b.media_type,
                                                               "data": base64.b64encode(b.data).decode("ascii")}})
            else:
                blocks.append({"type": "tool_result", "tool_use_id": b.tool_use_id, "content": b.content,
                               "is_error": b.is_error})
        out.append({"role": m.role, "content": blocks})
    return out


class AnthropicProvider:
    name = "anthropic"
    capabilities = Capabilities(tools=True, vision=True, streaming=True, json_mode=True, context_window=1_000_000)

    def __init__(self, client: anthropic.AsyncAnthropic, *, effort: str = "medium", fallbacks: bool = True) -> None:
        if effort not in EFFORTS:
            raise ValueError(f"effort must be one of {', '.join(EFFORTS)}")
        self._client = client
        self._effort = effort
        self._fallbacks = fallbacks

    def _params(self, request: ChatRequest) -> dict[str, Any]:
        params: dict[str, Any] = {
            "model": request.model,
            "max_tokens": request.max_tokens,
            "messages": to_api_messages(request.messages),
            "thinking": {"type": "adaptive"},
            "output_config": {"effort": self._effort},
            "cache_control": {"type": "ephemeral"},
        }
        if request.system:
            params["system"] = request.system
        if request.tools:
            # Inputs stream as they are generated; the session validates every input before running it.
            params["tools"] = [
                {"name": t.name, "description": t.description, "input_schema": t.input_schema,
                 "eager_input_streaming": True}
                for t in request.tools
            ]
        if self._fallbacks:
            # On a safety decline the API re-runs the turn on a fallback model chosen by refusal category.
            params["betas"] = [FALLBACK_BETA]
            params["fallbacks"] = "default"
        return params

    async def chat(self, request: ChatRequest) -> AsyncIterator[Event]:
        try:
            async with self._client.beta.messages.stream(**self._params(request)) as stream:
                async for event in stream:
                    if event.type == "text":
                        yield TextDelta(event.text)
                final = await stream.get_final_message()
        except anthropic.APIStatusError as exc:
            raise ProviderError(self.name, exc.message, status=exc.status_code) from exc
        except anthropic.APIConnectionError as exc:
            raise ProviderError(self.name, f"connection failed: {exc}") from exc
        except ValueError as exc:  # tool-input JSON the SDK could not parse at all
            raise ProviderError(self.name, f"unparseable streamed tool input: {exc}") from exc

        blocks: list[Block] = []
        for block in final.content:
            if block.type == "text":
                blocks.append(Text(block.text))
            elif block.type == "tool_use":
                raw = block.input
                parsed = raw if isinstance(raw, dict) else {"__invalid_json__": raw}
                blocks.append(ToolUse(block.id, block.name, parsed))
        native = [b.model_dump(mode="json", exclude_none=True) for b in final.content]
        usage = Usage(
            input_tokens=final.usage.input_tokens,
            output_tokens=final.usage.output_tokens,
            cache_read_tokens=final.usage.cache_read_input_tokens or 0,
            cache_write_tokens=final.usage.cache_creation_input_tokens or 0,
        )
        stop = _STOP.get(str(final.stop_reason), "other")
        detail = ""
        details = final.stop_details if stop == "refusal" else None
        if details is not None:
            # Only refusal details carry these; newer SDKs type stop_details as a union of every kind.
            detail = f"{getattr(details, 'category', '')}: {getattr(details, 'explanation', '')}"
        message = Message("assistant", blocks, provider=self.name, native=native)
        yield Completed(message=message, stop_reason=stop, usage=usage, detail=detail)

    async def count_tokens(self, request: ChatRequest) -> int:
        kwargs: dict[str, Any] = {"model": request.model, "messages": to_api_messages(request.messages)}
        if request.system:
            kwargs["system"] = request.system
        if request.tools:
            kwargs["tools"] = [{"name": t.name, "description": t.description, "input_schema": t.input_schema}
                               for t in request.tools]
        result = await self._client.messages.count_tokens(**kwargs)
        return int(result.input_tokens)

    async def list_models(self) -> list[ModelInfo]:
        return [ModelInfo(m.id, m.display_name) async for m in self._client.models.list()]


def create(config: ProviderConfig, api_key: str | None) -> AnthropicProvider:
    # With no stored key the SDK still finds an 'ant auth login' profile.
    client = anthropic.AsyncAnthropic(api_key=api_key) if api_key else anthropic.AsyncAnthropic()
    return AnthropicProvider(
        client,
        effort=str(config.options.get("effort", "medium")),
        fallbacks=bool(config.options.get("fallbacks", True)),
    )
