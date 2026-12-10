# Add a tool for the assistant

Tools are what the model can **do**. A model's reply is untrusted input, so a tool is the most sensitive
thing you can add to GuildaOS. Read [ADR-0012](../decisions/0012-guilda-core.md),
[ADR-0013](../decisions/0013-guilda-privsvc.md) and the [threat model](../security/threat-model.md) first.

## 1. Choose the risk tier

| Tier | Meaning | Policy |
|---|---|---|
| T0 | Read only | runs |
| T1 | A reversible change to the user's own files | runs if it can be undone; otherwise asks |
| T2 | A system change | asks, with GuildaPrivSvc's plan; exists only when the service answers |
| T3 | Destructive or critical | refused |

Two rules:

- **A system change is never a T1 tool that elevates.** It is a typed GuildaPrivSvc operation: the service
  validates it, plans it, journals it and can undo it, so it is a T2 tool around `SystemTools`. Adding one
  means a new operation in `src/guilda-privsvc`, with its own tests and threat-model row.
- **Nothing may touch the never-list:** Defender, the firewall, UAC, SmartScreen, BitLocker, Secure Boot,
  VBS/HVCI, boot, SAM/LSA, disk partitioning and credentials. The AI cannot change its own policy or the
  service either (spec §3.5 and §8.5).

## 2. Define it

A tool is a `guilda_core.tools.base.Tool`:

```python
Tool(
    "fs_count", "Count the files under a folder in the user's profile.",
    {"type": "object", "properties": {"path": {"type": "string"}},
     "required": ["path"], "additionalProperties": False},
    RiskTier.T0, True, lambda a: _fs_count(a, home),
    untrusted_output=True,      # names come from the disk: label them as untrusted text
)
```

The fields that matter:

- **The name** may use only letters, digits, `_` and `-`.
- **The input schema** is enforced before the handler runs (`validate_input`). Keep
  `additionalProperties: false` and give limits (`minimum`, `maximum`).
- **`reversible`.** A T1 tool records its change in the `UndoJournal`, so `guilda undo` works.
- **`untrusted_output=True`** for anything that returns text someone else wrote, such as files or web
  pages. The session wraps it so it cannot be mistaken for instructions (spec §10.1).
- **`preview`** describes exactly what will happen. The user approves that text.
- **`always_ask=True`** for changes to code GuildaOS loads (W9). These tools are asked every time and are
  never offered over MCP.
- A handler reports expected failures by raising `ToolError`. Paths go through `canonical()` and
  `is_secret()`. Refuse links that leave the allowed folder.

Add it where it belongs:

- `tools/builtin.py` for user-level tools;
- `tools/system.py` for T2;
- `tools/local.py` for local packages.

`app.create_session` (the CLI and the daemon) and `guilda_mcp/server.py` build the same registry. A new
tool is offered everywhere, under the same policy. Check how it looks over MCP: the read-only and
destructive hints come from its tier.

## 3. Tests

In `src/guilda-core/tests/` (see `test_core.py`), cover:

- the happy path, and invalid input that never reaches the handler;
- every refusal: paths outside the allowed folder, secrets, links, sizes;
- for T1, that `guilda undo` reverts it;
- the policy decision for the tier (`test_policy_tiers`);
- for a T2 tool, that it is absent when the service is unavailable, and that it applies only the plan the
  user approved.

Add a row to the threat model if the tool reaches anything new.

## 4. Docs

Describe the tool, and what it asks, in `docs/user/en/assistant.md` and `docs/user/es/asistente.md`. For a
T2 tool, use `system-changes.md` and `cambios-de-sistema.md` instead.
