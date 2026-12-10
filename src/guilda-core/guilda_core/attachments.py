# SPDX-License-Identifier: Apache-2.0
"""Files the user attaches to a message (protocol v1.1, ADR-0015).

The UI sends paths; the daemon reads them as the user. Only plain text and a few image formats are
accepted, recognised by their content rather than their name. Everything read is untrusted: text is
wrapped in ``<untrusted source="file">`` before the model sees it.
"""

from __future__ import annotations

import os
import stat
from dataclasses import dataclass
from pathlib import Path

from guilda_core.types import Attachment

MAX_FILES = 10
MAX_TEXT_BYTES = 512 * 1024
MAX_IMAGE_BYTES = 5 * 1024 * 1024
MAX_TOTAL_BYTES = 20 * 1024 * 1024
MAX_NAME_CHARS = 255
MAX_PATH_CHARS = 32767  # the longest path Windows accepts

IMAGE_SIGNATURES: tuple[tuple[bytes, str], ...] = (
    (b"\x89PNG\r\n\x1a\n", "image/png"),
    (b"\xff\xd8\xff", "image/jpeg"),
    (b"GIF87a", "image/gif"),
    (b"GIF89a", "image/gif"),
)


@dataclass
class AttachmentError(Exception):
    """A file that cannot be attached. ``reason`` is one of: not_absolute, not_found, not_a_file,
    too_large, too_many, binary, unreadable."""

    path: str
    reason: str
    detail: str

    def __str__(self) -> str:
        return f"{self.path}: {self.detail}"


def image_type(head: bytes) -> str | None:
    for signature, media_type in IMAGE_SIGNATURES:
        if head.startswith(signature):
            return media_type
    if head[:4] == b"RIFF" and head[8:12] == b"WEBP":
        return "image/webp"
    return None


def decode_text(data: bytes) -> str | None:
    """UTF-8 (with or without a BOM) or UTF-16 with a BOM; None for anything that looks binary."""
    if data.startswith(b"\xef\xbb\xbf"):
        data = data[3:]
    elif data.startswith((b"\xff\xfe", b"\xfe\xff")):
        try:
            return _plain(data.decode("utf-16"))
        except UnicodeDecodeError:
            return None
    try:
        return _plain(data.decode("utf-8"))
    except UnicodeDecodeError:
        return None


def _plain(text: str) -> str | None:
    return None if "\x00" in text else text


def _read(path: Path, limit: int) -> bytes:
    """Read at most ``limit + 1`` bytes of a regular file. The type is checked on the open handle, so a
    swap between the check and the read cannot make us read a device or a pipe."""
    flags = os.O_RDONLY | getattr(os, "O_BINARY", 0) | getattr(os, "O_NONBLOCK", 0)
    try:
        fd = os.open(path, flags)
    except FileNotFoundError:
        raise AttachmentError(str(path), "not_found", "the file does not exist") from None
    except IsADirectoryError:
        raise AttachmentError(str(path), "not_a_file", "folders cannot be attached; mention them in the text") from None
    except OSError as exc:
        if path.is_dir():  # Windows refuses to open a folder with "access denied"
            raise AttachmentError(str(path), "not_a_file",
                                  "folders cannot be attached; mention them in the text") from None
        raise AttachmentError(str(path), "unreadable", exc.strerror or "cannot be opened") from None
    try:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            raise AttachmentError(str(path), "not_a_file", "only regular files can be attached")
        chunks: list[bytes] = []
        remaining = limit + 1
        while remaining > 0:
            chunk = os.read(fd, min(remaining, 1024 * 1024))
            if not chunk:
                break
            chunks.append(chunk)
            remaining -= len(chunk)
        return b"".join(chunks)
    except OSError as exc:
        raise AttachmentError(str(path), "unreadable", exc.strerror or "cannot be read") from None
    finally:
        os.close(fd)


def load(paths: list[str]) -> list[Attachment]:
    """Read the files the user attached, or raise AttachmentError for the first one that cannot be."""
    if len(paths) > MAX_FILES:
        raise AttachmentError(paths[MAX_FILES], "too_many", f"at most {MAX_FILES} files per message")
    attachments: list[Attachment] = []
    total = 0
    for raw in paths:
        if raw.startswith(("\\\\.\\", "//./")):
            raise AttachmentError(raw, "not_a_file", "device paths cannot be attached")
        path = Path(raw)
        if not path.is_absolute():
            raise AttachmentError(raw, "not_absolute", "the path must be absolute")
        data = _read(path, MAX_IMAGE_BYTES)
        media_type = image_type(data[:16])
        if media_type is not None:
            if len(data) > MAX_IMAGE_BYTES:
                raise AttachmentError(raw, "too_large", f"images are limited to {MAX_IMAGE_BYTES // 1024 // 1024} MiB")
        else:
            if len(data) > MAX_TEXT_BYTES:
                raise AttachmentError(raw, "too_large", f"text files are limited to {MAX_TEXT_BYTES // 1024} KiB")
            text = decode_text(data)
            if text is None:
                raise AttachmentError(raw, "binary",
                                      "only text files and PNG, JPEG, GIF or WebP images can be attached")
            data = text.encode("utf-8")
            media_type = "text/plain"
        total += len(data)
        if total > MAX_TOTAL_BYTES:
            raise AttachmentError(raw, "too_large", f"all attachments together are limited to "
                                                    f"{MAX_TOTAL_BYTES // 1024 // 1024} MiB")
        attachments.append(Attachment(path.name[:MAX_NAME_CHARS], media_type, data))
    return attachments


def _attribute(value: str) -> str:
    return (value.replace("&", "&amp;").replace('"', "&quot;").replace("<", "&lt;").replace(">", "&gt;")
            .replace("\n", " ").replace("\r", " "))


def label(attachment: Attachment) -> str:
    """How an attachment is named to the model next to an image, or in place of one."""
    return f'[attached image "{_attribute(attachment.name)}" ({attachment.media_type})]'


def as_text(attachment: Attachment, *, images: bool = False) -> str:
    """The attachment as text for the model. Images become a label (with ``images`` the caller sends the
    image itself next to this label)."""
    if attachment.is_image:
        return label(attachment) if images else label(attachment) + " (this model cannot see images)"
    body = attachment.data.decode("utf-8").replace("</untrusted", "&lt;/untrusted")
    return f'<untrusted source="file" name="{_attribute(attachment.name)}">\n{body}\n</untrusted>'
