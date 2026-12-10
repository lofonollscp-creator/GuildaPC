# SPDX-License-Identifier: Apache-2.0
"""Gemini through the real google-genai SDK, with the network replaced by recorded streams."""

from __future__ import annotations

import asyncio
import base64
import json
from collections.abc import Callable
from typing import Any

import httpx2
import pytest
from google import genai
from google.genai import types

from guilda_core.providers.gemini import LOCAL_ID, GeminiProvider
from guilda_core.types import (
    ChatRequest,
    Completed,
    Event,
    Message,
    ProviderError,
    Text,
    TextDelta,
    ToolResult,
    ToolSpec,
    ToolUse,
)

from .conftest import Recorder, sse

TOOLS = [ToolSpec("fs_list", "List a folder", {"type": "object", "properties": {"path": {"type": "string"}}})]
SIG1 = base64.b64encode(b"sig-1").decode()
SIG2 = base64.b64encode(b"sig-2").decode()


def gemini(transport: httpx2.MockTransport) -> GeminiProvider:
    client = genai.Client(api_key="g-test", http_options=types.HttpOptions(
        httpx_async_client=httpx2.AsyncClient(transport=transport)))
    return GeminiProvider(client)


def collect(provider: GeminiProvider, request: ChatRequest) -> list[Event]:
    async def run() -> list[Event]:
        return [e async for e in provider.chat(request)]
    return asyncio.run(run())


def tool_turn(call_id: str | None = "fc_1") -> bytes:
    call: dict[str, Any] = {"name": "fs_list", "args": {"path": "C:/"}}
    if call_id:
        call["id"] = call_id
    return sse([
        (None, {"candidates": [{"content": {"role": "model", "parts": [
            {"text": "Let me look. ", "thoughtSignature": SIG1}]}}]}),
        (None, {"candidates": [{"content": {"role": "model", "parts": [
            {"text": "", "thoughtSignature": SIG2},
            {"functionCall": call}]}, "finishReason": "STOP"}],
            "usageMetadata": {"promptTokenCount": 120, "cachedContentTokenCount": 100,
                              "candidatesTokenCount": 7, "thoughtsTokenCount": 30}}),
    ])


def text_turn(text: str = "Done.", finish: str = "STOP") -> bytes:
    return sse([(None, {"candidates": [{"content": {"role": "model", "parts": [{"text": text}]},
                                        "finishReason": finish}],
                        "usageMetadata": {"promptTokenCount": 5, "candidatesTokenCount": 2}})])


def test_gemini_request_and_stream(recorder: Callable[[list[bytes]], Recorder]) -> None:
    rec = recorder([tool_turn()])
    events = collect(gemini(rec.transport),
                     ChatRequest("gemini-test", [Message("user", [Text("list C:")])], system="sys", tools=TOOLS,
                                 max_tokens=500))
    request = rec.requests[0]
    assert str(request.url).endswith("/models/gemini-test:streamGenerateContent?alt=sse")
    assert request.headers["x-goog-api-key"] == "g-test"
    body = rec.json(0)
    assert body["systemInstruction"]["parts"][0]["text"] == "sys"
    assert body["generationConfig"]["maxOutputTokens"] == 500
    assert body["tools"][0]["functionDeclarations"][0]["name"] == "fs_list"
    assert [e.text for e in events if isinstance(e, TextDelta)] == ["Let me look. "]
    done = events[-1]
    assert isinstance(done, Completed)
    assert done.stop_reason == "tool_use"  # Gemini says STOP even when it calls a function
    assert done.message.tool_uses == [ToolUse("fc_1", "fs_list", {"path": "C:/"})]
    # Cached tokens are split out; thinking tokens are billed as output.
    assert (done.usage.input_tokens, done.usage.cache_read_tokens, done.usage.output_tokens) == (20, 100, 37)


