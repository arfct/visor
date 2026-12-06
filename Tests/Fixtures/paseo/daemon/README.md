# Paseo daemon frames

Frames as the Paseo daemon sends them on `ws://127.0.0.1:6767/ws`, written from the schemas in
getpaseo/paseo at `f64d11a` (`packages/protocol/src/messages.ts`: `WSOutboundMessageSchema`,
`fetch_agents_response`, `agent_update`, `hello.rejected`), not captured from a running daemon.
Fields Visor does not read are trimmed. Numbered in the order `PaseoDaemonTests` feeds them:

1. `server_info` status, sent after a hello the daemon admits; Visor then lists.
2. First page of `fetch_agents_response` (`hasMore: true`), answering request `visor-1`.
3. Second page, answering `visor-2`: a subagent (`paseo.parent-agent-id`) idle with background
   work, and an initializing agent.
4. `agent_update` upsert: `d1` asks for a permission (`pendingPermissions[0].title` is the `ask`).
5. `agent_update` remove of `d3`.
6. `hello.rejected` for a wrong password.
7. `pong`, which Visor ignores.

Passwords used by the tests are made up.
