# SPDX-License-Identifier: Apache-2.0
"""Chat history (W6): one file per conversation, encrypted with DPAPI on Windows (owner's choice).

DPAPI with the user's own key (``CryptProtectData`` without ``CRYPTPROTECT_LOCAL_MACHINE``) means only
this Windows user can read the files; other programs running *as* the user still can, which is what
DPAPI protects against and what it does not. Elsewhere (the Linux edition, tests) the files are plain
JSON with mode 0600, and the store says so (``encrypted``), so the UI can show it.
"""

from __future__ import annotations

import base64
import ctypes
import json
import os
import re
import sys
import uuid
from datetime import UTC, datetime
from pathlib import Path
from typing import Any, Protocol

from guilda_core.types import Attachment, Block, Message, Text, ToolResult, ToolUse

ID_PATTERN = re.compile(r"^[0-9a-f]{32}$")
FORMAT = 1
TITLE_CHARS = 60
# Bound to this purpose: a blob made by another program for the same user does not decrypt here.
ENTROPY = b"GuildaOS.history.v1"


class Protector(Protocol):
    encrypted: bool

    def protect(self, data: bytes) -> bytes: ...

    def unprotect(self, data: bytes) -> bytes: ...


class PlainProtector:
    encrypted = False

    def protect(self, data: bytes) -> bytes:
        return data

    def unprotect(self, data: bytes) -> bytes:
        return data


class _Blob(ctypes.Structure):
    _fields_ = [("cbData", ctypes.c_uint32), ("pbData", ctypes.POINTER(ctypes.c_char))]


class DpapiProtector:
    """``CryptProtectData`` / ``CryptUnprotectData`` with the current user's key, no UI."""

    encrypted = True
    UI_FORBIDDEN = 0x1

    def __init__(self) -> None:
        if sys.platform != "win32":
            raise OSError("DPAPI only exists on Windows")
        self._crypt32: Any = ctypes.WinDLL("crypt32", use_last_error=True)
        self._kernel32: Any = ctypes.WinDLL("kernel32", use_last_error=True)
        self._kernel32.LocalFree.argtypes = [ctypes.c_void_p]
        self._kernel32.LocalFree.restype = ctypes.c_void_p
        for name in ("CryptProtectData", "CryptUnprotectData"):
            fn = getattr(self._crypt32, name)
            fn.argtypes = [ctypes.POINTER(_Blob), ctypes.c_void_p, ctypes.POINTER(_Blob), ctypes.c_void_p,
                           ctypes.c_void_p, ctypes.c_uint32, ctypes.POINTER(_Blob)]
            fn.restype = ctypes.c_int

    def _call(self, name: str, data: bytes) -> bytes:
        source = ctypes.create_string_buffer(data, len(data))
        entropy = ctypes.create_string_buffer(ENTROPY, len(ENTROPY))
        blob_in = _Blob(len(data), ctypes.cast(source, ctypes.POINTER(ctypes.c_char)))
        blob_entropy = _Blob(len(ENTROPY), ctypes.cast(entropy, ctypes.POINTER(ctypes.c_char)))
        blob_out = _Blob()
        ok = getattr(self._crypt32, name)(ctypes.byref(blob_in), None, ctypes.byref(blob_entropy), None, None,
                                          self.UI_FORBIDDEN, ctypes.byref(blob_out))
        if not ok:
            raise OSError(ctypes.get_last_error(), f"{name} failed")  # type: ignore[attr-defined,unused-ignore]
        try:
            return ctypes.string_at(blob_out.pbData, blob_out.cbData)
        finally:
            self._kernel32.LocalFree(ctypes.cast(blob_out.pbData, ctypes.c_void_p))

    def protect(self, data: bytes) -> bytes:
        return self._call("CryptProtectData", data)

    def unprotect(self, data: bytes) -> bytes:
        return self._call("CryptUnprotectData", data)


def default_protector() -> Protector:
    return DpapiProtector() if sys.platform == "win32" else PlainProtector()


def default_history_dir() -> Path:
    if sys.platform == "win32":
        base = Path(os.environ.get("LOCALAPPDATA", str(Path.home() / "AppData" / "Local")))
        return base / "GuildaOS" / "history"
    return Path.home() / ".local" / "state" / "guildaos" / "history"


# ---------------------------------------------------------------------------- messages <-> JSON


def block_to_json(block: Block) -> dict[str, Any]:
    if isinstance(block, Text):
        return {"type": "text", "text": block.text}
    if isinstance(block, ToolUse):
        return {"type": "tool_use", "id": block.id, "name": block.name, "input": block.input}
    if isinstance(block, Attachment):
        return {"type": "attachment", "name": block.name, "media_type": block.media_type,
                "data": base64.b64encode(block.data).decode("ascii")}
    return {"type": "tool_result", "tool_use_id": block.tool_use_id, "content": block.content,
            "is_error": block.is_error}


def block_from_json(raw: dict[str, Any]) -> Block:
    kind = raw.get("type")
    if kind == "text":
        return Text(str(raw["text"]))
    if kind == "tool_use":
        return ToolUse(str(raw["id"]), str(raw["name"]), dict(raw["input"]))
    if kind == "attachment":
        return Attachment(str(raw["name"]), str(raw["media_type"]), base64.b64decode(str(raw["data"]), validate=True))
    if kind == "tool_result":
        return ToolResult(str(raw["tool_use_id"]), str(raw["content"]), bool(raw.get("is_error", False)))
    raise ValueError(f"unknown block type {kind!r}")


