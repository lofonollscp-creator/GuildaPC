# SPDX-License-Identifier: Apache-2.0
"""Mistral through the official ``mistralai`` SDK."""

from __future__ import annotations

from collections.abc import AsyncIterator
from typing import Any

from mistralai.client import Mistral
from mistralai.client.errors import SDKError

from guilda_core.config import ProviderConfig
from guilda_core.providers.base import estimate_tokens, parse_arguments
from guilda_core.providers.openai_compatible import to_chat_messages, to_chat_tools
from guilda_core.types import (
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

_STOP: dict[str, StopReason] = {"stop": "end_turn", "tool_calls": "tool_use", "length": "max_tokens",
                                "model_length": "max_tokens", "error": "error"}


def _text_of(content: Any) -> str:
    """Delta content is a string, or a list of chunks (text and others) on some models."""
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        return "".join(str(getattr(c, "text", "")) for c in content)
    return ""


class MistralProvider:
    name = "mistral"
    capabilities = Capabilities(tools=True, streaming=True)

    def __init__(self, client: Mistral) -> None:
        self._client = client

    async def chat(self, request: ChatRequest) -> AsyncIterator[Event]:
        params: dict[str, Any] = {
            "model": request.model,
            "messages": to_chat_messages(request.system, request.messages),
            "max_tokens": request.max_tokens,
        }
        if request.tools:
            params["tools"] = to_chat_tools(request)

        text: list[str] = []
        calls: dict[int, dict[str, Any]] = {}
        finish: str | None = None
        usage = Usage()
        try:
            stream = await self._client.chat.stream_async(**params)
            async with stream as events:
                async for event in events:
                    chunk = event.data
                    if chunk.usage is not None:
                        usage = Usage(input_tokens=chunk.usage.prompt_tokens or 0,
                                      output_tokens=chunk.usage.completion_tokens or 0)
                    if not chunk.choices:
                        continue
                    choice = chunk.choices[0]
                    piece = _text_of(choice.delta.content)
                    if piece:
                        text.append(piece)
                        yield TextDelta(piece)
                    for position, tc in enumerate(choice.delta.tool_calls or []):
                        index = tc.index if isinstance(tc.index, int) else position
                        slot = calls.setdefault(index, {"id": "", "name": "", "arguments": ""})
                        if tc.id:
                            slot["id"] = tc.id
                        slot["name"] += tc.function.name or ""
                        args = tc.function.arguments
                        slot["arguments"] = args if isinstance(args, dict) else slot["arguments"] + (args or "")
                    if choice.finish_reason:
                        finish = str(choice.finish_reason)
        except SDKError as exc:
            raise ProviderError(self.name, str(exc), status=getattr(exc, "status_code", None)) from exc

        blocks: list[Text | ToolUse | ToolResult] = [Text("".join(text))] if text else []
        for index in sorted(calls):
            slot = calls[index]
            blocks.append(ToolUse(slot["id"] or f"call_{index}", slot["name"], parse_arguments(slot["arguments"])))
        stop = _STOP.get(finish or "", "other")
        if calls and stop == "end_turn":
            stop = "tool_use"
        yield Completed(Message("assistant", blocks, provider=self.name), stop_reason=stop, usage=usage)

    async def count_tokens(self, request: ChatRequest) -> int:
        return estimate_tokens(request)

    async def list_models(self) -> list[ModelInfo]:
        try:
            listing = await self._client.models.list_async()
        except SDKError as exc:
            raise ProviderError(self.name, str(exc), status=getattr(exc, "status_code", None)) from exc
        models: list[ModelInfo] = []
        for m in listing.data or []:
            model_id = getattr(m, "id", None)  # unknown card types from newer API versions have no id
            if model_id:
                models.append(ModelInfo(str(model_id), str(getattr(m, "name", "") or "")))
        return models


def create(config: ProviderConfig, api_key: str | None) -> MistralProvider:
    if not api_key:
        raise ProviderError("mistral", "no API key: run 'guilda key set mistral'")
    return MistralProvider(Mistral(api_key=api_key))
