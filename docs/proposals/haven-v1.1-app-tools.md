# haven.v1.1 — agent runs on Pi-Host, app tools in the app

Status: adopted 2026-12-03 as hub ADR 0008; the contract is now `mySlyy/.github` `contracts/haven/v1` (haven.v1.1), vendored here as `contracts/haven.v1.schema.json`. This page is history; the hub schema wins where they differ.

## Why

Until Mailr 0.12 the agent loop ran on the device (`MailAssistant`: rounds of `chat/stream` with tools,
`tools/list`, `tools/call`, `sources/list`). None of that is in haven.v1 (I-10..I-13). Decision C4: the loop runs
on **Pi-Host** (Node agent runtime in the user's DART), reached via Haven → Slyyd. An app only **exposes tools**
over data that lives on the device (Mailr: its local mail) and shows the run.

## Additions to haven.v1 (minor version haven.v1.1)

All JSON-RPC 2.0, newline-delimited JSON on the Haven socket (`HAVEN_SOCKET`), snake_case names, like haven.v1.
Nothing in haven.v1 changes; a haven.v1.0 Haven answers `assist/run` with `-32601` and the app shows
"not available yet".

| Direction | Message | Kind |
|---|---|---|
| app → Haven | `assist/run` | request |
| app → Haven | `assist/cancel` | request |
| app → Haven | `assist/confirm` | request |
| Haven → app | `assist/event` | notification |
| Haven → app | `app_tools/call` | **request** (new: Haven calls the app) |
| `haven/initialize` | `capabilities.app_tools: true` | client capability |

### `assist/run` (app → Haven)

```json
{"agent": "mailr",
 "prompt": "What did we agree with Schott?",
 "context": {"kind": "reading", "text": "…mail headers and text…", "time_zone": "Europe/Berlin", "now": "2026-11-29T10:00:00Z"},
 "tools": [{"name": "mailr__search_mail", "description": "…", "input_schema": {"type": "object", …}}]}
```

- `agent`: which Pi-Host agent profile (prompt, data-source tools) runs. `mailr` for Mailr.
- `context.kind`: `composing` | `reading` | `mailbox` (app-defined); `text` is what the app knows there.
- `tools`: the app's tools for this run only, namespaced `<app>__<tool>`, `input_schema` = JSON Schema.
- Result: `{"run_id": "r_…"}`. Errors: `-32601` (no assist support), `GRANT_DENIED`, `BUDGET_EXCEEDED`.

### `app_tools/call` (Haven → app, request)

```json
{"jsonrpc": "2.0", "id": "t1", "method": "app_tools/call",
 "params": {"run_id": "r_…", "name": "mailr__search_mail", "arguments": {"query": "Schott"}}}
```

The app answers with `{"content": [{"type": "text", "text": "…"}], "is_error"?: true}`. A tool that fails
is a result with `is_error: true` (the agent sees it); params without `run_id` are a JSON-RPC error `-32602`.
A call for a `run_id` the app has not seen yet (it may arrive before the `assist/run` response) is held until
the response is in. Haven only calls tools the app listed in this run's `tools`. Request ids are Haven's
(string or number); the app echoes them. Any other method Haven sends gets `-32601`.

### `assist/event` (Haven → app, notification)

`{"run_id": "r_…", "kind": …, …}`, in order, per run:

| kind | fields | app shows |
|---|---|---|
| `text` | `text` (append) | answer text |
| `step` | `text`, e.g. "odoo · search partner" | "what Haven did" list |
| `source` | `title`, `uri`? | a cited non-app source (app sources are the app's own tool results) |
| `proposal` | `proposal: {type, …}` | a proposal card (below) |
| `done` | — | end of run |
| `error` | `error: {code, message, data?}` (haven.v1 error codes) | error; end of run |

Events may arrive before the `assist/run` response; the app buffers them by `run_id`. Unknown kinds are ignored.

Proposals (the agent never applies them; the app shows them and the user decides):

- `{"type": "draft", "body", "subject"?, "to"?: [addr], "cc"?: [addr]}` — mail text; the user inserts it.
- `{"type": "event", "title", "start", "end"?, "all_day"?, "location"?, "attendees"?: [addr], "video"?, "notes"?}`
  — ISO 8601 times; the user reviews it in the event editor.
- `{"type": "action", "proposal_id", "title", "detail", "tool", "arguments"}` — a write in a data source
  (`<source>__<tool>`); runs only after `assist/confirm`.

### `assist/confirm` (app → Haven)

`{"run_id", "proposal_id"}` → `{"text": "Task 4711 created"}`. Sent only after the user confirmed the action
in the app (F-2/F-13: write confirms stay in the app). Pi-Host runs the write; Haven still checks the app's
write grant. A proposal stays confirmable for 15 minutes after `done`, or until the connection closes.
Not confirming needs no message.

### `assist/cancel` (app → Haven)

`{"run_id"}` → `{}`. Stops the run (and the model provider's billing). No more events or tool calls follow.

## Grants

`assist/run` needs the app's `agent` grant (Haven settings: "may run agents"; a separate `assist` grant if
Haven prefers); without it `GRANT_DENIED`.
Data-source reads by the agent follow the grants Haven holds for the app; `assist/confirm` needs the app's
write grant for the source. The app's own tools need no grant: the app answers them itself, read-only.

## Mailr (client side, from the release after 0.12.6)

- Offers `mailr__search_mail {query}` (Inbox, Sent, Archive; numbered results `[n]`) and
  `mailr__read_mail {ref}` (text of result `n`, cut at 20 000 characters). Read-only, nothing marked as read.
- Shows mails found by its search as numbered sources; shows `draft`, `event` and `action` proposals.
- On `-32601` or without Haven: "Ask Haven is not available yet." Mailr works fully without Haven (F-5).
