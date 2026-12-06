# Connect a tool to Visor

Visor lists items: one row per piece of work, each with a state. A tool shows its work by sending items. [integrating.md](integrating.md) is the full guide and [protocol.md](protocol.md) the spec.

## 1. Check that Visor is running

```sh
curl -s http://127.0.0.1:7531/v1/health     # {"ok":true}
```

No answer: `open -a Visor`. Visor listens on `127.0.0.1:7531` unless `~/.config/visor/config.json` sets `listen`.

## 2. Pick a way in

| The tool | Do this |
| --- | --- |
| Claude Code, Codex or Gemini CLI | Install Visor's hooks (section 3). Claude Code shows without them. |
| A script, build step, cron job or bot on this Mac | Push items (section 4) |
| A service on another machine | Push to Visor's tailnet address (section 4) |
| A service with its own list of work and an HTTP server | Serve the list and add it to Visor (section 5) |

## 3. Hooks

```sh
/Applications/Visor.app/Contents/MacOS/Visor hooks install claude-code   # or codex, gemini-cli
/Applications/Visor.app/Contents/MacOS/Visor hooks remove claude-code
```

The `codex` and `gemini-cli` hooks run `visor-hook`, which must be on `PATH`. It is at `/Applications/Visor.app/Contents/Resources/visor-hook`.

## 4. Push

Post an item. A second post with the same `source` and `id` replaces it.

```sh
curl -X POST http://127.0.0.1:7531/v1/items -d '{
  "source": "backup", "id": "nightly-2026-12-05",
  "title": "Nightly backup", "state": "running",
  "detail": "copying 3 of 8 volumes", "progress": 0.375,
  "url": "https://example.com/backups/2026-12-05"
}'
```

Visor answers `{"accepted":1}`. `DELETE /v1/sources/<source>/items/<id>` removes the item.

- Every post sends the whole item; fields left out are dropped.
- `id` stays the same for the life of the work. A new `id` is a new row.
- A `done`, `failed` or `cancelled` item leaves 30 minutes after its last post, any other after 6 hours. Posting a live item again, unchanged, keeps it.
- From another machine, set `listen.host` to Visor's tailnet address and `listen.token`, send `Authorization: Bearer <token>`, and add `"origin": "<host name>"` to each item.

## 5. Serve a source

A service that keeps its own list serves it, and Visor subscribes. [`examples/activity-source.py`](https://github.com/arfct/visor/blob/main/examples/activity-source.py) in the Visor repo is a complete server in stdlib Python: replace its `items()` with a read of the service's state.

```sh
python3 examples/activity-source.py 8930
python3 scripts/activity-check.py http://127.0.0.1:8930     # checks it against the spec; also in the repo
```

Add it with a link. Visor adds nothing until the person confirms:

```sh
open 'visor://add?url=http://127.0.0.1:8930&name=Builds'
```

A link carries no token: a server that needs one gets `token` on its entry in the config. A service that can only return a JSON array of items (section 6) at a URL is added under Settings, Sources, and Visor polls it.

## 6. Item fields

| Field | |
| --- | --- |
| `id` | Required. Unique within the source, stable |
| `title` | Required. The row's first line |
| `source` | The tool's name: `ci`, `backup`. Set it in the body, or post to `/v1/sources/<source>/items` |
| `state` | One of the states below; default `running` |
| `detail` | One line on what it is doing now |
| `ask` | The question, when the state is `needs_input` or `blocked` |
| `url` | Opened on click: https, an app link or a file URL |
| `progress` | 0 to 1, when known |
| `project` | A repository or project slug |

| State | Use it when |
| --- | --- |
| `needs_input` | A person must answer a question or approve something |
| `blocked` | It can't continue until something is fixed |
| `running` | Working now |
| `queued` | Accepted, not started |
| `waiting` | A turn ended and the next move is a person's |
| `idle` | Nothing happening |
| `done`, `failed`, `cancelled` | Over for good |

`queued` and `cancelled` reach older clients as `running` and `done` ([protocol.md 3.4](protocol.md#34-compatibility)). Every other field is in [protocol.md section 2](protocol.md#2-item-model).

## 7. Check it

```sh
curl -s http://127.0.0.1:7531/activity/v1/snapshot     # the items this Mac observes, pushed ones included
```

The item shows in the panel (`⌃``) and its source under Settings, Sources.
