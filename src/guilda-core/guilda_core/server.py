# SPDX-License-Identifier: Apache-2.0
"""guilda-core daemon (W6, ADR-0003, ADR-0014): sessions for the UIs over JSON-RPC 2.0.

One process per user. Each connection owns the sessions it opens; approvals for a session go only to that
connection, and when it closes its turns are cancelled and its pending approvals count as rejected.
Protocol reference: ``src/guilda-core/protocol/README.md`` and ``guilda-core.schema.json``.
"""

from __future__ import annotations

import argparse
import asyncio
import contextlib
import logging
import sys
import uuid
from collections.abc import Awaitable, Callable
from dataclasses import dataclass, field
from datetime import UTC, datetime
from typing import Any

from guilda_core import __version__, attachments
from guilda_core.history import HistoryStore, display_messages, new_id
from guilda_core.policy import Approver
from guilda_core.privsvc import PrivSvcClient, PrivSvcError
from guilda_core.rpc import (
    ATTACHMENT_REFUSED,
    BUSY,
    INTERNAL_ERROR,
    INVALID_PARAMS,
    METHOD_NOT_FOUND,
    NOT_FOUND,
    NOT_INITIALIZED,
    PRIVSVC_ERROR,
    PROTOCOL_VERSION,
    PROVIDER_ERROR,
    UNKNOWN_SESSION,
    UNSUPPORTED_PROTOCOL,
    Channel,
    LineTooLong,
    RpcError,
    encode,
    error_response,
    notification,
    parse_request,
    response,
)
from guilda_core.session import Session
from guilda_core.tools.base import Tool
from guilda_core.types import (
    Attachment,
    Completed,
    ProviderError,
    ProviderSwitched,
    TextDelta,
    ToolFinished,
    ToolStarted,
    Usage,
)
from guilda_core.undo import UndoJournal

log = logging.getLogger("guilda_core.server")

APPROVAL_TIMEOUT_S = 300.0
TOOL_OUTPUT_CHARS = 4000
MAX_TEXT_CHARS = 100_000
MAX_SESSIONS_PER_CONNECTION = 16

# (provider, model, approver) -> Session. Raises ProviderError when the provider cannot be opened.
SessionFactory = Callable[[str | None, str | None, Approver], Session]
CostFormatter = Callable[[Session], str]


@dataclass
class Hub:
    """What every connection shares: how to make sessions and where history and undo live."""

    factory: SessionFactory
    describe: Callable[[], dict[str, Any]]
    history: HistoryStore | None = None
    history_enabled: bool = True
    undo: UndoJournal = field(default_factory=UndoJournal)
    privsvc: PrivSvcClient | None = None
    cost: CostFormatter = lambda _: ""
    approval_timeout: float = APPROVAL_TIMEOUT_S
    stopping: asyncio.Event = field(default_factory=asyncio.Event)


@dataclass
class SessionState:
    id: str
    session: Session | None = None
    conversation_id: str | None = None
    created: str | None = None
    save: bool = True
    turn_id: str | None = None
    turn: asyncio.Task[None] | None = None
    reading: bool = False  # attachments of the next turn are being read

    @property
    def busy(self) -> bool:
        return self.turn is not None or self.reading


@dataclass
class Deferred:
    """A result whose follow-up starts only after the response is written (so a turn's notifications
    never arrive before the response that names the turn)."""

    result: dict[str, Any]
    start: Callable[[], None]


def _short_id() -> str:
    return uuid.uuid4().hex[:16]


def _string(params: dict[str, Any], name: str, *, required: bool = True, limit: int = 256) -> str | None:
    value = params.get(name)
    if value is None:
        if required:
            raise RpcError(INVALID_PARAMS, f"'{name}' is required")
        return None
    if not isinstance(value, str) or not value or len(value) > limit:
        raise RpcError(INVALID_PARAMS, f"'{name}' must be a non-empty string of at most {limit} characters")
    return value


FEATURES = ("attachments",)  # protocol 1.1 additions, announced by initialize


