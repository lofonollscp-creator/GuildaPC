# SPDX-License-Identifier: Apache-2.0
"""Providers through the real SDKs, with the network replaced by recorded streams."""

from __future__ import annotations

import asyncio
from collections.abc import Callable
from typing import Any

import anthropic
import httpx2
import openai
import pytest
from mistralai.client import Mistral

from guilda_core.config import ProviderConfig
from guilda_core.providers.anthropic import FALLBACK_BETA, AnthropicProvider
from guilda_core.providers.base import available_providers, create_provider
from guilda_core.providers.mistral import MistralProvider
from guilda_core.providers.openai_compatible import OpenAICompatibleProvider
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
)

from .conftest import Recorder, sse

TOOLS = [ToolSpec("fs_list", "List a folder", {"type": "object", "properties": {"path": {"type": "string"}}})]


def collect(provider: Any, request: ChatRequest) -> list[Event]:
    async def run() -> list[Event]:
        return [e async for e in provider.chat(request)]
    return asyncio.run(run())


# ------------------------------------------------------------------------------------------ Claude

def claude_tool_turn() -> bytes:
    return sse([
        ("message_start", {"type": "message_start", "message": {
            "id": "msg_1", "type": "message", "role": "assistant", "model": "claude-sonnet-5-5", "content": [],
            "stop_reason": None, "stop_sequence": None,
            "usage": {"input_tokens": 120, "output_tokens": 1, "cache_read_input_tokens": 100,
                      "cache_creation_input_tokens": 40}}}),
        ("content_block_start", {"type": "content_block_start", "index": 0,
                                 "content_block": {"type": "thinking", "thinking": "", "signature": ""}}),
        ("content_block_delta", {"type": "content_block_delta", "index": 0,
                                 "delta": {"type": "signature_delta", "signature": "sig-abc"}}),
        ("content_block_stop", {"type": "content_block_stop", "index": 0}),
        ("content_block_start", {"type": "content_block_start", "index": 1,
                                 "content_block": {"type": "text", "text": ""}}),
        ("content_block_delta", {"type": "content_block_delta", "index": 1,
                                 "delta": {"type": "text_delta", "text": "Let me look."}}),
        ("content_block_stop", {"type": "content_block_stop", "index": 1}),
        ("content_block_start", {"type": "content_block_start", "index": 2, "content_block": {
            "type": "tool_use", "id": "toolu_1", "name": "fs_list", "input": {}}}),
        ("content_block_delta", {"type": "content_block_delta", "index": 2,
                                 "delta": {"type": "input_json_delta", "partial_json": '{"path": "Doc'}}),
        ("content_block_delta", {"type": "content_block_delta", "index": 2,
                                 "delta": {"type": "input_json_delta", "partial_json": 'uments"}'}}),
        ("content_block_stop", {"type": "content_block_stop", "index": 2}),
        ("message_delta", {"type": "message_delta", "delta": {"stop_reason": "tool_use", "stop_sequence": None},
                           "usage": {"output_tokens": 30}}),
        ("message_stop", {"type": "message_stop"}),
    ])


def claude_text_turn(text: str, stop: str = "end_turn", extra: dict[str, Any] | None = None) -> bytes:
    delta: dict[str, Any] = {"stop_reason": stop, "stop_sequence": None}
    delta.update(extra or {})
    return sse([
        ("message_start", {"type": "message_start", "message": {
            "id": "msg_2", "type": "message", "role": "assistant", "model": "claude-sonnet-5-5", "content": [],
            "stop_reason": None, "stop_sequence": None, "usage": {"input_tokens": 200, "output_tokens": 1}}}),
        ("content_block_start", {"type": "content_block_start", "index": 0,
                                 "content_block": {"type": "text", "text": ""}}),
        ("content_block_delta", {"type": "content_block_delta", "index": 0,
                                 "delta": {"type": "text_delta", "text": text}}),
        ("content_block_stop", {"type": "content_block_stop", "index": 0}),
        ("message_delta", {"type": "message_delta", "delta": delta, "usage": {"output_tokens": 5}}),
        ("message_stop", {"type": "message_stop"}),
    ])


