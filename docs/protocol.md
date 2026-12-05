# Activity Protocol v1

Status: draft for implementation, 2026-12-05. Defined in this repo; implemented by Visor and by the multiplexer board (arfct/multiplexer). The implementation plan is [plans/2026-12-05-activity-protocol.md](plans/2026-12-05-activity-protocol.md).

The words MUST, SHOULD and MAY are used as in RFC 2119.

## 1. Overview

The protocol describes units of agent work ("items") and moves them between programs. It has four parts:

| Part | Direction | Transport | Section |
| --- | --- | --- | --- |
| Item model | all | JSON | 2, 3 |
| Local providers | tool on this Mac to Visor | files, hooks, commands | 4 |
| Remote protocol | host to subscriber | HTTP GET, Server-Sent Events | 5 |
| Push API | reporter to Visor | HTTP POST, PUT, DELETE | 6 |

Terms:

- **Item**: one unit of work: a conversation, a coding session, a subagent, a pull request, a CI run.
- **Origin**: the host where an item is observed. One machine is one origin.
- **Source**: the thing within an origin that produced the item: `claude-code`, `hermes`, `github`, `ci`.
- **Provider**: code in Visor that observes one local tool and produces items for one source.
- **Server**: a program that serves the remote protocol. The multiplexer board and Visor are both servers.
- **Relay**: a server that also forwards items from other origins.
- **Client**: a program that reads a server. Visor is a client; so is a relay reading its peers.

An item's identity is the triple (`origin`, `source`, `id`). The same triple from any path is the same item. Everything about deduplication follows from that rule.

Design constraints: HTTP, JSON and SSE only; a server is implementable in stdlib Python 3.9 and a client in Swift with URLSession on macOS 14; no polling when the server can stream; today's Visor push API and item JSON keep working unchanged.

## 2. Item model

An item is a JSON object. Field names are snake_case. A receiver MUST ignore fields it does not know. Absent and `null` mean the same thing.

| Field | Type | Required | Meaning |
| --- | --- | --- | --- |
| `id` | string, 1 to 200 chars | yes | Unique within (`origin`, `source`). Stable for the life of the item. |
| `title` | string, up to 200 chars | yes | First line of the row. |
| `source` | string, `[a-z0-9][a-z0-9._-]{0,63}` | set by server | The producer within the origin. In the push API the URL path or the receiver supplies it (section 6). |
| `origin` | string, `[a-z0-9][a-z0-9._-]{0,62}` | set by server | The origin's id (section 5.2). A server MUST set it on every item it serves. |
| `via` | array of strings | no | Origin ids of the relays the item passed through, first relay first. Absent or `[]` means the server observed the item itself. |
| `kind` | string | no | What the item is. See 2.1. Default `task`. |
| `tool` | string | no | The software doing the work: `claude-code`, `claude-desktop`, `codex`, `gemini-cli`, `hermes`, `github`, or any other name. |
| `platform` | string | no | Where a person talks to it: `discord`, `slack`, `desktop`, `terminal`, `github`, `web`. |
| `parent` | string | no | `id` of the parent item. The parent is in the same origin and source unless the next two fields say otherwise. |
| `parent_source` | string | no | The parent's `source`, when it differs. |
| `parent_origin` | string | no | The parent's `origin`, when it differs. |
| `state` | string | no | One of the seven states in section 3. Default `running`. |
| `state_since` | time | no | When the item entered its current state. |
| `detail` | string, up to 500 chars | no | One line: what it is doing now, or why it is in its state. |
| `summary` | array of up to 2 strings, each up to 200 chars | no | Line 1: what the item is about. Line 2: where it stands. Shown in place of `title` and `detail` when present. |
| `ask` | string, up to 500 chars | no | What a person must do or answer. Meaningful in `needs_input` and `blocked`. |
| `progress` | number, 0 to 1 | no | Fraction complete. Absent means unknown. |
| `project` | string | no | Project slug. Key into the directory's `projects` (2.3). Also shown as text. |
| `people` | array of strings | no | Person ids, keys into the directory's `people`. The first is the person the item belongs to or waits on. |
| `url` | string | no | Opened on click: an app deep link (`discord://`, `claude://`), an https URL or a file URL. |
| `web_url` | string | no | Opened instead when nothing handles `url`. |
| `links` | array of `{ "label": string, "url": string }`, up to 8 | no | Further places to go: the pull request, the wrap post, the thread. |
| `icon` | icon (2.5) | no | Image for the row. Overrides the project's icon. |
| `color` | string | no | LED color as hex (`#RGB`, `#RRGGBB`, `#RRGGBBAA`). Overrides the state's color. |
| `model` | string | no | Model name, as the tool reports it. |
| `cwd` | string | no | Working directory on the origin. |
| `branch` | string | no | Git branch. |
| `started_at` | time | no | When the item began. |
| `updated_at` | time | no | When the item last changed or showed activity. Default: arrival time. |
| `ended_at` | time | no | When it finished. Set only in `done` and `failed`. |
| `ttl` | number, seconds | no | The receiver drops the item this long after `updated_at` unless it is refreshed. Default: section 2.4. |
| `meta` | object, up to 4 KB serialized | no | Producer-specific data. Clients MUST NOT depend on it for display. |

**Time** is either a JSON number of epoch seconds (fractions allowed) or an ISO 8601 string with a zone (`2026-12-05T16:38:54Z`, fractional seconds allowed). Receivers MUST accept both. Servers of the remote protocol SHOULD send epoch seconds.

Strings longer than their limit are truncated by the receiver, not rejected. An item over 16 KB serialized is rejected (push: `413`; remote: the client skips it).

### 2.1 Kinds

`kind` is an open vocabulary. A client shows an unknown kind as `task`.

| Kind | Meaning | Multiplexer kind |
| --- | --- | --- |
| `conversation` | A chat thread between people and an agent | `conversation` |
| `session` | A coding-agent session in a terminal or app | `claude-code` |
| `subagent` | An agent started by another item | `subagent` |
| `delegation` | Background work handed off by another item | `delegation` |
| `job` | A scheduled job | `cron` |
| `process` | A command or background process | `process` |
| `pr` | A pull request | `pr` |
| `issue` | An issue | `issue` |
| `run` | A CI run | `run` |
| `alert` | A fault in the origin itself: gateway unreachable, platform disconnected | platform alert rows |
| `task` | Anything else | none |

### 2.2 Nesting

`parent` makes a tree. A client that draws nesting places an item under its parent when the parent is present, and at the top level when it is not. A parent row SHOULD show the strongest state in its subtree (order in section 3) as a badge. Cycles are a producer bug; a client breaks one by treating the item whose key sorts first as top level.

### 2.3 Directory

Project and person details are sent once, not on every item. The directory is an object with two maps:

```json
{
  "projects": {
    "visor": { "title": "Visor", "icon": "icon/visor", "symbol": "symbol/visor", "color": "#e8457a", "url": "https://github.com/arfct/visor" }
  },
  "people": {
    "nicholas": { "name": "Nicholas", "avatar": "https://github.com/<login>.png?size=80", "agent": false }
  }
}
```

| Map | Field | Type | Meaning |
| --- | --- | --- | --- |
| `projects.<slug>` | `title` | string | Display name |
| | `icon` | icon (2.5) | The project's app icon, usually real. |
| | `symbol` | icon (2.5) | Line symbol, usually a template. Used when `icon` is absent. |
| | `color` | string | Hex color for the project |
| | `url` | string | The project's home |
| `people.<id>` | `name` | string | Display name |
| | `avatar` | icon (2.5) | The person's picture, usually real |
| | `agent` | boolean | True when the person is an agent |

