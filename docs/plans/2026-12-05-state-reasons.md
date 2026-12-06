# States, reasons and Paseo: implementation plan

Addendum to [2026-12-05-activity-protocol.md](2026-12-05-activity-protocol.md). It implements the revised section 3 of [the protocol](../protocol.md) (nine states, `reason`, `same_as`, the `states` request parameter) and the Paseo provider (4.10). Each phase ends with a test that must pass before the next starts.

Nothing here needs a coordinated release. Visor build 14 and the deployed board keep working against every combination of old and new (protocol 3.4).

## Shared

Done on branch `state-reasons`:

- `scripts/activity-check.py` knows the nine states, the reason table, `same_as`, the descriptor's `states`, and checks that a request without `states=` gets base states only.
- Fixtures: `Tests/Fixtures/activity/snapshot-states.json` and `snapshot-base.json` (the same snapshot with and without `states=queued,cancelled`), reasons in `snapshot.json` and `events.txt`, `Tests/Fixtures/paseo/`.

`snapshot.json` keeps its five items, so the existing Swift tests pass with no decoder change. `swift test` on this branch: 68 tests, 0 failures.

## Visor

### V1. Model

`Sources/VisorCore/ActivityItem.swift`:

- `State` gains `queued` and `cancelled`. `allCases` order: `needsInput, blocked, running, queued, waiting, failed, cancelled, done, idle`.
- `init(parsing:)` treats `-` and `_` alike and adds the aliases of 3.1: `input_required`, `in_progress`, `pending`, `starting`, `submitted`, `completed`, `success`, `failure`, `canceled`, `aborted`.
- `legacy`: `queued` is `running`, `cancelled` is `done`.
- `isTerminal`: `done`, `failed`, `cancelled`. `isActive` excludes all three. `needsAttention` is unchanged.
- `static let fallback: [State: State] = [.queued: .running, .cancelled: .done]` and `func downgraded(accepting: Set<State>) -> State`.
- `ActivityItem.reason: String?`, stored as received. `var knownReason: Reason?` returns a `Reason` enum case only when the string is in the table and valid with the item's state, or with the state it is the fallback of. Encoding writes the stored string, so an unknown reason passes through.
- `ActivityItem.sameAs: SameAs?` (`source`, `id`), JSON key `same_as`.
- The store clears `reason` when an update changes `state` and carries no `reason`.

Exit test: `ProtocolV1Tests` decodes `snapshot-states.json` (10 items) and asserts `queued`, `cancelled` with `superseded`, the extension reason kept as a string with `knownReason == nil`, `same_as` decoded; a table test of every alias; a round trip that keeps an unknown reason; `State.allCases` order as above.

### V2. Client and server negotiation

- `ActivitySource.swift`: add `states=queued,cancelled` to the snapshot and event stream URLs, always. Accept all nine in responses whatever the descriptor says.
- `IngestServer.swift` (serving section 5 and the push API): the descriptor gains `"states": ["queued", "cancelled"]`. Snapshot and stream responses apply `downgraded(accepting:)` from the request's `states` parameter, per connection. `GET /v1/items` writes `legacy` states and omits `reason`. `POST /v1/items` accepts nine states, `reason` and `same_as`.
- `scripts/visor-push`: `--reason`; before sending `queued` or `cancelled`, read the descriptor and send the fallback when `states` lacks it.

Exit test: `python3 scripts/activity-check.py http://127.0.0.1:<port>` passes against a running Visor, including `snapshot base states`, `snapshot states= valid` and `snapshot fallback`. A Swift test posts a `queued` item, reads the snapshot with and without `states=queued`, and gets `queued` and `running`.

### V3. Display

`NotchLEDs.swift`, `ActivityListView.swift`, `ItemIcon.swift`. Colour comes from the state; the reason changes the symbol and, in two cases, the tone.

| State | LED | Row colour | Row symbol by reason |
| --- | --- | --- | --- |
| `needs_input` | orange, fast pulse (0.9 s) | orange | `permission`: lock. `question`: question mark. `plan`: checklist. `review`: eye. `auth`: key. None: ellipsis bubble |
| `blocked` | red, slow pulse (2.4 s). Amber for `rate_limit`, which clears by itself | red; amber for `rate_limit` | `checks`: cross in circle. `rate_limit`, `quota`: hourglass. `auth`: key. `offline`: wifi slash. `conflict`: merge arrows. `stalled`: pause. `budget`: gauge. Else: exclamation triangle |
| `running` | green, slow pulse | green | none; `background`: stacked squares |
| `queued` | green at 40% brightness, steady | green, dimmed | clock; `starting`: dotted circle |
| `waiting` | none | secondary text | none; `interrupted`: stop square; `review`: eye |
| `failed` | red, steady | red | cross; `timeout`: clock with exclamation |
| `cancelled` | none | tertiary text | circle with slash |
| `done` | none | tertiary text | check; `skipped`: forward arrow |
| `idle` | none | tertiary text | none; `scheduled`: calendar; `paused`: pause |

- `NotchLEDs.swift:63`: the lit set adds `queued`. `:583` sort rank: `needsInput` 0, `blocked` 1, `failed` 2, `running` 3, `queued` 4.
- The row's second line shows `ask`, else `detail`, else a short phrase for the reason ("Rate limited", "Checks failed", "Waiting for a runner"). The phrases live in one table keyed by `Reason`.
- `same_as` (3.5): `ActivityStore` hides the named item while an item naming it is present, fills absent fields from it, and shows the state that comes first in display order with that item's `reason`, `ask` and `detail`.