def message_to_json(message: Message) -> dict[str, Any]:
    out: dict[str, Any] = {"role": message.role, "content": [block_to_json(b) for b in message.content]}
    if message.provider:
        out["provider"] = message.provider
    if message.native is not None:
        out["native"] = message.native
    return out


def message_from_json(raw: dict[str, Any]) -> Message:
    role = raw.get("role")
    if role not in ("user", "assistant"):
        raise ValueError(f"unknown role {role!r}")
    return Message(role, [block_from_json(b) for b in raw["content"]], raw.get("provider"), raw.get("native"))


def display_messages(messages: list[Message]) -> list[dict[str, Any]]:
    """What a UI shows for a stored conversation: the text turns and, per assistant turn, its tool calls.
    Tool results travel back to the model as user turns; they are folded into the tool entries."""
    results = {b.tool_use_id: b for m in messages for b in m.content if isinstance(b, ToolResult)}
    shown: list[dict[str, Any]] = []
    for m in messages:
        tools = [{"name": b.name, "is_error": results[b.id].is_error if b.id in results else False}
                 for b in m.content if isinstance(b, ToolUse)]
        files = [{"name": b.name, "media_type": b.media_type} for b in m.content if isinstance(b, Attachment)]
        if m.text or tools or files:
            entry: dict[str, Any] = {"role": m.role, "text": m.text, "tools": tools}
            if files:
                entry["attachments"] = files
            shown.append(entry)
    return shown


# ---------------------------------------------------------------------------- store


def new_id() -> str:
    return uuid.uuid4().hex


class HistoryStore:
    def __init__(self, root: Path | None = None, protector: Protector | None = None) -> None:
        self.root = root or default_history_dir()
        self.protector = protector or default_protector()

    @property
    def encrypted(self) -> bool:
        return self.protector.encrypted

    def _path(self, conversation_id: str) -> Path:
        if not ID_PATTERN.match(conversation_id):
            raise KeyError(f"no conversation '{conversation_id}'")
        return self.root / f"{conversation_id}.json{'.dpapi' if self.encrypted else ''}"

    def save(self, conversation_id: str, messages: list[Message], *, provider: str, model: str,
             created: str | None = None) -> dict[str, Any]:
        first_user = next((m.text for m in messages if m.role == "user" and m.text), "")
        now = datetime.now(UTC).isoformat(timespec="microseconds")  # fixed width, so strings sort by time
        record = {
            "format": FORMAT,
            "id": conversation_id,
            "title": " ".join(first_user.split())[:TITLE_CHARS],
            "created": created or now,
            "updated": now,
            "provider": provider,
            "model": model,
            "messages": [message_to_json(m) for m in messages],
        }
        self.root.mkdir(parents=True, exist_ok=True)
        path = self._path(conversation_id)
        temp = path.with_name(path.name + ".tmp")
        data = self.protector.protect(json.dumps(record, ensure_ascii=False).encode("utf-8"))
        # Created owner-only where the platform honours the mode; on Windows the profile's ACL applies.
        fd = os.open(temp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC | getattr(os, "O_BINARY", 0), 0o600)
        with os.fdopen(fd, "wb") as fh:
            fh.write(data)
        os.replace(temp, path)
        return record

    def load(self, conversation_id: str) -> dict[str, Any]:
        path = self._path(conversation_id)
        if not path.is_file():
            raise KeyError(f"no conversation '{conversation_id}'")
        record: dict[str, Any] = json.loads(self.protector.unprotect(path.read_bytes()).decode("utf-8"))
        if record.get("format") != FORMAT or record.get("id") != conversation_id:
            raise ValueError(f"conversation '{conversation_id}' has an unknown format")
        return record

    def messages(self, conversation_id: str) -> list[Message]:
        return [message_from_json(m) for m in self.load(conversation_id)["messages"]]

    def list(self) -> list[dict[str, Any]]:
        """Newest first. A file that does not decrypt or parse is listed as unreadable, not dropped."""
        if not self.root.is_dir():
            return []
        found: list[dict[str, Any]] = []
        suffix = ".json.dpapi" if self.encrypted else ".json"
        for path in self.root.glob(f"*{suffix}"):
            conversation_id = path.name.removesuffix(suffix)
            if not ID_PATTERN.match(conversation_id):
                continue
            try:
                record = self.load(conversation_id)
            except (OSError, ValueError, KeyError):
                found.append({"id": conversation_id, "title": "(unreadable)", "updated": "", "provider": "",
                              "model": "", "messages": 0, "readable": False})
                continue
            found.append({"id": conversation_id, "title": record["title"], "updated": record["updated"],
                          "provider": record["provider"], "model": record["model"],
                          "messages": len(record["messages"]), "readable": True})
        found.sort(key=lambda r: (str(r["updated"]), str(r["id"])), reverse=True)
        return found

    def delete(self, conversation_id: str) -> bool:
        path = self._path(conversation_id)
        if not path.is_file():
            return False
        path.unlink()
        return True

    def delete_all(self) -> int:
        count = 0
        for entry in self.list():
            count += self.delete(str(entry["id"]))
        return count
