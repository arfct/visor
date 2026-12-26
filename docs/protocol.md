# Activity Protocol v1

Status: draft for implementation, 2026-12-05. Defined in this repo; implemented by Visor and by the multiplexer board (arfct/multiplexer). The implementation plan is [plans/2026-12-05-activity-protocol.md](plans/2026-12-05-activity-protocol.md), with [plans/2026-12-05-state-reasons.md](plans/2026-12-05-state-reasons.md) for the nine states, reasons and Paseo.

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

An item's identity is the triple (`origin`, `source`, `id`). The same triple from any path is the same item. Everything about deduplication follows from that rule. The one case it does not cover, two providers on one host describing the same session under different sources, is handled by `same_as` (3.5).

[integrating.md](integrating.md) is the practical guide for a service that wants its work shown: which part of this document applies to it, with working examples.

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
| `tool` | string | no | The software doing the work: `claude-code`, `claude-desktop`, `codex`, `gemini-cli`, `hermes`, `github`, `opencode`, or any other name. |
| `platform` | string | no | Where a person talks to it: `discord`, `slack`, `desktop`, `terminal`, `github`, `web`, `paseo`. |
| `parent` | string | no | `id` of the parent item. The parent is in the same origin and source unless the next two fields say otherwise. |
| `parent_source` | string | no | The parent's `source`, when it differs. |
| `parent_origin` | string | no | The parent's `origin`, when it differs. |
| `children` | object: state name to count | no | Counts, by state, of the item's descendants that the source does not send as items, for example `{"needs_input": 1, "running": 2}` (2.2). |
| `state` | string | no | One of the nine states in section 3. Default `running`. |
| `reason` | string | no | Why the item is in its state, from the vocabulary in 3.2. Absent means not known or not worth saying. |
| `state_since` | time | no | When the item entered its current state. |
| `detail` | string, up to 500 chars | no | One line: what it is doing now, or why it is in its state. |
| `summary` | array of up to 2 strings, each up to 200 chars | no | Line 1: what the item is about. Line 2: where it stands. Shown in place of `title` and `detail` when present. |
| `ask` | string, up to 500 chars | no | What a person must do or answer. Meaningful in `needs_input` and `blocked`. `reason` says what kind of ask it is; `ask` holds its text. |
| `same_as` | `{ "source": string, "id": string }` | no | Another item in the same origin that describes the same work, seen by a second provider. A receiver shows one row for the pair (3.5). |
| `unread` | boolean, `true` only | no | The item has output its person has not seen (2.6). Absent means seen, or not known. |
| `private` | boolean, `true` only | no | The row's text stays off the screen until the person reveals the row (2.7). Absent means not private. |
| `pinned` | `true`, or an integer from 0 | no | The row is listed above unpinned rows, unless the person turns that off, and is never hidden by a filter, a sort or a row limit (2.8). An integer is the row's place among the pinned ones, lowest first. Display only. Absent means not pinned. |
| `refs` | array of `{ "origin"?: string, "source": string, "id": string }`, up to 100 | no | The items this item is working with (2.9). Links only: no nesting, no counts, no effect on either item's state. |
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
| `ended_at` | time | no | When it finished. Set only in the terminal states `done`, `failed` and `cancelled`. |
| `resume_at` | time | no | When the item is expected to resume. Meaningful with the reasons `scheduled`, `snoozed`, `paused`, `rate_limit` and `external` (3.2). Absent means no time is known. |
| `ttl` | number, seconds | no | The receiver drops the item this long after the time 2.4 measures from: `updated_at` for a provider's item, the last receipt for a pushed one. Default: section 2.4. |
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

A source that holds more descendants than it sends MAY count the rest in the parent's `children`: an object whose keys are state names of section 3 and whose values are non-negative integers, for example `{"needs_input": 1, "running": 2}`. The counts cover descendants at any depth that the source does not send as items. A descendant is sent as an item or counted, never both. A state with no such descendants is left out, and a parent with none omits the field.

A client MAY ignore `children`. A client that reads it ignores keys it does not know, and MAY count the listed states as part of the parent's subtree for the badge above. `queued` and `cancelled` are valid keys for every client, with no fallback (3.4), because an unknown key is ignored. A change to the counts is a change to the item (5.4).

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

A receiver drops an item it holds from a local provider (section 4) or from a push (section 6) when:

- its `ttl` has passed; or, with no `ttl`,
- it is `done`, `failed` or `cancelled` and 30 minutes have passed; or
- it is in any other state and 6 hours have passed.

The time the three limits are measured from depends on the path:

- **A provider's item:** from `updated_at`.
- **A pushed item:** from when the receiver last received the item, in any POST or PUT that carried it, changed or not. `updated_at` has no part in a pushed item's lifetime and keeps its one meaning: when the item last changed.

The reason for the second rule: 5.4 forbids advancing `updated_at` when nothing changed, so under a limit measured from `updated_at` a pushed session that waits 6 hours for a person would leave while it was still waiting. A pusher keeps an unchanged item by posting it again before the limit, with `updated_at` as it was.

The 30 minutes and the 6 hours are Visor's defaults. Items held from a remote server are instead governed by that server: they live until the server removes them or the connection is lost for 120 seconds (5.6).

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

A template's **tint** is the first of: the icon's `color`; the item's `color`; the state's color when the item is in an attention or active state (`needs_input`, `blocked`, `running`, `queued`, `waiting`); the row's text color. A real raster image is drawn with app-icon rounded corners; a real vector image (SVG, PDF) without them. The same rules apply to directory icons, using the item the icon is shown for.

Producers SHOULD send the object form for project app icons (`"template": false`) and line symbols (`"template": true`) so that clients need not infer. A receiver that writes the pre-v1 shape (`GET /v1/items`, section 6) writes the string form.

### 2.6 Unread

`unread: true` means the item produced output that its person has not seen since they last viewed the item in its own app. It is the sidebar dot of a chat or session list, carried on the item.

- **Values.** `true`, or the field is absent. A sender omits the field when the output has been seen and when it cannot tell which is the case. A sender SHOULD NOT send `false`; a receiver treats `false` and `null` as absent, and treats any other non-boolean value as absent.
- **Whose view.** The view is in the tool that owns the item: the session opened in the Claude desktop app, the thread opened in the chat client. Opening the row in Visor or on a board does not clear it. The producer clears it, by sending the item without the field.
- **Independent of state.** `unread` does not change `state`, `reason`, the display order of section 3, the attention class, or lifetime (2.4). It is valid with every state. A `waiting` item with `unread: true` is a finished turn nobody has read; a `waiting` item without it has been read and left.
- **Display.** A client MAY mark the row. It MUST NOT count the item as needing attention on this field alone: the attention states are `needs_input` and `blocked`.
- **Changes.** A change to `unread` is a change to the item. On the event stream it is an `upsert` of the whole item (5.4). It does not move `state_since`. A producer SHOULD NOT move `updated_at` when only `unread` changed, so that a person reading a session does not reorder the list.
- **Compatibility.** The field is additive (section 9). A v1 receiver built before it ignores it, by the rule at the head of this section, and shows the row as it did. No negotiation and no `states`-style parameter is involved. A relay passes it through unchanged (section 7).
- **Pairs.** When two items are shown as one row through `same_as` (3.5), the row is unread when either item is.

Providers that set it today: the Claude desktop app provider (4.3). Claude Code alone, Codex, Gemini CLI, Hermes, Paseo and the multiplexer board do not; their items never carry the field. The transcript and hook records of 4.2 hold nothing about what a person has looked at.

### 2.7 Private

`private: true` asks a client to keep the item's text off the screen until the person reveals the row. The case it is for: a session title that should not be visible while a screen is shared.

- **Values.** `true`, or the field is absent. A sender SHOULD NOT send `false`; a receiver treats `false`, `null` and any non-boolean value as absent.
- **Display.** A client that knows the field shows a generic title in place of `title`, and does not show `detail`, `summary`, `ask`, `cwd` or `branch`, until the person reveals that row. Every other field is shown as usual. How a row is revealed, and for how long, is the client's choice.
- **A display hint, not access control.** The item travels whole. Every field is in each snapshot and stream that carries the item, and any client or relay can read it. A client built before the field ignores it and shows the title. A source that must keep a title from a client does not send that title.
- **Changes and relays.** A change to `private` is an `upsert` of the whole item (5.4). A relay forwards the field unchanged (section 7).

### 2.8 Pinned

`pinned: true`, or `pinned` with an integer from 0, asks a client to keep the item's row at the top of its list and in view. It is a display field. It says nothing about what the item is: `kind`, `tool` and `state` do that.

- **Values.** `true`, or the field is absent. A sender SHOULD NOT send `false`; a receiver treats `false`, `null` and any non-boolean value as absent.
- **Order.** A client that knows the field lists pinned items above unpinned ones. Pinned items with an integer come first, lowest first; `0` is a place, not false. Those with `true` follow. Its usual order decides between equal integers, among the `true` ones, and among unpinned items. A client MAY let the person turn this order off, and then lists every item in its usual order. A client that reads only `true` treats an integer as not pinned, so a sender that needs the pin honored by older clients sends `true`. A pinned item drawn under a parent (2.2) stays under that parent, above its unpinned siblings.
- **Never hidden.** A client that knows the field MUST NOT hide a pinned item through a filter, a sort order, or a limit on how many rows it shows. A client that shows a kind only in some states shows a pinned item of that kind in every state.
- **Lifetime is unchanged.** `pinned` does not exempt an item from 2.4. A pinned pushed item stays by being posted again within the limit, or by its `ttl`, as any other pushed item does. An item that has left is not listed.
- **Independent of state.** `pinned` does not change `state`, `reason` or the attention class. A pinned `idle` item is at the top of the list and needs nobody.
- **With `private`.** The two are independent: a pinned private row is at the top with its text hidden (2.7).
- **Pairs.** When two items are shown as one row through `same_as` (3.5), the row is pinned when either item is, at the lowest integer either gives.
- **Changes and relays.** A change to `pinned` is an `upsert` of the whole item (5.4). It does not move `state_since`. A relay forwards the field unchanged (section 7).
- **Compatibility.** The field is additive (section 9). A client built before it ignores it and applies its own order and filters.

### 2.9 Refs

`refs` lists the items this item is working with. Each entry is a reference to one item by its key:

```json
"refs": [
  { "source": "claude-code", "id": "0b9c1a52-6c1e-4a57-9f0e-2f3f5f0f8a11" },
  { "origin": "delvaux", "source": "codex", "id": "0197c3a4-51b2-7e10-8d3c-6a4f2b9e7c55" }
]
```

| Field | Type | Required | Meaning |
| --- | --- | --- | --- |
| `source` | string | yes | The referenced item's `source`. |
| `id` | string | yes | The referenced item's `id`. |
| `origin` | string | no | The referenced item's `origin`. Default: the origin of the item that carries the ref. |

