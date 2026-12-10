# Add a model provider

A provider connects `guilda-core` to a model API. Every front end uses it the same way: `guilda`, the
daemon behind the shell and the Tauri window, and `guilda-mcp`. Read
[ADR-0012](../decisions/0012-guilda-core.md) first.

> If the service speaks the OpenAI Chat Completions API, you may not need code. The `compatible` provider
> takes a `base_url`:
>
> ```toml
> [providers.compatible]
> base_url = "http://localhost:1234/v1"
> model = "my-model"
> ```

## 1. The interface

A provider implements `guilda_core.providers.base.Provider`:

```python
class Provider(Protocol):
    name: str
    capabilities: Capabilities          # tools, streaming, ...

    def chat(self, request: ChatRequest) -> AsyncIterator[Event]: ...
    async def count_tokens(self, request: ChatRequest) -> int: ...
    async def list_models(self) -> list[ModelInfo]: ...
```

`chat` streams `TextDelta` and tool-use events and ends with **exactly one** `Completed`. `Completed`
carries the assistant `Message`, the stop reason (`end_turn`, `tool_use`, `max_tokens`, `refusal` or
`error`) and the `Usage`. Turn API errors into `ProviderError(name, message)`, and never include the key in
the message.

Look at `providers/mistral.py` for a small example on an official SDK. `providers/openai_compatible.py`
shows the shared helpers: `to_chat_messages`, `to_chat_tools`, `parse_arguments` and `estimate_tokens`,
for APIs without a token-counting endpoint.

## 2. The factory and the entry point

Each provider module has a factory that gets the `ProviderConfig` (`model`, `max_tokens`, plus any other
keys from `[providers.<name>]` in `options`) and the key from Credential Manager:

```python
def create(config: ProviderConfig, api_key: str | None) -> ExampleProvider:
    if not api_key:
        raise ProviderError("example", "no API key: run 'guilda key set example'")
    return ExampleProvider(ExampleClient(api_key=api_key))
```

Register it in `src/guilda-core/pyproject.toml`:

```toml
[project.entry-points."guilda_core.providers"]
example = "guilda_core.providers.example:create"
```

Re-run `pip install -e "src/guilda-core[dev]"` so the entry point is picked up. A provider in **another
package** can register under the same group, and `guilda-core` finds it without any change.

If the provider needs a new SDK, add it to `dependencies` with a range. Then refresh the wheelhouse lock
with `pwsh tools/release/Update-GuildaWheelhouseLock.ps1` and commit
`tools/release/wheelhouse/requirements.txt` ([ADR-0020](../decisions/0020-supply-chain.md)). CI fails
until the lock includes it.

## 3. Defaults, keys and prices

- `config.py` `DEFAULTS["providers"]`: add `"example": {"max_tokens": ...}`. Give it no default model
  unless the owner chooses one (ADR-0012).
- A provider that needs no key, such as a local server, goes into `KEYLESS` in
  `guilda-cli/guilda_cli/main.py`. It also goes into `FREE_PROVIDERS` in `pricing.py` if its use costs
  nothing.
- Prices live in `pricing.py`. Add them only with a source and a date (`PRICES_SOURCE`,
  `PRICES_VERIFIED_ON`), and log them in `docs/verification/`. Otherwise cost shows as unknown, and the
  user can add `[pricing."<model>"]` themselves.

## 4. Tests

In `src/guilda-core/tests/test_providers.py`, test against **recorded HTTP** (`conftest.Recorder`, `sse`),
never the real API. Cover:

- a plain answer and a tool call, checking the request body you send;
- the stop reasons and the usage;
- an API error that becomes a `ProviderError`, without the key in the message;
- `available_providers()` lists the new name.

Then run `ruff check .`, `mypy --strict .` and `pytest`.

## 5. Docs

Add the provider to `docs/user/en/assistant.md` and `docs/user/es/asistente.md`, with its key command and
any `core.toml` keys. If its terms of use matter, for example where data goes, say so there.
