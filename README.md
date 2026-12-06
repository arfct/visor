# Visor

<img src="docs/images/icon.png" width="128" alt="Visor's icon: the VISOR wordmark in a black notch">

Visor is a drop-down panel for macOS that opens out of the MacBook notch on `⌃`` (control-backtick). It holds a list of agent activity, and clicking an item opens its source. With the pointer over the notch, the notch grows 2 points to each side and below, with a bounce. A shell sits beside the list when Visor is launched with `-ShowTerminal YES`; it's hidden by default for now. It follows [Blacktree Visor](https://code.google.com/archive/p/blacktree-visor/), the Quake-style Terminal.app plugin, as a standalone app. The plan and its decisions are in [issue #1](https://github.com/arfct/visor/issues/1) and [docs/plans/2026-12-04-visor.md](docs/plans/2026-12-04-visor.md).

![The panel opening out of the notch, then closing back to the LEDs](docs/images/notch.gif)

## Run it

```sh
scripts/build-app.sh                  # builds build/Visor.app (ad hoc signature)
scripts/release.sh                    # signed with Developer ID, notarized, zipped into dist/
scripts/release.sh --publish          # the same, then published as a Sparkle update
open build/Visor.app
swift test                            # VisorCore: adapters, store, push API
```

Visor has no Dock icon. A menu bar item toggles the panel, opens Settings and the config folder, checks for updates, turns automatic updates off and on, and quits.

- `⌃`` opens the panel on the display the pointer is on, and closes it again. Displays without a notch get a stand-in: a small notch 200 points wide and 4 points deep, centered on the top edge, drawn with [`docs/images/notch-curve-standin.svg`](docs/images/notch-curve-standin.svg) at 1:1, the small curve ([`notch-curve-small.svg`](docs/images/notch-curve-small.svg)) at a quarter height with its corner stretched to twice the width. Its LEDs sit inside the bar, centered on its depth, and their color bleeds along the bar and down past it as below a notch. `-SimulateNotch <points>` at launch gives such a display a 185 point hardware notch that tall instead, to try the tall curve. Settings chooses which display shows the LEDs: Notch (the built-in display when it has one, else the menu bar's display) or Menu bar (always the display with the menu bar). The panel also closes when it loses focus: a click outside it, another window taking the keyboard, or opening an item.
- The panel is dark Liquid Glass (a dark vibrancy material before macOS 26) under a black radial shade centered on the notch: solid over the whole notch, then fading out in an ellipse 1520 points wide and 220 deep, its midline on the top edge of the screen; the terminal's background is clear. The panel is a separate element from the notch: it unrolls down from the top edge of the screen, its round bottom edge moving down over the content, and the shade covers the notch as it does. Closing rolls it back up for as long as the LEDs take to sweep back to the strip, so the last one lands as it closes. The notch keeps its own shape, morphing only to grow on hover and spring back on a click. Dragging the panel's sides, bottom or bottom corners resizes it, kept centered under the notch and on the top edge; dragging a side grows it on both sides. The size is kept across launches, and double-clicking an edge puts back the default.
- Closed, the black takes the notch's own shape, mirrored from one side so it's symmetrical: an ear that flares out along the screen edge, a side that slants inward, and a wide soft corner into the flat bottom. Its top corners sit 23 points outside the hardware notch, so a 185 point notch gets a 231 point wide shape. The side is the canonical curve in [`docs/images/notch-curve.svg`](docs/images/notch-curve.svg), drawn 48 points tall at 1:1: its ear and corner keep their size and the slanted edge between them shortens to fit the notch's height; `-NotchOutset <points>` at launch overrides the 23. Settings, in the open panel behind the gear at the top right of the list (or Settings… in the menu bar item), switches these edges between Angled, this shape, and Flat: straight sides with a 6 point ear and 8 point bottom corners, reaching 6 points past the hardware notch. In both, the width follows the hardware notch as macOS reports it (the gap between the menu bar areas either side of it, and the safe area's height), and only the curves at the sides are fixed; `--print-geometry` prints each screen's measured notch, and the unified log (`subsystem == "com.artifact.visor"`, category `geometry`) records it at launch and whenever a display changes. Opening the panel leaves this shape where it is and grows a rectangle with round bottom corners out from behind it; closing draws the rectangle back in.
- While the panel is closed, the black extends one point (two Retina pixels) below the notch, and each item that is working (soft gray, at 28% of a colored LED's brightness), needs input (orange), failed (red) or idle with something unread (blue) lights three LEDs; an idle item stays dark gray and lights none in that strip. Each is a near-white core: a rounded rectangle 14 pixels wide of which the flat bottom five pixels show, two on the black and three past it, with its color bleeding sideways and in a soft glow down the screen. Between two neighboring groups sits a dim LED: a gray core, 0.05 of SDR white, with no color or glow of its own, tinted like an inner shadow by the lit LED on each side (40% on its nearest pixel, 4% by the middle) only while that LED is above 85% of fully lit. Every LED runs one sine wave, 1.8 seconds long, that sweeps left to right at 0.1 seconds per LED spacing, the gaps between groups counted as the spacings they span, and every group keeps to the same clock however it arrived. Its depth depends on the state: working dips to 30%, unread to 45% while its color swings from blue at the dip to cyan at the crest, failed to 85%, and idle lights in the list to 47%. Needs input runs the wave at 22% depth under a pulse twice as fast that lights its three LEDs together, timed to its middle LED, dipping to 8%. A new item's LEDs spread out of their center as their glow drops down the screen; the others slide aside to make room, and an item that finishes draws its LEDs back into their center. Clicking the notch opens the panel, and the LEDs sweep down to their items' status lights in the list: each travels an arc around the notch's top left corner and turns a quarter turn on the way, so the row along the notch swings down into the column of lights and each item's three end as upright bars, the list in the strip's order, left to right becoming top to bottom. The column repeats every 11 points, four to a 44 point row: the item's three lights, and on the line between rows a dim light, where the strip's dim LED between those two groups lands, tinted by the lights above and below it. The LEDs leave as an even cascade, one every 0.012 seconds in strip order, each taking 0.32 seconds on the same easing; once the panel has finished opening and they have landed, the lights no LED flew to (idle items' and those past the strip) fade in one after another from the top, 0.035 seconds apart; the lights keep the same wave, each row in step with the others. Closing the panel sweeps them back up to the strip the same way, the top and left ones first, while the panel rolls back up. The color is always the state's. An item's `color` (hex: `#RGB`, `#RRGGBB` or `#RRGGBBAA`) colors only its progress bar; its components are read as Display P3, so `#ff0000` is the display's full red. Where the display has EDR headroom, the core draws at 2.5 times SDR white and the color and glow at twice their SDR value; `-LEDBrightness <n>` and `-GlowBrightness <n>` at launch override them. The sort menu (the arrows left of the connection lights at the top right) orders the list three ways, kept across launches (`-ActivitySort status|recency|source` at launch overrides it): Status (the default) puts items on this Mac first, then other machines', each in the order needs input, working, error, unread, idle, then newest first; Recency puts the newest first; Source groups by source name, then by state, then newest first. The strip lights the lit items in the same order, left to right; sorted by status, the list follows the strip, lit items first. Clicking the black opens the panel, on the first click even while another app is active. While closed, the panel takes clicks only with the pointer over the black; anywhere else, the LEDs' glow included, clicks go through to the app or menu bar underneath. Each click the panel or its global monitor sees is logged under category `input`. When nothing is lit, the strip draws back into the notch. `--snapshot <png> --state led-detail` renders the strip at 8 pixels per point.
- The shell is your `$SHELL` as a login shell, running in [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm). It keeps running while the panel is closed and restarts if it exits.
- `--demo` replaces the configured sources with sample items. `--snapshot <png> [--state open|leds|closed]` saves a picture of the panel and quits, and `--record <dir>` saves frames of items arriving and the panel opening and closing, with an ffmpeg concat list. Neither needs Screen Recording permission. `--backdrop <image>` puts a window showing the image behind the panel, in place of the desktop, so the glass has something to blur.

## Updates

The Developer ID build updates itself with [Sparkle](https://sparkle-project.org) 2.10.1 (`Sources/Visor/Updates.swift`), without asking. `SUEnableAutomaticChecks` and `SUAutomaticallyUpdate` are on in `App/project.yml`, so Sparkle checks the appcast once a day (its default interval, and at the first launch) and downloads a newer build without a prompt. Sparkle installs a downloaded update when the app quits, and Visor seldom quits, so Visor installs it and relaunches as soon as the panel is closed, checking every 15 seconds while it is open. Install Updates Automatically in the menu bar item's menu turns all of this off; Check for Updates… still works.

- The appcast is `https://arfct.github.io/visor/appcast.xml`, served by GitHub Pages from the `gh-pages` branch, which is public though the repository is private. It holds one item, the newest build. `https://arfct.github.io/visor/Visor.zip` always downloads the newest build. `scripts/release.sh --publish` writes it (`scripts/appcast.py`) and force-pushes the branch as one commit holding the appcast and that zip (`scripts/publish-update.sh`). GitHub turns Pages on for the branch at the first push; check `gh api repos/arfct/visor/pages` after it.
- The build number is the commit count (`git rev-list --count HEAD`); Sparkle offers an item only when its build is higher than the running copy's.
- Updates are signed with Visor's own EdDSA key, kept in Magritte's login keychain under the account `visor`; its public half is `SPARKLE_PUBLIC_KEY` in `App/project.yml`. `release.sh` signs with that keychain key, or with `SPARKLE_PRIVATE_KEY` when set. A copy only installs updates signed with the key it was built with, so losing this key strands every installed copy.
- The package build (`swift build`, `scripts/build-app.sh`) does not link Sparkle and never updates.
- `defaults write com.artifact.visor VisorUpdateFeed <url>` points a copy at another appcast, for trying an update against a local feed.

## Sources

Visor shows whatever sources answer. Each source has a light beside the gear at the panel's top right, level with the notch: green when it answers, orange while connecting, red when it doesn't; its tooltip names them, and a click opens Settings at the sources. In Settings the lights move beside their sources' rows, with a dim ring for a source that is switched off. Below the polled sources, Settings lists every other source found pushing to this Mac (any source with a push status or an item on this Mac) with its light and item count; these have no switch or remove, and leave the list once their items expire. A source that doesn't answer has its items cleared after three missed polls. Two kinds exist.

**Push.** Anything that can send HTTP reports activity to `http://127.0.0.1:7531`:

```sh
curl -X POST http://127.0.0.1:7531/v1/sources/ci/items \
  -d '{"id":"build-42","title":"Build visor","state":"running","progress":0.4,"color":"#00c8ff","url":"https://github.com/arfct/visor/actions"}'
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

**Poll.** Visor fetches a URL on an interval and replaces the source's items with the response. Visor works out the response's format from the response itself: `visor` is the format above, and `multiplexer` reads the board's `/api/fleet`, where each conversation opens its Discord or Slack thread (in the app when it's installed), including after the thread is wrapped, and shows the project's app icon, or its line symbol when it has no app icon. Because `GET /v1/items` returns the `visor` format, one Visor can poll another.

### Item format

A body is one item, an array of items, or `{"items": [...]}`.

| Field | Required | Meaning |
| --- | --- | --- |
| `id` | yes | Unique within its source |
| `title` | yes | First line of the row |
| `state` | no | `running` (working, the default), `waiting` (needs input), `failed` (error), `unread` (idle, with something new to read), `idle`. `done` reads as `unread`. Opening an unread item shows it as idle until its source updates it again |
| `host` | no | The machine the work runs on. Absent means the machine the source is on: this Mac for a webhook or a poll of `localhost`, the URL's host for any other poll. A host that matches this Mac's name (`Hg` or `Hg.local`) is local |
| `color` | no | Hex color for the progress bar |
| `detail`, `project` | no | Second line of the row |
| `progress` | no | 0 to 1; draws a bar under the row |
| `url` | no | Opened on click: an app link (`discord://…`), https, or file URL |
| `web_url` | no | Opened instead when no app handles `url` |
| `icon` | no | Image left of the title: an https, file or data URL, or a path resolved against a poll source's URL. An SVG draws in the row's text color; any other image draws as an app icon with rounded corners. Without one, or when it fails to load, the row shows the first letter of the project, or of the title without a project, in a line-drawn rounded square |
| `updated_at` | no | Epoch seconds or ISO 8601; defaults to arrival time |

Failed items leave the list 30 minutes after their last update; any other item leaves after 6 hours.

### Config

`~/.config/visor/config.json`. Without the file, Visor has no sources and listens on `127.0.0.1:7531`. An item with no `icon` shows its agent's mark when its source names one: `claude` (Claude Code, Claude), `codex`, `chatgpt` or `openai` (the OpenAI mark), `gemini`, `cursor`, `vscode` or `copilot`, `lmstudio`, and `multiplexer` or `mux` (Multiplexer's own symbol), matched in the source id with case and punctuation ignored. Settings shows the same mark beside a pushing source's name. The agents' marks are the monochrome SVGs in arfct/vapor's `app/assets/agents`; arfct/agent-connection has none. Multiplexer's is the `symbol.svg` in arfct/multiplexer's `.artifact/`.

Sources are added (a name and URL on one line, with Add shown once the URL is a valid http or https address), switched off and removed in Settings, under Sources, which rewrites this file and applies the change at once; headers and other fields set in the file are kept. Adding the multiplexer board means a source with the URL `https://mux.blue-sun.ts.net/api/fleet` (tailnet only). A source's `format` is optional: when set, Visor tries it first and falls back to the others when it doesn't parse; the panel's connection tooltip names the format that worked.

```json
{
  "listen": { "host": "127.0.0.1", "port": 7531, "token": null },
  "sources": [
    { "id": "multiplexer", "url": "https://mux.blue-sun.ts.net/api/fleet", "interval": 5 },
    { "id": "builds", "url": "http://127.0.0.1:9000/status", "headers": { "Authorization": "Bearer …" } }
  ]
}
```

Setting `listen.host` to a tailnet address makes the push API reachable from other machines as a webhook; set `listen.token` as well, and every request then needs `Authorization: Bearer <token>`.

To read a new response format, add an `ActivityAdapter` in `Sources/VisorCore/Adapters.swift` and list it in `ActivityAdapters.all`; its decoder has to reject the other formats' responses, because inference takes the first one that parses.

## Layout

- `Sources/VisorCore`: the item model, store, adapters, config, poll source and push API. No AppKit; covered by `swift test`.
- `Sources/Visor`: the app. `NotchGeometry` finds the notch, `NotchWindow` draws its outline, `PanelController` moves between hidden, LEDs and open, `NotchLEDs` places the LEDs, and `TerminalEngine` wraps SwiftTerm so another engine (libghostty) can replace it.