- **A link and nothing else.** A ref does not nest either item, is not a parent link (2.2), and is not counted in `children`. It changes neither item's `state`, `reason`, badge or lifetime. A referenced item's state is not rolled up into the item that refers to it.
- **Any source, any origin.** A referenced item may come from another source or another origin than the item that carries the ref.
- **Unresolved refs are ignored.** A referenced item need not exist at the receiver: it may have expired, been left out of the snapshot, or never been sent. A client ignores a ref it cannot resolve and shows the item as it would without it. A ref that resolves later, when the referenced item arrives, is then a link like any other.
- **Hidden items.** A ref to an item hidden by `same_as` (3.5) resolves to the row shown for the pair.
- **Ref objects may grow.** A later revision of v1 may add fields to a ref object, for example `rel` for the kind of link. A receiver ignores ref fields it does not know. A receiver skips an entry that is not an object or lacks a string `source` or `id`, and keeps the rest.
- **Size.** A sender SHOULD send at most 100 refs on one item. A receiver MAY keep the first 100 and drop the rest. Refs count toward the 16 KB limit on an item (section 2).
- **Display.** What a client draws for a ref is its choice: a count, a list of the referenced rows, a way to jump to them. A client MAY ignore `refs`.
- **Changes and relays.** A change to `refs` is an `upsert` of the whole item (5.4). It does not move `state_since`. A relay forwards the array unchanged (section 7). A relayed item keeps its `origin`, so a ref without `origin` still names the same item after relaying.
- **Compatibility.** The field is additive (section 9). A client built before it ignores it.

## 3. States

Ten states. A server sends exactly these strings, and sends `queued`, `cancelled` and `user_action` only to a client that asked for them (3.4).

| State | Meaning | A person must act | Class |
| --- | --- | --- | --- |
| `user_action` | A to-do assigned to a person, outside any agent run: a P0 GitHub issue labelled `user-action`. Nothing continues until the person does it. | yes | attention |
| `needs_input` | Stopped on a question, a permission prompt or an approval. It continues when a person answers. | yes | attention |
| `blocked` | Cannot continue for another reason: an error to fix, failed checks, a limit, a lost connection. | usually | attention |
| `running` | Working now. | no | active |
| `queued` | Accepted and not yet working: waiting for a runner, a slot, or its own startup. It starts without anyone acting. | no | active |
| `waiting` | Finished or stopped a turn. The next move is a person's, and nothing specific was asked. | optional | active |
| `idle` | Nothing happening and nothing expected. | no | quiet |
| `done` | Ended normally. | no | terminal |
| `failed` | Ended with an error. | no | terminal |
| `cancelled` | Ended before it finished because a person or the system stopped it. Not an error and not a result. | no | terminal |

`user_action`, `needs_input` and `blocked` are the **attention** states. `done`, `failed` and `cancelled` are the **terminal** states: the item's work is over, `ended_at` applies, and the item leaves by the rules of 2.4. A terminal state describes the item, not a turn. A session whose turn was interrupted and that still accepts a prompt is `waiting` with reason `interrupted`, not `cancelled`.

The recommended display order is `user_action`, `needs_input`, `blocked`, `running`, `queued`, `waiting`, `failed`, `cancelled`, `done`, `idle`.

Each state answers one question a notch display asks:

| Question | States |
| --- | --- |
| Must I act now? | `user_action`, `needs_input`, `blocked` |
| Is something in motion? | `running` (now), `queued` (soon) |
| Is it my move, with no hurry? | `waiting` |
| How did it end? | `done`, `failed`, `cancelled` |
| Nothing? | `idle` |

**States that were considered and left out.** Each is expressible as a state plus a reason, and none changes what a person must do.

| Candidate | Expressed as | Why not a state |
| --- | --- | --- |
| `starting`, `initializing`, `creating` | `queued` with reason `starting` | Same answer as queued: it will run without me |
| `scheduled` | `idle` with reason `scheduled` | A job due tomorrow is not in motion. It becomes `queued` or `running` when it is dispatched |
| `paused`, `suspended`, `sleeping` | `idle` with reason `paused`; `blocked` with reason `quota` when a limit paused it | "Paused" alone does not say whether anyone must act. The two mappings do |
| `stale`, `offline` | Source health: `origins[].ok` and `origins[].sources[].ok` (5.3) | A source that stopped answering says nothing about its items. A server MUST NOT rewrite item states when a source goes quiet; the client dims those rows. `blocked` with reason `offline` is for an item whose own connection is lost (a chat platform that dropped) |
| `rejected`, `refused` | `failed` with reason `refused` | It ended without a result |
| `expired` | `cancelled` with reason `expired` | The system stopped it |
| `skipped`, `neutral` | `done` with reason `skipped` | It ended and nothing is wrong |
| progress phases | `progress` (section 2) and `detail` | Already fields |

### 3.1 Aliases

Receivers MUST accept these aliases on input and normalize them. Matching is case-insensitive, and `-` and `_` are the same character.

| Alias | State |
| --- | --- |
| `needs-input`, `asking`, `input_required` | `needs_input` |
| `working`, `busy`, `in_progress` | `running` |
| `pending`, `starting`, `submitted` | `queued` |
| `ended`, `finished`, `completed`, `success` | `done` |
| `error`, `crashed`, `failure` | `failed` |
| `canceled`, `aborted` | `cancelled` |

Any other unknown value becomes `idle`; the item is kept. Visor's five original states (`running`, `waiting`, `idle`, `done`, `failed`) keep their names and meanings, so every item accepted before v1 is a valid v1 item.

### 3.2 Reasons

`reason` is one optional string that says why the item is in its state. The state alone is always enough to draw a correct row. The reason picks a more exact icon, colour or line of text. `detail` and `ask` stay free text for people; `reason` is for code.

| Reason | Meaning | Valid with |
| --- | --- | --- |
| `permission` | A tool call or an action waits for approval | `needs_input` |
| `question` | The agent asked something | `needs_input` |
| `plan` | A plan waits for approval | `needs_input` |
| `review` | Work waits for a person's review | `needs_input`, `waiting` |
| `auth` | A login or credential is needed or was refused | `needs_input`, `blocked`, `failed` |
| `rate_limit` | A rate limit that clears by itself | `blocked`, `failed` |
| `quota` | A usage cap, credit or billing limit that a person must lift | `blocked`, `failed` |
| `checks` | Checks or CI failed | `blocked`, `failed` |
| `conflict` | A merge conflict or a contended resource | `blocked` |
| `stalled` | No activity for longer than the source expects | `blocked` |
| `offline` | The item's connection is lost | `blocked` |
| `error` | An error not covered above. With `waiting`: a turn ended in an error and the session still accepts a prompt | `blocked`, `waiting`, `failed` |
| `budget` | The run used up its own token, turn or step budget | `blocked`, `failed` |
| `timeout` | A time limit ran out | `failed`, `cancelled` |
| `refused` | The agent or the service declined the work | `failed` |
| `starting` | Starting up: creating a machine, loading a session. With `running`: provisioning, or waiting for a machine, in the middle of a run | `queued`, `running` |
| `background` | The turn is over and work it started continues | `running` |
| `delegated` | It is running only because its children are | `running` |
| `interrupted` | A person stopped the turn; the session is still open | `waiting` |
| `scheduled` | It will start at a set time | `idle`, `queued` |
| `paused` | Held until someone resumes it | `idle` |
| `snoozed` | A person hid it until a time | `idle` |
| `external` | The turn is over and the item wakes itself on an outside event: CI, a deploy, a review, a timer | `idle` |
| `user` | A person stopped it | `cancelled` |
| `superseded` | A newer run replaced it | `cancelled` |
| `expired` | The system gave up on it: abandoned, reaped or out of date | `cancelled` |
| `skipped` | It ended without doing its work, by design | `done` |

Rules:

- A producer sends a reason from this table with a state it is valid with, or an extension reason, or none.
- **Extension reasons** have the form `x-<tool>-<name>`, lowercase, matching `^x-[a-z0-9]+(-[a-z0-9_]+)+$`, for example `x-devin-out_of_credits`. They are valid with any state. A tool uses one when the table has no fit, and SHOULD prefer a table reason when one fits.
- A receiver that does not know a reason, or that sees a table reason with a state it is not valid with, treats the item as having no reason. It keeps the item and its state, and it MUST pass the reason through unchanged when it relays the item.
- The table grows within v1. A new reason needs no negotiation, because an unknown reason costs nothing.
- When a server replaces a state for an older client (3.4), it sends the reason unchanged. So a reason valid with `queued` may arrive with `running`, and one valid with `cancelled` with `done`. That is correct, and a client that sees it knows the true state.
- `reason` is cleared when the state changes, unless the update that changes the state carries one.
- `idle` with reason `scheduled`, `paused`, `snoozed` or `external` is an item that needs no one now and is expected to resume. `resume_at` (section 2) carries the time, when the producer knows one. The same field says when a `rate_limit` clears. It is information for display: the item's state changes when the producer sends the change, not when the time passes.

### 3.3 Native values

Every native status that was found, and what it becomes. **L**: verified locally on Magritte on 2026-12-05 (code read, or distinct values counted). **D**: the vendor's documentation, read that day; nothing was run. **S**: read in source at the commit named; nothing was run. A blank reason means none is sent.

**Multiplexer board** (L: `mux/hermes.py`, `mux/github.py`, `mux/claude.py`, `mux/activity.py`). The board keeps its six internal states. The activity endpoint derives the v1 state and reason from the record.

| Board state | Record | State | Reason |
| --- | --- | --- | --- |
| `needs-input` | conversation with an open `clarify` call | `needs_input` | `question` |
| `needs-input` | run with `status: waiting` or `conclusion: action_required` | `needs_input` | `permission` |
| `needs-input` | issue labelled `user-action` and `P0` | `user_action` | |
| `needs-input` | issue labelled `user-action`, not `P0` | `needs_input` | |
| `blocked` | pr with failed checks; run that is the latest failure of its workflow on a branch | `blocked` | `checks` |
| `blocked` | session with a handoff error or a compression cooldown; delegation in `error`, `failed` or `timeout`; job whose last run failed | `blocked` | `error` |
| `blocked` | subagent with no activity and no tool running | `blocked` | `stalled` |
| `blocked` | platform alert | `blocked` | `offline` |
| `working` | run with `status` `queued`, `pending` or `requested` | `queued` | |
| `working` | anything else | `running` | |
| `waiting` | | `waiting` | |
| `idle` | job that is paused | `idle` | `paused` |
| `idle` | job with a next run time | `idle` | `scheduled` |
| `idle` | anything else | `idle` | |
| `ended` | run with `conclusion` `cancelled` | `cancelled` | |
| `ended` | run with `conclusion` `stale` | `cancelled` | `expired` |
| `ended` | run with `conclusion` `skipped` or `neutral` | `done` | `skipped` |
| `ended` | run with `conclusion` `failure` or `startup_failure` that the board does not mark `blocked` | `failed` | `checks` |
| `ended` | run with `conclusion` `timed_out` that the board does not mark `blocked` | `failed` | `timeout` |
| `ended` | session with `end_reason` `startup_orphan_reap` or `ws_orphan_reap`; subagent with detail `never closed` | `cancelled` | `expired` |
| `ended` | anything else (`end_reason` `agent_close`, `cli_close`, empty; wrapped; run `success`) | `done` | |

