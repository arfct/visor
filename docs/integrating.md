# Integrating a service with Visor

How a CI system, a bot, an agent runner, a dashboard or a script gets its work into Visor's list. The rules are in [protocol.md](protocol.md) (Activity Protocol v1). This guide says which part of it applies to which kind of service and gives working examples. Where the two differ, protocol.md is right.

## Summary

- A script, a CI step or a cron job pushes: `POST /v1/items` to the Visor on the same Mac. No install, no server.
- A service that holds many items serves them: a descriptor and a snapshot first, the event stream when it can. [examples/activity-source.py](../examples/activity-source.py) is a complete one.
- Claude Code, Codex and Gemini CLI use hooks: `Visor hooks install <tool>`.
- A tool that only writes files on the same Mac, or that already serves status JSON in its own format, needs code in Visor: a provider or an `ActivityAdapter`.
- Every item needs a stable `id`, a `title`, and one of nine states. Send the reason when the table has one.
- `python3 scripts/activity-check.py <base-url>` checks a served source against the spec.

## 1. Choose a path by what the service can do

| The service | Path | Spec |
| --- | --- | --- |
| Runs now and then, on the Mac that runs Visor: a script, a build step, a cron job | Push items to Visor | [6](protocol.md#6-push-api) |
| Runs elsewhere and can reach a Visor that listens on a tailnet address | Push to that address | [6](protocol.md#6-push-api), [5.7](protocol.md#57-auth) |
| Keeps its own list of work and has an HTTP server, or can add one | Serve a source: descriptor and snapshot, then the event stream | [5](protocol.md#5-remote-protocol) |
| Can only write a JSON file on a schedule | Serve that file as a snapshot-only source | [5.3](protocol.md#53-snapshot) |
| Is Claude Code, Codex or Gemini CLI | Install Visor's hooks | [4.9](protocol.md#49-adding-a-provider) |
| Has hooks that run a command or post JSON, and is not one of those three | Push from the hook | [6](protocol.md#6-push-api) |
| Writes files or a database on the same Mac and has no hooks and no server | A provider inside Visor | [4.1](protocol.md#41-lifecycle), [4.9](protocol.md#49-adding-a-provider) |
| Already serves status JSON in its own format | A `poll` source and an `ActivityAdapter` inside Visor | [8](protocol.md#8-visor-config) |
| Collects items from several hosts for other clients | A relay | [7](protocol.md#7-aggregation-and-relays) |

**Push** is the least work and has one limit: the pusher must be able to reach Visor. Visor listens on `127.0.0.1:7531` unless its config says otherwise, so a pusher on another machine needs `listen.host` set to a tailnet address, or to another address with `listen.token` set ([8](protocol.md#8-visor-config)). A pushed item stays until it is replaced, deleted or expires ([2.4](protocol.md#24-lifetime)). The expiry is measured from the last time Visor received the item, so a pusher that runs for hours posts each live item again within the limit, and a pusher that dies leaves its last state on screen until the limit passes.

**Serving a source** is the path for a service that outlives any one item. Visor connects to it, so the service never needs to reach Visor, and one server feeds every Visor that subscribes. Start with capabilities `["snapshot"]`: Visor reads a snapshot-only server with conditional GETs at an interval of at least 5 seconds. Add `events` when the service can hold a connection open; Visor then stops polling.

**Hooks** for the three agent CLIs are installed by the app binary, and only when asked:

```sh
/Applications/Visor.app/Contents/MacOS/Visor hooks install claude-code   # or codex, gemini-cli
/Applications/Visor.app/Contents/MacOS/Visor hooks remove claude-code
```

Each hook posts the tool's native JSON to `POST /v1/hooks/<provider>`, and Visor applies the mapping of [3.3](protocol.md#33-native-values). A tool with hooks of its own that is not one of the three does not get a hook endpoint without a change to Visor (an unknown provider is `404`); its hook pushes an item instead.

**Code inside Visor** is the last resort, because it ships with Visor's releases and not with the service. Two forms exist:

- A provider observes one tool's files and produces items for one source. It lives in `Sources/VisorCore`, uses Foundation only, watches with FSEvents and never wakes on an interval ([4.1](protocol.md#41-lifecycle)). `ClaudeCodeProvider.swift` is the model.
- An `ActivityAdapter` (`Sources/VisorCore/Adapters.swift`) decodes one response format for `kind: "poll"` sources. Its decoder has to reject the other formats' responses, because Visor takes the first adapter that parses.

**Relays** read other servers with `scope=local` and serve their items beside their own. A relay keeps each item's `origin`, `source` and `id`, appends its own origin id to `via`, and drops anything that already passed through it ([7](protocol.md#7-aggregation-and-relays)). A service that only reports its own work is not a relay and does not list the `relay` capability.

Section 4.9 of the spec also defines `kind: "command"` sources (a program that writes items on stdout) and drop-in files in `~/.config/visor/providers.d/`. At the commit this guide was written against (`ab7f741`), Visor loads drop-in files when it loads its config and reports a `command` source as an unknown kind. Section 4.9 introduces its list as four ways and names five.

## 2. Map the service's statuses to a state and a reason

The state says what a person must do. The reason says why, for code. Pick the state first.

**State.** Use the table in [3](protocol.md#3-states). The distinctions that decide most cases:

- A person must answer a specific question, prompt or approval: `needs_input`. Put the question in `ask`.
- It cannot continue and no question was asked (an error, failed checks, a limit, a lost connection): `blocked`.
- A turn ended and the next move is a person's, with nothing asked: `waiting`.
- Accepted and not started: `queued`. Scheduled for later and not dispatched: `idle` with reason `scheduled`.
- Over, for good: `done`, `failed` or `cancelled`. A terminal state describes the item, not a turn. A session that was interrupted and still accepts a prompt is `waiting` with reason `interrupted`.
- "Paused" is `idle` with reason `paused`, or `blocked` with reason `quota` when a limit paused it.
- A turn ended and the session wakes itself on CI, a deploy, a review or a timer: `idle` with reason `external`. The next move is not a person's, so it is not `waiting`.
- A person hid it until a time: `idle` with reason `snoozed`.
- A turn ended in an error and the session still accepts a prompt: `waiting` with reason `error`. `blocked` is for an item that cannot continue until something is fixed.
- Running, and provisioning or waiting for a machine: `running` with reason `starting`. Accepted and not started: `queued` with reason `starting`.
- Running only because its children are: `running` with reason `delegated`.

A native status with no row of its own is usually in [3.3](protocol.md#33-native-values), which maps GitHub checks, Claude Code, Codex, Gemini CLI, Paseo, Cursor, Devin, A2A, ACP, OpenAI Responses and Linear. Aliases such as `working`, `pending`, `success` and `error` are accepted on input ([3.1](protocol.md#31-aliases)); any other unknown value becomes `idle`.

**Reason.** Take it from the table in [3.2](protocol.md#32-reasons), and only with a state the table lists it as valid with. When nothing fits, send an extension reason of the form `x-<tool>-<name>` (for example `x-acme-license_expired`), or no reason. A receiver that does not know a reason, or sees a table reason with the wrong state, keeps the item and its state and drops the reason for display. `detail` and `ask` are the text a person reads; `reason` is for code.

**What older clients see.** `queued` and `cancelled` are extended states. A client that did not ask for them gets `running` in place of `queued` and `done` in place of `cancelled`, with the reason unchanged ([3.4](protocol.md#34-compatibility)). This lands on the two sides differently:

- A server keeps the true state and applies the fallback per request: it sends an extended state only on a response whose URL carried `states=` naming it, and lists what it can send in the descriptor's `states`.
- A pusher reads `GET /.well-known/activity` from the receiver before posting `queued` or `cancelled`, and posts the fallback when `states` does not list the state.

`reason` and `same_as` go to every client. A client that does not know them ignores them.

**Identity.** An item is the triple (`origin`, `source`, `id`) ([1](protocol.md#1-overview)).

- `id` is the service's own identifier for the work (a run id, a session UUID), unique within the source and unchanged for the item's life. An id that changes on every report makes a new row each time.
- `source` names the producer: `ci`, `backup`, the tool's name. For the tools named in section 4 the names and id forms are fixed (`claude-code` with the session UUID, `codex` with the thread UUID, `hermes` with the session id), so that the same session seen by two paths is one row ([7](protocol.md#7-aggregation-and-relays)).
- `origin` is the host the work was observed on. A server sets it on every item. A push without it is attributed to the receiving Mac, so a pusher on another machine sets its own ([6](protocol.md#6-push-api)).

**`same_as`** is for one case: the service manages a session that another provider on the same origin also reports, as Paseo does with Claude Code and Codex sessions. The managing item names the other item's `source` and `id`, and a client shows one row with the more urgent of the two states ([3.5](protocol.md#35-one-item-seen-twice)). It is not a parent link; nesting uses `parent` ([2.2](protocol.md#22-nesting)).

**Fields worth sending** beyond `id`, `title` and `state` ([2](protocol.md#2-item-model)):

| Field | Send it when |
| --- | --- |
| `url` | Always, when the item has a page or an app link. It is what a click opens. `web_url` is the fallback when nothing handles `url`. |
| `ask` | The state is `needs_input` or `blocked` and there is something specific to do. |
| `detail` | There is one line about what it is doing now. |
| `unread` | The service knows the item has output its person has not opened in the service's own UI. Send `true`, or leave the field out; never `false` ([2.6](protocol.md#26-unread)). |
| `project` | The work belongs to a repository or project. It is a slug; its title, icon and color go once in the directory ([2.3](protocol.md#23-directory)). |
| `kind` | It is one of the listed kinds: `run`, `pr`, `job`, `session` and the rest ([2.1](protocol.md#21-kinds)). |
| `progress` | The fraction complete is known. Leave it out when it is not. |
| `resume_at` | The reason is `scheduled`, `snoozed`, `paused`, `rate_limit` or `external` and the service knows when the item resumes. A receiver does not change the state at that time; send the change when it happens. |
| `children` | The item has descendants that are not sent as items. It is an object of counts by state, `{"needs_input": 1, "running": 2}` ([2.2](protocol.md#22-nesting)). |
| `pinned` | The row should stay at the top of the list and never be filtered out or trimmed. Send `true`, or an integer from 0 for its place among the pinned rows (lowest first), or leave the field out. Visor builds from before the integer form read an integer as not pinned. It changes where the row is drawn and nothing else; the item still expires ([2.8](protocol.md#28-pinned)). |
| `refs` | The item works with other items that it did not start: the sessions a coordinator tracks. It is an array of `{"source": ..., "id": ...}`, with `origin` when the other item is on another host, at most 100. A ref is a link: it does not nest and does not change either item's state ([2.9](protocol.md#29-refs)). |
| `private` | The title should stay off the screen until the person reveals the row. Send `true`, or leave the field out. It hides text on screen and nothing else ([2.7](protocol.md#27-private)). |
| `updated_at` | The service knows when the item last changed. Leave it as it was when nothing changed: a server must not advance it ([5.4](protocol.md#54-event-stream)), and a pusher keeps an item by posting it again, not by moving this field ([2.4](protocol.md#24-lifetime)). |

**Lifetime.** `ended_at` is set only in `done`, `failed` and `cancelled`. A pushed terminal item leaves 30 minutes after Visor last received it, any other pushed item after 6 hours, or after `ttl` seconds when the item sets one ([2.4](protocol.md#24-lifetime)). `updated_at` plays no part: it says when the item last changed. A pusher keeps an unchanged item, such as a session that waits a day for a person, by posting it again within the limit with `updated_at` as it was. Items from a served source live until the server removes them or the connection has been lost for 120 seconds. A pusher that wants a row gone at once sends `DELETE /v1/sources/<source>/items/<id>`. `pinned` changes none of this: a pinned pushed item is posted again within the limit, or carries a `ttl`, like any other ([2.8](protocol.md#28-pinned)).

A pushed item replaces the stored one whole. In the example below the second POST leaves out `progress` and `project`, and the stored item no longer has them. Send every field that should stay on every push.

**How many items to send.** Send every item that is not `idle`, `done` or `failed`, every item that changed in the last 6 hours, and every pinned item, whatever its state or age ([2.8](protocol.md#28-pinned)). Do not send the rest as rows: count the ones that have a parent in that parent's `children` ([2.2](protocol.md#22-nesting)), and leave the others out. A service with hundreds of sessions idle for days does not send hundreds of idle rows. On a served source an item left out of the snapshot does not exist for the client ([5.3](protocol.md#53-snapshot)); it comes back as an `upsert` when it changes.

**Coordinators.** A coordinator is an item that manages other sessions, including ones it did not start: it tracks them, relays their questions and holds decisions for a person. Send it with `pinned: true` and with `refs` naming the sessions it tracks ([2.8](protocol.md#28-pinned), [2.9](protocol.md#29-refs)). It uses `refs` and not `parent`, because a ref does not nest the sessions under it or roll their states up. The coordinator keeps its own state: `waiting` when nothing is asked of the person, or `needs_input` when it holds decisions for them, with an `ask` such as `3 decisions pending`. It does not repeat a tracked session's question. That session is already `needs_input` with its own `ask`, and a copy on the coordinator would show one question as two.

**Send changes only.** A server sends an `upsert` when an item changed and at no other time ([5.4](protocol.md#54-event-stream)). A service whose upstream resends whole records on every token compares each record with the item it last sent and drops the ones that are the same. A client may drop an identical `upsert` too; the rule is still the server's.

**When the service loses its upstream.** Leave the items as they are and report the source. A server sets `ok: false` on the source's entry in `origins[].sources[]` ([5.3](protocol.md#53-snapshot)). A pusher sends `PUT /v1/sources/<source>/status` with `{"ok": false, "error": "..."}`, and the same with `{"ok": true}` when the upstream is back ([6](protocol.md#6-push-api)). The status does not keep pushed items alive: the pusher goes on posting them.

## 3. Minimal examples

The first two were run on 2026-12-05 against a Visor built from `ab7f741` with `scripts/build-app.sh`, started with a temporary `$VISOR_CONFIG` on a spare port. The commands below use the default port.

### Push one item, then mark it done

```sh
curl -X POST http://127.0.0.1:7531/v1/items \
  -d '{"id":"nightly-2026-12-05","source":"backup","title":"Nightly backup","state":"running","detail":"copying 3 of 8 volumes","progress":0.375,"project":"ops","url":"https://example.com/backups/2026-12-05"}'
```

Visor answers `{"accepted":1}`. The same `source` and `id` update it:

```sh
curl -X POST http://127.0.0.1:7531/v1/items \
  -d '{"id":"nightly-2026-12-05","source":"backup","title":"Nightly backup","state":"done","detail":"8 volumes copied","ended_at":"2026-12-05T10:00:00Z","url":"https://example.com/backups/2026-12-05"}'
```

`POST /v1/sources/backup/items` does the same without `source` in the body. `GET /activity/v1/snapshot` on the same port shows the pushed items as Visor holds them. A body without `title` is `400` with the decoding error in `{"error": ...}`.

### Serve a source

[examples/activity-source.py](../examples/activity-source.py) is a source in stdlib Python 3.9: the descriptor, the snapshot, and an event stream with `hello`, `snapshot`, `upsert`, `remove` and a `ping` every 15 seconds. It applies the `queued` and `cancelled` fallbacks per request, refuses foreign `Host` and `Origin` headers, and sends no CORS header.

```sh
python3 examples/activity-source.py 8930                 # two sample items
python3 examples/activity-source.py 8930 items.json      # items from a file, read every second
python3 scripts/activity-check.py http://127.0.0.1:8930
```

`items.json` is a JSON array of items without `origin`. Changing the file sends an `upsert` for each changed item and a `remove` for each one that left; replace the file by renaming a finished copy over it, so that a half-written file is never read. To use it for a real service, replace the `items()` function with a read of the service's state.

What it leaves out, and the spec allows: resume (every connection gets `resumed: false` and a snapshot, [5.5](protocol.md#55-cursors-and-resume)), `ETag` on the snapshot, gzip, the directory, and the limit of 200 items per `upsert` ([5.4](protocol.md#54-event-stream)), which a source with more than 200 items must add. It binds loopback only and has no token support.

Resume, for a server that adds it ([5.5](protocol.md#55-cursors-and-resume)): a client that reconnects sends the `id` of the last event it applied as the `Last-Event-ID` header, or as `?cursor=` when it cannot set headers, and the header wins when both are present. A server that still holds that position answers `hello` with `resumed: true` and then the events after it. In every other case it answers `resumed: false` and a snapshot, which is always correct.

Visor reads it from a config entry, or from an add link (section 4):

```json
{ "sources": [ { "id": "example", "kind": "activity", "url": "http://127.0.0.1:8930" } ] }
```

The multiplexer board (arfct/multiplexer, `mux/activity.py` and `mux/server.py`) is the full implementation: resume, `ETag`, the directory and relaying.

### Report a GitHub Actions run

An example, not run on GitHub. Its two shell scripts were run locally with the `GITHUB_*` variables set by hand, against a Visor with `listen.token` set, for `job.status` values `success`, `failure` and `cancelled`. The runner must be able to reach Visor: a self-hosted runner on the same Mac uses `http://127.0.0.1:7531`, and any other runner needs a Visor that listens on an address the runner can reach ([5.7](protocol.md#57-auth)). A GitHub-hosted runner cannot reach a loopback port on a Mac.

```yaml
jobs:
  build:
    runs-on: self-hosted
    env:
      VISOR_URL: ${{ vars.VISOR_URL }}        # http://127.0.0.1:7531 on the same Mac
      VISOR_TOKEN: ${{ secrets.VISOR_TOKEN }}  # Visor's listen.token; empty when it has none
      JOB_STATUS: ${{ job.status }}
    steps:
      - name: Tell Visor the run started
        run: |
          jq -n --arg id "$GITHUB_REPOSITORY/$GITHUB_RUN_ID" --arg title "$GITHUB_WORKFLOW" \
                --arg project "${GITHUB_REPOSITORY#*/}" --arg branch "$GITHUB_REF_NAME" \
                --arg url "$GITHUB_SERVER_URL/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID" \
            '{id: $id, title: $title, kind: "run", tool: "github", platform: "github",
              state: "running", project: $project, branch: $branch, url: $url}' |
          curl -sS --max-time 5 -X POST "$VISOR_URL/v1/sources/ci/items" \
            ${VISOR_TOKEN:+-H "Authorization: Bearer $VISOR_TOKEN"} -d @- || true

      # ... the job's own steps ...

      - name: Tell Visor how the run ended
        if: always()
        run: |
          case "$JOB_STATUS" in
            success)   state=done      reason= ;;
            failure)   state=failed    reason=checks ;;
            cancelled) state=cancelled reason= ;;
            *)         state=failed    reason=error ;;
          esac
          # 3.4: post cancelled only to a receiver that lists it; otherwise its fallback.
          if [ "$state" = cancelled ] && ! curl -sS --max-time 5 "$VISOR_URL/.well-known/activity" |
               jq -e '(.states // []) | index("cancelled")' >/dev/null; then state=done; fi
          jq -n --arg id "$GITHUB_REPOSITORY/$GITHUB_RUN_ID" --arg title "$GITHUB_WORKFLOW" \
                --arg project "${GITHUB_REPOSITORY#*/}" --arg branch "$GITHUB_REF_NAME" \
                --arg url "$GITHUB_SERVER_URL/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID" \
                --arg state "$state" --arg reason "$reason" --arg ended "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
            '{id: $id, title: $title, kind: "run", tool: "github", platform: "github",
              state: $state, project: $project, branch: $branch, url: $url, ended_at: $ended}
             + (if $reason == "" then {} else {reason: $reason} end)' |
          curl -sS --max-time 5 -X POST "$VISOR_URL/v1/sources/ci/items" \
            ${VISOR_TOKEN:+-H "Authorization: Bearer $VISOR_TOKEN"} -d @- || true
```

Both steps end in `|| true` and a 5 second limit, so a Visor that is off never fails or delays the build. The id is the same in both steps, so the second replaces the first. The mapping follows the GitHub table in [3.3](protocol.md#33-native-values). A runner on another machine also adds `origin` to both items ([6](protocol.md#6-push-api)). If a board that reads GitHub already shows these runs, they appear twice: this step's key differs from the board's.

## 4. Let people add the service with a link

A served source can put an "Add to Visor" link on its own page ([5.10](protocol.md#510-add-link)):

```html
<a id="add-to-visor" href="visor://add?kind=activity">Add to Visor</a>
<script>
  // The base URL is this page's origin; percent-encode it, and the name.
  document.getElementById("add-to-visor").href = "visor://add?url=" +
    encodeURIComponent(location.origin) + "&name=" + encodeURIComponent("Build status") + "&kind=activity";
</script>
```

This is the form the multiplexer board's page uses (`mux/web/app.js`). A fixed link works too: `visor://add?url=https://builds.example.com&name=Build%20status`.

Rules, all from 5.10:

- `url` is the server's base URL, `http` or `https`, at most 2048 characters. `name` is at most 64. `kind` is `activity` (the default), `poll` or `paseo`.
- The link only proposes. Visor shows the name, URL and kind and adds nothing until the person clicks Add. A source with the same URL and kind is reported as already added.
- A link carries no credentials. `token`, `headers` and user info in the URL are refused. A server that needs a token is added from the link, and the person sets `token` in the config by hand.
- The one exception is `kind=paseo`, which may carry the Paseo daemon password. It is sent only to the host in the same URL and is shown masked.

**Discovery** is the other way in, and it does little for a new service ([5.9](protocol.md#59-discovery)). With no config, Visor probes the loopback ports in `discover.loopback` (default `[8920]`, the multiplexer board) and `https://mux.<tailnet suffix>` when Tailscale is running. A service is found without a link only if the person adds its port to `discover.loopback`, or if a relay at the rendezvous name already carries its items. Observed with the build above: a loopback server whose descriptor gives this Mac's own origin id is not added by the probe, and the same server added as a configured source is read. A service on the same Mac is therefore added by link or by config.

## 5. Auth and safety

**Tokens live in config.** Visor's own listener takes `listen.token`; a served source that needs one is configured with `token` on the source entry ([8](protocol.md#8-visor-config)). Either way the token travels as `Authorization: Bearer <token>` on every request, never in a query string and never in a `visor://` link ([5.7](protocol.md#57-auth)). Observed with the build above: with `listen.token` set, a request without the header is `401`, a request with `?token=` is `401`, and the descriptor still answers `200` without credentials. The descriptor is public for that reason and must not contain items.

**Bind narrowly.** A server binds loopback, or its tailnet address, or loopback behind `tailscale serve`. It must refuse to start on any other address unless a bearer token is configured, and a token sent across the internet requires HTTPS. Plain HTTP is allowed on a local network, where the token can be read by anyone who can read the traffic ([5.7](protocol.md#57-auth)).

**Browser safety** applies to every server on a loopback port, because any web page the person visits can send requests to it ([5.7](protocol.md#57-auth)):

- Send no `Access-Control-Allow-Origin` header.
- Answer `403` to a request whose `Origin` header names another host.
- Answer `403` to a request whose `Host` header is not a loopback name, an IP address, the machine's own name, its tailnet name or a configured name. This defeats DNS rebinding.

The example source does all three, and the checker tests them on loopback servers.

**A read-only source** answers GET requests and does nothing else. It must never:

- accept a credential in a URL, or echo one into an item, an error body or a log;
- put anything secret in an item. Items pushed to Visor are served in Visor's own snapshot and stream ([6](protocol.md#6-push-api)), and a relay forwards items to its own clients; `url`, `detail`, `ask` and `meta` are read by all of them. `private: true` changes what is drawn on screen and not who can read the item ([2.7](protocol.md#27-private));
- change an item's state because the thing it reads went quiet. That is source health (`origins[].ok` and `origins[].sources[].ok`, [5.3](protocol.md#53-snapshot)), and the client dims the rows;
- expect the client to send anything but GET. Visor holds itself to the same rule in the other direction: against a Paseo daemon, whose socket can prompt, approve and delete agents, it sends only `hello`, `ping` and the list request ([4.10](protocol.md#410-paseo)).

## 6. Check the integration

`scripts/activity-check.py` is the conformance check for a served source. Stdlib only, Python 3.9.

```sh
python3 scripts/activity-check.py http://127.0.0.1:8930              # descriptor, snapshot, stream, resume
python3 scripts/activity-check.py http://127.0.0.1:8930 --no-stream  # descriptor and snapshot only
python3 scripts/activity-check.py https://builds.example.com --token "$TOKEN"
python3 scripts/activity-check.py --validate descriptor.json snapshot.json stream.txt
python3 scripts/activity-check.py --self-test                        # the checker against its own fixture server
```

It prints one `PASS`, `FAIL`, `WARN` or `SKIP` line per check, then the counts, and exits 1 when any check failed. A `WARN` is a SHOULD the server does not follow, such as a snapshot without an `ETag`.

What it does with states: every request it makes omits `states=` unless the descriptor lists extended states, and any `queued` or `cancelled` in those responses is a failure. When the descriptor lists `states`, it also requests the snapshot with `states=<those names>` and checks that the two responses differ only by the fallback table. When the descriptor lists none, it sends `states=queued,cancelled` anyway and expects `200`, because a server ignores parameters it does not know.

The stream check waits for `hello`, `snapshot` and one `ping`, so it takes one heartbeat (15 seconds by default) plus up to `--ping-slack` seconds (default 10). `--timeout` sets the request timeout. The browser-safety checks run only against a loopback base URL.

The checker reads a server. It does not check a pusher: for that, post the item and read it back from `GET /activity/v1/snapshot?states=queued,cancelled` on the Visor that received it.

## 7. Common mistakes

Each is a MUST in the spec, or follows from one.

- **An id that is not stable.** A timestamp or a counter in `id` makes a new item on every report ([2](protocol.md#2-item-model)).
- **Sending `queued` or `cancelled` to a client that did not ask.** A server sends the fallback unless the request named the state; a pusher checks the descriptor first ([3.4](protocol.md#34-compatibility)).
- **A reason with a state it is not valid with**, or a private reason without the `x-<tool>-` prefix. Both are treated as no reason ([3.2](protocol.md#32-reasons)).
- **A terminal state for a finished turn.** A session that still accepts input is `waiting` ([3](protocol.md#3-states)).
- **Marking items failed or idle when the service loses its own upstream.** Report the source as `ok: false` and leave the items alone: a server in `origins[].sources[]`, a pusher with `PUT /v1/sources/<source>/status` ([3](protocol.md#3-states), [5.3](protocol.md#53-snapshot), [6](protocol.md#6-push-api)).
- **Items without `origin` or `source` from a server.** A server sets both on every item ([2](protocol.md#2-item-model)).
- **A partial snapshot.** An item absent from a snapshot does not exist on that server, and the client deletes it ([5.3](protocol.md#53-snapshot)).
- **Partial items in `upsert`.** Items are whole, never patches ([5.4](protocol.md#54-event-stream)).
- **Advancing `updated_at` when nothing changed.** A server then resends every item on every pass ([5.4](protocol.md#54-event-stream)). A pusher gains nothing by it: a pushed item's lifetime runs from receipt, not from `updated_at` ([2.4](protocol.md#24-lifetime)).
- **An `upsert` for an item that did not change.** A server sends an `upsert` only when the item differs from the one it last sent ([5.4](protocol.md#54-event-stream)).
- **Letting a live pushed item lapse.** A pushed item that is not posted again leaves 6 hours after the last post, 30 minutes when it is terminal, or after its `ttl`. Post it again, unchanged, to keep it ([2.4](protocol.md#24-lifetime), [6](protocol.md#6-push-api)).
- **No `ping`.** A client that receives no bytes for three heartbeats closes the connection and reconnects ([5.6](protocol.md#56-liveness-reconnect-errors)). `ping` is sent every `heartbeat` seconds whether or not other events were sent.
- **A compressed or buffered stream.** The stream is not compressed, has no `Content-Length`, and is flushed after every event ([5.1](protocol.md#51-endpoints), [5.4](protocol.md#54-event-stream)).
- **A `data:` payload with raw newlines.** Each event's data is one JSON object on one line ([5.4](protocol.md#54-event-stream)).
- **Items in the descriptor**, which is served without credentials ([5.7](protocol.md#57-auth)).
- **A token in a query string or an add link** ([5.7](protocol.md#57-auth), [5.10](protocol.md#510-add-link)).
- **A CORS header, or no `Host` and `Origin` checks, on a loopback server** ([5.7](protocol.md#57-auth)).
- **Rejecting unknown fields or parameters.** A receiver ignores fields, events, capabilities and query parameters it does not know ([2](protocol.md#2-item-model), [9](protocol.md#9-versioning)).
- **A relay that renames keys or forwards relative URLs.** A relayed item keeps its `origin`, `source` and `id`, and every relative reference is made absolute first ([7](protocol.md#7-aggregation-and-relays), [5.8](protocol.md#58-relative-references)).
- **A different source name or id form for a tool section 4 names.** The same session then shows once per path ([7](protocol.md#7-aggregation-and-relays)).
