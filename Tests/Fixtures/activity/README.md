# Activity protocol fixtures

Shared test data for [docs/protocol.md](../../../docs/protocol.md), taken from its examples. Visor's tests read them in place; the multiplexer copies them.

- `descriptor.json`: `GET /.well-known/activity` (5.2).
- `snapshot.json`: `GET /activity/v1/snapshot` (5.3): two origins, a directory, a parent conversation with a nested subagent, a Claude Code session in `needs_input` (reason `permission`) with `unread: true` (2.6; the same item carries it in the other two snapshots and in `events.txt`) and a pull request in `blocked` (reason `checks`) nested under it from another source, and a finished CI run with a relative icon.
- `snapshot-states.json`: the same snapshot as a client that sent `states=queued,cancelled` receives it (3.4), with a queued and a cancelled CI run, a Paseo session in `queued` with reason `starting` and a `same_as` link to the Claude Code session, a scheduled job, and an extension reason.
- `snapshot-base.json`: that snapshot as a client that sent no `states` receives it: `queued` is `running`, `cancelled` is `done`, reasons unchanged. A server test asserts the pair.
- `events.txt`: a recorded event stream (5.4): `hello`, `snapshot`, a comment, `upsert`, an `upsert` with a queued and a cancelled run (a stream opened with `states=queued,cancelled`), `ping`, `directory`, an unknown event type a client must ignore, `remove`, `bye`.

All content is synthetic. Check them with `python3 scripts/activity-check.py --validate Tests/Fixtures/activity/*.json Tests/Fixtures/activity/events.txt`; `--self-test` does too.

`../paseo/` holds synthetic Paseo agent records in the layout of `$PASEO_HOME/agents/` and `expected.json`, the items the Paseo provider must produce from them (protocol 4.10).