def _attachment_paths(params: dict[str, Any]) -> list[str]:
    raw = params.get("attachments", [])
    if not isinstance(raw, list) or len(raw) > attachments.MAX_FILES:
        raise RpcError(INVALID_PARAMS, f"'attachments' must be a list of at most {attachments.MAX_FILES} items")
    paths: list[str] = []
    for item in raw:
        if not isinstance(item, dict) or set(item) != {"path"}:
            raise RpcError(INVALID_PARAMS, "each attachment must be an object with only a 'path'")
        path = _string(item, "path", limit=attachments.MAX_PATH_CHARS)
        paths.append(str(path))
    return paths


def _bool(params: dict[str, Any], name: str, default: bool) -> bool:
    value = params.get(name, default)
    if not isinstance(value, bool):
        raise RpcError(INVALID_PARAMS, f"'{name}' must be true or false")
    return value


def _only(params: dict[str, Any], *allowed: str) -> None:
    extra = sorted(set(params) - set(allowed))
    if extra:
        raise RpcError(INVALID_PARAMS, f"unknown parameter(s): {', '.join(extra)}")


def _usage(after: Usage, before: Usage) -> dict[str, int]:
    return {"input": after.input_tokens - before.input_tokens,
            "output": after.output_tokens - before.output_tokens,
            "cache_read": after.cache_read_tokens - before.cache_read_tokens,
            "cache_write": after.cache_write_tokens - before.cache_write_tokens}


