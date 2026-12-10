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

Vision, and the `%ProgramData%` runtime packaging (W6/W10).

## Addendum 2026-12-10: W4 extension (owner's choice at the end of W4)

The owner asked to extend W4 with Gemini, provider fallback and cost estimates (and, in W3, a stricter
`.msu` signature check, see ADR-0011 and `docs/verification/2026-12-w3.md`).

| Topic | Decision |
|---|---|
| Gemini | Seventh provider, `gemini`, through the official `google-genai` SDK (3.9, `httpx2`), Gemini API with an API key from the Credential Manager. No default model, like the other non-Claude providers. Its own turns are kept in `Message.native` and replayed exactly as received (thought signatures, also on parts with empty text). Turns written by another provider are sent as **text**, never as function-call parts, so no thought signature is ever invented. Tool-call ids made up locally (Gemini sent none) are never sent back. |
| Fallback | `assistant.fallback = [...]`: providers tried in order when the current one fails **before anything was shown** with no status (network, no key), 401, 403, 404, 408, 409, 429 or 5xx. A 400/413 or a failure after text was shown is raised as before. **Empty by default**: a fallback sends the conversation to another company, so the owner opts in. Every new message starts again with the preferred provider; a provider whose key is missing at start is skipped with a notice. `guilda chat --no-fallback` turns it off. This is on top of Claude's server-side model fallback, which stays. |
| Usage | `Usage.input_tokens` now means the input neither read from nor written to the cache, for every provider; `cache_write_tokens` added. OpenAI's `cached_tokens` and Gemini's `cachedContentTokenCount` are split out; Gemini's thinking tokens count as output. |
| Cost | `guilda_core/pricing.py`: USD per million tokens. The built-in table holds **only prices taken from the provider's documentation** (Claude Fable 5.2, Opus 5.5, Sonnet 5.5; 5-minute cache writes). Haiku 5.5 is left out because its price depends on prompt length. Ollama is free. Every other model is priced by the owner under `[pricing."<model>"]`; without a price the session reports "cost unknown", never a guess. `[cost] currency`/`rate` converts at a rate the owner sets; nothing is looked up online. `guilda prices` shows the table. |
