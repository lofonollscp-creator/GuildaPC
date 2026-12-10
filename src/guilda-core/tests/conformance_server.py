# SPDX-License-Identifier: Apache-2.0
"""Serve one conformance vector's daemon on stdin/stdout, so a UI's own tests can drive the real daemon code.

    python -m tests.conformance_server protocol/conformance/02-turn-and-history.json   (from src/guilda-core)

The hub is the one tests/test_protocol.py uses (scripted provider, demo tools, history in a temporary
folder). It serves until stdin closes.
"""

from __future__ import annotations

import asyncio
import json
import sys
import tempfile
from pathlib import Path

from guilda_core.rpc import BlockingChannel
from guilda_core.server import Connection
from tests.test_protocol import make_hub


def main(argv: list[str]) -> int:
    vector = json.loads(Path(argv[0]).read_text(encoding="utf-8"))
    stdin = getattr(sys.stdin.buffer, "raw", sys.stdin.buffer)

    def write(data: bytes) -> None:
        sys.stdout.buffer.write(data)
        sys.stdout.buffer.flush()

    with tempfile.TemporaryDirectory() as tmp:
        hub = make_hub(Path(tmp), vector["script"])
        asyncio.run(Connection(hub, BlockingChannel(stdin.read, write, lambda: None)).run())
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