Hermes values counted in `~/.hermes/state.db` (L): `sessions.end_reason` is empty, `agent_close`, `cli_close`, `startup_orphan_reap` or `ws_orphan_reap`; `async_delegations.state` is `running` or `completed`. The board's code also handles delegation states `error`, `failed` and `timeout`, which were not present in the data.

**GitHub checks and workflow runs** (D: docs.github.com REST "Check runs"; the board's handling is L).

| Native | State | Reason |
| --- | --- | --- |
| status `queued`, `pending`, `requested` | `queued` | |
| status `in_progress` | `running` | |
| status `waiting` (set only by GitHub Actions; the docs give no meaning, so the mapping is this spec's reading) | `needs_input` | `permission` |
| conclusion `action_required` | `needs_input` | `permission` |
| conclusion `success` | `done` | |
| conclusion `neutral`, `skipped` | `done` | `skipped` |
| conclusion `failure`, `startup_failure` | `failed` | `checks` |
| conclusion `timed_out` | `failed` | `timeout` |
| conclusion `cancelled` | `cancelled` | |
| conclusion `stale` | `cancelled` | `expired` |

`startup_failure` is a workflow run conclusion handled in the board's code (L); the check run documentation does not list it, and neither does the workflow runs documentation.

**Claude Code** (transcript values L, counted across recent transcripts: `stop_reason` is `tool_use` or `end_turn`, `system.subtype` is `stop_hook_summary`; hook values D: code.claude.com/docs/en/hooks).

| Native | State | Reason |
| --- | --- | --- |
| open `tool_use` named `AskUserQuestion` | `needs_input` | `question` |
| open `tool_use` named `ExitPlanMode` | `needs_input` | `plan` |
| `Notification` `permission_prompt`; `PermissionRequest` | `needs_input` | `permission` |
| `Notification` `elicitation_dialog`, `elicitation_url_dialog`, `agent_needs_input` | `needs_input` | `question` |
| `Notification` `idle_prompt`; `Stop`; `stop_reason: end_turn` | `waiting` | |
| `Notification` `auth_success`, `auth_storage_failure`, `elicitation_complete`, `elicitation_response`, `agent_completed`, `quota_auto_resume_fired`, `quota_auto_resume_stale`, `quota_auto_resume_disabled`, `plugin_notification` | no change | |
| `StopFailure` `rate_limit` | `blocked` | `rate_limit` |
| `StopFailure` `authentication_failed`, `oauth_org_not_allowed`, `cloud_credential_error` | `blocked` | `auth` |
| `StopFailure` `account_on_hold`, `billing_error` | `blocked` | `quota` |
| `StopFailure` `max_output_tokens` | `blocked` | `budget` |
| `StopFailure` `invalid_request`, `model_not_found`, `server_error`, `unknown`, or any other | `blocked` | `error` |
| `SessionEnd` (`clear`, `resume`, `logout`, `prompt_input_exit`, `other`) while a turn was in flight | `cancelled` | `user` |
| `SessionEnd`, any reason, otherwise; last record `cost-state` | `done` | |

**Claude desktop app, Code sessions** (S: `app.asar` of Claude.app 18.35363.2, read on 2026-12-05; nothing in it is documented. L: five session files on Magritte, whose stored categories were `completed` twice, `review_ready`, `blocked` and none; the permission and dialog summaries in the code of the CLI bundled with the same app version, 2.1.335). "Category" is the effective category of 4.3, which is not always the stored one. First match wins; 4.3 has the conditions in full.

| Native | State | Reason |
| --- | --- | --- |
| `needs_input` by the Claude Code rows above: an open `AskUserQuestion` or `ExitPlanMode`, or a hook | `needs_input` | as that row gives it |
| a pending permission (app display state `awaiting_permission`): category `blocked` with an unanswered `tool_use` and a `status_detail` beginning `Waiting on permission`; or `interruptedAtPermissionsCard: true` while `turnOpenAt` is present | `needs_input` | `permission` |
| a pending dialog: category `blocked` with an unanswered `tool_use` and a `status_detail` beginning `Waiting on a user dialog` | `needs_input` | `question` |
| a turn is open (app display state `running`) | `running` | |
| a turn is over and its background work continues | `running` | `background` |
| category `failed` with `lastActivityAt` under 7 days old, or `error` set with `errorAt` under 7 days old (app display state `failed`) | `blocked` | `error` |
| category `blocked`, `need_input` (app display state `needs_input`) | `needs_input` | `question` |
| category `review_ready` | `waiting` | `review` |
| category `completed`, `waiting`, any other value, or no summary (app display state `idle`), under 900 s after `lastTurnEdgeAt` | `waiting` | |
| the same, 900 s or more after `lastTurnEdgeAt` | `idle` | |
| `isArchived: true` | item removed | |

**Codex** (D: developers.openai.com/codex hooks and app-server pages; rollout record names from third-party write-ups, unverified).

| Native | State | Reason |
| --- | --- | --- |
| rollout `task_started`; hook `UserPromptSubmit`, `PostToolUse` | `running` | |
| rollout `task_complete`; hook `Stop`; notify `agent-turn-complete` | `waiting` | |
| rollout `turn_aborted`; hook `Interrupt`; app-server turn status `interrupted` | `waiting` | `interrupted` |
| hook `PermissionRequest`; app-server thread `active` with flag `waitingOnApproval` | `needs_input` | `permission` |
| app-server thread status `systemError`; turn status `failed` | `blocked` | `error` |
| app-server thread status `idle`, `notLoaded` | `idle` | |
| hook `SessionEnd` (`reason` is always `other` today) | `done` | |

**Gemini CLI** (D: geminicli.com/docs/hooks). `BeforeAgent`: `running`. `AfterAgent`: `waiting`. `Notification`: `needs_input` with reason `permission`. `SessionEnd`: `done`. No native value for queued or cancelled was found.

**Paseo** (S: getpaseo/paseo at `f64d11a`, version 0.19.2; `packages/protocol/src/agent-lifecycle.ts`, `agent-state-bucket.ts`, `messages.ts`).

| Native | State | Reason |
| --- | --- | --- |
| `attentionReason: permission`, or a pending permission | `needs_input` | `permission` |
| `attentionReason: error` | `blocked` | `error` |
| status `initializing` | `queued` | `starting` |
| status `running` | `running` | |
| status `idle` with background work running (wire only) | `running` | `background` |
| `attentionReason: finished` | `waiting` | |
| stream event `turn_canceled` (wire only) | `waiting` | `interrupted` |
| status `idle` or `error`, `requiresAttention` false | `idle` | |
| status `closed` | `done` | |
| `archivedAt` set | no item | |

**Other systems**, as future sources. None has a provider in v1; the table shows that the nine states and the reasons hold them.

| System | Native | State | Reason |
| --- | --- | --- | --- |
| Cursor cloud agents (D: cloud-agents OpenAPI, run `status`) | `CREATING` | `queued` | `starting` |
| | `RUNNING` | `running` | |
| | `WAITING_FOR_BACKGROUND_WORK` | `running` | `background` |
| | `FINISHED` | `done` | |
| | `ERROR` | `failed` | `error` |
| | `CANCELLED` | `cancelled` | |
| | `EXPIRED` | `cancelled` | `expired` |
| Devin (D: docs.devin.ai API v3 session `status` and `status_detail`) | `new`, `claimed`, `resuming` | `queued` | `starting` |
| | `running` with `working` | `running` | |
| | `running` with `waiting_for_user` | `needs_input` | `question` |
| | `running` with `waiting_for_approval` | `needs_input` | `permission` |
| | `running` with `finished` | `waiting` | |
| | `suspended` with `inactivity`, `user_request` | `idle` | `paused` |
| | `suspended` with `usage_limit_exceeded`, `out_of_credits`, `out_of_quota`, `no_quota_allocation`, `payment_declined`, `org_usage_limit_exceeded`, `user_usage_limit_exceeded`, `total_session_limit_exceeded`, `contract_expired` | `blocked` | `quota` |
| | `suspended` with `error`; `error` | `blocked`; `failed` | `error` |
| | `exit` | `done` | |
| A2A protocol (D: a2a-protocol.org `TaskState`; wire names carry a `TASK_STATE_` prefix, such as `TASK_STATE_INPUT_REQUIRED`; `UNSPECIFIED` is not mapped) | `SUBMITTED` | `queued` | |
| | `WORKING` | `running` | |
| | `INPUT_REQUIRED` | `needs_input` | `question` |
| | `AUTH_REQUIRED` | `needs_input` | `auth` |
| | `COMPLETED` | `done` | |
| | `FAILED` | `failed` | `error` |
| | `CANCELED` | `cancelled` | |
| | `REJECTED` | `failed` | `refused` |
| Agent Client Protocol (D: agentclientprotocol.com prompt turn, `StopReason`) | `end_turn` | `waiting` | |
| | `max_tokens`, `max_turn_requests` | `blocked` | `budget` |
| | `refusal` | `waiting` | |
| | `cancelled` | `waiting` | `interrupted` |
| | `session/request_permission` pending | `needs_input` | `permission` |
| OpenAI Responses, background mode (D: developers.openai.com background mode guide and Responses API reference, `status`) | `queued` | `queued` | |
| | `in_progress` | `running` | |
| | `completed` | `done` | |
| | `incomplete` | `failed` | `budget` |
| | `failed` | `failed` | `error` |
| | `cancelled` | `cancelled` | |
| Linear (D: API schema, `WorkflowState.type`) | `triage`, `backlog` | `idle` | |
| | `unstarted` | `queued` | |
| | `started` | `running` | |
| | `completed` | `done` | |
| | `canceled`, `duplicate` | `cancelled` | |

GitHub Copilot's coding agent was looked at and its public pages give no session status vocabulary, so it has no row. Its work reaches the stream as GitHub pull requests and workflow runs.

### 3.4 Compatibility

The first release of v1 had seven states, and a receiver built to it turns an unknown state into `idle`. `queued` and `cancelled` are therefore sent only on request.

- The **base states** are the seven of the first release: `needs_input`, `blocked`, `running`, `waiting`, `idle`, `done`, `failed`. Every v1 client knows them.
- A client that knows more adds `states=<names>` to the snapshot and event stream URLs: a comma-separated list of the states it accepts beyond the base seven, for example `?states=queued,cancelled`. Naming a base state is allowed and has no effect. A server ignores names it does not know.
- A server that can send extended states lists them in the descriptor as `"states": ["queued", "cancelled", "user_action"]`. Absent means it sends the base seven only.
- A server sends an extended state only on a response whose request named it. Otherwise it sends the state's fallback:

| Extended state | Fallback | Why |
| --- | --- | --- |
| `queued` | `running` | The item is in motion and nobody needs to act. This is what servers sent before `queued` existed. |
| `cancelled` | `done` | It ended and it is not an error. |
| `user_action` | `needs_input` | A person must act. |

- The fallback is applied when a response is written, per connection. A server keeps the true state internally, and a relay asks upstream for every state it knows, whatever its own clients asked for.
- `reason`, `same_as`, `unread`, `private`, `pinned`, `refs`, `resume_at` and `children` are optional fields. They are sent to every client, and a client that does not know them ignores them.
- A future extended state follows the same pattern: a name, one fallback among the base seven, and a line in this table. The base seven never change.

What each deployed piece does:

| Piece | Today | Required change |
| --- | --- | --- |
| Visor build 14 | Seven states; unknown becomes `idle`; sends no `states` | None. It keeps receiving the base seven from every server. It ignores `reason`. |
| The multiplexer board as deployed | Sends the seven; ignores unknown query parameters (verified in `mux/server.py`: only `scope` is read) | None to stay correct. To send the new states it advertises `states`, reads the `states` parameter per request, and applies the fallback table when the parameter does not name a state. It MAY send `reason` at once. |
| A new Visor | | Sends `states=queued,cancelled` on every snapshot and stream request, and accepts all nine with or without a descriptor `states` field. Against an old board it receives seven and nothing breaks. |
| A pusher (section 6) | Posts any of the seven | Before posting `queued` or `cancelled` it reads `GET /.well-known/activity` from the receiver and checks `states`. A receiver without the field would show `queued` as `idle`, so the pusher sends the fallback instead. |

### 3.5 One item seen twice

A tool that manages other tools (Paseo, 4.10) reports a session that the managed tool's own provider also reports. The managing provider sets `same_as` on its item to the other item's `source` and `id`.

- A receiver shows one row: the item that carries `same_as`. The item it names is hidden while both are present, and reappears if the first is removed.
- Fields absent on the shown item are taken from the hidden one.
- The shown state is whichever of the two comes first in the display order of section 3, with that item's `reason`, `ask` and `detail`. So a question found in the transcript is not masked by a manager that only knows the session is idle.
- The row is unread when either item has `unread: true` (2.6).
- The row is pinned when either item is pinned, at the lowest integer either gives (2.8).
- `same_as` names an item in the same origin. It is not a parent link and does not nest.
- A client that does not know `same_as` shows both rows. That is a duplicate, not an error.

## 4. Local providers

A provider observes one tool on this Mac and produces items for one source under the local origin. Providers live in VisorCore and use Foundation only (FSEvents through `DispatchSource` or `FSEventStream`, SQLite, `Process`). Anything that needs AppKit (running applications) is injected by the app target through a protocol.

### 4.1 Lifecycle

1. **Probe.** At launch, each enabled provider checks its paths. A provider whose tool is absent reports `absent` and costs nothing further.
2. **Re-probe.** Visor watches the parent directories of the probe paths (`~`, `~/Library/Application Support`) for creation of the names it knows, so a tool installed later is found without a restart. No timer.
3. **Watch.** A found provider opens an FSEvents stream on its data directories with a latency of 0.5 seconds. On an event it re-reads only the changed file (the last 64 KB of a JSONL transcript) and re-infers that item.
4. **Timers.** States that change with the clock (`running` to `waiting` after quiet time, `waiting` to `idle`; a `reason` leaves with the state it came with) are driven by one one-shot timer per item, set to the next transition. No provider wakes on an interval.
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
| 2 | The last `assistant` record has a `tool_use` named `AskUserQuestion` or `ExitPlanMode` with no later `tool_result` for its `id` | `needs_input` | `reason` is `question` for `AskUserQuestion` and `plan` for `ExitPlanMode`. `ask` is the question text |
| 3 | The last `assistant` record has any other `tool_use` with no later `tool_result`, quiet under 600 s | `running` | The tool's name |
| 4 | As 3, quiet 600 s or more | `waiting` | `quiet; may be waiting for permission` |
| 5 | The last `user` or `assistant` record is `assistant` with `stop_reason: "end_turn"`, under 900 s ago | `waiting` | |
| 6 | As 5, 900 s or more ago | `idle` | |
| 7 | The last such record is `user`, quiet under 120 s | `running` | |
| 8 | Anything else | `idle` | |

The transcript has no record for a queued or a cancelled session, so the file provider reports neither. Limits of inference: a pending permission prompt writes nothing to the transcript, so rules 3 and 4 cannot tell a long build from a prompt awaiting approval. The hook closes that gap. The 120 s window in rule 7 is the multiplexer's rule (`mux/claude.py`, `RECENT = 120`). The 900 s threshold is `idle_after`, configurable.

A transcript not written for 6 hours produces no item unless rule 2 holds. 4.3 has one more exception, for a desktop session in `needs_input`; every other desktop session has the same 6 hours, counted from its `updated_at`.

**Hook option.** Docs (code.claude.com/docs/en/hooks). Claude Code supports HTTP hooks: an entry `{ "type": "http", "url": ..., "timeout": ... }` posts the event's JSON as the request body. Every event carries `session_id`, `transcript_path`, `cwd`, `permission_mode` and `hook_event_name`. `visor hooks install claude-code` adds this to `<root>/settings.json` for each root, for each event in the table:

```json
{ "hooks": { "Stop": [ { "hooks": [ { "type": "http", "url": "http://127.0.0.1:7531/v1/hooks/claude-code", "timeout": 2 } ] } ] } }
```

| Hook event | Extra fields used | Result |
| --- | --- | --- |
| `SessionStart` | | `idle` |
| `UserPromptSubmit` | | `running` |
| `Notification` | `notification_type`, `message` | `permission_prompt`: `needs_input`, reason `permission`, `ask` = `message`. `elicitation_dialog`, `elicitation_url_dialog`, `agent_needs_input`: `needs_input`, reason `question`, `ask` = `message`. `idle_prompt`: `waiting`. Others: ignored (the full list is in 3.3). |
| `PermissionRequest` | `tool_name` | `needs_input`, reason `permission`, `ask` = `Allow <tool_name>` |
| `PostToolUse` | `tool_name` | `running`, `detail` = tool name. Clears a `needs_input` set by a prompt. |
| `Stop` | `last_assistant_message` | `waiting`, `detail` = the message clipped to 500 chars |
| `StopFailure` | the error type | `blocked`, with the reason table 3.3 gives for the error type: `rate_limit`, `auth`, `quota`, `budget` or `error`. Docs list the error types as matcher values. Unverified: the name of the payload field that carries the type; the implementer reads one real payload, and until then every `StopFailure` is reason `error`. |
| `SubagentStart`, `SubagentStop` | | Unverified payload. Deferred. |
| `SessionEnd` | `reason` | `cancelled` with reason `user` when the item was `running` or `needs_input` (a turn was in flight); otherwise `done`. The native `reason` (`clear`, `resume`, `logout`, `prompt_input_exit`, `other`) goes to `meta.end_reason`. |

Unverified: that every event in the table accepts a hook of type `http`. Where one does not, the installer writes a command hook instead: `visor-hook claude-code` (4.9).

### 4.3 Claude desktop app

Source `claude-code` (it enriches the same items). Bundle id `com.anthropic.claudefordesktop`, URL scheme `claude`. Verified locally. This section covers Code sessions: their state, their question and whether their last turn was read.

**Discovery.** `~/Library/Application Support/Claude/claude-code-sessions/` exists.

**Data.** `claude-code-sessions/<uuid>/<uuid>/local_<uuid>.json`: one JSON file per Code session started in the app, rewritten as the session changes. Five session files were read on Magritte on 2026-12-05, with 49 to 52 keys each.

The file format is undocumented. Everything below about what the fields mean was read from the app's own code: `Contents/Resources/app.asar` of Claude.app 18.35363.2. The code is minified, so function names are not quoted here. Another version of the app may write different fields; the provider treats a field it cannot read as absent and falls back to the transcript's state (4.2).

| Field | Use |
| --- | --- |
| `cliSessionId` | The Claude Code session UUID. Verified: a transcript with this name exists under `~/.claude/projects`. The provider merges onto that item. |
| `title` | Title, replacing the transcript's |
| `cwd`, `model` | As named |
| `createdAt`, `lastActivityAt`, `lastTurnEdgeAt` | Epoch milliseconds: `started_at`, `updated_at` (see Lifetime below), `state_since` |
| `turnOpenAt` | Epoch milliseconds, present while a turn is open. Used by state rule 2. |
| `lastFocusedAt` | Epoch milliseconds: when the session last became visible in the app. Used for `unread`. |
| `isArchived` | True: the item is removed |
| `error`, `errorAt` | A turn error and its time in epoch milliseconds. Used by state rule 3. Absent from the five files. |
| `interruptedAtPermissionsCard` | True: the app quit while the session was at its macOS permissions card. Used by state rule 1. Absent from the five files. |
| `postTurnSummary.status_category` | The app's verdict on the last turn. Values the app's code tests for: `blocked`, `need_input`, `failed`, `review_ready`. Values in the five files: `completed`, `review_ready`, `blocked`. Used through the effective category below. |
| `postTurnSummary.status_detail` | `detail`. Also read by state rule 1, which sets the reason from it. |
| `postTurnSummary.needs_action`, `turnWrapUp.needsUser` | `ask`, through the effective summary below |
| `turnWrapUp.description` | `summary[1]` |

**Effective summary.** The app does not show `postTurnSummary` as stored when `turnWrapUp` is present. The provider applies the same rewrite before the state rules:

| `turnWrapUp` | Stored category | Effective category | Effective `needs_action` |
| --- | --- | --- | --- |
| absent | any | as stored | as stored |
| present | `failed` | `failed` | `turnWrapUp.needsUser` when that key is present, else as stored |
| present, with a `needsUser` key | any other | `blocked` | `turnWrapUp.needsUser` |
| present, no `needsUser` key | `blocked`, `need_input` | `review_ready` | none |
| present, no `needsUser` key | any other | as stored | none |

The test on `needsUser` is for the key, not for text: `"needsUser": ""` counts as present, and the shared fixture has that case. `review_ready` also occurs as a stored value: one of the five files had it. `ask` is the first non-empty of the effective `needs_action`, `status_detail` and `turnWrapUp.description`, which is the order the app uses for the same text.

**State rules.** Apply the first that matches. They replace the transcript rules of 4.2 for a session that has a session file; a Claude Code hook (4.1) still overrides both until a newer event.

| # | Condition | State | Reason | Text |
| --- | --- | --- | --- | --- |
| 1 | A person is asked: 4.2 gives `needs_input`, or a permission or a dialog is inferred as described under the table | `needs_input` | 4.2's reason when 4.2 gives the state; else `permission`, or `question` for a dialog | `ask` = 4.2's, or the permission or dialog text |
| 2 | A turn is open, by either test described under the table: the app's `turnOpenAt`, or a transcript that is `running` by 4.2 | `running` | `background` when the turn is over and its background work continues, else none | `detail` from the transcript |
| 3 | Effective category `failed` with `lastActivityAt` under 7 days old, or `error` set with `errorAt` under 7 days old | `blocked` | `error` | `detail` = `status_detail` |
| 4 | Effective category `blocked` or `need_input`, and the session is unread | `needs_input` | `question` | `ask` as above |
| 5 | Effective category `review_ready`, and the session is unread | `waiting` | `review` | |
| 6 | Any other turn that has ended: effective category `completed`, `waiting`, any other value or no summary, or a summary of rules 4 and 5 already read | `waiting` until 900 s have passed since `lastTurnEdgeAt`, then `idle` | | |
| 7 | `isArchived: true` | item removed | | |

Rule 7 is checked before the others: an archived session produces no item whatever else its file says. It is numbered last because it is the only rule that yields no state.

**Rule 1 signals.** The rule matches when any of these holds, tested in this order:

- **4.2 gives `needs_input`.** Either the transcript does, by 4.2's rule 2: an unanswered `AskUserQuestion` (reason `question`) or `ExitPlanMode` (reason `plan`). Or a Claude Code `PermissionRequest` or `Notification` hook that sets `needs_input` is the newest event for the session. The reason, `ask` and `state_since` are the ones 4.2 gives, unchanged.
- **The CLI's summary.** All three of: the effective category is `blocked`; the transcript's last `assistant` turn ends with a `tool_use` that has no matching `tool_result`; and `status_detail` begins with one of the two strings below. `ask` is the first non-empty of the effective `needs_action`, `status_detail` and `turnWrapUp.description`.
- **A card the app quit on.** `interruptedAtPermissionsCard` is true and `turnOpenAt` is present. Reason `permission`, `ask` as in the second signal, `state_since` = `turnOpenAt`. `turnOpenAt` is ignored while the app is not running (see the table below), so this signal matches only while the app runs.

| `status_detail` begins | Reason | The CLI writes it when | `needs_action` as the CLI writes it |
| --- | --- | --- | --- |
| `Waiting on permission` | `permission` | a permission prompt waits on a tool | `Approve or deny <tool>` |
| `Waiting on a user dialog` | `question` | the waiting tool's name begins `dialog:` | the dialog's description of what it asks |

The second signal needs all three parts. An unanswered `tool_use` alone is also a build still running (4.2, rules 3 and 4). The category test is on the effective category: the CLI writes both summaries with `status_category: "blocked"`, and a `turnWrapUp` without a `needsUser` key rewrites that to `review_ready`, which is a turn that has ended and not a prompt. The match is on the prefix as the table gives it. The CLI writes the first string followed by a colon; the match does not require the colon. Both strings were read in the code of CLI 2.1.335, bundled with Claude.app 18.35363.2. Neither is documented, and neither was seen in a session file: none of the five sessions was at a prompt. A CLI that words them differently produces no match, and the session falls to rule 2.

The third signal is the app's own record. The app sets `interruptedAtPermissionsCard` at quit, from its permission broker's test for a session at the macOS permissions card, and clears it together with `turnOpenAt`. The field was absent from the five files, so the signal was read from the code and not observed. It does not test `turnOpenAt` against `lastTurnEdgeAt` as rule 2 does: presence is enough.

**Rule 2 tests.** The rule matches when either holds, tested in this order:

- **The app's record.** `turnOpenAt` is present and not older than `lastTurnEdgeAt`, and the transcript was last written under 6 hours ago (21600 s, `openTurnLimit` in Visor's code). An absent `lastTurnEdgeAt` passes the first test. The 6 hours are counted from the transcript's last write, not from `turnOpenAt`: an open turn that has written nothing for that long is taken as a crashed one. `state_since` = `turnOpenAt`. No reason.
- **The transcript.** 4.2 gives `running` (its rules 3 and 7, or a hook), and the transcript's last write is more than 30 s after `lastTurnEdgeAt`. An absent `lastTurnEdgeAt` passes. Reason and `state_since` are 4.2's. The 30 s keeps the records written as a turn closes from reopening it: a write later than that is a turn the session file has not recorded yet.

The first test has no margin: `turnOpenAt` equal to `lastTurnEdgeAt` passes, and one millisecond older fails. `turnOpenAt` is ignored while the app is not running (see the table below), which leaves the second test alone.

Notes on the rules:

- **Rule 3 is `blocked`, not `failed`.** The session is open and takes another prompt. `failed` is a terminal state (section 3) and would drop the item after 30 minutes (2.4).
- **Rule 3 has two conditions, each with a 7-day limit.** The first is the effective category `failed`, until `lastActivityAt` is 7 days old; a summary with no `lastActivityAt` counts as current. The second is an `error` value that is present, not null and not an empty string, with an `errorAt` under 7 days old; an `error` with no `errorAt` does not match. Both are inputs of the function the app uses to compute its displayed state, which shows `failed` for the same 7 days. `error` and `errorAt` were in none of the five files, so the second condition was read from the code and not observed. The 7 days bound the rule and not the item: the 6-hour limit below removes the item first.
- **Rules 4 and 5 hold until the session is read** (see Unread below). The app's sidebar counts a `blocked` or `need_input` summary only while the session is unread; once read, the row is idle. Read in the window code of Claude.app 19.56994.1 (`ion-dist.asar`), and seen on 2026-12-22: two read sessions with a `blocked` summary were idle in the sidebar. The code has two exceptions, a `standingAsk` and a `seenQuestionWaits` flag; no session file on that Mac held a `standingAsk`, and neither is mapped. Rule 1 does not depend on reading.
- **Rule 4 is `needs_input`.** The app shows these sessions as needing input, and the summary carries the question. `blocked` in the app's vocabulary means blocked on the person, which is this protocol's `needs_input` (section 3).
- **Rule 6 decays to `idle`.** The session is `waiting` for the first 900 s after `lastTurnEdgeAt` and `idle` after that. The app shows every one of these sessions as idle from the moment the turn ends; `waiting` covers the first minutes after the turn ends. The 900 s is `idle_after`, the threshold of 4.2's rules 5 and 6, measured here from `lastTurnEdgeAt` and not from the transcript's last record. Rules 3, 4 and 5 do not decay. `unread` is separate: an `idle` session can still be unread.
- **`state_since`** is `lastTurnEdgeAt`. The app sets it when a turn starts and when one ends. For an `idle` session it is `lastTurnEdgeAt` plus 900 s.

**Lifetime: one exception to 4.2.** 4.2 produces no item for a transcript not written for 6 hours. A desktop session that these rules put in `needs_input` keeps its item past that limit for as long as the condition of rule 1 or rule 4 holds, up to 7 days after `lastActivityAt`. The reason: a question is still open however old it is, and the app goes on listing the session as needing input. The provider sends such an item with a `ttl`, in seconds, counted from `updated_at` as 2.4 counts it:

```
ttl = min(604800, max(21600, lastActivityAt + 604800 - updated_at))
```

with the three times in epoch seconds. When the session file has no `lastActivityAt`, the transcript's last write stands in for it. The item is dropped, by the provider and by a receiver applying 2.4, once `ttl` has passed since `updated_at`. The three terms read: the item ends 7 days after `lastActivityAt`; it never ends sooner than 6 hours (21600 s) after `updated_at`, the time every desktop session gets; and `ttl` is never more than 7 days (604800 s). A desktop session in any other state has 6 hours: `running`, `waiting`, `idle`, and `blocked` by rule 3. Its item is gone 6 hours after `updated_at`, and it carries no `ttl` from this section.

**`updated_at`.** For a `running` session it is the later of the transcript's last write and `lastActivityAt`. For any other it is the latest of `lastTurnEdgeAt`, the transcript's last `user` or `assistant` record and the last hook. The app rewrites the session file and the transcript when a session is only opened, so their write times and `lastActivityAt` would list a session again days after its last turn. Without a `lastTurnEdgeAt` the first rule applies to every state.

**Unread.** `unread: true` when `lastTurnEdgeAt` is greater than `lastFocusedAt`, both epoch milliseconds; an absent `lastFocusedAt` counts as 0. Otherwise the field is omitted (2.6). Two limits, both verified:

- The rule is Visor's. The app's code holds no comparison of these two fields, and how the app decides its own sidebar mark was not found. The result has not been compared with what the app shows.
- `lastFocusedAt` is written when a session becomes visible (and when it is unarchived or forked), not while it stays visible. A session that a person watches until its turn ends therefore has `lastTurnEdgeAt` later than `lastFocusedAt` and is reported unread until they leave it and return. On Magritte, three of the five session files had `lastFocusedAt` between 9.8 and 16.1 seconds before `lastTurnEdgeAt`; whether those turns were watched is not known.

**What the provider cannot see.** The app computes its displayed state (`awaiting_permission`, `running`, `failed`, `needs_input`, `idle`) from the session file's fields and from values held in memory. The provider reads only what the session file and the transcript record.

| App input | In the session file | Effect on the provider |
| --- | --- | --- |
| Pending permission | No. The flag is held in memory by the app's permission broker. | Rule 1 infers it from a hook, from the effective category, the transcript and the CLI's summary together, or from `interruptedAtPermissionsCard`. When no signal is present, a session at a permission prompt is `running` by rule 2 while its turn is open. None of the five sessions was at a prompt. |
| `isRunning`, the shown turn start | No. `turnOpenAt` is the stored trace. | Rule 2 uses `turnOpenAt` and the transcript. The app re-examines `turnOpenAt` at its next start and clears it when the turn is no longer running, so the stored value can be stale after the app quits or crashes. While the app is not running the provider ignores it and uses the transcript alone. |
| Live workflows, background work | Not present in the five files | `running` with reason `background` comes only from a hook or a transcript that reports it. Otherwise the session reads as rule 3 to 6 while its background work runs. |
| `error`, `errorAt` (shown as `failed` for 7 days) | Not present in the five files; none of the five sessions had failed | Rule 3 reads them when present. Unverified whether the app writes them; a session with a turn error and neither field reads as `blocked` only through the `failed` category. |
| A scheduled wake-up due soon (shown as `running`) | No | Not mapped. The session reads as rule 3 to 6 until the turn opens. |
| `interruptedByQuitAt` | Named in the code as stored; absent from the five files | Not mapped. It records when the app quit during a turn. `interruptedAtPermissionsCard`, stored beside it, is mapped by rule 1. |

The app's displayed state reads the stored category, and its summary card reads the effective one. The provider uses the effective one throughout, so a session the app's sidebar counts as `needs_input` and whose card says ready for review is `waiting` with reason `review` here.

The merged item gets `tool: "claude-desktop"`, `platform: "desktop"`, and `url` `claude://code/continue?session=<sessionId>&source=<client>`, where `sessionId` is the session file's `local_` id, not `cliSessionId`. **S** (Claude 1.8.35363, `app.asar`): the app's handler for `claude://code/continue` takes `session` matching `^local_[A-Za-z0-9-]{1,64}$` (or `last`), finds the unarchived session with that `sessionId`, and opens its route; its Dock menu and Spotlight entries use the same link. The app ignores deep links while it is signed out or when `disableDeepLinks` is set, and an archived or unknown id opens the default Code view. A session without a `local_` id gets `claude://`, which opens the app.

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
| 4 | It is `turn_aborted`, under 900 s ago | `waiting`, reason `interrupted` |
| 5 | Anything older | `idle` |

A rollout has no end-of-session record, so the file provider never reports `done` or `cancelled`; the item leaves by the 6 hour rule. A rollout has no queued record either.

**Hook option.** Docs (developers.openai.com/codex/hooks, config-advanced). Two mechanisms:

- Command hooks in `~/.codex/hooks.json` or inline in `config.toml`. The hook receives one JSON object on stdin with `session_id`, `transcript_path`, `cwd`, `hook_event_name`, `model`. Events used: `SessionStart` (`idle`), `UserPromptSubmit` (`running`), `PermissionRequest` (`needs_input`, reason `permission`, `ask` from `tool_input.description` or `Allow <tool_name>`), `PostToolUse` (`running`), `Stop` (`waiting`), `Interrupt` (`waiting`, reason `interrupted`), `SessionEnd` (`done`; its `reason` is always `other` today). `visor hooks install codex` writes entries whose command is `visor-hook codex` with `"async": true`.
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

**Hook option.** Command hooks in `~/.gemini/settings.json` under `hooks`, with `hooksConfig.enabled` true. The hook gets JSON on stdin with `session_id` and `transcript_path`. `SessionStart`: `idle`. `BeforeAgent`: `running`. `AfterAgent`: `waiting`. `Notification` (the docs' example is tool permission): `needs_input`, reason `permission`. `SessionEnd`: `done`. Command: `visor-hook gemini-cli`.

### 4.7 Hermes

Source `hermes`. Kinds `conversation`, `subagent`, `delegation`, `job`, `process`, `alert`. Item `id` is the Hermes session id; delegations are `delegation:<id>` and jobs `cron:<id>`, as the multiplexer names them today.

**Discovery.** `~/.hermes/state.db` exists. Verified locally: SQLite in WAL mode with tables `sessions` (`id`, `source`, `parent_session_id`, `title`, `started_at`, `ended_at`, `end_reason`, `last_activity_at`, `message_count`, `tool_call_count`, `model`, `cwd`, `git_branch`), `session_turn_leases` (`conversation_id`, `expires_at`) and `async_delegations` (`delegation_id`, `parent_session_id`, `state`, `dispatched_at`, `completed_at`).

**Decision.** Visor does not read `state.db` in v1. The multiplexer already holds the state rules (`mux/hermes.py`: an open `clarify` call is `needs_input` with reason `question`; an unexpired turn lease is `running`; a turn ended under `idle_after` ago is `waiting`; and so on; table 3.3 lists every rule with its reason), and two implementations of them would drift. Visor's Hermes provider is a probe: when `~/.hermes` exists it requests `http://127.0.0.1:8920/.well-known/activity`, and when that answers it subscribes to it as a remote with `scope=local` and `states=queued,cancelled` (section 5). When it does not answer, the provider's status is `error` with the message `Hermes found; run the multiplexer board to see its activity`.

### 4.8 Visor's terminal

Source `visor-terminal`. Kind `process`. One item per shell tab, `id` the tab's index.

The shell's programs report progress with `OSC 9 ; 4 ; <st> ; <pr> ST` (the ConEmu sequence, also emitted by recent build tools):

| `st` | Result |
| --- | --- |
| `0` | `done`, then removed after 10 s |
| `1` | `running`, `progress` = `pr` / 100 |
| `2` | `failed`, reason `error`, `progress` = `pr` / 100 when given |
| `3` | `running`, no `progress` |
| `4` | `waiting`, `progress` = `pr` / 100 (the sequence calls this state paused) |

`title` is the foreground command when the terminal engine knows it, else `Shell`. This replaces M3 of the Visor plan.

### 4.9 Adding a provider

Four ways, from least work to most.

**Push.** POST items to `http://127.0.0.1:7531/v1/sources/<source>/items` (section 6). Nothing to install.

**Hook endpoint.** `POST /v1/hooks/<provider>` takes a tool's native hook JSON and applies that provider's mapping. Built-in: `claude-code`, `codex`, `codex-notify`, `gemini-cli`. Each applies the state and reason of table 3.3. The response is always `200` with body `{}` within 100 ms, so a hook never delays or blocks its tool. An unknown provider is `404`. `visor-hook <provider>` is a shell script in the app bundle (`Visor.app/Contents/Resources/visor-hook`, linked into `~/.local/bin` by the installer) for tools whose hooks run commands: it posts its last argument when given one (Codex `notify` passes the JSON as an argument), else stdin, to the endpoint with a 2 second timeout and always exits 0. `VISOR_PORT` overrides the port 7531. Hooks for a tool whose file provider is off or not built yet (Codex and Gemini CLI in v1) still make items: one per `session_id`, titled by the last component of `cwd`, gone 6 hours after its last hook.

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

Paseo has its own section (4.10). Candidates not specified in v1: Cursor (state in `~/Library/Application Support/Cursor/User/globalStorage/state.vscdb`, unverified), opencode, aider. Each can use one of the four ways above today.

### 4.10 Paseo

Source `paseo`. Paseo (paseo.sh, github.com/getpaseo/paseo) is a local daemon that runs coding agents (Claude Code, Codex, Copilot, OpenCode, Pi, Antigravity and ACP agents), each in a workspace that is often its own git worktree, with desktop, mobile, web and CLI clients attached to the daemon. Not installed on Magritte. Everything in this section is **from source at `f64d11a`** (2026-12-05, version 0.19.2): the repository's `docs/` and `packages/protocol`, `packages/server`, `packages/cli`. Nothing was run. The implementer confirms each point marked "confirm" on a machine with Paseo before the provider ships enabled.

**What Paseo offers.** File:line references are to `f64d11a`, under `packages/`.

| Surface | From source | Use to Visor |
| --- | --- | --- |
| Daemon WebSocket | `ws://127.0.0.1:6767/ws` by default; the bound address is in `$PASEO_HOME/paseo.pid` (`listen`). The daemon binds loopback unless `daemon.listen` names another address, for example `0.0.0.0:6767` or a Tailscale address (`public-docs/configuration.md:38`, `docs/docker.md:15`); a non-IP `Host` header must be in `daemon.hostnames` (`server/src/server/hostnames.ts`). JSON frames: `hello` (`protocol/src/messages.ts:9027`), then the daemon's `server_info` status (`messages.ts:4249`); `fetch_agents_request` with `subscribe` (`messages.ts:1519`) answers `fetch_agents_response` pages (`messages.ts:5014`) and then pushes `agent_update` (`upsert` with the agent snapshot and its project placement, or `remove`; `messages.ts:4931`) | The primary path, local and remote |
| Agent store | `$PASEO_HOME/agents/<cwd-with-dashes>/<agent-id>.json`, one JSON file per agent; `$PASEO_HOME` defaults to `~/.paseo`. Schema in `server/src/server/agent/agent-storage.ts` | Local fallback while the daemon can't be reached |
| Relay and pairing | The mobile apps reach a daemon through Paseo's relay: a pairing link or QR code carries a `relay://` offer with the daemon's public key, and the traffic is end-to-end encrypted (`protocol/src/daemon-endpoints.ts:35`, `protocol/src/host-target.ts:104`). The relay offer carries the password the same way as the direct URL and it still ends up in the hello; pairing does not replace it. It is the path for a phone off the tailnet, not the only remote path: a daemon that listens on a reachable address takes plain WebSocket clients | Not implemented; a direct `ws://` or `wss://` URL is |
| CLI | `paseo ls --json`; it speaks the same WebSocket | None |
| Hooks, webhooks | Inbound to Paseo, or the separate Paseo Hub | None |

**Password.** A daemon has no password unless one is set, and then every client must present it, local or remote:

- Set with `paseo daemon set-password` or `PASEO_PASSWORD`; stored as a bcrypt hash in `config.json` at `daemon.auth.password` (`server/src/server/persisted-config.ts:94`, `server/src/server/config.ts:489`, hashing with bcrypt `server/src/server/auth.ts:41`). The daemon never stores the clear text.
- Sent in the first frame, `hello.auth = {"kind": "password", "password": "<clear text>"}` (`messages.ts:9038`; the client builds it at `client/src/daemon-client-core.ts:496`). The daemon compares it with the hash (`server/src/server/session-admission-auth.ts:46`, bcrypt `compare` at `server/src/server/auth.ts:67`). A missing or wrong password answers `hello.rejected` with `reason` `password_required` or `incorrect_password` (`server/src/server/websocket-server.ts:2341`, schema `messages.ts:9100`); repeated failures are throttled. An `Authorization: Bearer` header or `Sec-WebSocket-Protocol` bearer is also read, marked `COMPAT(headerAuth)`, to be removed after 2027-03-24 (`server/src/server/websocket-server.ts:1241`); Visor does not use it.
- Paseo's clients write it into a URL as a query parameter: `ws://host:6767/ws?password=<pw>` (`protocol/src/host-target.ts:138`, which removes the parameter before dialling) or the connection URI `tcp://host:6767?password=<pw>&ssl=true` (`protocol/src/daemon-endpoints.ts:157`, password at `:172`). Both reject user info in the URL (`host-target.ts:137`, `daemon-endpoints.ts:166`). A relay offer carries it the same way (`daemon-endpoints.ts:44`).
- Paseo's own CLI and desktop app skip the password on the same machine with `$PASEO_HOME/local-credential` (`session-admission-auth.ts:20`). Visor never reads that file.

**Path chosen.** A remote daemon is read over its WebSocket. The local daemon is read over its socket too, with the agent store as fallback while the daemon is down; `providers.paseo.daemon: false` reads the store only. The default is one constant (`PaseoProvider.localDaemonByDefault`). The socket, read-only: the stream carries what the file path can't (the text of a pending permission, background work, removal at once) and it is the only way to see a daemon on another machine. A client admitted to the socket can prompt, approve, stop, archive and delete agents and read files, so Visor holds itself to listing:

1. Outgoing frames pass an allow-list: `hello`, `ping`, and the session message `fetch_agents_request`. Anything else is refused before it reaches the socket (`PaseoWire.allowedOutgoing`; tested for `send_agent_message_request`, `agent_permission_response`, `cancel_agent_request`, `archive_agent_request` and `delete_agent_request`).
2. The hello asks for `sessionPermissions: ["workspace.read"]`. The daemon intersects that with what the password grants (`server/src/server/websocket-server.ts:2229`, `:4029`), so the session could not change an agent even if a frame slipped past the allow-list.
3. Connection, local and remote: the hello, then one `fetch_agents_request` with `filter: {includeArchived: false}`, `page: {limit: 200}` and `subscribe: {subscriptionId: "visor"}`, following `pageInfo.nextCursor` while `hasMore`. Updates that arrive while listing are applied after the list. `ping` every 10 s as Paseo's client does (`client/src/daemon-client-core.ts:1452`); this is keep-alive, not polling. A dropped socket reconnects after 1 s, doubling to 60 s. A `hello.rejected` stops the connection until the config changes: retrying a wrong password only feeds the daemon's throttle.

**Sources.** The local daemon is source `paseo`, from `providers.paseo` (off until `enabled: true`): `home` for `$PASEO_HOME`; `daemon` (default false: files only); `url` (default the `listen` in `paseo.pid`, else `ws://127.0.0.1:6767/ws`) and `password`, either of which turns `daemon` on unless it is set false. While its socket is down Visor reads the agent store (below). A remote daemon is a configured source of `kind: "paseo"`:

```json
{ "id": "mini", "kind": "paseo", "url": "ws://mini.tailnet.ts.net:6767/ws", "password": "<password>" }
```

`url` is `ws://` or `wss://` (a path of `/` or none becomes `/ws`), or Paseo's `tcp://host:port?ssl=true`. The password is accepted in three places, first found wins: `?password=` in `url` (Paseo's own form), user info (`ws://:<password>@host:6767/ws`, which Paseo itself rejects; Visor moves it to the hello, and a user name is refused), and the source's `password` field. Remote sources read no files.

The password goes in the hello and nowhere else: never in the URL dialled, a header or a log. It is sent only to the host named in the URL: Visor refuses every HTTP redirect on the upgrade and does not send the hello when the socket was answered by another host. It never appears in the served descriptor or snapshot (`origins[].sources` carries ids and errors, not URLs), the panel, a tooltip, a log line or a test's output; every displayed or logged source URL goes through `PaseoWire.redact`, which drops user info and replaces `password` and `token` query values.

**Item fields.**

| Stored field | Item field |
| --- | --- |
| `id` | `id` |
| `status` (daemon) or `lastStatus` (file), `requiresAttention`, `attentionReason`, `backgroundWork` (daemon) | `state` and `reason` by table 3.3 |
| `pendingPermissions[0]` (daemon; `messages.ts:661`) | `ask`: its `title`, else `description`, else `name`, at most 200 characters. From a file: `Allow a tool` |
| placement `projectName`, `checkout.currentBranch`, `checkout.isPaseoOwnedWorktree` (daemon; `messages.ts:4741`) | `project`, `branch`, `meta.worktree: true` |
| `labels["paseo.parent-agent-id"]` | `parent`; the item's `kind` is `subagent` when set, else `session`. Paseo sets the label for agents created by an agent (`create_agent`) and for provider-managed child sessions, and removes it on detach |
| `provider` | `tool`: `claude` and `claude-acp` become `claude-code`; other values (`codex`, `opencode`, `copilot`, `pi`, `omp`, `antigravity`, custom ids) pass through |
| `title` | `title`; when empty, the last path component of `cwd` |
| `cwd` | `cwd`. From a file (or a daemon agent with no placement), `project` is the last path component of the main repository root, found by following the worktree's `.git` file, and `branch` is read from that worktree's `HEAD` |
| `workspaceId` | `meta.workspace` |
| `cwd` under `$PASEO_HOME/worktrees/` | `meta.worktree: true` |
| `runtimeInfo.model`, else `config.model` | `model` |
| `createdAt`, `updatedAt`, `lastActivityAt`, `attentionTimestamp` | `started_at`, `updated_at`, `updated_at` when later, `state_since` when the state came from attention. ISO 8601 strings |
| `lastError` | `detail` when the state is `blocked`, clipped to 500 chars |
| `persistence.provider`, `persistence.sessionId` | `same_as`, below |
| `archivedAt` set, or `internal: true`, or `background: true` | No item |

`platform` is `paseo`. `url` opens the Paseo app (`paseo://app`; confirm whether a link to one agent exists). From the file fallback, a stored record whose `lastStatus` is not `closed` while no daemon is running (`paseo.pid` absent or its `pid` not alive) is shown as `idle`: the record is the last thing a dead daemon wrote. Checking the pid file is a file read on the same FSEvents stream, not a timer.

Limits of the file fallback: `needs_input` carries `ask` = `Allow a tool` without the tool's name, because the pending request is not in the stored record; `running` with reason `background` is not produced; a removed agent leaves when its file does. From either path, `waiting` with reason `interrupted` is not produced: `turn_canceled` is a stream event (`agent_stream`) that Visor does not subscribe to.

**The same session seen twice.** Paseo runs Claude Code and Codex, which write their own transcripts, so the `claude-code` and `codex` providers see the same sessions. The Paseo item sets `same_as`:

| `persistence.provider` | `same_as` |
| --- | --- |
| `claude`, `claude-acp` | `{ "source": "claude-code", "id": <persistence.sessionId> }` |
| `codex` | `{ "source": "codex", "id": <persistence.sessionId> }` |
| anything else | absent |

By 3.5 the Paseo row is the one shown: it carries the worktree, the workspace and the parent link, and it is where the person goes to act. The native item fills in what Paseo's record lacks (the question's text, `summary`, a plan waiting for approval), and the more urgent of the two states wins. Confirm: that `persistence.sessionId` equals the Claude Code transcript's UUID and the Codex thread UUID. If it does not, `same_as` is omitted and both rows show until a mapping is found.

