# Activity protocol v1: implementation plan

The spec is [docs/protocol.md](../protocol.md). This plan orders the work so that each phase ships on its own and has a test that can be run. It supersedes M2 and M3 of [2026-12-04-visor.md](2026-12-04-visor.md).

Two repos change: Visor (this one) and arfct/multiplexer. The two tracks meet at Visor phase 2 and multiplexer phase 2; before that each is tested against fixtures.

The nine states, reasons, `same_as` and the Paseo provider are planned in [2026-12-05-state-reasons.md](2026-12-05-state-reasons.md), which follows this plan.

## Shared

**S1. Conformance check.** `scripts/activity-check.py <base-url>` in this repo, stdlib Python 3.9. It fetches the descriptor and snapshot, validates every field against sections 2, 3 and 5 of the spec, opens the stream, waits for `hello`, `snapshot` and one `ping`, then reconnects with `Last-Event-ID` and checks for `hello` followed by either resumed events or a `snapshot`. It prints one line per check and exits non-zero on a failure. Both tracks use it as their exit test.

Exit test: `python3 scripts/activity-check.py --self-test` passes against the fixture server in the script.

**S2. Fixtures.** `Tests/Fixtures/activity/`: a descriptor, a snapshot with nested items and a directory, and a recorded event stream, taken from the examples in the spec. Used by both test suites; the multiplexer copies them.

## Visor

**V1. Item model and store.**
- `ActivityItem` gains the fields of section 2; `State` gains `needsInput` and `blocked`; the decoder accepts the aliases of 3.1 and maps unknown states to `idle`.
- `ActivityStore` keys by `origin/source/id`, keeps one observation per path, and applies the preference rule of section 7. Rank becomes the order in section 3.
- `GET /v1/items` writes the five legacy states.
- `Origin` and `Host` checks on the listener (5.7).

Exit test: `swift test` passes, including new cases: every example in the current README decodes unchanged; `{"id":"a","title":"t","state":"needs-input"}` decodes to `needsInput`; the README's `curl -X POST .../v1/sources/ci/items` returns `{"accepted":1}`; a POST with `Origin: https://example.com` returns `403`.

**V2. Remote client.**
- `ActivitySource` in VisorCore: descriptor, snapshot, SSE over `URLSession.bytes(for:)`, cursor resume, liveness timer, backoff, stale removal, snapshot-poll fallback, legacy `/api/fleet` fallback.
- `sources[].kind == "activity"`; the default config becomes discovery (V3) with the legacy fallback.

Exit test: `swift test --filter ActivitySourceTests` against an in-process fixture server: applies snapshot, upsert, remove; resumes with `Last-Event-ID`; reconnects after the server drops; removes items after the stale window (clock injected). By hand, once multiplexer phase 2 is deployed: with Visor running, `curl -s http://127.0.0.1:7531/v1/items` shows a board item within 2 seconds of it changing state.

**V3. Discovery and serving.**
- Loopback probe and tailnet rendezvous (5.9, steps 2 and 3); `tailscale status --json` through `Process`.
- `IngestServer` serves `/.well-known/activity`, `/activity/v1/snapshot` and `/activity/v1/events` when `listen.serve` is true. The listener must hold connections open for the stream; today it closes after one response.

Exit test: `python3 scripts/activity-check.py http://127.0.0.1:7531` passes. With no config file on a Mac on the tailnet, the footer lists the board as a source.

**V4. Providers: framework, Claude Code, Claude desktop.**
- `ActivityProvider` protocol, probe and re-probe, FSEvents watcher, per-item transition timers, provider status in the footer.
- Claude Code file provider (4.2) and Claude desktop enrichment (4.3).

Exit test: `swift test --filter ClaudeCodeProviderTests` with fixture transcripts, one per state rule in 4.2, built from synthetic records (no user content). By hand: start `claude` in a terminal; an item appears as `running` within 2 seconds of the first prompt and becomes `waiting` when the reply ends.

**V5. Hooks.**
- `POST /v1/hooks/<provider>` with the Claude Code, Codex, Codex notify and Gemini CLI mappings; the `visor-hook` script; `visor hooks install|remove <tool>`, which edits the tool's settings file, keeps a backup beside it, and is idempotent.

