# SPDX-License-Identifier: GPL-3.0-or-later
"""``guilda``: command line for the GuildaOS AI core (W4)."""

from __future__ import annotations

import argparse
import asyncio
import getpass
import sys
from typing import Any, TextIO

from guilda_core import credentials
from guilda_core.app import create_session, open_provider
from guilda_core.config import ConfigError, CoreConfig, load_config
from guilda_core.providers.base import available_providers
from guilda_core.session import Session
from guilda_core.tools.base import Tool
from guilda_core.types import Completed, ProviderError, TextDelta, ToolFinished, ToolStarted
from guilda_core.undo import UndoJournal

KEYLESS = {"ollama", "compatible"}


def _approver(out: TextIO) -> Any:
    def ask(tool: Tool, args: dict[str, object], reason: str) -> bool:
        if not sys.stdin.isatty():
            return False
        out.write(f"\n[{tool.name}] {reason}\n  {args}\n  Allow? [y/N] ")
        out.flush()
        return sys.stdin.readline().strip().lower() in ("y", "yes", "s", "si", "sí")
    return ask


async def _turn(session: Session, text: str, out: TextIO) -> int:
    code = 0
    async for event in session.send(text):
        if isinstance(event, TextDelta):
            out.write(event.text)
            out.flush()
        elif isinstance(event, ToolStarted):
            out.write(f"\n[{event.call.name} · {event.decision}]")
        elif isinstance(event, ToolFinished) and event.result.is_error:
            out.write(f" -> {event.result.content[:200]}")
        elif isinstance(event, Completed):
            if event.stop_reason == "refusal":
                out.write(f"\n[the model declined: {event.detail or 'no details'}]")
                code = 3
            elif event.stop_reason == "max_tokens":
                out.write("\n[answer cut at max_tokens]")
    out.write("\n")
    return code


def cmd_chat(config: CoreConfig, args: argparse.Namespace, out: TextIO) -> int:
    session = create_session(config, provider=args.provider, model=args.model, approver=_approver(out))
    if args.message:
        code = asyncio.run(_turn(session, " ".join(args.message), out))
    else:
        code = 0
        out.write(f"GuildaOS · {session.provider.name} · {session.model}. Empty line or Ctrl+D to leave.\n")
        while True:
            out.write("> ")
            out.flush()
            line = sys.stdin.readline()
            if not line.strip():
                break
            code = asyncio.run(_turn(session, line.strip(), out))
    u = session.usage
    out.write(f"[tokens: {u.input_tokens} in, {u.output_tokens} out, {u.cache_read_tokens} from cache]\n")
    return code


def cmd_providers(config: CoreConfig, _: argparse.Namespace, out: TextIO) -> int:
    for name in sorted(available_providers()):
        pc = config.provider(name)
        key = "no key needed" if name in KEYLESS else ("key stored" if credentials.get_api_key(name) else "no key")
        default = " (default)" if name == config.default_provider else ""
        out.write(f"{name:<11} model={pc.model or '-':<22} {key}{default}\n")
    return 0


def cmd_models(config: CoreConfig, args: argparse.Namespace, out: TextIO) -> int:
    provider = open_provider(config, args.provider)
    for m in asyncio.run(provider.list_models()):
        out.write(f"{m.id}{'  ' + m.display_name if m.display_name else ''}\n")
    return 0


def cmd_key(_: CoreConfig, args: argparse.Namespace, out: TextIO) -> int:
    if args.action == "set":
        key = getpass.getpass(f"API key for {args.provider} (not shown): ")
        credentials.set_api_key(args.provider, key)
        out.write(f"Saved in {credentials.backend_name()}.\n")
    elif args.action == "delete":
        out.write("Deleted.\n" if credentials.delete_api_key(args.provider) else "There was no key.\n")
    else:
        out.write("stored\n" if credentials.get_api_key(args.provider) else "not stored\n")
    return 0


def cmd_undo(_: CoreConfig, args: argparse.Namespace, out: TextIO) -> int:
    journal = UndoJournal()
    if args.list:
        for e in journal.entries():
            out.write(f"{e['id']}  {'undone' if e['undone'] else 'pending':<8} {e['tool']}  {e['path']}\n")
        return 0
    entry = journal.undo(args.id)
    out.write(f"Restored {entry['path']} ({entry['id']}).\n")
    return 0


def cmd_config(config: CoreConfig, _: argparse.Namespace, out: TextIO) -> int:
    out.write("files: " + (", ".join(str(p) for p in config.sources) or "none (defaults)") + "\n")
    out.write(f"provider={config.default_provider} autonomy={config.autonomy} write_root={config.write_root}\n")
    out.write(f"key store: {credentials.backend_name()}\n")
    return 0


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(prog="guilda", description="GuildaOS assistant")
    sub = parser.add_subparsers(dest="command", required=True)
    chat = sub.add_parser("chat", help="talk to the assistant (one message, or interactive)")
    chat.add_argument("-p", "--provider")
    chat.add_argument("-m", "--model")
    chat.add_argument("message", nargs="*")
    chat.set_defaults(func=cmd_chat)
    sub.add_parser("providers", help="list providers, models and key status").set_defaults(func=cmd_providers)
    models = sub.add_parser("models", help="list the models a provider offers")
    models.add_argument("-p", "--provider")
    models.set_defaults(func=cmd_models)
    key = sub.add_parser("key", help="store or delete an API key in the credential store")
    key.add_argument("action", choices=["set", "delete", "status"])
    key.add_argument("provider")
    key.set_defaults(func=cmd_key)
    undo = sub.add_parser("undo", help="undo the last change made by a tool")
    undo.add_argument("id", nargs="?")
    undo.add_argument("--list", action="store_true")
    undo.set_defaults(func=cmd_undo)
    sub.add_parser("config", help="show where the configuration comes from").set_defaults(func=cmd_config)
    return parser


def main(argv: list[str] | None = None, out: TextIO | None = None) -> int:
    stream = out or sys.stdout
    args = build_parser().parse_args(argv)
    try:
        config = load_config()
        code: int = args.func(config, args, stream)
    except (ConfigError, ProviderError, KeyError, LookupError, ValueError) as exc:
        sys.stderr.write(f"guilda: {exc}\n")
        return 2
    except KeyboardInterrupt:
        return 130
    return code


if __name__ == "__main__":
    raise SystemExit(main())