Agents that launch agents nest by `parent` within source `paseo`. A Paseo subagent whose provider is Claude Code is still one row: the Paseo item, with `same_as` naming the transcript.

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
  "states": ["queued", "cancelled", "user_action"],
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
| `states` | no | The extended states this server sends to a client that asks (3.4). Absent: the base seven only. |
| `endpoints` | no | URL references resolved against the base URL with a trailing slash. Absent: the paths in 5.1. |
| `auth` | no | `none` (default) or `bearer` |
| `heartbeat` | no | Seconds between `ping` events. Default 15. |
| `limits` | no | Advisory |

**Origin id.** Default: the first label of the machine's host name (`gethostname`), lowercased, with characters outside `[a-z0-9._-]` replaced by `-`. Configurable. Visor and a multiplexer on the same Mac MUST arrive at the same id, which this rule gives them. On a tailnet the id SHOULD equal the machine's MagicDNS name, which Tailscale keeps unique. Two hosts with the same origin id are a configuration error; a client that sees one origin id directly from two base URLs keeps the first and reports the second as `duplicate origin id`.

### 5.3 Snapshot

`GET /activity/v1/snapshot[?scope=all|local][&states=<names>]`

- `scope=all` (default): this origin's items plus, on a relay, every item it relays.
- `scope=local`: this origin's items only. Relays use this to read peers.
- `states=queued,cancelled`: the extended states the client accepts (3.4). Absent: the server sends the base seven, replacing each extended state with its fallback. The same parameter applies to the event stream, including the `snapshot` events inside it.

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
| `origins` | yes | Health of every origin represented, this one first. `ok: false` with `error` when a peer or source cannot be read. `sources` lists that origin's sources and their health. A server that accepts pushes reports a pushed source's status in its own entry, the first (section 6). |
| `directory` | no | Section 2.3 |
| `items` | yes | Every current item. Order carries no meaning. |

