# CLAUDE.md

This repo follows the Artifact Primer: https://github.com/arfct/ops/tree/main/primer

- Standards (style, commits, branches): https://github.com/arfct/ops/blob/main/primer/standards.md
- Work tracking: GitHub Issues in this repo — https://github.com/arfct/ops/blob/main/primer/issues.md
- Bugs: https://github.com/arfct/ops/blob/main/primer/bugs.md · Deployment: https://github.com/arfct/ops/blob/main/primer/deployment.md
- Agent conventions and boundaries: https://github.com/arfct/ops/blob/main/primer/agents.md

## This repo

Visor is a macOS app (Swift package, macOS 14+) that drops a terminal and an agent activity list out of the notch on control-backtick. `swift test` covers `VisorCore` (no AppKit); `scripts/build-app.sh` builds `build/Visor.app` (ad hoc); `scripts/release.sh` builds the Developer ID, notarized zip in `dist/` the way `arfct/alchemy` signs Quicksilver, and `--publish` puts it in the Sparkle appcast on `gh-pages`, from which every copy updates itself (docs/reference.md, Updates); `build/Visor.app/Contents/MacOS/Visor --demo --snapshot out.png` saves a picture of the open panel without Screen Recording permission. It ships as a notarized Developer ID build. `release.sh --publish` is a production release: run it only when a member asks. From `main` it is a stable release and needs `--notes <file>`: it also puts `visor.zip` on the GitHub releases page with those notes, written for users and covering everything since the last GitHub release. `ios/` is the iPhone app, its widget and its Live Activity, built with XcodeGen (README, iPhone; plan in `docs/plans/2026-12-25-ios-app.md`). They link `VisorCore`, so it has to build for iOS too: fence Mac-only code with `#if os(macOS)`. `android/` is the Android app (README, Android; plan in `docs/plans/2026-12-26-android-app.md`). Its `:core` module is a Kotlin port of the parts of `VisorCore` a phone uses, with the same names and test fixtures, so a change to those parts is made in both. Keep `VisorCore` free of AppKit, and add new activity formats as an `ActivityAdapter`.

Research and plans live in `docs/research/` and `docs/plans/`.
