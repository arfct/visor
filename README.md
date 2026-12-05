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

Visor has no Dock icon. A menu bar item toggles the panel, opens the config folder, checks for updates, turns automatic updates off and on, and quits.

- `⌃`` opens the panel on the display the pointer is on, and closes it again. Displays without a notch get a stand-in notch of the same height, 200 points wide, centered on the top edge. The panel also closes when it loses focus: a click outside it, another window taking the keyboard, or opening an item.
- The panel is dark Liquid Glass (a dark vibrancy material before macOS 26) under a black radial shade centered on the notch: solid over the whole notch, then fading out in an ellipse 1520 points wide and 220 deep, its midline on the top edge of the screen; the terminal's background is clear. Every change of state is the outline morphing out of the notch or back into it.
- Closed, the black takes the notch's own shape, mirrored from one side so it's symmetrical: an ear that flares out along the screen edge, a side that slants inward, and a wide soft corner into the flat bottom. Its top corners sit 23 points outside the hardware notch, so a 185 point notch gets the drawing's 231 by 33 point shape; `-NotchOutset <points>` at launch overrides the 23. Opening the panel leaves this shape where it is and grows a rectangle with round bottom corners out from behind it; closing draws the rectangle back in.
- While the panel is closed, the black extends one point (two Retina pixels) below the notch, and each item that is running (green, slow pulse), waiting (orange, fast pulse) or failed (red, steady) lights three LEDs in that strip, each a near-white core that shows as the bottom six pixels of an 8 pixel radius dot, two on the black and four past it, with its color bleeding sideways and in a soft glow down the screen. The pulses run as one wave, left to right across every lit LED at 0.1 seconds per LED spacing, the gaps between groups counted as the spacings they span, and every group keeps to the same clock however it arrived. A new item's LEDs spread out of their center as their glow drops down the screen; the others slide aside to make room, and an item that finishes draws its LEDs back into their center. Clicking the notch opens the panel, and the LEDs fly down to their items' status lights in the list, three per row, top row first; the lights keep the same wave, each row in step with the others. An item's `color` (hex: `#RGB`, `#RRGGBB` or `#RRGGBBAA`) replaces its state's color; its components are read as Display P3, so `#ff0000` is the display's full red. Where the display has EDR headroom, the core draws at 2.5 times SDR white and the color and glow at twice their SDR value; `-LEDBrightness <n>` and `-GlowBrightness <n>` at launch override them. The most urgent sit at the center. Clicking the notch opens the panel; when nothing is lit, the strip draws back into the notch. `--snapshot <png> --state led-detail` renders the strip at 8 pixels per point.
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

Visor shows whatever sources answer. A source that doesn't answer is listed as unavailable in the panel's footer, and its items are cleared after three missed polls. Two kinds exist.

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

**Poll.** Visor fetches a URL on an interval and replaces the source's items with the response. The response format is named per source; `visor` is the format above, and `multiplexer` reads the board's `/api/fleet`, where each conversation opens its Discord or Slack thread (in the app when it's installed), including after the thread is wrapped, and shows the project's app icon, or its line symbol when it has no app icon. Because `GET /v1/items` returns the `visor` format, one Visor can poll another.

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
| `icon` | no | Image left of the title: an https, file or data URL, or a path resolved against a poll source's URL. An SVG draws in the row's text color; any other image draws as an app icon with rounded corners |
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
- `Sources/Visor`: the app. `NotchGeometry` finds the notch, `NotchWindow` draws its outline, `PanelController` moves between hidden, LEDs and open, `NotchLEDs` places the LEDs, and `TerminalEngine` wraps SwiftTerm so another engine (libghostty) can replace it.