A snapshot is complete: an item absent from it does not exist on that server. Servers SHOULD send `ETag` and answer `If-None-Match` with `304`.

A server with no stream (a static file, a cron-written JSON) is a valid server with capabilities `["snapshot"]`. A client reads it with conditional GETs at an interval of at least 5 seconds. That is the only case in which a client polls.

### 5.4 Event stream

`GET /activity/v1/events[?scope=all|local][&states=<names>][&cursor=<cursor>]` with `Accept: text/event-stream`.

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

- An `upsert` is sent when any field of an item changes, and only then. A server MUST NOT send an `upsert` for an item identical to what the connection last carried for that key. A source whose own upstream resends whole records on every tick compares them and sends the ones that differ. Replay on resume (5.5) and `snapshot` events are outside this rule. A client MAY drop an `upsert` item identical to the one it holds.
- A server MUST NOT advance `updated_at` when nothing else changed, or every item would be resent on every pass. The rule is about served items, whose lifetime the server controls (2.4). A pushed item's lifetime is measured from receipt, so a pusher refreshes an item by posting it again unchanged (section 6).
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

Bearer tokens are the alternative for LAN or direct internet use: `Authorization: Bearer <token>` on every request, `auth: "bearer"` in the descriptor (which itself is served without credentials and MUST NOT contain items). Tokens are compared in constant time and are never accepted in a query string. A server MAY accept a token over plain HTTP on a local network, where anyone who can read the traffic can read the token. Across the internet, a token requires HTTPS.