Exit test: unit tests for the colour, LED and symbol tables covering every state and every table reason; a store test for `same_as` (pair shows one row; removing the Paseo item restores the other; the more urgent state wins). `Snapshot.swift` gains demo items for `queued`, `cancelled` and three reasons, and the rendered panel image is attached to the PR.

### V4. Hooks and providers

`Hooks.swift`:

| Event | Change |
| --- | --- |
| Claude Code `Notification` | reason `permission` for `permission_prompt`; `question` for `elicitation_dialog`, `elicitation_url_dialog`, `agent_needs_input` |
| Claude Code `PermissionRequest` | reason `permission` |
| Claude Code `StopFailure` | reason from the error type by table 3.3. First read one real payload to find the field that carries the type; until then, reason `error` |
| Claude Code `SessionEnd` | `cancelled` with reason `user` when the item was `running` or `needs_input`, else `done`; native reason to `meta.end_reason` |
| Codex `PermissionRequest` | reason `permission` |
| Codex `Interrupt` | `waiting`, reason `interrupted` |
| Gemini CLI `Notification` | reason `permission` |

`ClaudeCodeProvider.swift`: rule 2 sets reason `question` for `AskUserQuestion` and `plan` for `ExitPlanMode`. The Codex file provider's rule for `turn_aborted` becomes `waiting` with reason `interrupted` for 900 s. `Adapters.swift` (OSC 9;4): state 2 sets reason `error`.

Exit test: `HooksTests` feeds one recorded payload per row and asserts state and reason; `ClaudeCodeProviderTests` asserts the two rule 2 reasons on fixture transcripts.

### V5. Paseo provider

New `Sources/VisorCore/PaseoProvider.swift`, registered in `Providers.swift`, source `paseo`, following protocol 4.10: watch `$PASEO_HOME/agents/` (default `~/.paseo/agents/`) with FSEvents, decode each `<agent-id>.json` leniently, map by table 3.3, set `parent` from `labels["paseo.parent-agent-id"]`, set `same_as` from `persistence`, read `project` and `branch` from the worktree's git files, and treat records as `idle` when `paseo.pid` names no live process. Status `absent` when the directory does not exist. Revised after Nicholas asked for remote daemons: the provider reads the local daemon over its WebSocket (`ws://127.0.0.1:6767/ws`), with the agent files as fallback while the daemon is down, and `kind: paseo` sources read remote daemons the same way, with an optional password. Outgoing frames pass an allow-list of `hello`, `ping` and `session:fetch_agents_request`. Paseo's `local-credential` file is never read.

Exit test without Paseo: `PaseoProviderTests` points the provider at `Tests/Fixtures/paseo/agents` with a stubbed "daemon alive" check and asserts the items of `Tests/Fixtures/paseo/expected.json` (seven items, two records skipped, one `parent`, two `same_as`); the same directory with the daemon reported dead gives `idle` for all but the closed one; a truncated JSON file is skipped without an error.

Exit test with Paseo (on a machine that has it; not Magritte today): start one Claude Code agent and one Codex agent in Paseo. Visor shows one row for each, not two. Trigger a permission prompt: the row turns `needs_input` within 2 s. Archive the agent: the row leaves. While doing it, confirm what 4.10 could only read from source: atomic writes, `persistence.sessionId` equal to the native session id, the `agents/` directory naming, the pid file's fields, and a deep link to one agent, and correct the spec where the source reading was wrong.

## Multiplexer

The board's six internal states (`needs-input`, `blocked`, `working`, `waiting`, `idle`, `ended`) do not change. They drive the board's own page and its tests, and each new protocol state is a split of one of them that the record's other fields already decide. The work is in `mux/activity.py` and one field in `mux/github.py`.

### M1. State and reason from records

`mux/activity.py`: replace the `STATE` dictionary lookup with `state_reason(a) -> (state, reason)` implementing the multiplexer table of protocol 3.3. In order:

1. `needs-input`: reason `question` for a conversation, `permission` for a run, none otherwise.
2. `blocked`: `checks` for a pr or run; `stalled` for a subagent with no activity; `offline` for a platform alert; `error` otherwise.
3. `working`: `queued` when the record is a run with `status` in `queued`, `pending`, `requested`; else `running`.
4. `idle`: reason `paused` or `scheduled` for a job; none otherwise.
5. `ended`: by `conclusion` and `end_reason`: `cancelled`; `cancelled` with `expired` (`stale`, the orphan reaps, `never closed`); `done` with `skipped`; `failed` with `checks` or `timeout`; else `done`.

`mux/github.py`: keep the run's `status` on the record beside `conclusion` (today `ACTIVE` folds `queued`, `in_progress`, `pending` and `requested` into `working` and the status is lost).

Exit test: `tests/test_activity.py` gains one case per row of the table (20 rows) asserting state and reason, and every produced item passes `validate_item` from a copy of `activity-check.py`.

### M2. Negotiation

`mux/server.py` reads `states` from the query string of the snapshot and events endpoints. `mux/activity.py` applies the fallback (`queued` to `running`, `cancelled` to `done`, reason unchanged) when it writes a response whose request did not name the state. The descriptor gains `"states": ["queued", "cancelled"]`. The stream keeps true states internally and downgrades per connection. `mux/relay.py` reads peers with `states=queued,cancelled`.

Exit test: `python3 scripts/activity-check.py http://127.0.0.1:8920` passes, including `snapshot base states` and `snapshot fallback`. A server test requests the fixture board with and without `states=` and compares against `snapshot-states.json` and `snapshot-base.json` for state values. Visor build 14 pointed at the new board shows a queued run as running and a cancelled run as done.

## Order

V1, then M1 and V2 in either order, then M2, V3, V4, V5. M1 without M2 is safe only if M1 already applies the fallback to every response, so land them together or land M2's fallback first.