def claude(rec: Recorder, **kwargs: Any) -> AnthropicProvider:
    client = anthropic.AsyncAnthropic(api_key="test-key", max_retries=0,
                                      http_client=anthropic.DefaultAsyncHttpxClient(transport=rec.transport))
    return AnthropicProvider(client, **kwargs)


def test_claude_request_and_stream(recorder: Callable[[list[bytes]], Recorder]) -> None:
    rec = recorder([claude_tool_turn()])
    events = collect(claude(rec), ChatRequest("claude-sonnet-5-5", [Message("user", [Text("hi")])],
                                              system="sys", tools=TOOLS))

    body = rec.json(0)
    assert body["model"] == "claude-sonnet-5-5"
    assert body["thinking"] == {"type": "adaptive"}
    assert body["output_config"] == {"effort": "medium"}
    assert body["fallbacks"] == "default"
    assert body["cache_control"] == {"type": "ephemeral"}
    assert body["tools"][0]["eager_input_streaming"] is True
    assert FALLBACK_BETA in rec.requests[0].headers["anthropic-beta"]
    assert rec.requests[0].headers["authorization"] == "Bearer test-key"

    assert [e.text for e in events if isinstance(e, TextDelta)] == ["Let me look."]
    done = events[-1]
    assert isinstance(done, Completed)
    assert done.stop_reason == "tool_use"
    assert done.message.tool_uses[0].input == {"path": "Documents"}
    assert done.usage.input_tokens == 120 and done.usage.output_tokens == 30 and done.usage.cache_read_tokens == 100
    assert done.usage.cache_write_tokens == 40


def test_claude_replays_thinking_blocks_unchanged(recorder: Callable[[list[bytes]], Recorder]) -> None:
    rec = recorder([claude_tool_turn(), claude_text_turn("Done.")])
    provider = claude(rec)
    first = collect(provider, ChatRequest("claude-sonnet-5-5", [Message("user", [Text("hi")])], tools=TOOLS))[-1]
    assert isinstance(first, Completed)
    history = [Message("user", [Text("hi")]), first.message,
               Message("user", [ToolResult("toolu_1", "file.txt")])]
    collect(provider, ChatRequest("claude-sonnet-5-5", history, tools=TOOLS))

    sent = rec.json(1)["messages"]
    assert sent[1]["content"][0] == {"type": "thinking", "thinking": "", "signature": "sig-abc"}
    assert sent[1]["content"][2]["type"] == "tool_use"
    assert sent[2]["content"][0] == {"type": "tool_result", "tool_use_id": "toolu_1", "content": "file.txt",
                                     "is_error": False}


def test_claude_refusal_and_options(recorder: Callable[[list[bytes]], Recorder]) -> None:
    rec = recorder([claude_text_turn("", stop="refusal")])
    done = collect(claude(rec, effort="low", fallbacks=False),
                   ChatRequest("claude-sonnet-5-5", [Message("user", [Text("x")])]))[-1]
    assert isinstance(done, Completed) and done.stop_reason == "refusal"
    body = rec.json(0)
    assert "fallbacks" not in body and "tools" not in body
    assert body["output_config"] == {"effort": "low"}
    with pytest.raises(ValueError, match="effort"):
        claude(rec, effort="extreme")


def test_claude_api_error_becomes_provider_error() -> None:
    def deny(_: httpx2.Request) -> httpx2.Response:
        return httpx2.Response(401, json={"type": "error", "error": {"type": "authentication_error",
                                                                     "message": "invalid x-api-key"}})
    client = anthropic.AsyncAnthropic(api_key="bad", max_retries=0, http_client=anthropic.DefaultAsyncHttpxClient(
        transport=httpx2.MockTransport(deny)))
    with pytest.raises(ProviderError) as info:
        collect(AnthropicProvider(client), ChatRequest("claude-sonnet-5-5", [Message("user", [Text("x")])]))
    assert info.value.status == 401