Behind `tailscale serve`, requests carry `Tailscale-User-Login`. A server MAY log it or restrict by it, and MUST trust it only on connections from loopback.

Browser safety, for every server on a loopback port, Visor included:

- No `Access-Control-Allow-Origin` header is sent, so pages on other sites cannot read responses.
- A request with an `Origin` header whose host is not the server's own is rejected with `403`. Browsers send `Origin` on cross-site POST, so a web page cannot push items or fire hooks.
- A request whose `Host` header is not a loopback name, an IP address, the machine's own name, its tailnet name or a configured name is rejected with `403`. This defeats DNS rebinding, which needs a name the attacker controls. The machine's own name is its host name, its first label alone, or that label under `local`, `localdomain`, `lan`, `home`, `internal` or `home.arpa`; under any other suffix it could be someone else's and has to be configured.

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
| `url` | yes | `activity`: the server's base URL (5.1). `poll`: the URL to poll. `http` or `https` only. `paseo`: a daemon URL, `ws`, `wss` or `tcp` (4.10). At most 2048 characters, percent-encoded when it has its own query |
| `name` | no | Display name, at most 64 characters. The client derives the source id from it (lowercase `[a-z0-9._-]`), else from the host, unique among its sources |
| `kind` | no | `activity` (default), `poll` or `paseo` |
| `password` | no | `paseo` only: the daemon password. Ignored for other kinds |

