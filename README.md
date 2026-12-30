# Visor

<img src="docs/images/icon.png" width="128" alt="Visor's icon: the VISOR wordmark in a black notch">

Visor is a macOS app that drops a panel out of the MacBook notch. The panel lists what your agents, builds and services are doing, and a click on a row opens it. While the panel is closed, each item that needs input or is blocked, running, queued, waiting or failed lights three LEDs along the bottom of the notch.

![The notch lighting up, the panel opening, then closing back to the LEDs](docs/images/notch.gif)

## Install

Download [visor.zip](https://arfct.github.io/visor/visor.zip), unzip it, and move Visor.app to Applications. It requires macOS 26 and updates itself.

## Use

- `⌃`` (control-backtick) or a click on the notch opens the panel. `⌃`` again, or a click outside it, closes it.
- A click on a row opens its source: a Discord thread, a pull request, a Claude Code session.
- The switches at the top right open Settings, where sources are added and removed.
- Send Feedback in Settings, or `⇧⌘2` while the panel has the keyboard, opens [Revision](https://github.com/arfct/revision) on a picture of the panel.
- A display without a notch gets a small stand-in on its top edge.

<img src="docs/images/open.png" width="398" alt="The open panel listing active items, each with an icon, a title, a line of detail, and its status lights down the left edge">

<img src="docs/images/leds.png" alt="The closed notch enlarged, with five items lit as groups of three LEDs along its lower edge">

## Sources

Visor shows Claude Code sessions on this Mac with no setup, and finds a multiplexer board on the same Mac or tailnet. Any other tool pushes items to `http://127.0.0.1:7531`, serves its own list, or gets Visor's hooks installed.

```sh
curl -X POST http://127.0.0.1:7531/v1/items \
  -d '{"source":"ci","id":"build-42","title":"Build visor","state":"running","progress":0.4}'
```

[docs/connect.md](docs/connect.md) covers all three, for a person or an agent. Settings, under Sources, links to it and copies a prompt that sends an agent there.

## Build

```sh
swift test                      # VisorCore: adapters, store, push API
scripts/build-app.sh            # build/Visor.app, ad hoc signed
open build/Visor.app
build/Visor.app/Contents/MacOS/Visor --demo --snapshot open.png   # picture of the panel with sample items
scripts/release.sh              # Developer ID, notarized, zipped into dist/
scripts/release.sh --publish --notes release-notes/<build>.md   # the same, then published as a Sparkle update and a GitHub release
```

`Sources/VisorCore` holds the item model, store, adapters, config and HTTP API, with no AppKit. `Sources/Visor` is the Mac app.

### iPhone

`ios/` is the iPhone app, its widget and its Live Activity ([plan](docs/plans/2026-12-25-ios-app.md)). It needs Xcode 26 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
cd ios && xcodegen generate
xcodebuild -project VisorPhone.xcodeproj -scheme VisorPhone -destination 'platform=iOS Simulator,name=iPhone 18 Pro' test
```

Launch it with `-demo` for sample items.

### Android

`android/` is the Android app: a fullscreen board, settings and `visor://` links ([plan](docs/plans/2026-12-26-android-app.md)). It posts notifications while it is open. The widget and the ongoing notification aren't built yet. It needs JDK 21 and the Android SDK, with `ANDROID_HOME` set. The feedback sheet builds from an [arfct/revision](https://github.com/arfct/revision) checkout beside this one, or at `REVISION_DIR`.

```sh
cd android
./gradlew :core:test :app:testDebugUnitTest :app:assembleDebug
```

## Docs

- [docs/connect.md](docs/connect.md): connect a tool
- [docs/integrating.md](docs/integrating.md): the full integration guide
- [docs/protocol.md](docs/protocol.md): Activity Protocol v1, the spec
- [docs/reference.md](docs/reference.md): every behaviour, setting, launch flag and config key
- [docs/plans/](docs/plans/): plans and decisions; the first is [issue #1](https://github.com/arfct/visor/issues/1)

Visor follows [Blacktree Visor](https://code.google.com/archive/p/blacktree-visor/), the Quake-style Terminal.app plugin, as a standalone app.
