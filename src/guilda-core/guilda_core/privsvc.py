# SPDX-License-Identifier: Apache-2.0
"""Client for GuildaPrivSvc, the privileged service (spec 8.5, ADR-0013).

One message is a 4-byte little-endian length followed by UTF-8 JSON (snake_case). The service decides who
the caller is from the pipe itself, never from the request, so nothing here claims an identity.
"""

from __future__ import annotations

import json
import struct
import sys
import uuid
from collections.abc import Callable
from typing import Any, BinaryIO

PROTOCOL_VERSION = 1
PIPE_PATH = r"\\.\pipe\GuildaPrivSvc"
# 1 MiB: overlay.apply carries a local package inline (W9).
MAX_MESSAGE_BYTES = 1024 * 1024


class PrivSvcError(Exception):
    """The service refused or failed; ``code`` is its error code (denied, declined, conflict, ...)."""

    def __init__(self, code: str, message: str) -> None:
        super().__init__(f"{message} ({code})")
        self.code = code
        self.message = message


class PrivSvcUnavailable(PrivSvcError):
    """The service is not installed, not running, or this user may not use it."""

    def __init__(self, message: str) -> None:
        super().__init__("unavailable", message)


Opener = Callable[[], BinaryIO]


def _open_pipe() -> BinaryIO:
    if sys.platform != "win32":
        raise PrivSvcUnavailable("GuildaPrivSvc only exists on Windows")
    try:
        # Windows named pipes open like files; unbuffered so each frame goes out whole.
        return open(PIPE_PATH, "r+b", buffering=0)
    except FileNotFoundError as exc:
        raise PrivSvcUnavailable("GuildaPrivSvc is not running (is it installed?)") from exc
    except PermissionError as exc:
        raise PrivSvcUnavailable("this user is not in the GuildaUsers group") from exc
    except OSError as exc:
        raise PrivSvcUnavailable(f"cannot reach GuildaPrivSvc: {exc}") from exc


def _read_exact(stream: BinaryIO, size: int) -> bytes:
    data = b""
    while len(data) < size:
        chunk = stream.read(size - len(data))
        if not chunk:
            raise PrivSvcUnavailable("GuildaPrivSvc closed the connection")
        data += chunk
    return data


def encode_frame(message: dict[str, Any]) -> bytes:
    body = json.dumps(message, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    if len(body) > MAX_MESSAGE_BYTES:
        raise PrivSvcError("invalid_request", "request too large")
    return struct.pack("<i", len(body)) + body


def read_frame(stream: BinaryIO) -> dict[str, Any]:
    (length,) = struct.unpack("<i", _read_exact(stream, 4))
    if not 0 < length <= MAX_MESSAGE_BYTES:
        raise PrivSvcError("invalid_request", f"response length {length} is out of range")
    value = json.loads(_read_exact(stream, length).decode("utf-8"))
    if not isinstance(value, dict):
        raise PrivSvcError("invalid_request", "response is not a JSON object")
    return value


class PrivSvcClient:
    def __init__(self, opener: Opener = _open_pipe, origin: str = "guilda") -> None:
        self._opener = opener
        self.origin = origin

    def call(self, action: str, **fields: Any) -> dict[str, Any]:
        request = {"v": PROTOCOL_VERSION, "id": uuid.uuid4().hex[:12], "action": action, "origin": self.origin}
        request.update({k: v for k, v in fields.items() if v is not None})
        with self._opener() as pipe:
            pipe.write(encode_frame(request))
            response = read_frame(pipe)
        if not response.get("ok"):
            raise PrivSvcError(str(response.get("error", "failed")), str(response.get("message", "no details")))
        return response

    def ping(self) -> str:
        return str(self.call("ping").get("service_version", "?"))

    def available(self) -> bool:
        try:
            self.ping()
        except PrivSvcError:
            return False
        return True

    def plan(self, operation: dict[str, Any]) -> dict[str, Any]:
        plan: dict[str, Any] = self.call("plan", operation=operation)["plan"]
        return plan

    def apply(self, operation: dict[str, Any], plan_hash: str) -> dict[str, Any]:
        return self.call("apply", operation=operation, plan_hash=plan_hash)

    def undo(self, entry_id: str) -> dict[str, Any]:
        return self.call("undo", entry_id=entry_id)

    def journal(self) -> list[dict[str, Any]]:
        entries: list[dict[str, Any]] = self.call("journal").get("entries", [])
        return entries

    def build_status(self) -> dict[str, Any]:
        build: dict[str, Any] = self.call("build_status").get("build", {})
        return build

    def build_cancel(self) -> dict[str, Any]:
        build: dict[str, Any] = self.call("build_cancel").get("build", {})
        return build


def format_build(build: dict[str, Any]) -> str:
    """The ISO build job as the user should read it."""
    state = build.get("state", "idle")
    if state == "idle":
        return "no ISO build has run since the service started"
    lines = [f"{build.get('summary') or 'ISO build'}: {state}"]
    if build.get("stage"):
        lines.append(f"  stage: {build['stage']}")
    if build.get("message"):
        lines.append(f"  {build['message']}")
    if build.get("output_iso"):
        lines.append(f"  ISO: {build['output_iso']} (test it in a VM first)")
    lines += [f"  | {line}" for line in (build.get("log") or [])[-10:]]
    return "\n".join(lines)


def format_plan(plan: dict[str, Any]) -> str:
    """The plan as the user should read it before approving."""
    lines = [plan["summary"]]
    if plan.get("no_change"):
        lines.append("  nothing to change: the system is already like that")
    for change in plan.get("changes", []):
        lines.append(f"  {change['target']}: {change['before']} -> {change['after']}")
    lines.append(f"  undo: {plan['undo']}")
    lines.append(f"  restore point: {plan['restore_point']}")
    return "\n".join(lines)
