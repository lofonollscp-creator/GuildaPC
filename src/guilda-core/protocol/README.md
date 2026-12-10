<!-- SPDX-License-Identifier: Apache-2.0 -->
# guilda-core UI protocol, version 1 (with the 1.1 additions)

This is how a chat window talks to `guilda-core`, the assistant's core process (ADR-0003, ADR-0014).
The machine-readable definition is [`guilda-core.schema.json`](guilda-core.schema.json) (JSON Schema
2020-12). The [`conformance/`](conformance/) vectors are tests that the daemon (`tests/test_protocol.py`)
and every UI (`src/guilda-ui/winui/tests`) must pass. This folder is Apache-2.0 so other clients can
implement it.

## Transport

- **Windows:** the named pipe `\\.\pipe\guilda-core-<SID>`, where `<SID>` is the user's SID, for example
  `S-1-5-21-…-1001`.
  - Its DACL allows only that user.
  - The daemon creates it with `FILE_FLAG_FIRST_PIPE_INSTANCE`, so it refuses to start if the name
    already exists.
  - It rejects remote clients.
  - A client that started the daemon should check that the pipe's server process is the one it started
    (`GetNamedPipeServerProcessId`).
- **Anywhere:** `guilda-core --stdio` serves a single client on stdin/stdout. Tests and debugging use it.
- **Framing:** JSON-RPC 2.0. Each message is one compact UTF-8 JSON object ending in `\n`, at most
  1 MiB per line. A longer line closes the connection. Batches are not supported.

## Lifecycle

1. The first request must be `initialize` with `{"protocol": 1}`. Every other request before it gets
   `-32006`. A different protocol number gets `-32007`, and `data.supported` lists the numbers the
   daemon accepts.
2. `session.open` creates a session. Pass `conversation_id` to resume a stored conversation; the result's
   `messages` then holds what to show. Pass `save: false` to keep the conversation out of history.
   Sessions belong to the connection that opened them.
3. `session.send` returns a `turn_id` at once. The turn's output then arrives as notifications:
   - `turn.text`: a piece of the answer
   - `turn.provider_switched`
   - `turn.tool_started` and `turn.tool_finished`
   - `approval.requested` and `approval.closed`
   - then exactly one of `turn.completed` or `turn.failed`.

   A session runs one turn at a time; a second `session.send` gets `-32002`. `turn.cancel` stops the turn.
4. **Approvals.** For a change that needs the user's consent, the daemon sends `approval.requested`.
   The UI answers with `approval.respond {approval_id, approved}`.
   - Show `reason` whole: for system changes (T2) it contains GuildaPrivSvc's plan, which the user
     approves a second time in the service's own Windows dialog.
   - No answer within `timeout_s` counts as a rejection.
   - Closing the connection rejects everything still pending and cancels its turns.
   - `approval.closed` reports how each request ended: `approved`, `rejected`, `expired` or `cancelled`.
5. **Undo.** `undo.list` and `undo.apply` take `scope`:
   - `user`: file changes, from the journal shared with `guilda undo`.
   - `system`: GuildaPrivSvc's journal. Applying asks for confirmation in the service's own dialog.
6. **History.** `history.list` lists conversations, newest first. An entry with `readable: false` could
   not be decrypted, for example because it came from another user or machine. `history.delete` takes
   `conversation_id` or `all: true`.
7. `shutdown` stops the daemon. The tray uses it when the user quits.

### Version 1.1 additions

Additions keep `"protocol": 1`. A core announces them in the `initialize` result's `features`; a client
uses one only when it is listed, and a missing `features` means none.

- **`attachments`** (ADR-0015). `session.send` takes `attachments: [{"path": "C:\\..."}]`, at most 10.
  - The daemon reads each file as the user, before it answers. Text (UTF-8, or UTF-16 with a BOM) is
    limited to 512 KiB, and PNG, JPEG, GIF or WebP images to 5 MiB. Together they may not exceed
    20 MiB. Content decides the type, not the file name.
  - A refused file fails the request with `-32008`, and no turn starts. `data.path` names the file and
    `data.reason` says why.
  - The model receives text wrapped in `<untrusted source="file" name="...">`. Images are sent as
    images to providers that accept them, and as a label otherwise.
  - Stored conversations keep the files, so a user turn in `messages` may list `attachments`
    (`name` and `media_type`).

Responses and notifications can interleave. A turn's notifications never arrive before the
`session.send` response that names the turn.

## Errors

| Code | Meaning |
|---|---|
| -32700 / -32600 / -32601 / -32602 / -32603 | JSON-RPC: parse error, invalid request, unknown method, invalid params, internal error |
| -32001 | unknown session (or one owned by another connection) |
| -32002 | busy: a turn is running, or too many sessions are open |
| -32003 | provider error, such as no key or an unknown model |
| -32004 | GuildaPrivSvc refused or is unavailable (`data.code` has the service's code) |
| -32005 | not found: conversation, approval or undo entry |
| -32006 | `initialize` first |
| -32007 | unsupported protocol version |
| -32008 | attachment refused (1.1): `data.reason` is `not_absolute`, `not_found`, `not_a_file`, `too_large`, `too_many`, `binary` or `unreadable` |

## Conformance vectors

Each file sets up the test and then lists the exchange:

- `script` gives the scripted provider's model calls, one entry per call:
  - `blocks` holds `text` and `tool_use` entries, and `stop` gives the stop reason.
  - `hold: true` makes the call wait until it is cancelled.
  - `echo_attachments: true` first answers with the attachments of the last user turn, as the model
    received them (a model without vision).
- The test daemon has two tools:
  - `demo_read` (T0) returns `read: <value>`.
  - `demo_change` (T1, no undo, so it is asked) returns `changed: <value>`.
- `steps` lists the exchange in order:
  - `client`: a request or notification to send.
  - `client_raw`: a raw line to send, such as invalid JSON.
  - `server`: the next message expected.
  - `server_unordered`: the next messages, in any order.

  A client step marked `invalid` breaks the schema on purpose, to check that the server refuses it too.

Placeholders in expected messages:

- `"$any"` matches any value.
- `"$save:name"` matches any value and remembers it.
- `"${name}"` is replaced by a value remembered earlier.
- `"$fixture:name"` (in client steps) is replaced by the absolute path of `conformance/fixtures/name`.

Matching rules:

- In an expected object, only the listed keys are checked. A server may add keys; a client must ignore
  keys it does not know.
- Lists and scalars must match exactly.