def test_gemini_replays_its_parts_unchanged(recorder: Callable[[list[bytes]], Recorder]) -> None:
    rec = recorder([tool_turn(), text_turn()])
    provider = gemini(rec.transport)
    first = collect(provider, ChatRequest("g", [Message("user", [Text("hi")])], tools=TOOLS))[-1]
    assert isinstance(first, Completed)
    history = [Message("user", [Text("hi")]), first.message, Message("user", [ToolResult("fc_1", "a\nb")])]
    collect(provider, ChatRequest("g", history, tools=TOOLS))
    model_turn, results = rec.json(1)["contents"][1:3]
    assert model_turn["role"] == "model"
    # Every part comes back as received, signatures included, even the one with empty text.
    assert [p.get("thoughtSignature") or p.get("thought_signature") for p in model_turn["parts"]] == [SIG1, SIG2, None]
    assert model_turn["parts"][2]["functionCall"] == {"id": "fc_1", "name": "fs_list", "args": {"path": "C:/"}}
    assert results["parts"][0]["functionResponse"] == {"id": "fc_1", "name": "fs_list", "response": {"output": "a\nb"}}


def test_gemini_local_ids_are_never_sent(recorder: Callable[[list[bytes]], Recorder]) -> None:
    rec = recorder([tool_turn(call_id=None), text_turn()])
    provider = gemini(rec.transport)
    first = collect(provider, ChatRequest("g", [Message("user", [Text("hi")])], tools=TOOLS))[-1]
    assert isinstance(first, Completed)
    call = first.message.tool_uses[0]
    assert call.id.startswith(LOCAL_ID)
    history = [Message("user", [Text("hi")]), first.message, Message("user", [ToolResult(call.id, "x", True)])]
    collect(provider, ChatRequest("g", history, tools=TOOLS))
    sent = rec.json(1)["contents"]
    assert "id" not in sent[1]["parts"][2]["functionCall"]
    assert sent[2]["parts"][0]["functionResponse"] == {"name": "fs_list", "response": {"error": "x"}}


def test_gemini_turns_another_providers_tools_into_text(recorder: Callable[[list[bytes]], Recorder]) -> None:
    rec = recorder([text_turn()])
    foreign = Message("assistant", [Text("Checking."), ToolUse("toolu_1", "fs_list", {"path": "C:/"})],
                      provider="anthropic", native=[{"type": "thinking", "signature": "s"}])
    history = [Message("user", [Text("hi")]), foreign, Message("user", [ToolResult("toolu_1", "files")])]
    collect(gemini(rec.transport), ChatRequest("g", history, tools=TOOLS))
    sent = rec.json(0)["contents"]
    assert sent[1] == {"role": "model", "parts": [{"text": 'Checking.\n[called tool fs_list with {"path": "C:/"}]'}]}
    assert sent[2] == {"role": "user", "parts": [{"text": "[tool result toolu_1]\nfiles"}]}
    assert "functionCall" not in json.dumps(sent) and "thinking" not in json.dumps(sent)


@pytest.mark.parametrize(("finish", "stop"), [("SAFETY", "refusal"), ("MAX_TOKENS", "max_tokens"),
                                              ("MALFORMED_FUNCTION_CALL", "error")])
def test_gemini_finish_reasons(recorder: Callable[[list[bytes]], Recorder], finish: str, stop: str) -> None:
    done = collect(gemini(recorder([text_turn("x", finish)]).transport),
                   ChatRequest("g", [Message("user", [Text("x")])]))[-1]
    assert isinstance(done, Completed)
    assert done.stop_reason == stop


def test_gemini_api_error_becomes_provider_error() -> None:
    def handler(_: httpx2.Request) -> httpx2.Response:
        return httpx2.Response(429, json={"error": {"code": 429, "message": "quota", "status": "RESOURCE_EXHAUSTED"}})
    with pytest.raises(ProviderError) as info:
        collect(gemini(httpx2.MockTransport(handler)), ChatRequest("g", [Message("user", [Text("x")])]))
    assert info.value.status == 429 and info.value.provider == "gemini"
