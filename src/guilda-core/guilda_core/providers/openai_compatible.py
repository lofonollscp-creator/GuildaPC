# SPDX-License-Identifier: Apache-2.0
"""OpenAI, OpenRouter, Ollama and any OpenAI-compatible server, through the official ``openai`` SDK."""

from __future__ import annotations

import json
from collections.abc import AsyncIterator
from typing import Any

import openai

from guilda_core import attachments
from guilda_core.config import ProviderConfig
from guilda_core.providers.base import estimate_tokens, parse_arguments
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
    ToolResult,
    ToolUse,
    Usage,
)

_STOP: dict[str, StopReason] = {
    "stop": "end_turn",
    "tool_calls": "tool_use",
    "function_call": "tool_use",
    "length": "max_tokens",
    "content_filter": "refusal",
}


def to_chat_messages(system: str, messages: list[Message]) -> list[dict[str, Any]]:
    """Chat Completions shape, also used by Mistral."""
    out: list[dict[str, Any]] = [{"role": "system", "content": system}] if system else []
    for m in messages:
        if m.role == "assistant":
            entry: dict[str, Any] = {"role": "assistant", "content": m.text or None}
            if m.tool_uses:
                entry["tool_calls"] = [
                    {"id": t.id, "type": "function", "function": {"name": t.name, "arguments": json.dumps(t.input)}}
                    for t in m.tool_uses
                ]
            out.append(entry)
            continue
        # Attachments go as text; images only as a label: vision differs per model behind this API.
        text = "\n\n".join([m.text] * bool(m.text) + [attachments.as_text(b) for b in m.content
                                                     if isinstance(b, Attachment)])
        if text:
            out.append({"role": "user", "content": text})
        for b in m.content:
            if isinstance(b, ToolResult):
                content = f"ERROR: {b.content}" if b.is_error else b.content
                out.append({"role": "tool", "tool_call_id": b.tool_use_id, "content": content})
    return out


def to_chat_tools(request: ChatRequest) -> list[dict[str, Any]]:
    return [
        {"type": "function", "function": {"name": t.name, "description": t.description, "parameters": t.input_schema}}
        for t in request.tools
    ]


class OpenAICompatibleProvider:
    capabilities = Capabilities(tools=True, streaming=True)

    def __init__(self, name: str, client: openai.AsyncOpenAI, *, max_tokens_param: str = "max_tokens",
                 include_usage: bool = True) -> None:
        self.name = name
        self._client = client
        self._max_tokens_param = max_tokens_param
        self._include_usage = include_usage

    async def chat(self, request: ChatRequest) -> AsyncIterator[Event]:
        params: dict[str, Any] = {
            "model": request.model,
            "messages": to_chat_messages(request.system, request.messages),
            "stream": True,
            self._max_tokens_param: request.max_tokens,
        }
        if request.tools:
            params["tools"] = to_chat_tools(request)
        if self._include_usage:
            params["stream_options"] = {"include_usage": True}

        text: list[str] = []
        calls: dict[int, dict[str, str]] = {}
        finish: str | None = None
        usage = Usage()
        try:
            stream = await self._client.chat.completions.create(**params)
            async for chunk in stream:
                if chunk.usage is not None:
                    usage = _usage(chunk.usage)
                if not chunk.choices:
                    continue
                choice = chunk.choices[0]
                delta = choice.delta
                if delta.content:
                    text.append(delta.content)
                    yield TextDelta(delta.content)
                for tc in delta.tool_calls or []:
                    slot = calls.setdefault(tc.index, {"id": "", "name": "", "arguments": ""})
                    if tc.id:
                        slot["id"] = tc.id
                    if tc.function is not None:
                        slot["name"] += tc.function.name or ""
                        slot["arguments"] += tc.function.arguments or ""
                if choice.finish_reason:
                    finish = choice.finish_reason
        except openai.APIStatusError as exc:
            raise ProviderError(self.name, exc.message, status=exc.status_code) from exc
        except openai.APIConnectionError as exc:
            raise ProviderError(self.name, f"connection failed: {exc}") from exc

        blocks: list[Block] = [Text("".join(text))] if text else []
        for index in sorted(calls):
            slot = calls[index]
            blocks.append(ToolUse(slot["id"] or f"call_{index}", slot["name"], parse_arguments(slot["arguments"])))
        stop = _STOP.get(finish or "", "other")
        if calls and stop == "end_turn":
            stop = "tool_use"  # some compatible servers report "stop" after tool calls
        yield Completed(Message("assistant", blocks, provider=self.name), stop_reason=stop, usage=usage)

    async def count_tokens(self, request: ChatRequest) -> int:
        return estimate_tokens(request)

    async def list_models(self) -> list[ModelInfo]:
        try:
            return [ModelInfo(m.id) async for m in self._client.models.list()]
        except openai.APIStatusError as exc:
            raise ProviderError(self.name, exc.message, status=exc.status_code) from exc
        except openai.APIConnectionError as exc:
            raise ProviderError(self.name, f"connection failed: {exc}") from exc


def _usage(raw: Any) -> Usage:
    """``prompt_tokens`` includes the cached part; split it so each count has one price."""
    details = getattr(raw, "prompt_tokens_details", None)
    cached = int(getattr(details, "cached_tokens", 0) or 0)
    prompt = int(raw.prompt_tokens or 0)
    return Usage(input_tokens=max(0, prompt - cached), output_tokens=int(raw.completion_tokens or 0),
                 cache_read_tokens=cached)


def _client(api_key: str | None, base_url: str | None) -> openai.AsyncOpenAI:
    # The SDK refuses an empty key; local servers (Ollama, LM Studio) ignore it.
    return openai.AsyncOpenAI(api_key=api_key or "not-needed", base_url=base_url)


def create_openai(config: ProviderConfig, api_key: str | None) -> OpenAICompatibleProvider:
    if not api_key:
        raise ProviderError("openai", "no API key: run 'guilda key set openai'")
    return OpenAICompatibleProvider("openai", _client(api_key, config.options.get("base_url")),
                                    max_tokens_param="max_completion_tokens")


def create_openrouter(config: ProviderConfig, api_key: str | None) -> OpenAICompatibleProvider:
    if not api_key:
        raise ProviderError("openrouter", "no API key: run 'guilda key set openrouter'")
    return OpenAICompatibleProvider("openrouter", _client(api_key, str(config.options["base_url"])))


def create_ollama(config: ProviderConfig, api_key: str | None) -> OpenAICompatibleProvider:
    return OpenAICompatibleProvider("ollama", _client(api_key, str(config.options["base_url"])))


def create_compatible(config: ProviderConfig, api_key: str | None) -> OpenAICompatibleProvider:
    base_url = config.options.get("base_url")
    if not base_url:
        raise ProviderError("compatible", "set providers.compatible.base_url in core.toml (e.g. http://localhost:1234/v1)")
    return OpenAICompatibleProvider("compatible", _client(api_key, str(base_url)),
                                    include_usage=bool(config.options.get("include_usage", True)))
