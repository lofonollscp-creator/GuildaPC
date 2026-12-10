# SPDX-License-Identifier: Apache-2.0
"""Google Gemini through the official ``google-genai`` SDK (Gemini API, API-key authentication).

Gemini attaches opaque thought signatures to the parts of its answers, sometimes on a part with empty
text, and expects them back when the conversation continues. Its own assistant turns are therefore kept
in ``Message.native`` exactly as received and replayed unchanged. Turns written by another provider (after
a fallback) carry no signature: their tool calls and results are sent as plain text, never as
function-call parts, so no signature is ever invented.
"""

from __future__ import annotations

import json
from collections.abc import AsyncIterator
from typing import Any

from google import genai
from google.genai import errors, types

from guilda_core import attachments
from guilda_core.config import ProviderConfig
from guilda_core.providers.base import estimate_tokens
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

NAME = "gemini"
# Prefix of tool-call ids made up locally when Gemini sends a call without one. They only pair a result
# with its call inside GuildaOS and are never sent back; the replayed parts stay exactly as received.
LOCAL_ID = "guilda-gemini-"

_STOP: dict[str, StopReason] = {
    "STOP": "end_turn",
    "MAX_TOKENS": "max_tokens",
    "SAFETY": "refusal",
    "RECITATION": "refusal",
    "PROHIBITED_CONTENT": "refusal",
    "BLOCKLIST": "refusal",
    "SPII": "refusal",
    "IMAGE_SAFETY": "refusal",
    "MALFORMED_FUNCTION_CALL": "error",
}


def _foreign_turn(message: Message) -> types.Content:
    """An assistant turn from another provider, as text (it has no thought signatures)."""
    lines = [message.text] if message.text else []
    for call in message.tool_uses:
        lines.append(f"[called tool {call.name} with {json.dumps(call.input, ensure_ascii=False)}]")
    return types.Content(role="model", parts=[types.Part(text="\n".join(lines) or "[no text]")])


def to_contents(messages: list[Message]) -> list[types.Content]:
    contents: list[types.Content] = []
    native_calls: dict[str, str] = {}  # tool_use id -> name, for calls Gemini itself made
    for message in messages:
        if message.role == "assistant":
            if message.provider == NAME and message.native is not None:
                contents.append(types.Content(role="model",
                                              parts=[types.Part.model_validate(p) for p in message.native]))
                native_calls.update({c.id: c.name for c in message.tool_uses})
            else:
                contents.append(_foreign_turn(message))
            continue
        parts: list[types.Part] = []
        for block in message.content:
            if isinstance(block, Text):
                parts.append(types.Part(text=block.text))
            elif isinstance(block, Attachment):
                parts.append(types.Part(text=attachments.as_text(block, images=True)))
                if block.is_image:
                    parts.append(types.Part(inline_data=types.Blob(mime_type=block.media_type, data=block.data)))
            elif isinstance(block, ToolResult):
                name = native_calls.get(block.tool_use_id)
                if name is None:
                    label = "error from tool" if block.is_error else "tool result"
                    parts.append(types.Part(text=f"[{label} {block.tool_use_id}]\n{block.content}"))
                else:
                    key = "error" if block.is_error else "output"
                    call_id = None if block.tool_use_id.startswith(LOCAL_ID) else block.tool_use_id
                    parts.append(types.Part(function_response=types.FunctionResponse(
                        id=call_id, name=name, response={key: block.content})))
        contents.append(types.Content(role="user", parts=parts or [types.Part(text="")]))
    return contents


def _config(request: ChatRequest) -> types.GenerateContentConfig:
    tools: list[Any] | None = None  # the SDK's ToolListUnion; plain Tool objects only here
    if request.tools:
        tools = [types.Tool(function_declarations=[
            types.FunctionDeclaration(name=t.name, description=t.description, parameters_json_schema=t.input_schema)
            for t in request.tools])]
    return types.GenerateContentConfig(
        system_instruction=request.system or None,
        max_output_tokens=request.max_tokens,
        tools=tools,
        # The session runs tools under its own policy; the SDK must never call Python functions itself.
        automatic_function_calling=types.AutomaticFunctionCallingConfig(disable=True),
    )