# ---------------------------------------------------------------------------- OpenAI-compatible

def chunk(delta: dict[str, Any] | None = None, finish: str | None = None, usage: dict[str, Any] | None = None
          ) -> dict[str, Any]:
    choices = [] if delta is None else [{"index": 0, "delta": delta, "finish_reason": finish}]
    out: dict[str, Any] = {"id": "c1", "object": "chat.completion.chunk", "created": 1, "model": "m",
                           "choices": choices}
    if usage:
        out["usage"] = usage
    return out


def openai_tool_stream() -> bytes:
    return sse([
        (None, chunk({"role": "assistant", "content": "Looking"})),
        (None, chunk({"tool_calls": [{"index": 0, "id": "call_1", "type": "function",
                                      "function": {"name": "fs_list", "arguments": '{"pa'}}]})),
        (None, chunk({"tool_calls": [{"index": 0, "function": {"arguments": 'th": "C:/"}'}}]})),
        (None, chunk({}, finish="tool_calls")),
        (None, chunk(usage={"prompt_tokens": 11, "completion_tokens": 7, "total_tokens": 18})),
        (None, "[DONE]"),
    ])


def compatible(rec: Recorder, name: str = "openai", **kwargs: Any) -> OpenAICompatibleProvider:
    client = openai.AsyncOpenAI(api_key="sk-test", base_url="https://example.invalid/v1", max_retries=0,
                                http_client=openai.DefaultAsyncHttpxClient(transport=rec.transport))
    return OpenAICompatibleProvider(name, client, **kwargs)


def test_openai_stream_with_tool_calls(recorder: Callable[[list[bytes]], Recorder]) -> None:
    rec = recorder([openai_tool_stream()])
    history = [Message("user", [Text("list C:")])]
    events = collect(compatible(rec, max_tokens_param="max_completion_tokens"),
                     ChatRequest("gpt-test", history, system="sys", tools=TOOLS, max_tokens=500))
    body = rec.json(0)
    assert body["messages"][0] == {"role": "system", "content": "sys"}
    assert body["max_completion_tokens"] == 500 and "max_tokens" not in body
    assert body["stream_options"] == {"include_usage": True}
    assert body["tools"][0]["function"]["name"] == "fs_list"
    done = events[-1]
    assert isinstance(done, Completed)
    assert done.stop_reason == "tool_use"
    assert done.message.text == "Looking"
    assert done.message.tool_uses[0].input == {"path": "C:/"}
    assert done.usage.input_tokens == 11 and done.usage.output_tokens == 7


def test_openai_cached_tokens_are_split_out(recorder: Callable[[list[bytes]], Recorder]) -> None:
    stream = sse([(None, chunk({"content": "ok"}, finish="stop")),
                  (None, chunk(usage={"prompt_tokens": 1000, "completion_tokens": 9, "total_tokens": 1009,
                                      "prompt_tokens_details": {"cached_tokens": 800}})),
                  (None, "[DONE]")])
    done = collect(compatible(recorder([stream])), ChatRequest("m", [Message("user", [Text("x")])]))[-1]
    assert isinstance(done, Completed)
    assert (done.usage.input_tokens, done.usage.cache_read_tokens, done.usage.output_tokens) == (200, 800, 9)