Exit test: `swift test --filter HookTests` (each event payload from the vendor docs maps to the state in the spec). By hand: after `visor hooks install claude-code`, a permission prompt in Claude Code lights the `needs_input` LED within 7 seconds (Claude Code delays the notification by about 6).

**V6. Command sources, drop-ins, Codex, Gemini CLI, ChatGPT probe, terminal progress.**
- `kind: "command"` in both modes; `providers.d`.
- Codex and Gemini CLI file providers, built from fixtures and marked experimental until confirmed on a Mac that has the tools. The spec's "unverified" labels are updated with what is found.
- ChatGPT presence probe (status only).
- OSC 9;4 from the terminal engine (4.8).

Exit test: `swift test --filter CommandSourceTests`; `printf '\033]9;4;1;40\a'` in Visor's shell shows a `running` item at 40 percent; `printf '\033]9;4;0\a'` clears it.

**V7. Panel.** Nesting under parents, the strongest-state badge, `summary` lines, `ask` under attention items, avatars, LED treatment for the new states (open question 3).

Exit test: `--snapshot out.png --state open` with the S2 fixture shows a parent with a nested subagent and an `ask` line.

## Multiplexer

`/api/host`, `/api/fleet` and the board page do not change in any phase.

**M1. Snapshot.**
- `mux/activity.py`: maps the host snapshot to v1 items by the table in section 10 of the spec; builds `origins` and `directory`.
- `mux/server.py`: `GET /.well-known/activity`, `GET /activity/v1/snapshot?scope=local|all`, with `ETag`. `scope=all` reuses the fleet merge.
- The default host name follows the origin id rule (5.2).

Exit test: `python3 -m unittest tests.test_activity` (mapping of one record of each kind and each of the six states); `python3 /path/to/visor/scripts/activity-check.py --no-stream http://127.0.0.1:8920` passes; `curl -s http://127.0.0.1:8920/api/fleet` returns the same keys as before.

**M2. Stream.**
- A publisher thread builds the snapshot every 2 seconds while at least one stream is open, compares it with the last, and appends `upsert`, `remove`, `directory` and `status` events to a ring of 1,000 with `<start>-<seq>` cursors.
- `GET /activity/v1/events`: `hello`, resume or `snapshot`, then events from a per-connection queue, `ping` every 15 seconds, `bye` on shutdown, `503` over 32 streams. The handler writes and flushes each event; a write error ends the thread.

Exit test: `activity-check.py http://127.0.0.1:8920` passes. `curl -sN https://mux.blue-sun.ts.net/activity/v1/events` prints `hello` and `snapshot` at once and a `ping` within 20 seconds: this settles open question 5. With the stream open, starting a conversation produces an `upsert` within 3 seconds.

**M3. Relay over the stream.**
- Peers are read with `scope=local` over their streams, with the client rules of 5.5 and 5.6, falling back to `/api/host` for a peer that is not updated. `via`, loop rule and absolute references per section 7.

Exit test: `python3 -m unittest tests.test_relay` with two in-process servers: an item on the peer appears on the relay with `via: ["<relay>"]`, its relative icon made absolute; stopping the peer yields `status` with `ok: false` and, after the stale window, a `remove`.

**M4. Change-driven publishing.** Replace the 2 second rebuild with file events on `state.db-wal` and the Claude transcript directories where the platform allows it from stdlib (`select.kqueue` on macOS), keeping a 10 second rebuild as the floor.

Exit test: with one stream open and nothing changing, the board's CPU time over 60 seconds is under 0.5 seconds.

## Order

S1 and S2 first. Then V1 and M1 in parallel, V2 and M2 in parallel. V3 needs V2. V4 to V7 follow in order and do not depend on the multiplexer. M3 needs M2. M4 is last.

## Deferred

- Bonjour discovery; peer scanning beyond the opt-in in the spec.
- A native Hermes reader in Visor.
- Cowork items, ChatGPT items, Cursor and other tools without a verified format.
- Server-side filters (`?kinds=`), per-user views.
- Acting on items from Visor (answering, approving).
- Moving the board's page from `/api/fleet` to the stream.
- Removing the legacy `/api/fleet` fallback and the `kind: "poll"` multiplexer format from Visor.