class Connection:
    def __init__(self, hub: Hub, channel: Channel) -> None:
        self.hub = hub
        self.channel = channel
        self.initialized = False
        self.sessions: dict[str, SessionState] = {}
        self.approvals: dict[str, asyncio.Future[bool]] = {}
        self._write_lock = asyncio.Lock()
        self._requests: set[asyncio.Task[None]] = set()
        self._methods: dict[str, Callable[[dict[str, Any]], Awaitable[dict[str, Any] | Deferred]]] = {
            "initialize": self.initialize,
            "session.open": self.session_open,
            "session.close": self.session_close,
            "session.send": self.session_send,
            "turn.cancel": self.turn_cancel,
            "approval.respond": self.approval_respond,
            "history.list": self.history_list,
            "history.delete": self.history_delete,
            "undo.list": self.undo_list,
            "undo.apply": self.undo_apply,
            "shutdown": self.shutdown,
        }

    # ------------------------------------------------------------------ transport

    async def send(self, message: dict[str, Any]) -> None:
        async with self._write_lock:
            await self.channel.write(encode(message))

    async def notify(self, method: str, params: dict[str, Any]) -> None:
        with contextlib.suppress(OSError, ConnectionError):
            await self.send(notification(method, params))

    async def run(self) -> None:
        try:
            while True:
                try:
                    line = await self.channel.readline()
                except LineTooLong:
                    log.warning("closing a connection that sent a line over the limit")
                    return
                if not line:
                    return
                if not line.strip():
                    continue
                task = asyncio.create_task(self._handle(line))
                self._requests.add(task)
                task.add_done_callback(self._requests.discard)
        except (OSError, ConnectionError):
            return
        finally:
            await self._closed()

    async def _closed(self) -> None:
        for future in self.approvals.values():
            if not future.done():
                future.set_result(False)
        tasks = [s.turn for s in self.sessions.values() if s.turn is not None] + list(self._requests)
        for task in tasks:
            task.cancel()
        await asyncio.gather(*tasks, return_exceptions=True)
        with contextlib.suppress(OSError, ConnectionError):
            await self.channel.close()

    async def _handle(self, line: bytes) -> None:
        request_id: Any = None
        try:
            request_id, method, params = parse_request(line)
            handler = self._methods.get(method)
            if handler is None:
                raise RpcError(METHOD_NOT_FOUND, f"unknown method '{method}'")
            if not self.initialized and method != "initialize":
                raise RpcError(NOT_INITIALIZED, "call initialize first")
            result = await handler(params)
        except RpcError as exc:
            if request_id is None and isinstance(exc.data, dict):
                request_id = exc.data.get("id")
                exc.data = None
            await self._reply(error_response(request_id, exc), request_id)
            return
        except Exception as exc:  # a bug must not take the daemon down with it
            log.exception("internal error")
            await self._reply(error_response(request_id, RpcError(INTERNAL_ERROR, f"internal error: {exc}")),
                              request_id)
            return
        if isinstance(result, Deferred):
            await self._reply(response(request_id, result.result), request_id)
            result.start()
        else:
            await self._reply(response(request_id, result), request_id)

    async def _reply(self, message: dict[str, Any], request_id: Any) -> None:
        # Notifications (no id) get no answer, not even an error (JSON-RPC 2.0, section 4.1),
        # except a parse error, which has no id to begin with.
        if request_id is None and message.get("error", {}).get("code") not in (-32700, -32600):
            return
        with contextlib.suppress(OSError, ConnectionError):
            await self.send(message)

    # ------------------------------------------------------------------ methods

    async def initialize(self, params: dict[str, Any]) -> dict[str, Any]:
        _only(params, "protocol", "client")
        protocol = params.get("protocol")
        if protocol != PROTOCOL_VERSION:
            raise RpcError(UNSUPPORTED_PROTOCOL, f"this core speaks protocol {PROTOCOL_VERSION}, not {protocol!r}",
                           data={"supported": [PROTOCOL_VERSION]})
        client = params.get("client", {})
        if not isinstance(client, dict):
            raise RpcError(INVALID_PARAMS, "'client' must be an object")
        self.initialized = True
        history = self.hub.history
        return {
            "protocol": PROTOCOL_VERSION,
            "core_version": __version__,
            "features": list(FEATURES),
            "history": {"enabled": self.hub.history_enabled and history is not None,
                        "encrypted": bool(history and history.encrypted)},
            **self.hub.describe(),
        }

    def _state(self, params: dict[str, Any]) -> SessionState:
        session_id = _string(params, "session_id")
        state = self.sessions.get(str(session_id))
        if state is None or state.session is None:
            raise RpcError(UNKNOWN_SESSION, f"no session '{session_id}' on this connection")
        return state

    async def session_open(self, params: dict[str, Any]) -> dict[str, Any]:
        _only(params, "provider", "model", "conversation_id", "save")
        provider = _string(params, "provider", required=False, limit=64)
        model = _string(params, "model", required=False)
        conversation_id = _string(params, "conversation_id", required=False, limit=64)
        save = _bool(params, "save", True) and self.hub.history_enabled and self.hub.history is not None
        if len(self.sessions) >= MAX_SESSIONS_PER_CONNECTION:
            raise RpcError(BUSY, f"at most {MAX_SESSIONS_PER_CONNECTION} open sessions per connection")
        record: dict[str, Any] | None = None
        if conversation_id is not None:
            if self.hub.history is None:
                raise RpcError(NOT_FOUND, "history is off")
            try:
                record = self.hub.history.load(conversation_id)
                messages = self.hub.history.messages(conversation_id)
            except (KeyError, ValueError, OSError) as exc:
                raise RpcError(NOT_FOUND, str(exc).strip("'\"")) from exc
        state = SessionState(id=_short_id(), save=save)
        try:
            session = self.hub.factory(provider, model, self._approver(state))
        except ProviderError as exc:
            raise RpcError(PROVIDER_ERROR, str(exc)) from exc
        state.session = session
        shown: list[dict[str, Any]] = []
        if record is not None:
            session.history = messages
            state.conversation_id = conversation_id
            state.created = str(record["created"])
            shown = display_messages(messages)
        self.sessions[state.id] = state
        return {"session_id": state.id, "conversation_id": state.conversation_id, "provider": session.provider.name,
                "model": session.model, "saved": save, "notices": list(session.notices), "messages": shown}

    async def session_close(self, params: dict[str, Any]) -> dict[str, Any]:
        _only(params, "session_id")
        state = self._state(params)
        if state.turn is not None:
            state.turn.cancel()
            await asyncio.gather(state.turn, return_exceptions=True)
        del self.sessions[state.id]
        return {}

    async def session_send(self, params: dict[str, Any]) -> Deferred:
        _only(params, "session_id", "text", "attachments")
        text = _string(params, "text", limit=MAX_TEXT_CHARS)  # params first, then whether the session exists
        paths = _attachment_paths(params)
        state = self._state(params)
        if state.busy:
            raise RpcError(BUSY, "this session is still answering; wait for turn.completed or cancel it")
        state.reading = True
        try:
            files = await asyncio.to_thread(attachments.load, paths) if paths else []
        except attachments.AttachmentError as exc:
            raise RpcError(ATTACHMENT_REFUSED, str(exc), data={"path": exc.path, "reason": exc.reason}) from None
        finally:
            state.reading = False
        if self.sessions.get(state.id) is not state:  # closed while the files were read
            raise RpcError(UNKNOWN_SESSION, f"session '{state.id}' was closed")
        turn_id = _short_id()
        state.turn_id = turn_id

        def start() -> None:
            state.turn = asyncio.create_task(self._turn(state, turn_id, str(text), files))

        return Deferred({"turn_id": turn_id}, start)

    async def turn_cancel(self, params: dict[str, Any]) -> dict[str, Any]:
        _only(params, "turn_id")
        turn_id = _string(params, "turn_id")
        for state in self.sessions.values():
            if state.turn is not None and state.turn_id == turn_id:
                state.turn.cancel()
                await asyncio.gather(state.turn, return_exceptions=True)
                return {"cancelled": True}
        return {"cancelled": False}

    async def approval_respond(self, params: dict[str, Any]) -> dict[str, Any]:
        _only(params, "approval_id", "approved")
        approval_id = _string(params, "approval_id")
        if not isinstance(params.get("approved"), bool):
            raise RpcError(INVALID_PARAMS, "'approved' must be true or false")
        future = self.approvals.get(str(approval_id))
        if future is None or future.done():
            raise RpcError(NOT_FOUND, f"no pending approval '{approval_id}' (answered, expired or cancelled)")
        future.set_result(params["approved"])
        return {}

    async def history_list(self, params: dict[str, Any]) -> dict[str, Any]:
        _only(params)
        if self.hub.history is None:
            return {"conversations": []}
        return {"conversations": await asyncio.to_thread(self.hub.history.list)}

    async def history_delete(self, params: dict[str, Any]) -> dict[str, Any]:
        _only(params, "conversation_id", "all")
        store = self.hub.history
        conversation_id = _string(params, "conversation_id", required=False, limit=64)
        everything = _bool(params, "all", False)
        if (conversation_id is None) == (not everything):
            raise RpcError(INVALID_PARAMS, "pass either 'conversation_id' or 'all': true")
        if store is None:
            return {"deleted": 0}
        if everything:
            return {"deleted": await asyncio.to_thread(store.delete_all)}
        try:
            deleted = store.delete(str(conversation_id))
        except KeyError:
            deleted = False
        if not deleted:
            raise RpcError(NOT_FOUND, f"no conversation '{conversation_id}'")
        # A session still writing to it would bring it back: stop saving those.
        for state in self.sessions.values():
            if state.conversation_id == conversation_id:
                state.save = False
        return {"deleted": 1}

    def _scope(self, params: dict[str, Any]) -> str:
        scope = params.get("scope")
        if scope not in ("user", "system"):
            raise RpcError(INVALID_PARAMS, "'scope' must be 'user' or 'system'")
        return str(scope)

    def _privsvc(self) -> PrivSvcClient:
        if self.hub.privsvc is None:
            raise RpcError(PRIVSVC_ERROR, "GuildaPrivSvc is not available")
        return self.hub.privsvc

    async def undo_list(self, params: dict[str, Any]) -> dict[str, Any]:
        _only(params, "scope")
        if self._scope(params) == "user":
            raw = await asyncio.to_thread(self.hub.undo.entries)
            entries = [{"id": e["id"], "status": "undone" if e["undone"] else "applied", "at": e["createdUtc"],
                        "summary": f"{e['tool']}: {e['path']}"} for e in reversed(raw)]
            return {"entries": entries}
        try:
            raw = await asyncio.to_thread(self._privsvc().journal)
        except PrivSvcError as exc:
            raise RpcError(PRIVSVC_ERROR, exc.message, data={"code": exc.code}) from exc
        return {"entries": [{"id": e["id"], "status": e["status"], "at": e["at"], "summary": e["summary"]}
                            for e in raw]}

    async def undo_apply(self, params: dict[str, Any]) -> dict[str, Any]:
        _only(params, "scope", "id")
        scope = self._scope(params)
        entry_id = _string(params, "id", required=False, limit=128)
        if scope == "user":
            try:
                entry = await asyncio.to_thread(self.hub.undo.undo, entry_id)
            except LookupError as exc:
                raise RpcError(NOT_FOUND, str(exc)) from exc
            return {"id": entry["id"], "summary": f"restored {entry['path']}"}
        client = self._privsvc()
        try:
            if entry_id is None:
                entries = await asyncio.to_thread(client.journal)
                entry_id = next((e["id"] for e in entries if e["status"] == "applied"), None)
                if entry_id is None:
                    raise RpcError(NOT_FOUND, "Nothing to undo.")
            # Blocks until the user answers the service's own Windows dialog (or it times out).
            await asyncio.to_thread(client.undo, entry_id)
        except PrivSvcError as exc:
            raise RpcError(PRIVSVC_ERROR, exc.message, data={"code": exc.code}) from exc
        return {"id": entry_id, "summary": "undone"}

    async def shutdown(self, params: dict[str, Any]) -> dict[str, Any]:
        _only(params)
        self.hub.stopping.set()
        return {}

    # ------------------------------------------------------------------ turns and approvals

    def _approver(self, state: SessionState) -> Approver:
        async def approve(tool: Tool, args: dict[str, object], reason: str) -> bool:
            approval_id = _short_id()
            future: asyncio.Future[bool] = asyncio.get_running_loop().create_future()
            self.approvals[approval_id] = future
            outcome = "cancelled"
            try:
                await self.notify("approval.requested", {
                    "approval_id": approval_id, "turn_id": state.turn_id, "session_id": state.id,
                    "tool": tool.name, "tier": tool.tier.name, "input": args, "reason": reason,
                    "timeout_s": self.hub.approval_timeout})
                try:
                    approved = await asyncio.wait_for(future, self.hub.approval_timeout)
                    outcome = "approved" if approved else "rejected"
                except TimeoutError:
                    approved = False
                    outcome = "expired"
                return approved
            finally:
                self.approvals.pop(approval_id, None)
                await self.notify("approval.closed", {"approval_id": approval_id, "outcome": outcome})
        return approve

    async def _turn(self, state: SessionState, turn_id: str, text: str, files: list[Attachment]) -> None:
        session = state.session
        assert session is not None
        before = Usage(**vars(session.usage))
        last: Completed | None = None
        base = {"turn_id": turn_id, "session_id": state.id}
        try:
            async for event in session.send(text, files):
                if isinstance(event, TextDelta):
                    await self.notify("turn.text", {**base, "text": event.text})
                elif isinstance(event, ProviderSwitched):
                    await self.notify("turn.provider_switched", {
                        **base, "from": event.from_provider, "to": event.to_provider, "model": event.to_model,
                        "reason": event.reason})
                elif isinstance(event, ToolStarted):
                    await self.notify("turn.tool_started", {
                        **base, "call_id": event.call.id, "name": event.call.name, "input": event.call.input,
                        "decision": event.decision})
                elif isinstance(event, ToolFinished):
                    await self.notify("turn.tool_finished", {
                        **base, "call_id": event.call.id, "is_error": event.result.is_error,
                        "content": event.result.content[:TOOL_OUTPUT_CHARS]})
                elif isinstance(event, Completed):
                    last = event
            saved = await self._save(state)
            stop = last.stop_reason if last else "other"
            await self.notify("turn.completed", {
                **base, "stop_reason": stop, "detail": last.detail if last else "",
                "provider": session.provider.name, "model": session.model,
                "usage": _usage(session.usage, before), "cost": self.hub.cost(session),
                "conversation_id": state.conversation_id if saved else None})
        except asyncio.CancelledError:
            await self.notify("turn.failed", {**base, "code": "cancelled", "message": "cancelled"})
        except ProviderError as exc:
            await self.notify("turn.failed", {**base, "code": "provider", "message": str(exc)})
        except Exception as exc:
            log.exception("turn failed")
            await self.notify("turn.failed", {**base, "code": "internal", "message": f"{type(exc).__name__}: {exc}"})
        finally:
            state.turn = None
            state.turn_id = None

    async def _save(self, state: SessionState) -> bool:
        store = self.hub.history
        session = state.session
        if not state.save or store is None or session is None or not session.history:
            return False
        if state.conversation_id is None:
            state.conversation_id = new_id()
            state.created = datetime.now(UTC).isoformat()
        try:
            await asyncio.to_thread(store.save, state.conversation_id, list(session.history),
                                    provider=session.provider.name, model=session.model, created=state.created)
        except OSError:
            log.exception("could not save the conversation")
            return False
        return True