`visor://open` opens the panel. Other parameters are ignored, and other actions are refused.

A page can open a link without the user doing anything, so the link only proposes a source. A client MUST show the name, URL and kind and add nothing until the user confirms; it MAY fetch the descriptor first to show the server's `origin.name`, and still offer to add a server that doesn't answer. A source with the same URL and kind is already added: the client says so, and offers to turn it on if it is off. A client MUST NOT take credentials from a link: `token`, `headers` and user info in the URL are never accepted, so a site can't make the client send a secret anywhere. A server that needs a token is added from the link and the token set in the config by hand.

One exception: a `kind=paseo` link MAY carry the Paseo daemon password, in the `url` as Paseo writes it (`?password=`), as user info (`ws://:<password>@host:6767/ws`), or as the link's `password` parameter. It authenticates only to the host in the same `url`: the client stores it in the source's `password` field (the stored `url` carries none) and sends it only in that daemon's hello (4.10), never to another host. The confirmation shows it masked (`Password: •••••••• (sent only to <host>)`), never in clear, and the client MUST NOT write it, or the link that held it, to a log or an error message; the link is logged with `password` and the `url`'s password replaced by `redacted`. A link can't hand the client a password for a host the page didn't name, so the worst a hostile page can do is propose a daemon it controls, which the user sees and declines.