All directory fields are optional. A slug or person id with no directory entry is shown as its own text.

### 2.4 Lifetime

A receiver drops an item when:

- its `ttl` has passed since `updated_at`; or, with no `ttl`,
- it is `done` or `failed` and `updated_at` is more than 30 minutes old; or
- it is in any other state and `updated_at` is more than 6 hours old.

These are today's Visor defaults. Items held from a remote server are instead governed by that server: they live until the server removes them or the connection is lost for 120 seconds (5.6).

### 2.5 Icons

An icon (`icon` on an item, `icon`, `symbol` and `avatar` in the directory) is a string or an object:

```json
"icon": "icon/visor"
"icon": { "url": "symbol/visor", "template": true, "color": "#e8457a" }
```

| Field | Type | Meaning |
| --- | --- | --- |
| `url` | string, required | https, file or data URL, or a relative reference (5.8) |
| `template` | boolean | `true`: a template, drawn as a mask in a tint. `false`: a real image, drawn as it is. Absent: inferred. |
| `color` | string | Hex tint for a template. Ignored for a real image. |

A string is `{ "url": <string> }`. **Inference**, when `template` is absent: an SVG (a `.svg` path, an `image/svg+xml` data URL, or a body beginning `<svg`) is a template; anything else is real. Any format can be a template when `template` is `true`; PNG and PDF templates use their alpha channel as the mask.

A template's **tint** is the first of: the icon's `color`; the item's `color`; the state's color when the item is in an attention or active state (`needs_input`, `blocked`, `running`, `waiting`); the row's text color. A real raster image is drawn with app-icon rounded corners; a real vector image (SVG, PDF) without them. The same rules apply to directory icons, using the item the icon is shown for.

Producers SHOULD send the object form for project app icons (`"template": false`) and line symbols (`"template": true`) so that clients need not infer. A receiver that writes the pre-v1 shape (`GET /v1/items`, section 6) writes the string form.

## 3. States

Seven states, fixed for v1. Servers MUST send exactly these strings.

| State | Meaning | A person must act |
| --- | --- | --- |
| `needs_input` | Stopped on a question or a permission prompt. It continues when a person answers. | yes |
| `blocked` | Cannot continue for another reason: an error to fix, failed checks, a limit, a lost connection. | usually |
| `running` | Working now. | no |
| `waiting` | Finished a turn. The next move is a person's, and nothing specific was asked. | optional |
| `idle` | Nothing happening and nothing expected. | no |
| `done` | Ended normally. | no |
| `failed` | Ended with an error. | no |

`needs_input` and `blocked` are the attention states. The order above, then `failed` before `done` before `idle` for finished and quiet items, is the recommended display order: `needs_input`, `blocked`, `running`, `waiting`, `failed`, `done`, `idle`.

### 3.1 Mapping

| Multiplexer (schema 1) | v1 | Visor today | Note |
| --- | --- | --- | --- |
| `needs-input` | `needs_input` | `waiting` | New state in Visor |
| `blocked` | `blocked` | `waiting` | New state in Visor |
| `working` | `running` | `running` | |
| `waiting` | `waiting` | `waiting` | Same meaning: the turn ended, the person may reply |
| `idle` | `idle` | `idle` | |
| `ended` | `done` | `done` | `failed` instead when the record says it ended on an error (a CI run whose `conclusion` is `failure` or `startup_failure` and that the board does not already mark `blocked`) |
| none | `failed` | `failed` | |

Receivers MUST accept these aliases on input and normalize them: `needs-input`, `asking` to `needs_input`; `working`, `busy` to `running`; `ended`, `finished` to `done`; `error`, `crashed` to `failed`. Matching is case-insensitive. Any other unknown value becomes `idle`; the item is kept.

Visor's five existing states keep their names and meanings, so every item accepted today is a valid v1 item.

## 4. Local providers

A provider observes one tool on this Mac and produces items for one source under the local origin. Providers live in VisorCore and use Foundation only (FSEvents through `DispatchSource` or `FSEventStream`, SQLite, `Process`). Anything that needs AppKit (running applications) is injected by the app target through a protocol.

### 4.1 Lifecycle

1. **Probe.** At launch, each enabled provider checks its paths. A provider whose tool is absent reports `absent` and costs nothing further.
2. **Re-probe.** Visor watches the parent directories of the probe paths (`~`, `~/Library/Application Support`) for creation of the names it knows, so a tool installed later is found without a restart. No timer.
3. **Watch.** A found provider opens an FSEvents stream on its data directories with a latency of 0.5 seconds. On an event it re-reads only the changed file (the last 64 KB of a JSONL transcript) and re-infers that item.
4. **Timers.** States that change with the clock (`running` to `waiting` after quiet time, `waiting` to `idle`) are driven by one one-shot timer per item, set to the next transition. No provider wakes on an interval.
5. **Hooks.** Where a tool has hooks, they post to Visor's local endpoint (4.9). Hooks are exact where file inference guesses. They are opt-in: Visor never edits a tool's settings file without being asked.

When a hook and the file watcher describe the same item, the hook's state holds until a later hook event arrives or the transcript shows a newer user record.

Provider status is one of `absent`, `watching`, `error`, `disabled`, with a message, and is listed with the sources (5.3 `origins[].sources`).

Each provider section below says what was verified. "Verified locally" means read on Magritte (macOS 27.2.1) on 2026-12-05. "Docs" means the vendor's documentation was read that day and nothing was run. "Unverified" means third-party write-ups only; the implementer must confirm on a machine that has the tool before shipping the provider enabled.

### 4.2 Claude Code

