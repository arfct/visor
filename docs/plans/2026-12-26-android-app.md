# Visor for Android

Date: 2026-12-26. Asked for by Nicholas. Issue: https://github.com/arfct/visor/issues/72. It follows the iPhone app (`docs/plans/2026-12-25-ios-app.md`), and this file records only what differs.

## First version

A fullscreen board, a home screen widget, and notifications while the app is running.

## Decisions

1. **Kotlin, in `android/`.** `:core` is pure JVM Kotlin: the parts of `Sources/VisorCore` a phone uses, under the same type and member names, tested by JUnit against the Swift tests' own fixtures. `:app` is Compose. Versions match pennybook's Android build: AGP 9.2, Kotlin 2.4, Gradle 9.5.1, SDK 37, minimum SDK 33.
2. **Ported to `:core`:** `ActivityItem`, `ActivityFeed`, `ActivityStore`, `ActivitySource`, `StateLook`, `LEDWave`, `RowText`, `BoardSummary`, `ChatNotices`, `AddLink`, `AgentMark`, `PhoneLink` and `Euclid`, with whatever they depend on. Not ported: local providers, hooks, the ingest server, discovery, Paseo and the notch.
3. **Application ID** `com.artifact.visor`. Links use `visor://`, as on the iPhone.
4. **An ongoing notification stands in for the Live Activity.** It shows the counts and the item that most needs a person. It is updated only while the app's process runs, so it expires after 15 minutes without an update and never shows an old board as current. There is no foreground service.
5. **Alerts** follow `ChatNotices`, with one notification channel each for input, done and failed. Failed is off by default. The sounds are the Mac's themes (`App/Sounds`), Paper until set. Android fixes a channel's sound when the channel is made, so choosing a theme makes three new channels, which take the old ones' importance, and deletes the old three. The app closes its stream when it leaves the screen, so alerts arrive only while it is open, as on the iPhone without push.
6. **The widget** reads the snapshot itself about every 15 minutes, Android's shortest periodic schedule, and when the app has a new board. When the server can't be reached it shows the last snapshot. Its lights don't beat: Android has no counterpart to the iPhone's timer font.
7. **Reduce Motion** is Android's "Remove animations" setting.
8. **Private items** show "Private session" in the widget and in every notification.

## Not in this version

Updates while the app is closed (they need a second delivery path in multiplexer, which sends only to APNs) and a Play release.