Visor checks the link with `AddLink.parse` (Sources/VisorCore/AddLink.swift) and confirms in an alert; Add saves the source to the config file (section 8) and starts it.

## 6. Push API

Today's API is unchanged. It is served by Visor on `listen.host:listen.port` (default `127.0.0.1:7531`). A server that lists capability `push` serves the same paths under its base URL.

| Method and path | Effect |
| --- | --- |
| `POST /v1/sources/<source>/items` | Add or update items for one source |
| `PUT /v1/sources/<source>/items` | Replace everything that source holds (`[]` clears it) |
| `DELETE /v1/sources/<source>/items/<id>` | Remove one item. `404` when absent. |
| `DELETE /v1/sources/<source>/items` | Remove all of a source's items |
| `PUT /v1/sources/<source>/status` | New. Report the source's own health. Its items are kept. |
| `POST /v1/items` | Add or update items that name their own `source` (default `webhook`) |
| `GET /v1/items` | Every visible item as `{"items": [...]}` |
| `GET /v1/health` | `{"ok": true}` |
| `POST /v1/hooks/<provider>` | New. A tool's native hook payload (4.9). |

A body is one item, an array of items, or `{"items": [...]}`, at most 4 MB. Success is `200` with `{"accepted": n}` or `{"removed": n}`.

Changes in v1, all additive:

- Every field of section 2 is accepted. `id` and `title` remain the only required ones, and `state` still defaults to `running`.
- `origin` is set to the receiver's origin id when absent. A pusher on another machine SHOULD set its own, so that the item is not attributed to the receiver.
- In the per-source paths, `<source>` overrides any `source` in the body, as today.
- State aliases are normalized (3.1). All nine states are accepted, and `reason` and `same_as` are stored and sent on. A receiver that accepts `queued` and `cancelled` lists them in its descriptor's `states`; a pusher checks that before sending them (3.4).
- `{"directory": {...}}` beside `items` in the object form merges directory entries, so a pusher can supply a project icon or a person's avatar.
- `GET /v1/items` is kept for old readers and writes only the five original states: it sends `needs_input` and `blocked` as `waiting`, `queued` as `running` and `cancelled` as `done`, and it omits `reason`. Times stay ISO 8601 there, and icons are written in the string form (2.5). New readers use section 5.
- The `Origin` and `Host` checks of 5.7 apply.
- **Lifetime is measured from receipt** (2.4). The 30 minutes, the 6 hours and `ttl` run from when the receiver last received the item, not from `updated_at`. Posting an item again, identical, restarts the count and does nothing else: the receiver sends no `upsert` for it on its own stream (5.4). A pusher does not advance `updated_at` to keep an item.
- **Source status** is new, below.

**Source status.** A pusher that loses its own upstream reports that, and leaves its items as they are (section 3):

```sh
curl -X PUT http://127.0.0.1:7531/v1/sources/acme/status \
  -d '{"ok":false,"error":"upstream stream closed"}'
```

| Field | Type | Required | Meaning |
| --- | --- | --- | --- |
| `ok` | boolean | yes | `false`: the source cannot read what it reports on. `true`: it can. |
| `error` | string | no | One sentence for a person. Meaningful with `ok: false`. |

Success is `200` with `{"ok": true}`, which acknowledges the request and does not repeat the body. The receiver keeps the source's items and their states. It reports the status in its own snapshot, in the entry for that source in `origins[0].sources` (5.3): `{ "id": "acme", "ok": false, "error": "upstream stream closed" }`. On its stream the change is a `status` event (5.4).

The status is cleared by a later PUT with `ok: true`, or by `DELETE /v1/sources/<source>/items`. Posting items does not clear it. It does not extend an item's lifetime either: an item the pusher stops posting still leaves by 2.4. A receiver built before this path answers `404` or `405`, and a pusher treats either as a receiver that does not report source status.

The earlier example still works as written:

```sh
curl -X POST http://127.0.0.1:7531/v1/sources/ci/items \
  -d '{"id":"build-42","title":"Build visor","state":"running","progress":0.4,"url":"https://github.com/arfct/visor/actions"}'
```

Push and the stream are the two directions of one model: a host that can reach Visor pushes; a host Visor can reach is subscribed to. Items pushed to Visor appear in Visor's own snapshot and stream under the source they were pushed to.

## 7. Aggregation and relays

A relay reads other servers and serves their items with its own. The multiplexer's `/api/fleet` is a relay in today's terms; `scope=all` is its v1 form and `scope=local` is `/api/host`.

Rules:

1. **Read peers with `scope=local`.** A relay subscribes to each peer's stream with `scope=local` and with `states` naming every extended state the relay knows, so that it holds true states and applies fallbacks only when it writes to its own clients (3.4). It forwards what the peer observed, not what the peer relays, unless configured to chain (`"chain": true` on that peer), in which case it reads `scope=all`.
2. **Keep the key.** A relayed item keeps its `origin`, `source` and `id` unchanged. The relay appends its own origin id to `via`. Fields the relay does not know, `unread` (2.6), `private` (2.7), `pinned` (2.8) and `refs` (2.9) are forwarded unchanged. A relay does not rewrite a ref, and does not add `origin` to one that omits it.
3. **No loops.** A relay drops any incoming item whose `origin` is its own id or whose `via` already contains its own id.
4. **Absolute references.** Section 5.8.
5. **Report health.** Each peer appears in `origins` with `ok`, `error`, `last_ok` and `via`. When a peer is lost for 120 seconds the relay removes its items and sends `status` with `ok: false`.
6. **Merge directories.** The relay's own directory entries win over a peer's for the same slug or person id.

Client rule for duplicates: when the same key arrives by more than one path, keep one observation, choosing in this order: a local provider or push on this Mac; then the shortest `via`; then the newest `updated_at`. The choice is made per key each time an observation arrives or is removed, so losing the preferred path falls back to the next.

A poll of a machine's board (`/api/fleet`) names every item after the poll source, so its copy of an item the board's activity server also sends has another key. Visor hides a polled item from another machine while an activity server supplies one with the same `origin` and `id`; the polled item returns if the server goes away.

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
| `kind` | all | `activity`, `command`, `paseo` (4.10) or `poll` (default, as today) |
| `enabled` | all | Default `true` |
| `url` | `activity`, `poll` | Base URL, or the poll URL |
| `scope` | `activity` | `all` (default) or `local` |
| `token` | `activity` | Bearer token |
| `password` | `paseo` | Daemon password (4.10); `?password=` or user info in `url` wins. Sent only in the hello to `url`'s host; never served, shown or logged |
| `headers` | `activity`, `poll` | Extra request headers |
| `command`, `mode`, `interval` | `command` | 4.9 |
| `format`, `interval` | `poll` | As today |

Without a config file: providers probe, discovery runs steps 2 and 3, and the push API listens on `127.0.0.1:7531`. Files in `~/.config/visor/providers.d/*.json` are each one source entry.

## 9. Versioning

- The major version is in the path (`/activity/v1/`) and in `versions`. A breaking change is a new major, served beside the old one.
- Within v1, changes are additive only: new optional item fields, new kinds, new capabilities, new event types, new descriptor fields. Clients ignore what they do not know: unknown fields, unknown events, unknown capabilities. An unknown kind is `task`. An unknown state is `idle`. An unknown reason is no reason.
- The base seven states never change within v1. A state added later is an extended state: a server sends it only to a client that named it in `states`, and sends its fixed fallback to everyone else (3.4). `queued` and `cancelled` are the first two.
- The reason vocabulary grows within v1 without negotiation. Tool-specific reasons use the `x-<tool>-<name>` form (3.2).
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
| `state`, with `status`, `conclusion`, `end_reason` and the record's kind | `state` and `reason`, by the multiplexer table in 3.3 |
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

An open question on a conversation (`needs-input`) puts the question's text in `ask` and sets reason `question`. The board's six internal states do not change: `queued`, `cancelled` and every reason are derived in the activity endpoint from fields the records already carry. A run record gains `status` beside `conclusion` if it does not have it, so that a queued run can be told from one in progress. `gateway`, `seats`, `memory`, `media` and `counts` are board features, not activity, and stay in `/api/fleet` only.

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
| 3 | LED treatment for the states | `needs_input`: orange, fast pulse (today's `waiting`). `blocked`: red, slow pulse; amber instead for reasons that clear by themselves (`rate_limit`). `failed`: red, steady. `running`: green, slow pulse. `queued`: green, dim and steady. `waiting`, `cancelled`, `done`, `idle`: no LED; shown in the list, `cancelled` in grey with a struck circle. Reasons choose the row's symbol (lock for `permission`, question mark for `question`, list for `plan`, key for `auth`, hourglass for `rate_limit` and `quota`, cross for `checks`). |
| 4 | Should GitHub issues (230 idle on the board today) reach Visor? | They are in the stream; Visor shows `issue` items only in `needs_input` or `blocked`. A server-side `?kinds=` filter waits until the volume is a measured problem. |
| 5 | Does `tailscale serve` pass SSE without buffering? | Expected, not yet tested. It is the exit test of multiplexer phase 2. If it buffers, the board is also reachable at its tailnet address and port 8920 directly. |
| 6 | Bonjour for LAN discovery | Deferred. Configured URLs cover it. |
| 7 | A Cowork provider and ChatGPT items | Deferred until a session record is examined (Cowork) or the app exposes something readable (ChatGPT). |
| 8 | Should the board's own page move to the stream? | Later, and not required: `/api/fleet` stays. |
| 9 | Per-user filtering on a shared relay (show me only my threads) | Client-side, using `people`. No server filter in v1. |
| 10 | Acting on an item from Visor (answer a question, approve a tool) | Out of scope for v1. The protocol is read-only; `url` takes the person to where they can act. |
| 11 | Is `running` the right fallback for `queued` on an old client? | Yes. It is what the board sends for a queued run today, and `idle` would hide work that is about to start. |
| 12 | Should Visor connect to Paseo's daemon WebSocket rather than watch its agent files? | Remote daemons (`kind: paseo`): the WebSocket, read-only (4.10). The local daemon: the socket too, with the agent files as fallback while it is down; `providers.paseo.daemon: false` reads the files only. |
| 13 | Should an interrupted turn show as `waiting` with reason `interrupted`, or as `cancelled`? | `waiting`. The session is open and the next move is the person's. `cancelled` is for work that is over. |
