# Visor

Visor is a drop-down panel for macOS that opens out of the MacBook notch on `⌃`` (control-backtick). It holds a shell and a list of agent activity, and clicking an item opens its source. It follows [Blacktree Visor](https://code.google.com/archive/p/blacktree-visor/), the Quake-style Terminal.app plugin, as a standalone app. The plan and its decisions are in [issue #1](https://github.com/arfct/visor/issues/1) and [docs/plans/2026-12-04-visor.md](docs/plans/2026-12-04-visor.md).

![The open panel with the demo activity](docs/images/open.png)

## Run it

```sh
scripts/build-app.sh                  # builds build/Visor.app (ad hoc signature)
open build/Visor.app
swift test                            # VisorCore: adapters, store, push API
```

Visor has no Dock icon. A menu bar item toggles the panel, opens the config folder, and quits.

- `⌃`` opens the panel on the display the pointer is on, and closes it again. Displays without a notch get a stand-in notch of the same height, 200 points wide, centered on the top edge.
- While the panel is closed and something is running or waiting, the notch widens to show the count and a status dot. Clicking it opens the panel.
- The shell is your `$SHELL` as a login shell, running in [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm). It keeps running while the panel is closed and restarts if it exits.
- `--demo` replaces the configured sources with sample items. `--snapshot <png> [--state open|peek|closed]` opens the panel, saves its pixels, and quits; it needs no Screen Recording permission.

## Sources

Visor shows whatever sources answer. A source that doesn't answer is listed as unavailable in the panel's footer, and its items are cleared after three missed polls. Two kinds exist.

**Push.** Anything that can send HTTP reports activity to `http://127.0.0.1:7531`:

```sh
curl -X POST http://127.0.0.1:7531/v1/sources/ci/items \
  -d '{"id":"build-42","title":"Build visor","state":"running","progress":0.4,"url":"https://github.com/arfct/visor/actions"}'
```

| Method and path | Effect |
| --- | --- |
| `POST /v1/sources/<source>/items` | Add or update items for one source |
| `PUT /v1/sources/<source>/items` | Replace everything that source holds (`[]` clears it) |
| `DELETE /v1/sources/<source>/items/<id>` | Remove one item |
| `DELETE /v1/sources/<source>/items` | Remove all of a source's items |
| `POST /v1/items` | Add or update items that name their own `source` (default `webhook`) |
| `GET /v1/items` | Every visible item, in the same format |
| `GET /v1/health` | `{"ok":true}` |

**Poll.** Visor fetches a URL on an interval and replaces the source's items with the response. The response format is named per source; `visor` is the format above, and `multiplexer` reads the board's `/api/fleet`. Because `GET /v1/items` returns the `visor` format, one Visor can poll another.

### Item format

A body is one item, an array of items, or `{"items": [...]}`.

| Field | Required | Meaning |
| --- | --- | --- |
| `id` | yes | Unique within its source |
| `title` | yes | First line of the row |
| `state` | no | `running` (default), `waiting`, `idle`, `done`, `failed` |
| `detail`, `project` | no | Second line of the row |
| `progress` | no | 0 to 1; draws a bar under the row |
| `url` | no | Opened on click: an app link (`discord://…`), https, or file URL |
| `web_url` | no | Opened instead when no app handles `url` |
| `updated_at` | no | Epoch seconds or ISO 8601; defaults to arrival time |

Finished items (`done`, `failed`) leave the list 30 minutes after their last update; any other item leaves after 6 hours.

### Config

`~/.config/visor/config.json`. Without the file, Visor polls the multiplexer board at `https://mux.blue-sun.ts.net/api/fleet` (tailnet only) and listens on `127.0.0.1:7531`.

```json
{
  "listen": { "host": "127.0.0.1", "port": 7531, "token": null },
  "sources": [
    { "id": "multiplexer", "url": "https://mux.blue-sun.ts.net/api/fleet", "format": "multiplexer", "interval": 5 },
    { "id": "builds", "url": "http://127.0.0.1:9000/status", "format": "visor", "headers": { "Authorization": "Bearer …" } }
  ]
}
```

Setting `listen.host` to a tailnet address makes the push API reachable from other machines as a webhook; set `listen.token` as well, and every request then needs `Authorization: Bearer <token>`.

To read a new response format, add an `ActivityAdapter` in `Sources/VisorCore/Adapters.swift` and list it in `ActivityAdapters.all`.

## Layout

- `Sources/VisorCore`: the item model, store, adapters, config, poll source and push API. No AppKit; covered by `swift test`.
- `Sources/Visor`: the app. `NotchGeometry` finds the notch, `NotchWindow` draws its outline, `PanelController` moves between hidden, peek and open, and `TerminalEngine` wraps SwiftTerm so another engine (libghostty) can replace it.
