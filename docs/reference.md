# Visor reference

How Visor behaves, how it updates, and every way it reads sources, in detail. The [README](../README.md) is the overview; [connect.md](connect.md) is the short guide to connecting a tool.

## Panel and notch

With the pointer over the notch, the notch grows 2 points to each side and below, with a bounce. A shell sits beside the list when Visor is launched with `-ShowTerminal YES`; it's hidden by default for now. The plan and its decisions are in [issue #1](https://github.com/arfct/visor/issues/1) and [plans/2026-12-04-visor.md](plans/2026-12-04-visor.md).

Visor has no Dock icon and no menu bar item. `⌃`` or a click on the notch opens the panel, and opening Visor.app again while it runs does too. Settings, behind the gear in the open panel (or `⌘,` while it has the keyboard), sets updates to Automatic or Manual, checks for updates, opens the config folder, and quits Visor (also `⌘Q`).

- `⌃`` opens the panel on the display the pointer is on, and closes it again. Displays without a notch get a stand-in: a small notch 200 points wide and 4 points deep, centered on the top edge, drawn with [`images/notch-curve-standin.svg`](images/notch-curve-standin.svg) at 1:1, the small curve ([`notch-curve-small.svg`](images/notch-curve-small.svg)) at a quarter height with its corner stretched to twice the width. Its LEDs sit inside the bar, centered on its depth, and their color bleeds along the bar and down past it as below a notch. `-SimulateNotch <points>` at launch gives such a display a 185 point hardware notch that tall instead, to try the tall curve. Settings chooses which display shows the LEDs: Notch (the built-in display when it has one, else the menu bar's display) or Menu bar (always the display with the menu bar). The panel also closes when it loses focus: a click outside it, another window taking the keyboard, or opening an item.
- The panel is dark Liquid Glass (a dark vibrancy material before macOS 26) under a black radial shade centered on the notch: solid over the whole notch, then fading out in an ellipse 1520 points wide and 220 deep, its midline on the top edge of the screen; the terminal's background is clear. The panel is a separate element from the notch: it unrolls down from the top edge of the screen, its round bottom edge moving down over the content, and the shade covers the notch as it does. Closing rolls it back up for as long as the LEDs take to sweep back to the strip, so the last one lands as it closes. The notch keeps its own shape, morphing only to grow on hover and spring back on a click. While the panel is closed and the pointer is behind the hardware notch, where the system hides it, the black's edge catches its light: a white stroke on the sides and bottom (not the run along the screen edge), brightest nearest the pointer and fading out 46 points from it, with a fainter halo 30 points across, both inside the black. It follows the pointer, centered 4 points right of and 7 below the hotspot (about the middle of the arrow), fades in over 0.12 seconds as the pointer goes behind the notch and out over 0.25 as it leaves or the panel opens. Dragging the panel's sides, bottom or bottom corners resizes it, kept centered under the notch and on the top edge; dragging a side grows it on both sides. The size is kept across launches, and double-clicking an edge puts back the default.
- Closed, the black takes the notch's own shape, mirrored from one side so it's symmetrical: an ear that flares out along the screen edge, a side that slants inward, and a wide soft corner into the flat bottom. Its top corners sit 23 points outside the hardware notch, so a 185 point notch gets a 231 point wide shape. The side is the canonical curve in [`images/notch-curve.svg`](images/notch-curve.svg), drawn 48 points tall at 1:1: its ear and corner keep their size and the slanted edge between them shortens to fit the notch's height; `-NotchOutset <points>` at launch overrides the 23. Settings, in the open panel behind the gear at the top right of the list (or `⌘,`), switches these edges between Angled, this shape, and Flat: straight sides with a 6 point ear and 8 point bottom corners, reaching 6 points past the hardware notch. In both, the width follows the hardware notch as macOS reports it (the gap between the menu bar areas either side of it, and the safe area's height), and only the curves at the sides are fixed; `--print-geometry` prints each screen's measured notch, and the unified log (`subsystem == "com.artifact.visor"`, category `geometry`) records it at launch and whenever a display changes. Opening the panel leaves this shape where it is and grows a rectangle with round bottom corners out from behind it; closing draws the rectangle back in. On a display with a hardware notch this shape stays on screen while Visor runs, with nothing lit as well. At launch it starts as the hardware notch itself, straight sides and round bottom corners, hidden behind it, and after 0.25 seconds springs out to the configured edges in 0.6 seconds, the straight sides bending into the angled ones; LEDs for items already lit arrive once it has. A stand-in notch has no such shape: with nothing lit it isn't drawn.
- A faint white line, one point wide at 22% opacity, runs just outside the black's edge in every state, so the notch shows against a dark background. It draws over the open panel too, marking the notch, where a press closes the panel. The sort and filter menu sits at the open panel's top left, level with the notch.
- Settings' Open on hover (off by default; `-OpenOnHover YES` at launch overrides it) opens the panel once the pointer rests on the notch for 0.3 seconds, as a click would. After the panel closes with the pointer on the notch, the pointer has to leave and come back before it opens again.
- While the panel is closed, the black extends one point (two Retina pixels) below the notch, and each item whose state lights an LED (protocol.md 3: a user action, a P0 `user-action` issue, a steady purple; needs input orange with a fast pulse, blocked red with a slow pulse, running green with a slow pulse, queued a steady dim green, failed a steady red) lights three LEDs in that strip; waiting, done, cancelled and idle items light none. Each is a near-white core: a rounded rectangle 14 pixels wide of which the flat bottom five pixels show, two on the black and three past it, with its color bleeding sideways and in a soft glow down the screen. Between two neighboring groups sits a dim LED: a gray core, 0.05 of SDR white, with no color or glow of its own, tinted like an inner shadow by the lit LED on each side (40% on its nearest pixel, 4% by the middle) only while that LED is above 85% of fully lit. Every LED runs one sine wave, 1.8 seconds long, that sweeps left to right at 0.1 seconds per LED spacing, the gaps between groups counted as the spacings they span, and every group keeps to the same clock however it arrived. Its depth depends on the LED: a pulse dips by up to 70% (to its pulse's low), a steady LED by 15% from its brightness, and an unlit status light in the list sits at 55% with the same 15% dip. A pulse faster than the wave (needs input) runs the wave at 22% depth under a pulse twice as fast that lights its three LEDs together, timed to its middle LED. A new item's LEDs spread out of their center as their glow drops down the screen; the others slide aside to make room, and an item that finishes draws its LEDs back into their center. Clicking the notch opens the panel, and the LEDs sweep down to their items' status lights in the list: each travels an arc around the notch's top left corner and turns a quarter turn on the way, so the row along the notch swings down into the column of lights and each item's three end as upright bars, the list in the strip's order, left to right becoming top to bottom. The column repeats every 11 points, four to a 44 point row: the item's three lights, and on the line between rows a dim light, where the strip's dim LED between those two groups lands, tinted by the lights above and below it. The LEDs leave as an even cascade, one every 0.012 seconds in strip order, each taking 0.32 seconds on the same easing; once the panel has finished opening and they have landed, the lights no LED flew to (idle items' and those past the strip) fade in one after another from the top, 0.035 seconds apart; the lights keep the same wave, each row in step with the others. Closing the panel sweeps them back up to the strip the same way, the top and left ones first, while the panel rolls back up. An item's `color` (hex: `#RGB`, `#RRGGBB` or `#RRGGBBAA`) replaces its state's color, on its LEDs and progress bar; its components are read as Display P3, so `#ff0000` is the display's full red. Where the display has EDR headroom, the core draws at 2.5 times SDR white and the color and glow at twice their SDR value; `-LEDBrightness <n>` and `-GlowBrightness <n>` at launch override them. The sort menu (the arrows left of the connection lights at the top right) orders the list three ways, kept across launches (`-ActivitySort status|recency|source` at launch overrides it): Status (the default) puts items on this Mac first, then other machines', each in the state order of protocol.md 3, then newest first; Recency puts the newest first; Source groups by source name, then by state, then newest first. Below the orders, Hide completed (on by default, kept across launches; `-HideCompleted NO` at launch overrides it) leaves done and cancelled items out of the list, and Show CI (off by default, kept across launches; `-ShowCI YES` at launch overrides it) lists CI runs (`kind: run`, or source `ci`); a pinned item stays either way. The strip lights the lit items in the same order, left to right; sorted by status, the list follows the strip, lit items first. Clicking the black opens the panel, on the first click even while another app is active. While closed, the panel takes clicks only with the pointer over the black; anywhere else, the LEDs' glow included, clicks go through to the app or menu bar underneath. Each click the panel or its global monitor sees is logged under category `input`. When nothing is lit, the strip draws back into the closed shape. `--snapshot <png> --state led-detail` renders the strip at 8 pixels per point.
- The shell is your `$SHELL` as a login shell, running in [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm). It keeps running while the panel is closed and restarts if it exits.
- `--demo` replaces the configured sources with sample items. `--snapshot <png> [--state open|leds|idle|closed|hover|glint]` saves a picture of the panel and quits (`glint` puts the pointer's light at `-GlintAt x,y`, fractions of the notch's width from the left and height from the top, default `0.2,0.75`), and `--record <dir>` saves frames of the launch, items arriving, the panel opening and closing, and the items finishing, with an ffmpeg concat list. Neither needs Screen Recording permission. `--backdrop <image>` puts a window showing the image behind the panel, in place of the desktop, so the glass has something to blur.

## Updates

The Developer ID build updates itself with [Sparkle](https://sparkle-project.org) 2.10.1 (`Sources/Visor/Updates.swift`), without asking. `SUEnableAutomaticChecks` and `SUAutomaticallyUpdate` are on in `App/project.yml`, so Sparkle checks the appcast once a day (its default interval, and at the first launch) and downloads a newer build without a prompt. Sparkle installs a downloaded update when the app quits, and Visor seldom quits, so Visor installs it and relaunches as soon as the panel is closed, checking every 15 seconds while it is open. Setting Updates to Manual in Settings turns all of this off; Check now still works.

- The appcast is `https://arfct.github.io/visor/appcast.xml`, served by GitHub Pages from the `gh-pages` branch, which is public though the repository is private. It holds one item, the newest build. `https://arfct.github.io/visor/visor.zip` always downloads the newest build. `scripts/release.sh --publish` writes it (`scripts/appcast.py`) and force-pushes the branch as one commit holding the appcast and that zip (`scripts/publish-update.sh`). GitHub turns Pages on for the branch at the first push; check `gh api repos/arfct/visor/pages` after it.
- The build number is `main`'s commit count at the commit built (`27`). A build of a branch is the count where the branch left `main`, then the branch's own commits: `27.3` is three commits past `main`'s 27, above 27 and below `main`'s next build, 28. Sparkle compares the parts in turn, as numbers, and `CFBundleVersion` allows at most three; `--build <n>` overrides it. Sparkle offers an item only when its build is higher than the running copy's, so `--publish` refuses uncommitted changes, reads the live appcast first, and stops if the build isn't higher than the published one. `VisorCommit` in `Info.plist` names the commit built. Builds up to 18 were numbered by `HEAD`'s commit count on any branch, which let a branch build and a `main` build both be 18; builds from 26.1206.1900 to 26.1207.0407 were the UTC minute, `YY.MMDD.HHMM`, and `main`'s count passes them at 27.
- Updates are signed with Visor's own EdDSA key, kept in Magritte's login keychain under the account `visor`; its public half is `SPARKLE_PUBLIC_KEY` in `App/project.yml`. `release.sh` signs with that keychain key, or with `SPARKLE_PRIVATE_KEY` when set. A copy only installs updates signed with the key it was built with, so losing this key strands every installed copy.
- The package build (`swift build`, `scripts/build-app.sh`) does not link Sparkle and never updates.
- `defaults write com.artifact.visor VisorUpdateFeed <url>` points a copy at another appcast, for trying an update against a local feed.

## Sources

Visor shows whatever sources answer. Each source has a light beside the gear at the panel's top right, level with the notch: green when it answers, orange while connecting, red when it doesn't; its tooltip names them, and a click opens Settings at the sources. In Settings the lights move beside their sources' rows, with a dim ring for a source that is switched off. Below the polled sources, Settings lists every other source found pushing to this Mac (any source with a push status or an item on this Mac) with its light and item count; these have no switch or remove, and leave the list once their items expire. A source that doesn't answer has its items cleared after three missed polls. Two kinds exist.

To show another tool's work in Visor, read [connect.md](connect.md), then [integrating.md](integrating.md) for the details.

The next version of this format is [Activity Protocol v1](protocol.md): one item model, auto-discovered local providers, and a remote protocol that streams over SSE instead of polling. Items, the remote client, discovery, serving, the Claude Code provider and hooks are implemented; command sources and the Codex and Gemini CLI file providers land next.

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
| `POST /v1/hooks/<provider>` | A tool's native hook JSON (`claude-code`, `codex`, `codex-notify`, `gemini-cli`); always `200 {}` at once |
| `GET /.well-known/activity` | The activity protocol descriptor (with `listen.serve`, the default) |
| `GET /activity/v1/snapshot` | What this Mac observes itself, with an `ETag` |
| `GET /activity/v1/events` | The same as an SSE stream: `hello`, `snapshot`, then `upsert`/`remove`/`directory` as they happen; `Last-Event-ID` resumes |

The last three are the [activity protocol](protocol.md) section 5, so another Visor (or a relay) can subscribe to this one with an `activity` source. Items this Visor reads from other servers are not served again. `listen.serve: false` turns them off.

**Poll.** Visor fetches a URL on an interval and replaces the source's items with the response. Visor works out the response's format from the response itself: `visor` is the format above, and `multiplexer` reads the board's `/api/fleet`, where each conversation opens its Discord or Slack thread (in the app when it's installed), including after the thread is wrapped, and shows the project's app icon, or its line symbol when it has no app icon. Because `GET /v1/items` returns the `visor` format, one Visor can poll another.

**Local tools.** Visor watches Claude Code on this Mac without any setup: every `~/.claude` and `~/.claude-*` directory holding `projects/` (plus `$CLAUDE_CONFIG_DIR`), read with FSEvents. Each session is a row whose state comes from its transcript (protocol.md 4.2): `needs_input` for a pending question or plan approval, `running` while a tool runs, `waiting` after a turn ends, `idle` after `idle_after` seconds, `done` when the session exits. Sessions open in the Claude desktop app take its title and its "blocked" status. A tool not installed yet is picked up when its directory appears. `providers.disabled: ["claude-code"]` turns it off.

Paseo agents (protocol.md 4.10) are read from the Paseo daemon's WebSocket, read-only: Visor sends only `hello`, `ping` and the agent-list request. The local daemon needs no setup; while it is down Visor reads `$PASEO_HOME/agents/` (default `~/.paseo/agents/`) instead, and `"daemon": false` under `providers.paseo` reads only those files. A daemon on another machine is a source `{ "id": "studio", "kind": "paseo", "url": "ws://studio:6767/ws?password=…" }`; the password can also go in a `password` field, and Visor sends it only to that host and never shows it. A Paseo agent running Claude Code or Codex names that session in `same_as`, so it shows as one row. The provider is off until it has been checked against a running Paseo; `"providers": { "paseo": { "enabled": true } }` turns it on.

**Hooks.** Transcripts can't show a pending permission prompt; the tool's hooks can. `Visor.app/Contents/MacOS/Visor hooks install claude-code` adds HTTP hooks posting to `/v1/hooks/claude-code` to each `~/.claude*/settings.json` (a copy of the file as it was is kept as `settings.json.visor-backup`); `hooks remove claude-code` takes them out again. `codex` and `gemini-cli` install command hooks that run `Visor.app/Contents/Resources/visor-hook <provider>`, which must be on your `PATH`. Nothing is installed unless you ask.

**Discovery.** With no config, Visor looks for servers itself: the multiplexer board on `http://127.0.0.1:8920`, then `https://mux.<tailnet>` when Tailscale is running (read from `tailscale status --json`). The `discover` keys (`loopback`, `tailscale`, `rendezvous`) change or turn off each step; configured sources are not discovered again.

**Activity server.** A source with `"kind": "activity"` and a base URL subscribes to a server of the [activity protocol](protocol.md) (section 5): one snapshot, then an event stream that carries each change as it happens, resuming where it left off after a drop. Items stay for 2 minutes while the server is unreachable, then go. A server without a stream is read by snapshot every `interval` seconds (at least 5), and a multiplexer board that predates the protocol is read through its `/api/fleet`. `scope` (`all` or `local`) and `token` are optional.

**Add a server from a website.** A page can offer an "Add to Visor" link, which Visor opens:

```html
<a href="visor://add?url=https://mux.blue-sun.ts.net&name=Multiplexer">Add to Visor</a>
```

Visor shows the name, URL and kind, checks whether the server answers at `/.well-known/activity`, and adds the source to the config only when you click Add; a source already there is reported (and turned on, if it was off, when you say so). `kind=poll` adds a polled URL instead of an activity server. A link can't carry a token or headers, so a server that needs one is added from the link and its `token` set in the config. protocol.md 5.10 has the format.

### Item format

A body is one item, an array of items, or `{"items": [...], "directory": {...}}`. This is the subset most pushers need; [protocol.md](protocol.md) section 2 has every field (`kind`, `summary`, `ask`, `people`, `parent`, `links`, `meta`, …) and the directory of projects and people.

| Field | Required | Meaning |
| --- | --- | --- |
| `id` | yes | Unique within its source |
| `title` | yes | First line of the row |
| `state` | no | `needs_input` (a person must answer), `blocked` (a person must unblock it), `running` (default), `waiting`, `failed`, `done`, `idle`. Aliases such as `needs-input`, `working` and `error` are accepted |
| `origin` | no | The machine the item belongs to; defaults to this Mac, or, for a poll of a host other than `localhost`, the URL's host. An item's identity is `origin/source/id`. The Status sort puts this Mac's items first |
| `unread` | no | `true` when there is something new the person hasn't seen: a blue dot after the title. Opening the item clears the dot until its source updates it again |
| `detail`, `project` | no | Second line of the row. The line starts with the app when `tool` is `claude-code` or `claude-desktop` ("Claude Code", "Claude desktop"), and with the machine for an item from another one ("on Magritte", the name its server gives the origin); GitHub items get no machine. A Claude desktop session from another machine opens its web link, not the app: the app can only open its own Mac's sessions |
| `progress` | no | 0 to 1; draws a bar under the row |
| `url` | no | Opened on click: an app link (`discord://…`), https, or file URL |
| `web_url` | no | Opened instead when no app handles `url` |
| `icon` | no | Image left of the title: an https, file or data URL, or a path resolved against the source's URL; or `{"url": …, "template": true\|false, "color": "#hex"}`. A template draws as a mask in its `color`, else the item's `color`, else the state's color while the item needs a person or is active, else the text color; PNG and PDF templates work as well as SVG. A real image draws as it is, with app-icon corners when it is a raster image. As a plain string, an SVG is a template and anything else is real. Without one, or when it fails to load, the row shows its agent's mark when its source names one, else its project's icon from the directory (the app icon, else the line symbol), else its title's leading emoji, else the first letter of the project, or of the title without a project, in a line-drawn rounded square |
| `updated_at` | no | Epoch seconds or ISO 8601; defaults to arrival time |

Finished items (`done`, `failed`) leave the list 30 minutes after their last update; any other item leaves after 6 hours, or after `ttl` seconds when the item sets it. `GET /v1/items` returns the pre-v1 shape for old readers: `needs_input` and `blocked` read as `waiting`, and icons as strings.

Requests from a browser are refused (`403`) when their `Host` is not this Mac (loopback, `listen.host`, or a name in `listen.hosts`) or their `Origin` is another site.

### Config

`~/.config/visor/config.json` (or the path in `$VISOR_CONFIG`). Without the file, Visor watches local tools (below), discovers servers (above) and listens on `127.0.0.1:7531`. An item with no `icon` shows its agent's mark when its source names one: `claude` (Claude Code, Claude), `codex`, `chatgpt` or `openai` (the OpenAI mark), `gemini`, `cursor`, `vscode` or `copilot`, `lmstudio`, and `multiplexer` or `mux` (Multiplexer's own symbol), matched in the source id with case and punctuation ignored. Settings shows the same mark beside a pushing source's name. The agents' marks are the monochrome SVGs in arfct/vapor's `app/assets/agents`; arfct/agent-connection has none. Multiplexer's is the `symbol.svg` in arfct/multiplexer's `.artifact/`.

Sources are added (a name and URL on one line, with Add shown once the URL is a valid http or https address), switched off and removed in Settings, under Sources, which rewrites this file and applies the change at once; headers and other fields set in the file are kept. A source's `format` is optional: when set, Visor tries it first and falls back to the others when it doesn't parse; the panel's connection tooltip names the format that worked.

```json
{
  "version": 2,
  "origin": { "id": "magritte", "name": "Magritte" },
  "listen": { "host": "127.0.0.1", "port": 7531, "token": null, "hosts": [], "serve": true },
  "discover": { "loopback": [8920], "tailscale": true, "rendezvous": "mux" },
  "idle_after": 900,
  "providers": { "auto": true, "disabled": [], "claude-code": { "roots": ["~/.claude", "~/.claude-*"] } },
  "sources": [
    { "id": "builds", "url": "http://127.0.0.1:9000/status", "headers": { "Authorization": "Bearer …" } },
    { "id": "team", "kind": "activity", "url": "https://mux.blue-sun.ts.net" }
  ]
}
```

`origin.id` defaults to the first label of the host name, lowercased. Every key is optional and a file without `version` loads as before; protocol.md section 8 lists the rest.

Setting `listen.host` to a tailnet address makes the push API reachable from other machines as a webhook; set `listen.token` as well, and every request then needs `Authorization: Bearer <token>`.

To read a new response format, add an `ActivityAdapter` in `Sources/VisorCore/Adapters.swift` and list it in `ActivityAdapters.all`; its decoder has to reject the other formats' responses, because inference takes the first one that parses.

## Layout

- `Sources/VisorCore`: the item model, store, adapters, config, poll source, activity client and push API. No AppKit; covered by `swift test`.
- `Sources/Visor`: the app. `NotchGeometry` finds the notch, `NotchWindow` draws its outline, `PanelController` moves between hidden, LEDs and open, `NotchLEDs` places the LEDs, and `TerminalEngine` wraps SwiftTerm so another engine (libghostty) can replace it.
