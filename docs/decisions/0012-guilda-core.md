# ADR-0012: guilda-core and the `guilda` CLI (W4)

- **Status:** accepted (owner, 2026-12-10)
- **Date:** 2026-12-10
- **Milestone:** W4

## Decisions taken with the owner

| Topic | Decision | Why |
|---|---|---|
| Provider clients | **Each provider's official Python SDK**: `anthropic` for Claude; `openai` for OpenAI and for the OpenAI-compatible APIs of OpenRouter, Ollama and any generic server (LM Studio, llama.cpp); `mistralai` for Mistral | Streaming, retries, timeouts and typed errors are maintained by the vendors |
| Default model | **Claude Sonnet 5.5** (`claude-sonnet-5-5`), changeable in `core.toml` | Owner's choice: faster and half the price of Opus 5.5 ($2 / $10 per million tokens) |
| API keys | **`keyring` → Windows Credential Manager** (per user, protected by DPAPI). Never in files, never in persistent environment variables. Tests use an in-memory backend | Spec 8.1 |
| Providers in W4 | Claude, OpenAI, Mistral, OpenRouter, Ollama and a **generic OpenAI-compatible** one. Gemini later | W4 acceptance criterion plus the most common local servers |

## Decisions taken while building (trivial or forced by the spec)

- **Own agent loop on the Messages / Chat Completions APIs**, not a hosted agent service: the loop
  must run local Windows tools under GuildaOS's own policy engine (T0–T3, approvals) and must work with
  every provider, including local models.
- **Neutral message format** (`guilda_core.types`) translated per provider. Assistant turns keep the
  provider's native content as well, and it is sent back **unchanged** to the same provider. Claude's
  thinking blocks must be returned exactly as they were received.
- **Claude request settings:** adaptive thinking, `effort = "medium"` by default (multi-step tool use),
  streaming, automatic prompt caching (`cache_control`), and **server-side refusal fallbacks**
  (`fallbacks = "default"`, beta `server-side-fallback-2026-07-01`). Claude's tool inputs stream
  eagerly (`eager_input_streaming`), so every tool input is validated against its schema before it runs.
- **No default model for the other providers.** Their model names change often, so the user picks one
  (`guilda models -p openai`) and writes it in `core.toml` instead of trusting a name hard-coded here.
- **Providers are registered as entry points** (`guilda_core.providers`). Adding a provider means one
  module plus one line in `pyproject.toml`.
- **Tools in W4:** T0 (read-only, automatic): `fs_read`, `fs_list`, `fs_search` and `system_info`. T1
  (reversible user change, automatic with undo): `fs_write`, limited to the user's profile folder; the
  previous content is journalled and `guilda undo` restores it. T2/T3 are **refused** until
  `GuildaPrivSvc` exists (W5). Tool names use `_` because the APIs do not accept `.` in tool names.
- **Secrets filter:** `fs_read` refuses obvious secret files (`.env`, SSH keys, `*.pem`/`*.key`, browser
  and credential stores), and tool output is labelled as untrusted content (spec 10.1–10.2).
- **Licences** (LICENSING.md): `src/guilda-core` is Apache-2.0; the CLI in `src/guilda-cli` is
  GPL-3.0-or-later and imports the core, not the other way round.

## Deferred

Provider routing and fallback between providers, cost accounting in currency (tokens are counted per
session already), Gemini, vision, and the `%ProgramData%` runtime packaging (W6/W10).
