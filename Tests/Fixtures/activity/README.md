# Activity protocol fixtures

Shared test data for [docs/protocol.md](../../../docs/protocol.md), taken from its examples. Visor's tests read them in place; the multiplexer copies them.

- `descriptor.json`: `GET /.well-known/activity` (5.2).
- `snapshot.json`: `GET /activity/v1/snapshot` (5.3): two origins, a directory, a parent conversation with a nested subagent, a Claude Code session in `needs_input` and a pull request in `blocked` nested under it from another source, and a finished CI run with a relative icon.
- `events.txt`: a recorded event stream (5.4): `hello`, `snapshot`, a comment, `upsert`, `ping`, `directory`, an unknown event type a client must ignore, `remove`, `bye`.

All content is synthetic. Check them with `python3 scripts/activity-check.py --validate Tests/Fixtures/activity/*.json Tests/Fixtures/activity/events.txt`; `--self-test` does too.
