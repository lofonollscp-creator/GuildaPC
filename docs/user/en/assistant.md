# The GuildaOS assistant: `guilda` (W4)

`guilda` is GuildaOS's AI assistant for the terminal. It can talk to several providers:

- **Claude** (the default, Claude Sonnet 5.5)
- OpenAI, Mistral and OpenRouter
- **Ollama**, for local models
- any OpenAI-compatible server, such as LM Studio or llama.cpp

It can look at your system and write files in your profile folder, and every write can be undone.

## Install (from the repository for now)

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
- **System changes (T2) and critical changes (T3) are refused** until `GuildaPrivSvc` exists, in milestone W5.

## Privacy and cost

What you type, and what the assistant reads to answer you, is sent to the provider you chose. With Ollama or another local server, nothing leaves the PC.

`guilda chat` prints the number of tokens used when it ends.
