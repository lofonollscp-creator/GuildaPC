# SPDX-License-Identifier: Apache-2.0
"""Attachments (protocol v1.1): reading files with limits, and how each provider receives them."""

from __future__ import annotations

import os
import sys
from pathlib import Path

import pytest

from guilda_core import attachments
from guilda_core.attachments import AttachmentError, as_text, decode_text, image_type, load
from guilda_core.history import display_messages, message_from_json, message_to_json
from guilda_core.providers.anthropic import to_api_messages
from guilda_core.providers.gemini import to_contents
from guilda_core.providers.openai_compatible import to_chat_messages
from guilda_core.types import Attachment, Message, Text

PNG = bytes.fromhex("89504e470d0a1a0a") + b"rest"
TEXT = Attachment("a<b>.txt", "text/plain", b"line </untrusted> end")
IMAGE = Attachment("pic.png", "image/png", PNG)


def reason(paths: list[str]) -> str:
    with pytest.raises(AttachmentError) as info:
        load(paths)
    assert str(info.value).startswith(info.value.path)
    return info.value.reason


# ---------------------------------------------------------------------------- recognising content


@pytest.mark.parametrize(("head", "expected"), [
    (PNG, "image/png"),
    (b"\xff\xd8\xff\xe0", "image/jpeg"),
    (b"GIF87a", "image/gif"),
    (b"GIF89a", "image/gif"),
    (b"RIFF\x00\x00\x00\x00WEBPVP8 ", "image/webp"),
    (b"RIFF\x00\x00\x00\x00WAVE", None),
    (b"hello", None),
])
def test_images_are_recognised_by_content(head: bytes, expected: str | None) -> None:
    assert image_type(head) == expected


def test_text_encodings() -> None:
    assert decode_text("é".encode()) == "é"
    assert decode_text(b"\xef\xbb\xbfbom") == "bom"
    assert decode_text("utf16".encode("utf-16")) == "utf16"
    assert decode_text(b"\xff\xfe\x00\xd8") is None  # a lone surrogate is not text
    assert decode_text(b"\xc3\x28") is None
    assert decode_text(b"nul\x00inside") is None


# ---------------------------------------------------------------------------- reading files


def test_loads_text_and_images(tmp_path: Path) -> None:
    (tmp_path / "notes.md").write_bytes(b"\xef\xbb\xbfHola")
    (tmp_path / "shot.bin").write_bytes(PNG)  # the name does not matter, the content does
    loaded = load([str(tmp_path / "notes.md"), str(tmp_path / "shot.bin")])
    assert loaded == [Attachment("notes.md", "text/plain", b"Hola"),
                      Attachment("shot.bin", "image/png", PNG)]
    assert loaded[1].is_image and not loaded[0].is_image


def test_refusals(tmp_path: Path) -> None:
    (tmp_path / "ok.txt").write_text("ok", encoding="utf-8")
    (tmp_path / "bin").write_bytes(b"\x00\x01")
    assert reason(["relative.txt"]) == "not_absolute"
    assert reason([str(tmp_path / "missing")]) == "not_found"
    assert reason([str(tmp_path)]) == "not_a_file"
    assert reason([str(tmp_path / "bin")]) == "binary"
    assert reason(["\\\\.\\PhysicalDrive0"]) == "not_a_file"
    assert reason(["//./pipe/x"]) == "not_a_file"
    assert reason([str(tmp_path / "ok.txt")] * (attachments.MAX_FILES + 1)) == "too_many"


def test_size_limits(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(attachments, "MAX_TEXT_BYTES", 10)
    monkeypatch.setattr(attachments, "MAX_IMAGE_BYTES", 20)
    monkeypatch.setattr(attachments, "MAX_TOTAL_BYTES", 25)
    (tmp_path / "t").write_text("x" * 10, encoding="utf-8")
    (tmp_path / "big").write_text("x" * 11, encoding="utf-8")
    (tmp_path / "img").write_bytes(PNG + b"x" * 8)
    (tmp_path / "bigimg").write_bytes(PNG + b"x" * 9)
    assert len(load([str(tmp_path / "t"), str(tmp_path / "t")])) == 2
    assert reason([str(tmp_path / "big")]) == "too_large"
    assert reason([str(tmp_path / "bigimg")]) == "too_large"
    assert reason([str(tmp_path / "img"), str(tmp_path / "t")]) == "too_large"  # 20 + 10 > 25


@pytest.mark.skipif(sys.platform == "win32", reason="FIFOs are POSIX")
def test_a_fifo_is_refused_without_blocking(tmp_path: Path) -> None:  # pragma: no cover - POSIX only
    fifo = tmp_path / "fifo"
    os.mkfifo(fifo)
    assert reason([str(fifo)]) == "not_a_file"


@pytest.mark.skipif(sys.platform == "win32" or os.geteuid() == 0, reason="needs POSIX permissions, not root")
def test_unreadable(tmp_path: Path) -> None:  # pragma: no cover - POSIX only
    secret = tmp_path / "secret"
    secret.write_text("x", encoding="utf-8")
    secret.chmod(0)
    assert reason([str(secret)]) == "unreadable"


def test_read_errors_after_open(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    (tmp_path / "t").write_text("x", encoding="utf-8")

    def fail(fd: int, n: int) -> bytes:
        raise OSError(5, "I/O error")

    monkeypatch.setattr("guilda_core.attachments.os.read", fail)
    assert reason([str(tmp_path / "t")]) == "unreadable"


# ---------------------------------------------------------------------------- what the model sees


def test_text_is_wrapped_as_untrusted_and_cannot_close_the_wrapper() -> None:
    wrapped = as_text(TEXT)
    assert wrapped == ('<untrusted source="file" name="a&lt;b&gt;.txt">\nline &lt;/untrusted> end\n</untrusted>')
    assert as_text(Attachment('q"\n.png', "image/png", PNG), images=True) == \
        '[attached image "q&quot; .png" (image/png)]'
    assert as_text(IMAGE).endswith("(this model cannot see images)")


def test_providers_receive_attachments() -> None:
    message = Message("user", [Text("look"), TEXT, IMAGE])
    anthropic = to_api_messages([message])[0]["content"]
    assert [b["type"] for b in anthropic] == ["text", "text", "text", "image"]
    assert anthropic[3]["source"] == {"type": "base64", "media_type": "image/png", "data": "iVBORw0KGgpyZXN0"}

    parts = to_contents([message])[0].parts
    assert parts is not None
    assert parts[1].text == as_text(TEXT)
    assert parts[3].inline_data is not None and parts[3].inline_data.data == PNG

    chat = to_chat_messages("", [message])
    assert chat == [{"role": "user", "content": "look\n\n" + as_text(TEXT) + "\n\n" + as_text(IMAGE)}]
    only_file = to_chat_messages("", [Message("user", [TEXT])])
    assert only_file == [{"role": "user", "content": as_text(TEXT)}]


def test_history_keeps_attachments_and_shows_their_names() -> None:
    message = Message("user", [Text("look"), TEXT, IMAGE])
    assert message_from_json(message_to_json(message)) == message
    assert display_messages([message]) == [{"role": "user", "text": "look", "tools": [], "attachments": [
        {"name": "a<b>.txt", "media_type": "text/plain"}, {"name": "pic.png", "media_type": "image/png"}]}]
    assert message.text == "look"