def test_openai_history_shape(recorder: Callable[[list[bytes]], Recorder]) -> None:
    rec = recorder([openai_tool_stream(), sse([(None, chunk({"content": "ok"}, finish="stop")), (None, "[DONE]")])])
    provider = compatible(rec, name="ollama")
    first = collect(provider, ChatRequest("llama", [Message("user", [Text("hi")])], tools=TOOLS))[-1]
    assert isinstance(first, Completed)
    history = [Message("user", [Text("hi")]), first.message, Message("user", [ToolResult("call_1", "boom", True)])]
    last = collect(provider, ChatRequest("llama", history, tools=TOOLS))[-1]
    sent = rec.json(1)["messages"]
    assert sent[1]["tool_calls"][0]["function"] == {"name": "fs_list", "arguments": '{"path": "C:/"}'}
    assert sent[2] == {"role": "tool", "tool_call_id": "call_1", "content": "ERROR: boom"}
    assert rec.json(1)["max_tokens"] == 16000
    assert isinstance(last, Completed) and last.stop_reason == "end_turn"


def test_openai_bad_arguments_are_marked_invalid(recorder: Callable[[list[bytes]], Recorder]) -> None:
    stream = sse([
        (None, chunk({"tool_calls": [{"index": 0, "id": "c", "type": "function",
                                      "function": {"name": "fs_list", "arguments": "{oops"}}]}, finish="tool_calls")),
        (None, "[DONE]"),
    ])
    done = collect(compatible(recorder([stream])), ChatRequest("m", [Message("user", [Text("x")])], tools=TOOLS))[-1]
    assert isinstance(done, Completed)
    assert "__invalid_json__" in done.message.tool_uses[0].input


# ----------------------------------------------------------------------------------------- Mistral

def test_mistral_stream(recorder: Callable[[list[bytes]], Recorder]) -> None:
    def mchunk(delta: dict[str, Any], finish: str | None = None, usage: dict[str, Any] | None = None
               ) -> dict[str, Any]:
        out: dict[str, Any] = {"id": "m1", "object": "chat.completion.chunk", "created": 1, "model": "mistral-x",
                               "choices": [{"index": 0, "delta": delta, "finish_reason": finish}]}
        if usage:
            out["usage"] = usage
        return out

    rec = recorder([sse([
        (None, mchunk({"role": "assistant", "content": "Hola"})),
        (None, mchunk({"tool_calls": [{"id": "abc123def", "function": {"name": "fs_list",
                                                                       "arguments": '{"path": "."}'}}]},
                      finish="tool_calls", usage={"prompt_tokens": 9, "completion_tokens": 4, "total_tokens": 13})),
        (None, "[DONE]"),
    ])])
    client = Mistral(api_key="test", async_client=httpx2.AsyncClient(transport=rec.transport))
    events = collect(MistralProvider(client), ChatRequest("mistral-x", [Message("user", [Text("hi")])], tools=TOOLS))
    body = rec.json(0)
    assert body["model"] == "mistral-x" and body["stream"] is True
    assert body["tools"][0]["function"]["name"] == "fs_list"
    done = events[-1]
    assert isinstance(done, Completed)
    assert done.message.text == "Hola"
    assert done.stop_reason == "tool_use"
    assert done.message.tool_uses[0].input == {"path": "."}
    assert done.usage.input_tokens == 9


# ---------------------------------------------------------------------------------------- registry

def test_all_w4_providers_are_registered() -> None:
    assert set(available_providers()) >= {"anthropic", "openai", "mistral", "openrouter", "ollama", "compatible",
                                          "gemini"}


def test_providers_that_need_a_key_say_so() -> None:
    for name in ("openai", "openrouter", "mistral", "gemini"):
        with pytest.raises(ProviderError, match="guilda key set"):
            create_provider(ProviderConfig(name, "m", 100, {"base_url": "https://x.invalid"}), None)
    with pytest.raises(ProviderError, match="base_url"):
        create_provider(ProviderConfig("compatible", "m", 100, {}), None)
    ollama = create_provider(ProviderConfig("ollama", "m", 100, {"base_url": "http://localhost:11434/v1"}), None)
    assert ollama.name == "ollama"
    with pytest.raises(KeyError, match="Unknown provider"):
        create_provider(ProviderConfig("nope", "m", 1, {}), None)