def _usage(meta: types.GenerateContentResponseUsageMetadata | None) -> Usage:
    if meta is None:
        return Usage()
    cached = meta.cached_content_token_count or 0
    prompt = (meta.prompt_token_count or 0) + (meta.tool_use_prompt_token_count or 0)
    # Thinking tokens are billed as output.
    return Usage(input_tokens=max(0, prompt - cached),
                 output_tokens=(meta.candidates_token_count or 0) + (meta.thoughts_token_count or 0),
                 cache_read_tokens=cached)


def _error(exc: errors.APIError) -> ProviderError:
    return ProviderError(NAME, exc.message or str(exc), status=exc.code if isinstance(exc.code, int) else None)


class GeminiProvider:
    name = NAME
    capabilities = Capabilities(tools=True, vision=True, streaming=True, json_mode=True)

    def __init__(self, client: genai.Client) -> None:
        self._client = client

    async def chat(self, request: ChatRequest) -> AsyncIterator[Event]:
        native: list[dict[str, Any]] = []
        text: list[str] = []
        calls: list[ToolUse] = []
        finish: str | None = None
        usage = Usage()
        try:
            stream = await self._client.aio.models.generate_content_stream(
                model=request.model, contents=to_contents(request.messages), config=_config(request))
            async for chunk in stream:
                if chunk.usage_metadata is not None:
                    usage = _usage(chunk.usage_metadata)
                if not chunk.candidates:
                    continue
                candidate = chunk.candidates[0]
                if candidate.finish_reason is not None:
                    finish = str(getattr(candidate.finish_reason, "value", candidate.finish_reason))
                for part in (candidate.content.parts if candidate.content else None) or []:
                    native.append(part.model_dump(mode="json", exclude_none=True))
                    if part.function_call is not None:
                        fc = part.function_call
                        calls.append(ToolUse(fc.id or f"{LOCAL_ID}{len(calls)}", fc.name or "", dict(fc.args or {})))
                    elif part.text and not part.thought:  # thought summaries are not part of the answer
                        text.append(part.text)
                        yield TextDelta(part.text)
        except errors.APIError as exc:
            raise _error(exc) from exc

        blocks: list[Block] = [Text("".join(text))] if text else []
        blocks.extend(calls)
        stop = _STOP.get(finish or "", "other")
        if calls and stop == "end_turn":
            stop = "tool_use"
        detail = finish if stop in ("refusal", "error") and finish else ""
        yield Completed(Message("assistant", blocks, provider=self.name, native=native),
                        stop_reason=stop, usage=usage, detail=detail)

    async def count_tokens(self, request: ChatRequest) -> int:
        try:
            counted = await self._client.aio.models.count_tokens(model=request.model,
                                                                 contents=to_contents(request.messages))
        except errors.APIError:
            return estimate_tokens(request)
        # The system prompt and tools are not part of that count: add an estimate for them.
        extra = estimate_tokens(ChatRequest(request.model, [], system=request.system, tools=request.tools))
        return (counted.total_tokens or 0) + extra

    async def list_models(self) -> list[ModelInfo]:
        models: list[ModelInfo] = []
        try:
            async for m in await self._client.aio.models.list():
                if m.name and "generateContent" in (m.supported_actions or []):
                    models.append(ModelInfo(m.name.removeprefix("models/"), m.display_name or ""))
        except errors.APIError as exc:
            raise _error(exc) from exc
        return models


def create(config: ProviderConfig, api_key: str | None) -> GeminiProvider:
    if not api_key:
        raise ProviderError(NAME, "no API key: run 'guilda key set gemini'")
    return GeminiProvider(genai.Client(api_key=api_key))