# ---------------------------------------------------------------------------- serving


async def serve_channel(hub: Hub, channel: Channel) -> None:
    await Connection(hub, channel).run()


def build_hub() -> Hub:
    """The real hub: configuration, providers, history and GuildaPrivSvc of this user."""
    from guilda_core.app import create_session
    from guilda_core.config import load_config
    from guilda_core.pricing import format_spend
    from guilda_core.providers.base import available_providers

    config = load_config()
    privsvc = PrivSvcClient(origin="guilda ui")

    def factory(provider: str | None, model: str | None, approver: Approver) -> Session:
        return create_session(load_config(), provider=provider, model=model, approver=approver, privsvc=privsvc)

    def describe() -> dict[str, Any]:
        current = load_config()
        providers = [{"name": name, "model": current.provider(name).model, "default": name == current.default_provider}
                     for name in sorted(available_providers())]
        return {"providers": providers, "privileged": privsvc.available(), "ui": current.ui}

    return Hub(factory=factory, describe=describe, history=HistoryStore(), history_enabled=config.history_enabled,
               privsvc=privsvc, cost=lambda s: format_spend(s.spend, config.currency, config.currency_rate))


async def _serve_stdio(hub: Hub) -> None:
    """One client on stdin/stdout, read in a thread: asyncio cannot read an anonymous pipe on Windows."""
    from guilda_core.rpc import BlockingChannel

    stdin: Any = getattr(sys.stdin.buffer, "raw", sys.stdin.buffer)  # unbuffered: read returns what is there
    stdout = sys.stdout.buffer

    def write(data: bytes) -> None:
        stdout.write(data)
        stdout.flush()

    connection = asyncio.create_task(serve_channel(hub, BlockingChannel(stdin.read, write, lambda: None)))
    stop = asyncio.create_task(hub.stopping.wait())
    await asyncio.wait({connection, stop}, return_when=asyncio.FIRST_COMPLETED)
    connection.cancel()
    stop.cancel()


async def _serve_pipe(hub: Hub) -> None:
    from guilda_core import winpipe

    await winpipe.serve(winpipe.pipe_name(), lambda channel: serve_channel(hub, channel), hub.stopping)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="guilda-core", description="GuildaOS core daemon for the UIs")
    transport = parser.add_mutually_exclusive_group(required=True)
    transport.add_argument("--pipe", action="store_true", help=r"serve \\.\pipe\guilda-core-<SID> (Windows)")
    transport.add_argument("--stdio", action="store_true", help="serve one client on stdin/stdout")
    parser.add_argument("--log-level", default="WARNING")
    args = parser.parse_args(argv)
    logging.basicConfig(level=args.log_level.upper(), stream=sys.stderr,
                        format="%(asctime)s %(levelname)s %(name)s: %(message)s")
    hub = build_hub()
    try:
        asyncio.run(_serve_pipe(hub) if args.pipe else _serve_stdio(hub))
    except OSError as exc:
        sys.stderr.write(f"guilda-core: {exc}\n")
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