Source `claude-code`. Kind `session`, or `subagent` for a transcript whose records have `isSidechain: true`. Item `id` is the session UUID (the transcript's file name without `.jsonl`). `meta.seat` holds the config directory's suffix (`danvers` for `~/.claude-danvers`), absent for `~/.claude`.

**Discovery.** Every directory matching `~/.claude` or `~/.claude-*` that contains `projects/`, plus `$CLAUDE_CONFIG_DIR` when set. Verified locally: `~/.claude`, `~/.claude-geist`, `~/.claude-danvers`, `~/.claude-falken`.

**Data.** `<root>/projects/<encoded-cwd>/<session-uuid>.jsonl`, one JSON record per line, appended as the session runs. `<encoded-cwd>` is the working directory with `/` and `.` replaced by `-`. Verified locally with Claude Code 2.1.311 and 2.1.317.

| Record `type` | Fields used | Use |
| --- | --- | --- |
| `user` | `timestamp`, `cwd`, `gitBranch`, `sessionId`, `isSidechain`, `permissionMode`, `message.content` | A prompt, or a `tool_result` block answering a tool call |
| `assistant` | `timestamp`, `message.stop_reason` (`tool_use`, `end_turn`), `message.content[].type == "tool_use"` with `name` and `id`, `requestedModel` | A model reply |
| `system` with `subtype: "stop_hook_summary"` | `timestamp` | Marks a finished turn |
| `custom-title` | `customTitle` | Title |
| `agent-name` | `agentName` | Title when there is no custom title |
| `last-prompt` | `lastPrompt` | Title of last resort, clipped to 80 chars |
| `cost-state` | `totalCostUSD`, `totalDuration` | Written when the process exits. Verified: it was the last record of 14 of 15 finished transcripts. |

Other types seen and ignored: `api-request`, `api-request-blob`, `api-request-shape`, `atis-latch`, `attachment`, `file-history-snapshot`, `file-history-delta`, `queue-operation`, `relocated`, `tools-used`. An unknown type is ignored.

Title: latest `custom-title`, else latest `agent-name`, else `last-prompt`, else the last path component of `cwd`. `project` is the last path component of the git root of `cwd` when Visor can find one, else of `cwd`.

**State rules.** Apply the first that matches, reading the tail of the file. "Quiet" is the time since the file was last written.

| # | Condition | State | Detail |
| --- | --- | --- | --- |
| 1 | The last record is `cost-state` | `done` | `ended_at` is the file's modification time |
| 2 | The last `assistant` record has a `tool_use` named `AskUserQuestion` or `ExitPlanMode` with no later `tool_result` for its `id` | `needs_input` | `ask` is the question text |
| 3 | The last `assistant` record has any other `tool_use` with no later `tool_result`, quiet under 600 s | `running` | The tool's name |
| 4 | As 3, quiet 600 s or more | `waiting` | `quiet; may be waiting for permission` |
| 5 | The last `user` or `assistant` record is `assistant` with `stop_reason: "end_turn"`, under 900 s ago | `waiting` | |
| 6 | As 5, 900 s or more ago | `idle` | |
| 7 | The last such record is `user`, quiet under 120 s | `running` | |
| 8 | Anything else | `idle` | |

Limits of inference: a pending permission prompt writes nothing to the transcript, so rules 3 and 4 cannot tell a long build from a prompt awaiting approval. The hook closes that gap. The 120 s window in rule 7 is the multiplexer's rule (`mux/claude.py`, `RECENT = 120`). The 900 s threshold is `idle_after`, configurable.

A transcript not written for 6 hours produces no item unless rule 2 holds.

**Hook option.** Docs (code.claude.com/docs/en/hooks). Claude Code supports HTTP hooks: an entry `{ "type": "http", "url": ..., "timeout": ... }` posts the event's JSON as the request body. Every event carries `session_id`, `transcript_path`, `cwd`, `permission_mode` and `hook_event_name`. `visor hooks install claude-code` adds this to `<root>/settings.json` for each root, for each event in the table:

```json
{ "hooks": { "Stop": [ { "hooks": [ { "type": "http", "url": "http://127.0.0.1:7531/v1/hooks/claude-code", "timeout": 2 } ] } ] } }
```

| Hook event | Extra fields used | Result |
| --- | --- | --- |
| `SessionStart` | | `idle` |
| `UserPromptSubmit` | | `running` |
| `Notification` | `notification_type`, `message` | `permission_prompt`, `elicitation_dialog`, `elicitation_url_dialog`, `agent_needs_input`: `needs_input` with `ask` = `message`. `idle_prompt`: `waiting`. Others: ignored. |
| `PermissionRequest` | `tool_name` | `needs_input`, `ask` = `Allow <tool_name>` |
| `PostToolUse` | `tool_name` | `running`, `detail` = tool name. Clears a `needs_input` set by a prompt. |
| `Stop` | `last_assistant_message` | `waiting`, `detail` = the message clipped to 500 chars |
| `StopFailure` | | `blocked` |
| `SubagentStart`, `SubagentStop` | | Unverified payload. Deferred. |
| `SessionEnd` | `reason` | `done` |

Unverified: that every event in the table accepts a hook of type `http`. Where one does not, the installer writes a command hook instead: `visor-hook claude-code` (4.9).

### 4.3 Claude desktop app

Source `claude-code` (it enriches the same items). Bundle id `com.anthropic.claudefordesktop`, URL scheme `claude`. Verified locally.

**Discovery.** `~/Library/Application Support/Claude/claude-code-sessions/` exists.

**Data.** `claude-code-sessions/<uuid>/<uuid>/local_<uuid>.json`: one JSON file per Code session started in the app, rewritten as the session changes. Verified locally (one session file).

| Field | Use |
| --- | --- |
| `cliSessionId` | The Claude Code session UUID. Verified: a transcript with this name exists under `~/.claude/projects`. The provider merges onto that item. |
| `title` | Title, replacing the transcript's |
| `cwd`, `model` | As named |
| `createdAt`, `lastActivityAt`, `lastTurnEdgeAt` | Epoch milliseconds: `started_at`, `updated_at`, `state_since` |
| `isArchived` | True: the item is dropped |
| `postTurnSummary.status_category` | `blocked` (the only value observed) maps to `blocked`. Other values are unverified: ignore them and keep the transcript's state. |
| `postTurnSummary.status_detail` | `detail` |
| `postTurnSummary.needs_action`, `turnWrapUp.needsUser` | `ask`, the first that is not empty |
| `turnWrapUp.description` | `summary[1]` |

The merged item gets `tool: "claude-desktop"`, `platform: "desktop"`, and `url` set to open the app. Unverified: a `claude://` link that opens one session. Until one is confirmed, `url` activates the app by bundle id.

Not observable, stated plainly:

- **Chat conversations** in the desktop app are held by the service, not in a readable local file. No items.
- **Cowork sessions**: `local-agent-mode-sessions/` exists and holds plugin files, `manifest.json` and `scheduled-tasks.json`. No per-session record was present on this Mac. Unverified; no items until a session file is examined.

### 4.4 Codex

Source `codex`. Kind `session`. Item `id` is the thread UUID. Not installed on Magritte: everything here is unverified locally. The hooks are from the vendor's docs; the file format is from third-party write-ups and changes between versions.

**Discovery.** `$CODEX_HOME` or `~/.codex` contains `sessions/`.

**Data.** `sessions/YYYY/MM/DD/rollout-<local-time>-<thread-uuid>.jsonl` (older versions: `sessions/rollout-*.jsonl`; some versions compress to `.jsonl.zst`, which the provider skips). Each line is `{ "timestamp", "type", "payload" }`.

| Line `type` | Payload used |
| --- | --- |
| `session_meta` (first line) | `id` or `session_id`, `cwd`, `cli_version`, `originator` (`codex_cli_rs`, `Codex Desktop`) |
| `event_msg` | `payload.type`: `task_started`, `task_complete` (`last_agent_message`), `turn_aborted` |
| `turn_context` | `model` |
| `response_item` | `payload.type`: `function_call` or `custom_tool_call` with `call_id`, and the matching `..._output` |

**State rules.**

| # | Condition | State |
| --- | --- | --- |
| 1 | The last of `task_started`, `task_complete`, `turn_aborted` is `task_started`, quiet under 600 s | `running` |
| 2 | As 1, quiet 600 s or more | `waiting`, detail `quiet; may be waiting for approval` |
| 3 | It is `task_complete`, under 900 s ago | `waiting` |
| 4 | It is `turn_aborted`, or anything older | `idle` |

A rollout has no end-of-session record, so the file provider never reports `done`; the item leaves by the 6 hour rule.

**Hook option.** Docs (developers.openai.com/codex/hooks, config-advanced). Two mechanisms:

- Command hooks in `~/.codex/hooks.json` or inline in `config.toml`. The hook receives one JSON object on stdin with `session_id`, `transcript_path`, `cwd`, `hook_event_name`, `model`. Events used: `SessionStart` (`idle`), `UserPromptSubmit` (`running`), `PermissionRequest` (`needs_input`, `ask` from `tool_input.description` or `Allow <tool_name>`), `PostToolUse` (`running`), `Stop` (`waiting`). `visor hooks install codex` writes entries whose command is `visor-hook codex` with `"async": true`.
- `notify = ["visor-hook", "codex-notify"]` in `config.toml`. Codex appends one JSON argument with `type: "agent-turn-complete"`, `thread-id`, `last-assistant-message`, `input-messages`. Result: `waiting`. The installer sets `notify` only when it is unset.

### 4.5 ChatGPT desktop app

Source `chatgpt`. No items in v1.

What is observable without the user's secrets, as far as could be established without the app installed (unverified locally):

- The classic app (`com.openai.chat`) keeps conversations under `~/Library/Application Support/com.openai.chat/conversations-v2-*` or `-v3-*`, encrypted with a key in the Keychain since version 1.2024.171. Visor MUST NOT read these or ask for the key.
- Whether the app is running is observable through the running-application list. Window titles need Accessibility permission. Neither says whether a reply is in progress.
- The newer combined ChatGPT and Codex app writes Codex-mode threads to `~/.codex/sessions`. The Codex provider covers those.

So the provider probes for the bundle and reports status `absent` or `watching` with the message `no readable activity`, and produces nothing. It exists so the status list is honest and so a later version has a place to land. A ChatGPT task can still be shown by pushing an item (4.8).

### 4.6 Gemini CLI

Source `gemini-cli`. Kind `session`. Item `id` is the hook's `session_id`. Not installed on Magritte. Hooks are from the vendor's docs (geminicli.com/docs/hooks); the session path is unverified.

**Discovery.** `~/.gemini/` exists.

**Data.** Unverified: transcripts under `~/.gemini/tmp/<project-hash>/chats/`, one JSON file per session, rewritten whole. Without a verified format the file provider reports only presence: an item per transcript file written in the last 120 s, state `running`, then `idle`.

**Hook option.** Command hooks in `~/.gemini/settings.json` under `hooks`, with `hooksConfig.enabled` true. The hook gets JSON on stdin with `session_id` and `transcript_path`. `SessionStart`: `idle`. `BeforeAgent`: `running`. `AfterAgent`: `waiting`. `Notification` (the docs' example is tool permission): `needs_input`. `SessionEnd`: `done`. Command: `visor-hook gemini-cli`.

### 4.7 Hermes

Source `hermes`. Kinds `conversation`, `subagent`, `delegation`, `job`, `process`, `alert`. Item `id` is the Hermes session id; delegations are `delegation:<id>` and jobs `cron:<id>`, as the multiplexer names them today.

**Discovery.** `~/.hermes/state.db` exists. Verified locally: SQLite in WAL mode with tables `sessions` (`id`, `source`, `parent_session_id`, `title`, `started_at`, `ended_at`, `end_reason`, `last_activity_at`, `message_count`, `tool_call_count`, `model`, `cwd`, `git_branch`), `session_turn_leases` (`conversation_id`, `expires_at`) and `async_delegations` (`delegation_id`, `parent_session_id`, `state`, `dispatched_at`, `completed_at`).

**Decision.** Visor does not read `state.db` in v1. The multiplexer already holds the state rules (`mux/hermes.py`: an open `clarify` call is `needs_input`; an unexpired turn lease is `running`; a turn ended under `idle_after` ago is `waiting`; and so on), and two implementations of them would drift. Visor's Hermes provider is a probe: when `~/.hermes` exists it requests `http://127.0.0.1:8920/.well-known/activity`, and when that answers it subscribes to it as a remote with `scope=local` (section 5). When it does not answer, the provider's status is `error` with the message `Hermes found; run the multiplexer board to see its activity`.

### 4.8 Visor's terminal

Source `visor-terminal`. Kind `process`. One item per shell tab, `id` the tab's index.

The shell's programs report progress with `OSC 9 ; 4 ; <st> ; <pr> ST` (the ConEmu sequence, also emitted by recent build tools):

| `st` | Result |
| --- | --- |
| `0` | `done`, then removed after 10 s |
| `1` | `running`, `progress` = `pr` / 100 |
| `2` | `failed`, `progress` = `pr` / 100 when given |
| `3` | `running`, no `progress` |
| `4` | `waiting`, `progress` = `pr` / 100 |

`title` is the foreground command when the terminal engine knows it, else `Shell`. This replaces M3 of the Visor plan.

### 4.9 Adding a provider

Four ways, from least work to most.

**Push.** POST items to `http://127.0.0.1:7531/v1/sources/<source>/items` (section 6). Nothing to install.

**Hook endpoint.** `POST /v1/hooks/<provider>` takes a tool's native hook JSON and applies that provider's mapping. Built-in: `claude-code`, `codex`, `codex-notify`, `gemini-cli`. The response is always `200` with body `{}` within 100 ms, so a hook never delays or blocks its tool. An unknown provider is `404`. `visor-hook <provider>` is a shell script in the app bundle (`Visor.app/Contents/Resources/visor-hook`, linked into `~/.local/bin` by the installer) for tools whose hooks run commands: it posts its last argument when given one (Codex `notify` passes the JSON as an argument), else stdin, to the endpoint with a 2 second timeout and always exits 0. `VISOR_PORT` overrides the port 7531. Hooks for a tool whose file provider is off or not built yet (Codex and Gemini CLI in v1) still make items: one per `session_id`, titled by the last component of `cwd`, gone 6 hours after its last hook.

`visor hooks install|remove <tool>` (the app binary: `Visor.app/Contents/MacOS/Visor hooks ...`) honours `$HOME`, refuses a settings file that is not a JSON object, and refuses a tool whose directory does not exist.

**Command.** A config entry runs a program that writes items:

```json
{ "id": "builds", "kind": "command", "command": ["/usr/local/bin/build-status", "--watch"], "mode": "stream" }
```

- `mode: "stream"`: the program keeps running and writes one JSON value per line on stdout. A line that is an item, an array of items or `{"items": [...]}` upserts. `{"replace": [...]}` replaces everything the source holds. `{"remove": ["<id>", ...]}` removes. When the program exits, Visor restarts it with the backoff of section 5.6 and clears its items after 120 s without it.
- `mode: "interval"` with `"interval": <seconds, at least 5>`: the program runs to completion each time and stdout is the source's whole item list. This is polling, for tools that offer nothing else.

Lines over 1 MB are discarded. stderr goes to Visor's log.

**Drop-in file.** A JSON file `~/.config/visor/providers.d/<id>.json` holding one `sources[]` entry (section 8). Visor watches the directory; adding, changing or deleting a file takes effect without a restart. An installer for another tool can add itself this way without editing the user's config.

**Remote.** A tool that serves section 5 on a loopback port is added as a `kind: "activity"` source, or found by the loopback probe when it registers a drop-in file.

Candidates not specified in v1: Cursor (state in `~/Library/Application Support/Cursor/User/globalStorage/state.vscdb`, unverified), opencode, aider. Each can use one of the four ways above today.

## 5. Remote protocol

A server exposes its items over HTTP. A client fetches a snapshot, then holds one SSE stream that carries changes. The server never needs to reach the client.

### 5.1 Endpoints

| Method and path | Purpose | Required |
| --- | --- | --- |
| `GET /.well-known/activity` | Descriptor: who this is, what it supports, where the endpoints are | yes |
| `GET /activity/v1/snapshot` | Everything, now | yes |
| `GET /activity/v1/events` | SSE stream: snapshot, then changes | for capability `events` |

All three are relative to the server's **base URL**: the URL the client was given, without a trailing slash. `https://mux.blue-sun.ts.net` and `https://host.example/tools/board` are both valid bases, so a server mounted under a path prefix works.

Responses are `application/json; charset=utf-8`, except the stream. Servers SHOULD honor `Accept-Encoding: gzip` on the snapshot and MUST NOT compress the stream.

### 5.2 Descriptor

```json
{
  "protocol": "activity",
  "versions": [1],
  "origin": { "id": "magritte", "name": "Magritte" },
  "software": "multiplexer/0.9.0",
  "capabilities": ["snapshot", "events", "relay", "directory"],
  "endpoints": { "snapshot": "activity/v1/snapshot", "events": "activity/v1/events" },
  "auth": "none",
  "heartbeat": 15,
  "limits": { "max_streams": 32, "max_snapshot_bytes": 8388608 }
}
```

| Field | Required | Meaning |
| --- | --- | --- |
| `protocol` | yes | The string `activity`. Anything else: not a server. |
| `versions` | yes | Major versions served. A client uses the highest it shares. |
| `origin.id` | yes | This host's origin id. See below. |
| `origin.name` | no | Display name |
| `software` | no | `name/version`, for logs |
| `capabilities` | yes | Any of: `snapshot`, `events`, `relay` (forwards other origins), `directory` (sends projects and people), `push` (accepts section 6 at this base), `hooks` (accepts `/v1/hooks/*`). A client ignores names it does not know. |
| `endpoints` | no | URL references resolved against the base URL with a trailing slash. Absent: the paths in 5.1. |
| `auth` | no | `none` (default) or `bearer` |
| `heartbeat` | no | Seconds between `ping` events. Default 15. |
| `limits` | no | Advisory |

**Origin id.** Default: the first label of the machine's host name (`gethostname`), lowercased, with characters outside `[a-z0-9._-]` replaced by `-`. Configurable. Visor and a multiplexer on the same Mac MUST arrive at the same id, which this rule gives them. On a tailnet the id SHOULD equal the machine's MagicDNS name, which Tailscale keeps unique. Two hosts with the same origin id are a configuration error; a client that sees one origin id directly from two base URLs keeps the first and reports the second as `duplicate origin id`.

### 5.3 Snapshot

`GET /activity/v1/snapshot[?scope=all|local]`

- `scope=all` (default): this origin's items plus, on a relay, every item it relays.
- `scope=local`: this origin's items only. Relays use this to read peers.

```json
{
  "protocol": "activity",
  "version": 1,
  "origin": { "id": "magritte", "name": "Magritte" },
  "taken_at": 1796488425.09,
  "cursor": "1796480000-412",
  "origins": [
    { "id": "magritte", "name": "Magritte", "ok": true, "via": [],
      "sources": [ { "id": "hermes", "ok": true }, { "id": "github", "ok": false, "error": "rate limited until 16:50" } ] },
    { "id": "escher", "name": "Escher", "ok": false, "error": "timed out", "via": ["magritte"], "last_ok": 1796488100.0 }
  ],
  "directory": { "projects": {}, "people": {} },
  "items": [
    {
      "origin": "magritte", "source": "hermes", "id": "20261204_052030_77d4fbe1",
      "kind": "conversation", "tool": "hermes", "platform": "discord",
      "title": "Notch LEDs", "state": "running", "state_since": 1796488421.99,
      "detail": "running tests", "summary": ["Flatten the notch LEDs", "Tests pass; writing the PR"],
      "project": "visor", "people": ["nicholas"],
      "url": "discord://-/channels/1/2", "web_url": "https://discord.com/channels/1/2",
      "started_at": 1796390430.61, "updated_at": 1796488413.28
    },
    {
      "origin": "magritte", "source": "hermes", "id": "20261205_083328_964af8",
      "kind": "subagent", "parent": "20261204_052030_77d4fbe1",
      "title": "Define the activity protocol", "state": "running", "project": "visor",
      "updated_at": 1796488408.99
    }
  ]
}
```

| Field | Required | Meaning |
| --- | --- | --- |
| `protocol`, `version` | yes | `activity`, `1` |
| `origin` | yes | As in the descriptor |
| `taken_at` | yes | When the snapshot was built |
| `cursor` | with `events` | The stream position this snapshot corresponds to (5.5) |
| `origins` | yes | Health of every origin represented, this one first. `ok: false` with `error` when a peer or source cannot be read. `sources` lists that origin's sources and their health. |
| `directory` | no | Section 2.3 |
| `items` | yes | Every current item. Order carries no meaning. |

A snapshot is complete: an item absent from it does not exist on that server. Servers SHOULD send `ETag` and answer `If-None-Match` with `304`.

A server with no stream (a static file, a cron-written JSON) is a valid server with capabilities `["snapshot"]`. A client reads it with conditional GETs at an interval of at least 5 seconds. That is the only case in which a client polls.

### 5.4 Event stream

`GET /activity/v1/events[?scope=all|local][&cursor=<cursor>]` with `Accept: text/event-stream`.

The response is `200`, `Content-Type: text/event-stream`, `Cache-Control: no-store`, `X-Accel-Buffering: no`, no `Content-Length`. The body is delimited by chunked encoding or by closing the connection; clients handle both. The server flushes after every event.

Framing is standard SSE (the WHATWG HTML specification, "Server-sent events"): UTF-8; an event is `id:`, `event:` and `data:` lines ended by a blank line. Each event's data is one JSON object on one `data:` line, with no raw newlines. Clients MUST still join several `data:` lines with `\n` before parsing, MUST ignore lines starting with `:`, and MUST ignore event types they do not know.

| Event | Has `id` | Data | Client action |
| --- | --- | --- | --- |
| `hello` | no | `{ "version": 1, "origin": {...}, "heartbeat": 15, "resumed": false }` | First event on every connection. `resumed: true` means changes since the client's cursor follow, and held state stays valid. |
| `snapshot` | yes | A snapshot object (5.3) | Replace everything held from this server. Sent after `hello` when `resumed` is false, and at any later time the server chooses to resynchronize. |
| `upsert` | yes | `{ "items": [ <item>, ... ] }` | Add each item or replace the one with the same key. Items are whole, never partial. |
| `remove` | yes | `{ "items": [ { "origin": "...", "source": "...", "id": "..." }, ... ] }` | Delete those keys. Unknown keys are ignored. |
| `directory` | yes | `{ "projects": {...}, "people": {...} }` | Merge into the directory. A `null` value deletes that entry. |
| `status` | yes | `{ "origins": [ ... ] }` | Replace the entries for the origin ids given. An origin with `"gone": true` is removed along with its items. |
| `ping` | no | `{ "at": 1796488440.1 }` | Reset the liveness timer. Sent every `heartbeat` seconds, whether or not other events were sent in between, so a client can check the server's clock and the checker can test for it on a busy stream. |
| `bye` | no | `{ "reason": "restarting", "retry": 2 }` | The server is closing. Reconnect after `retry` seconds. |

Example, a new connection and two changes:

```
event: hello
data: {"version":1,"origin":{"id":"magritte","name":"Magritte"},"heartbeat":15,"resumed":false}

id: 1796480000-412
event: snapshot
data: {"protocol":"activity","version":1,"origin":{"id":"magritte"},"taken_at":1796488425.09,"cursor":"1796480000-412","origins":[{"id":"magritte","ok":true,"via":[]}],"items":[]}

id: 1796480000-413
event: upsert
data: {"items":[{"origin":"magritte","source":"claude-code","id":"2be20feb-545f-4cca-a6f5-4431e78368bb","kind":"session","title":"internal","state":"needs_input","ask":"Allow Bash","updated_at":1796488431.5}]}

event: ping
data: {"at":1796488446.5}

id: 1796480000-414
event: remove
data: {"items":[{"origin":"magritte","source":"claude-code","id":"2be20feb-545f-4cca-a6f5-4431e78368bb"}]}

```

Server rules:

- An `upsert` is sent when any field of an item changes. A server MUST NOT advance `updated_at` when nothing else changed, or every item would be resent on every pass.
- A server MAY produce events by building its snapshot on a schedule and comparing it with the previous one. That is internal to the server; what matters is that clients do not poll. It SHOULD react to change notifications (file events, hooks) where it has them.
- Changes are batched: at most 4 events per second per connection, at most 200 items per `upsert`. An event's data is at most 1 MB, except `snapshot`, which is bounded by `max_snapshot_bytes`.
- Events are sent to each connection in one order, and `id` values on a connection increase in that order.
- Over `max_streams` connections the server answers `503` with `Retry-After`.

### 5.5 Cursors and resume

A cursor is an opaque string of at most 64 characters from `[A-Za-z0-9._-]`. The recommended form is `<server start time in epoch seconds>-<sequence number>`, so cursors from before a restart are recognizably stale.

The client remembers the `id` of the last event it applied. On reconnect it sends it as the `Last-Event-ID` request header, or as `?cursor=` when it cannot set headers. The header wins when both are present.

The server keeps the most recent events in memory: at least 1,000 events or 5 minutes, whichever is less to hold.

- Cursor found: `hello` with `resumed: true`, then every event after that cursor, in order.
- Cursor unknown, too old, or from another scope: `hello` with `resumed: false`, then `snapshot`. This is always correct, so a server MAY implement no resume at all.

`upsert` carries whole items and `remove` is idempotent, so replaying an event the client already applied is harmless.

A client that prefers two requests can `GET` the snapshot and then open the stream with `?cursor=<snapshot.cursor>`.

### 5.6 Liveness, reconnect, errors

- **Liveness.** A client that receives no bytes for 3 times `heartbeat` (45 s by default) closes the connection and reconnects.
- **Backoff.** Reconnect delays are 1, 2, 4, 8, 16, then 30 seconds, each varied by plus or minus 20 percent at random. The delay returns to 1 second after a connection that delivered `hello` and stayed up for 30 seconds. A `retry` in `bye`, an SSE `retry:` field (milliseconds) or a `Retry-After` header sets the minimum for the next attempt. A client SHOULD also retry at once when the network path changes or the Mac wakes.
- **Stale state.** While disconnected, the client keeps the server's items and marks the server unavailable. After 120 seconds without a connection it removes them. On reconnect, `resumed: true` keeps them and `snapshot` replaces them.
- **Fallback.** When the descriptor lacks `events`, or the events endpoint answers `404` or `501`, the client polls the snapshot (5.3).

| Status | Meaning | Client |
| --- | --- | --- |
| `200` | OK | |
| `304` | Snapshot unchanged | Keep state |
| `400` | Bad parameter | Do not retry until config changes |
| `401`, `403` | Missing or wrong credentials | Mark `unauthorized`; retry every 60 s |
| `404` on the descriptor | Not a server | Try the legacy fallback (section 10), else mark `not an activity server`; retry every 5 minutes |
| `429`, `503` | Busy | Honor `Retry-After`, else backoff |
| other `5xx`, network error | | Backoff |

Error bodies are `{ "error": "<sentence>" }`.

### 5.7 Auth

The default is network-level, with no credentials in the protocol:

- A server binds loopback and, when it should be reachable from other machines, its tailnet address only, or it binds loopback and is published with `tailscale serve`. The tailnet's ACLs decide who can connect. This is how the multiplexer runs today (`https://mux.blue-sun.ts.net`, a Tailscale Service that proxies to port 8920; verified).
- A server MUST refuse to start when bound to an address that is neither loopback nor in the tailnet ranges (`100.64.0.0/10`, `fd7a:115c:a1e0::/48`) unless a bearer token is configured.

Bearer tokens are the alternative for LAN or direct internet use: `Authorization: Bearer <token>` on every request, `auth: "bearer"` in the descriptor (which itself is served without credentials and MUST NOT contain items). Tokens are compared in constant time and are never accepted in a query string. Off the tailnet, a token requires HTTPS.

Behind `tailscale serve`, requests carry `Tailscale-User-Login`. A server MAY log it or restrict by it, and MUST trust it only on connections from loopback.

Browser safety, for every server on a loopback port, Visor included:

- No `Access-Control-Allow-Origin` header is sent, so pages on other sites cannot read responses.
- A request with an `Origin` header whose host is not the server's own is rejected with `403`. Browsers send `Origin` on cross-site POST, so a web page cannot push items or fire hooks.
- A request whose `Host` header is not a loopback name, the machine's tailnet name or a configured name is rejected with `403`. This defeats DNS rebinding.

### 5.8 Relative references

`icon`, `avatar`, `symbol` (the string or the object's `url`), `url`, `web_url` and `links[].url` may be relative references. A client resolves them against the base URL of the server it read them from, with a trailing slash added: `icon/visor` at base `https://mux.blue-sun.ts.net` is `https://mux.blue-sun.ts.net/icon/visor`. A reference beginning with `/` resolves against the server's host root.

A relay MUST make every relative reference in a relayed item or directory entry absolute, resolved against the peer's base URL, before it forwards it. Clients fetch images with the same credentials they use for that server.

### 5.9 Discovery

A client finds servers in this order. Each step is independent and can be switched off (section 8).

1. **Configured.** Every `kind: "activity"` source in the config: a base URL, which can be a MagicDNS name, a LAN address or any https URL.
2. **Loopback.** At launch, and when the Hermes provider or a drop-in file says a local server exists, request the descriptor at `http://127.0.0.1:8920` (multiplexer). Loopback ports to try are a config list.
3. **Tailnet rendezvous.** When Tailscale is running, read `MagicDNSSuffix` from `tailscale status --json` (verified present in the CLI's output, with `Self` and `Peer`) and request the descriptor at `https://mux.<suffix>`. One relay there shows the whole tailnet, so Visor on a new Mac shows the team's activity with no config. For `blue-sun.ts.net` this is today's hard-coded default.
4. **Tailnet peers, off by default.** With `discover.tailscale_peers: true`, request the descriptor from each peer that `tailscale status --json` lists as `Online`, at `http://<DNSName>:7531`, 1 second timeout, 8 at a time, at launch and when the network path changes.

Step 4 is off by default because it does not scale and is not needed: this tailnet has 52 peers, most of which will never run a server; probing them opens a WireGuard session to each; and a relay at the rendezvous name already aggregates the hosts that matter. It exists for tailnets without a relay.

The `tailscale` binary is found at `/Applications/Tailscale.app/Contents/MacOS/Tailscale`, then on `PATH`. No Tailscale: steps 3 and 4 are skipped silently.

Servers found by more than one step are the same server when their descriptors give the same `origin.id`; the client keeps one connection, preferring loopback, then configured, then discovered.

Not in v1: Bonjour (`_activity._tcp`) for LANs without Tailscale. See section 11.

### 5.10 Add link

A server's web page can offer to add itself to a client with a link:

```
visor://add?url=<base url>&name=<display name>&kind=activity
```

| Parameter | Required | Meaning |
| --- | --- | --- |
| `url` | yes | `activity`: the server's base URL (5.1). `poll`: the URL to poll. `http` or `https` only, at most 2048 characters, percent-encoded when it has its own query |
| `name` | no | Display name, at most 64 characters. The client derives the source id from it (lowercase `[a-z0-9._-]`), else from the host, unique among its sources |
| `kind` | no | `activity` (default) or `poll` |

`visor://open` opens the panel. Other parameters are ignored, and other actions are refused.

A page can open a link without the user doing anything, so the link only proposes a source. A client MUST show the name, URL and kind and add nothing until the user confirms; it MAY fetch the descriptor first to show the server's `origin.name`, and still offer to add a server that doesn't answer. A source with the same URL and kind is already added: the client says so, and offers to turn it on if it is off. A client MUST NOT take credentials from a link: `token`, `headers` and user info in the URL are never accepted, so a site can't make the client send a secret anywhere. A server that needs a token is added from the link and the token set in the config by hand.

Visor checks the link with `AddLink.parse` (Sources/VisorCore/AddLink.swift) and confirms in an alert; Add saves the source to the config file (section 8) and starts it.

## 6. Push API

Today's API is unchanged. It is served by Visor on `listen.host:listen.port` (default `127.0.0.1:7531`). A server that lists capability `push` serves the same paths under its base URL.

| Method and path | Effect |
| --- | --- |
| `POST /v1/sources/<source>/items` | Add or update items for one source |
| `PUT /v1/sources/<source>/items` | Replace everything that source holds (`[]` clears it) |
| `DELETE /v1/sources/<source>/items/<id>` | Remove one item. `404` when absent. |
| `DELETE /v1/sources/<source>/items` | Remove all of a source's items |
| `POST /v1/items` | Add or update items that name their own `source` (default `webhook`) |
| `GET /v1/items` | Every visible item as `{"items": [...]}` |
| `GET /v1/health` | `{"ok": true}` |
| `POST /v1/hooks/<provider>` | New. A tool's native hook payload (4.9). |

A body is one item, an array of items, or `{"items": [...]}`, at most 4 MB. Success is `200` with `{"accepted": n}` or `{"removed": n}`.

Changes in v1, all additive:

- Every field of section 2 is accepted. `id` and `title` remain the only required ones, and `state` still defaults to `running`.
- `origin` is set to the receiver's origin id when absent. A pusher on another machine SHOULD set its own, so that the item is not attributed to the receiver.
- In the per-source paths, `<source>` overrides any `source` in the body, as today.
- State aliases are normalized (3.1).
- `{"directory": {...}}` beside `items` in the object form merges directory entries, so a pusher can supply a project icon or a person's avatar.
- `GET /v1/items` is kept for old readers and writes only the five original states: it sends `needs_input` and `blocked` as `waiting`. Times stay ISO 8601 there, and icons are written in the string form (2.5). New readers use section 5.
- The `Origin` and `Host` checks of 5.7 apply.

The earlier example still works as written:

```sh
curl -X POST http://127.0.0.1:7531/v1/sources/ci/items \
  -d '{"id":"build-42","title":"Build visor","state":"running","progress":0.4,"url":"https://github.com/arfct/visor/actions"}'
```

Push and the stream are the two directions of one model: a host that can reach Visor pushes; a host Visor can reach is subscribed to. Items pushed to Visor appear in Visor's own snapshot and stream under the source they were pushed to.

## 7. Aggregation and relays

A relay reads other servers and serves their items with its own. The multiplexer's `/api/fleet` is a relay in today's terms; `scope=all` is its v1 form and `scope=local` is `/api/host`.

Rules:

1. **Read peers with `scope=local`.** A relay subscribes to each peer's stream with `scope=local`. It forwards what the peer observed, not what the peer relays, unless configured to chain (`"chain": true` on that peer), in which case it reads `scope=all`.
2. **Keep the key.** A relayed item keeps its `origin`, `source` and `id` unchanged. The relay appends its own origin id to `via`.
3. **No loops.** A relay drops any incoming item whose `origin` is its own id or whose `via` already contains its own id.
4. **Absolute references.** Section 5.8.
5. **Report health.** Each peer appears in `origins` with `ok`, `error`, `last_ok` and `via`. When a peer is lost for 120 seconds the relay removes its items and sends `status` with `ok: false`.
6. **Merge directories.** The relay's own directory entries win over a peer's for the same slug or person id.

Client rule for duplicates: when the same key arrives by more than one path, keep one observation, choosing in this order: a local provider or push on this Mac; then the shortest `via`; then the newest `updated_at`. The choice is made per key each time an observation arrives or is removed, so losing the preferred path falls back to the next.

Example: Visor on Magritte has a Claude Code provider, is subscribed to the board on Magritte through loopback, and to a relay on another host that relays Magritte. One session is seen three times as (`magritte`, `claude-code`, `<uuid>`). Visor shows it once, from its own provider.

For this to work, every implementation MUST use the source names and id forms of section 4 for the tools named there: `claude-code` with the session UUID, `hermes` with the session id, `codex` with the thread UUID.

## 8. Visor config

`~/.config/visor/config.json`. Every field is optional. A config written for the current version loads unchanged: `kind: "poll"` sources keep working.

```json
{
  "version": 2,
  "origin": { "id": null, "name": null },
  "listen": { "host": "127.0.0.1", "port": 7531, "token": null, "serve": true },
  "idle_after": 900,
  "providers": {
    "auto": true,
    "disabled": [],
    "claude-code": { "roots": ["~/.claude", "~/.claude-*"], "hooks": false },
    "claude-desktop": {},
    "codex": { "home": "~/.codex", "hooks": false },
    "chatgpt": {},
    "gemini-cli": { "hooks": false },
    "hermes": { "board": "http://127.0.0.1:8920" },
    "visor-terminal": {}
  },
  "discover": {
    "loopback": [8920],
    "tailscale": true,
    "rendezvous": "mux",
    "tailscale_peers": false
  },
  "sources": [
    { "id": "team", "kind": "activity", "url": "https://mux.blue-sun.ts.net", "scope": "all" },
    { "id": "lan-box", "kind": "activity", "url": "http://192.168.1.20:8920", "token": "<token>" },
    { "id": "builds", "kind": "command", "command": ["build-status", "--watch"], "mode": "stream" },
    { "id": "legacy", "kind": "poll", "url": "http://127.0.0.1:9000/status", "format": "visor", "interval": 5 }
  ]
}
```

| Key | Default | Meaning |
| --- | --- | --- |
| `version` | `1` when absent | `2` marks a file written for this spec. Both load. |
| `origin.id`, `origin.name` | 5.2 rule | This Mac's origin |
| `listen.host`, `.port`, `.token` | `127.0.0.1`, `7531`, none | As today. A non-loopback, non-tailnet host requires `token`. |
| `listen.serve` | `true` | Serve section 5 on the same listener, so another Visor or a relay can subscribe to this one. Visor serves what it observes itself (providers and push), not what it reads from other servers: it is not a relay, so `scope` makes no difference |
| `idle_after` | `900` | Seconds after a turn ends before `waiting` becomes `idle` |
| `providers.auto` | `true` | Probe for every built-in provider |
| `providers.disabled` | `[]` | Provider ids never probed |
| `providers.<id>` | `{}` | Per-provider options. `hooks: true` records that the user asked for hooks to be installed; Visor then keeps them installed. |
| `discover.loopback` | `[8920]` | Loopback ports probed for a descriptor |
| `discover.tailscale` | `true` | Step 3 of 5.9 |
| `discover.rendezvous` | `"mux"` | The host label tried under the tailnet's MagicDNS suffix |
| `discover.tailscale_peers` | `false` | Step 4 of 5.9 |
| `sources[]` | `[]` | Explicit sources, below |

| Source field | Kinds | Meaning |
| --- | --- | --- |
| `id` | all | Unique name, shown in the footer |
| `kind` | all | `activity`, `command` or `poll` (default, as today) |
| `enabled` | all | Default `true` |
| `url` | `activity`, `poll` | Base URL, or the poll URL |
| `scope` | `activity` | `all` (default) or `local` |
| `token` | `activity` | Bearer token |
| `headers` | `activity`, `poll` | Extra request headers |
| `command`, `mode`, `interval` | `command` | 4.9 |
| `format`, `interval` | `poll` | As today |

Without a config file: providers probe, discovery runs steps 2 and 3, and the push API listens on `127.0.0.1:7531`. Files in `~/.config/visor/providers.d/*.json` are each one source entry.

## 9. Versioning

- The major version is in the path (`/activity/v1/`) and in `versions`. A breaking change is a new major, served beside the old one.
- Within v1, changes are additive only: new optional item fields, new kinds, new capabilities, new event types, new descriptor fields. Clients ignore what they do not know: unknown fields, unknown events, unknown capabilities. An unknown kind is `task`. An unknown state is `idle`.
- The state vocabulary does not grow within v1.
- A client that shares no major version with a server marks it `unsupported version` and retries hourly.
- The legacy forms have no version: the item JSON of the current README and the multiplexer's `schema: 1`. Section 10 covers both.

## 10. Migration

**Visor item JSON.** Every current item is a valid v1 item. The decoder gains fields and aliases; nothing is renamed. The store's key changes from `source/id` to `origin/source/id`.

**Multiplexer.** `/api/host` and `/api/fleet` (schema 1) stay as they are for the board's own page. The board adds the three endpoints of 5.1. Field mapping from an agent record:

| Multiplexer field | v1 field |
| --- | --- |
| `id` | `id`, except Claude Code runs: `claude:<seat>:<uuid>` becomes `id: <uuid>`, `meta.seat: <seat>` |
| host name | `origin` |
| derived | `source`: `hermes` for sessions, delegations, cron, processes and platform alerts; `claude-code` for Claude Code runs; `github` for `pr`, `issue`, `run` |
| `kind` | `kind` by table 2.1 |
| `platform` | `platform`; `tool` is `hermes`, `claude-code` or `github` |
| `parent`, `parent_host` | `parent`, `parent_origin`; `parent_source: "hermes"` on GitHub items whose parent is a session |
| `title`, `detail`, `project`, `model`, `cwd`, `branch` | same names |
| `state` | table 3.1 |
| `since` | `state_since` |
| `started_at`, `ended_at` | same names |
| `last_activity` | `updated_at` |
| `summary` (two lines joined by a newline) | `summary` (array of the two lines) |
| `people` | `people` |
| `app_link`, `link`, `thread_link` | `url` = app link of the thread; `web_url` = `thread_link` or `link`; when `thread_link` is set, `links` gains `{ "label": "Wrap post", "url": link }` |
| `goal`, `who`, `who_id`, `present`, `messages`, `tool_calls`, `running`, `channel`, `profile`, `schedule`, `unanswered`, `wrap`, `number`, `labels`, `merged`, `conclusion` | `meta.<same name>` |
| top-level `projects` | `directory.projects`: `title`, `icon`, `symbol`, `url`; `hue` goes to `meta` until the board has hex colors |
| top-level `people` | `directory.people` |
| `hosts[].ok`, `snapshot.errors` | `origins[].ok`, `origins[].error`, `origins[].sources[]` |

An open question on a conversation (`needs-input`) puts the question's text in `ask`. `gateway`, `seats`, `memory`, `media` and `counts` are board features, not activity, and stay in `/api/fleet` only.

**Visor's multiplexer source.** For a source whose base URL answers `404` at `/.well-known/activity`, Visor tries `<base>/api/fleet` and, if that is schema 1, reads it with the existing adapter on the old 5 second poll. This covers a board that has not been updated. The fallback is removed once every board serves v1.

## 11. Rejected alternatives

| Alternative | Why not |
| --- | --- |
| WebSocket | Two-way, and nothing here needs the second direction: changes flow one way and push covers the other with plain POST. Stdlib Python 3.9 has no WebSocket server, so the multiplexer would hand-roll the handshake and framing or take a dependency. SSE is a GET that proxies, `curl` and URLSession handle as it stands. |
| Long polling | One request per change, a held connection anyway, and the client must still solve resume. SSE does the same with one connection and a standard resume header. |
| Interval polling | What exists. Five seconds of lag per hop, constant work on both ends when nothing changes, and a 300 KB fleet response fetched 12 times a minute by each Visor. |
| gRPC | Needs HTTP/2 and generated code on both sides. Neither the stdlib server nor a `curl` debugging session speaks it. |
| MQTT, NATS, Redis streams | A broker to run and keep running on every tailnet, for a handful of subscribers. |
| JSON Patch or field-level deltas | Smaller messages, but items are under 2 KB, and whole-item upserts are idempotent, replayable and need no shared base state. |
| NDJSON over a held GET | Works, but has no standard for event ids, resume or keepalive. SSE is that standard, and browsers read it natively, so the board's page can use the same stream. |
| Bonjour for discovery | Tailscale does not carry multicast, and the stated priority is tailnet or direct URL. A LAN server is one config line. Left as an open question. |
| Scanning every tailnet peer by default | 52 peers on this tailnet; see 5.9. |
| Reading ChatGPT's encrypted store | It needs the user's Keychain key. Out of bounds. |
| Visor reading `~/.hermes/state.db` | A second copy of the board's state rules. Visor subscribes to the board instead (4.7). |
| Installing hooks without asking | Editing another tool's settings file is the user's decision. Hooks are opt-in. |

## 12. Open questions

Each has a proposed default, which the plan follows unless Nicholas says otherwise.

| # | Question | Proposed default |
| --- | --- | --- |
| 1 | Should Visor install tool hooks by itself? | No. File watching by default; the panel offers "Install hooks" once per tool found, and `visor hooks install <tool>` does it from a shell. |
| 2 | Is `mux` the right tailnet rendezvous name? | Yes for now: it is the name in use. `discover.rendezvous` changes it. |
| 3 | LED treatment for the new states | `needs_input`: orange, fast pulse (today's `waiting`). `blocked`: red, slow pulse. `failed`: red, steady. `running`: green, slow pulse. `waiting`: no LED; shown in the list. |
| 4 | Should GitHub issues (230 idle on the board today) reach Visor? | They are in the stream; Visor shows `issue` items only in `needs_input` or `blocked`. A server-side `?kinds=` filter waits until the volume is a measured problem. |
| 5 | Does `tailscale serve` pass SSE without buffering? | Expected, not yet tested. It is the exit test of multiplexer phase 2. If it buffers, the board is also reachable at its tailnet address and port 8920 directly. |
| 6 | Bonjour for LAN discovery | Deferred. Configured URLs cover it. |
| 7 | A Cowork provider and ChatGPT items | Deferred until a session record is examined (Cowork) or the app exposes something readable (ChatGPT). |
| 8 | Should the board's own page move to the stream? | Later, and not required: `/api/fleet` stays. |
| 9 | Per-user filtering on a shared relay (show me only my threads) | Client-side, using `people`. No server filter in v1. |
| 10 | Acting on an item from Visor (answer a question, approve a tool) | Out of scope for v1. The protocol is read-only; `url` takes the person to where they can act. |
