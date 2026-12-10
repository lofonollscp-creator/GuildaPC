# SPDX-License-Identifier: Apache-2.0
"""JSON-RPC 2.0 framing for the UI protocol (ADR-0003, ADR-0014).

One message per line: compact UTF-8 JSON followed by ``\\n`` (JSON text never holds a raw newline, so
no length prefix is needed and every language can read it with a line reader). Lines are capped at
``MAX_LINE_BYTES``; a longer line closes the connection, since the reader cannot resynchronise safely.
"""

from __future__ import annotations

import asyncio
import contextlib
import json
import threading
from collections.abc import Awaitable, Callable
from typing import Any, Protocol

PROTOCOL_VERSION = 1
MAX_LINE_BYTES = 1024 * 1024

# Standard JSON-RPC errors.
PARSE_ERROR = -32700
INVALID_REQUEST = -32600
METHOD_NOT_FOUND = -32601
INVALID_PARAMS = -32602
INTERNAL_ERROR = -32603
# GuildaOS errors (the -32000..-32099 range is reserved for implementations).
UNKNOWN_SESSION = -32001
BUSY = -32002
PROVIDER_ERROR = -32003
PRIVSVC_ERROR = -32004
NOT_FOUND = -32005
NOT_INITIALIZED = -32006
UNSUPPORTED_PROTOCOL = -32007
ATTACHMENT_REFUSED = -32008


class RpcError(Exception):
    def __init__(self, code: int, message: str, data: Any = None) -> None:
        super().__init__(message)
        self.code = code
        self.message = message
        self.data = data

    def to_json(self) -> dict[str, Any]:
        error: dict[str, Any] = {"code": self.code, "message": self.message}
        if self.data is not None:
            error["data"] = self.data
        return error


class LineTooLong(Exception):
    pass


def encode(message: dict[str, Any]) -> bytes:
    line = json.dumps(message, ensure_ascii=False, separators=(",", ":")).encode("utf-8") + b"\n"
    if len(line) > MAX_LINE_BYTES:
        raise LineTooLong(f"message of {len(line)} bytes is over the {MAX_LINE_BYTES}-byte limit")
    return line


def response(request_id: Any, result: Any) -> dict[str, Any]:
    return {"jsonrpc": "2.0", "id": request_id, "result": result}


def error_response(request_id: Any, error: RpcError) -> dict[str, Any]:
    return {"jsonrpc": "2.0", "id": request_id, "error": error.to_json()}


def notification(method: str, params: dict[str, Any]) -> dict[str, Any]:
    return {"jsonrpc": "2.0", "method": method, "params": params}


def parse_request(line: bytes) -> tuple[Any, str, dict[str, Any]]:
    """(id, method, params) of one line; id is None for a notification. Raises RpcError with the id
    already known where possible (in ``data``) so the caller can answer the right request."""
    try:
        message = json.loads(line.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError) as exc:
        raise RpcError(PARSE_ERROR, f"not valid JSON: {exc}") from exc
    if not isinstance(message, dict):
        raise RpcError(INVALID_REQUEST, "a request must be a JSON object (batches are not supported)")
    request_id = message.get("id")
    bad_id = request_id is not None and (isinstance(request_id, bool) or not isinstance(request_id, int | str))
    if bad_id:
        raise RpcError(INVALID_REQUEST, "id must be a string or an integer")
    if message.get("jsonrpc") != "2.0" or not isinstance(message.get("method"), str):
        raise RpcError(INVALID_REQUEST, "expected jsonrpc '2.0' and a method name", data={"id": request_id})
    params = message.get("params", {})
    if not isinstance(params, dict):
        raise RpcError(INVALID_PARAMS, "params must be an object", data={"id": request_id})
    return request_id, message["method"], params


class Channel(Protocol):
    """A connection to one client: read one line, write bytes, close."""

    async def readline(self) -> bytes: ...  # b"" at end of stream; raises LineTooLong

    async def write(self, data: bytes) -> None: ...

    async def close(self) -> None: ...


class StreamChannel:
    """A Channel over asyncio streams (stdio, Unix sockets, tests)."""

    def __init__(self, reader: asyncio.StreamReader, writer: asyncio.StreamWriter | None,
                 write: Callable[[bytes], Awaitable[None]] | None = None) -> None:
        self._reader = reader
        self._writer = writer
        self._write = write

    async def readline(self) -> bytes:
        try:
            return await self._reader.readuntil(b"\n")
        except asyncio.IncompleteReadError as exc:
            return exc.partial  # last line without newline, or b"" at the end
        except asyncio.LimitOverrunError as exc:
            raise LineTooLong("line over the limit") from exc

    async def write(self, data: bytes) -> None:
        if self._write is not None:
            await self._write(data)
            return
        assert self._writer is not None
        self._writer.write(data)
        await self._writer.drain()

    async def close(self) -> None:
        if self._writer is not None:
            self._writer.close()


async def off_loop[T](fn: Callable[..., T], *args: Any) -> T:
    """Run a blocking call in its own daemon thread. Unlike ``asyncio.to_thread`` a call that never returns
    (a read on stdin) cannot keep the process alive at exit, since ``asyncio.run`` waits for its executor."""
    loop = asyncio.get_running_loop()
    future: asyncio.Future[T] = loop.create_future()

    def settle(value: Any, error: BaseException | None) -> None:
        if future.done():
            return
        if error is not None:
            future.set_exception(error)
        else:
            future.set_result(value)

    def run() -> None:
        try:
            value, error = fn(*args), None
        except BaseException as exc:
            value, error = None, exc
        with contextlib.suppress(RuntimeError):  # the loop is already closed: nobody is waiting
            loop.call_soon_threadsafe(settle, value, error)

    threading.Thread(target=run, daemon=True, name="guilda-io").start()
    return await future


class BlockingChannel:
    """A Channel over blocking ``read(n)``/``write(data)``/``close()`` calls (the Windows pipe), each run in a
    worker thread. ``read`` returns b"" at the end of the stream."""

    def __init__(self, read: Callable[[int], bytes], write: Callable[[bytes], None], close: Callable[[], None],
                 chunk: int = 65536) -> None:
        self._read = read
        self._write = write
        self._close = close
        self._chunk = chunk
        self._buffer = bytearray()
        self._closed = False

    async def readline(self) -> bytes:
        while True:
            end = self._buffer.find(b"\n")
            if end >= 0:
                line = bytes(self._buffer[: end + 1])
                del self._buffer[: end + 1]
                return line
            if len(self._buffer) >= MAX_LINE_BYTES:
                raise LineTooLong("line over the limit")
            chunk = await off_loop(self._read, self._chunk)
            if not chunk:
                line = bytes(self._buffer)
                self._buffer.clear()
                return line
            self._buffer += chunk

    async def write(self, data: bytes) -> None:
        await off_loop(self._write, data)

    async def close(self) -> None:
        if not self._closed:
            self._closed = True
            self._close()
