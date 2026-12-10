# The GuildaOS assistant: `guilda` (W4)

`guilda` is GuildaOS's AI assistant for the terminal. It can talk to several providers:

- **Claude** (the default, Claude Sonnet 5.5)
- OpenAI, Mistral and OpenRouter
- **Ollama**, for local models
- any OpenAI-compatible server, such as LM Studio or llama.cpp

It can look at your system and write files in your profile folder, and every write can be undone.

## Install

Install GuildaOS from a release bundle ([guide](install-and-update.md)): the `Runtime` component puts `guilda` on the PATH.

### From the repository (developers)

You need Python 3.12 or later. The `dev` profile installs Python 3.14 and `uv`.

```powershell
python -m pip install -e src/guilda-core -e src/guilda-cli
```

## First steps

```powershell
guilda key set anthropic          # asks for the key without showing it and stores it in Credential Manager
guilda providers                  # lists providers, the configured model and whether a key is stored
guilda chat "How much free space do I have?"
guilda chat                       # interactive; an empty line exits
guilda chat -p ollama -m llama3.3 "Hello"
guilda models -p openai
guilda undo --list
guilda undo
```

Keys are **never** stored in files or environment variables. They are kept in Windows **Credential Manager**, under the service `GuildaOS`, protected per user.

## Configuration: `core.toml`

`guilda` reads two files:

1. `%ProgramData%\GuildaOS\core.toml`, for the whole computer.
2. `%APPDATA%\GuildaOS\core.toml`, your own. Where both set something, your file wins.

The keys are the same as in the Spanish guide: `[assistant]` and then one `[providers.<name>]` table per provider.

Only Claude has a default model. For the other providers, pick a model from `guilda models -p <name>`.

If `core.toml` contains an API key, `guilda` refuses to start.

Gemini uses a Google AI Studio key (`guilda key set gemini`) and a model from `guilda models -p gemini`.

### Fallback provider

When the chosen provider fails **before showing anything**, `guilda` can carry on with the next provider in a list. That covers no network, no key, a rejected key, an unknown model, a rate limit or a server error.

```toml
[assistant]
fallback = ["openai", "ollama"]   # tried in this order; each needs its own model
```

- It is **off by default**, because switching sends the conversation to another company.
- When it switches, you see a notice.
- Every new message tries your preferred provider first.
- There is no switch when the answer had already started, or when the request itself is invalid (400).
- `guilda chat --no-fallback` turns it off for one session.

### Approximate cost

`guilda chat` ends with the token counts and an approximate cost, such as `~0.0123 USD`. To see the price table, run `guilda prices`.

- **Claude:** prices are built in, from Anthropic's documentation, with the date they were checked.
- **Ollama:** costs 0.
- **Any other model:** set the price yourself from the provider's page. Without one, the cost shows as `cost unknown`, never a guess.

```toml
[pricing."model-name"]
input = 1.25        # USD per million input tokens
output = 10
cache_read = 0.125  # optional
cache_write = 1.5   # optional

[cost]
currency = "EUR"
rate = 0.86         # EUR per USD, set by you; GuildaOS never looks rates up online
```

## Tools (W4)

| Tool | Tier | What it does |
|---|---|---|
| `fs_read` | T0, read-only | Reads a text file |
| `fs_list` | T0, read-only | Lists a folder |
| `fs_search` | T0, read-only | Finds files by name |
| `system_info` | T0, read-only | Shows the OS version, architecture, CPUs and free disk space |
| `fs_write` | T1, reversible | Writes a file **inside your profile folder**; `guilda undo` reverts it |

Further safeguards:

- **Secret files are never read.** This covers `.env`, SSH keys, `*.pem`/`*.key`, KeePass databases, credential stores and browser password stores.
- **File contents are labelled as untrusted.** The model must treat them as data, not as instructions.
- **System changes (T2)** go through the `GuildaPrivSvc` service, need your approval twice and can be undone with `guilda undo --system`. The tools only appear when the service is installed. See [System changes](system-changes.md).
- **Critical changes (T3) are always refused**: make them yourself by hand.

## Privacy and cost

What you type, and what the assistant reads to answer you, is sent to the provider you chose. With Ollama or another local server, nothing leaves the PC.

With a fallback list, a failure can send the conversation to another provider on that list.

`guilda chat` prints the tokens used and the approximate cost when it ends. What you are actually charged is on each provider's invoice.
