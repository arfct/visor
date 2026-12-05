import XCTest
@testable import VisorCore

/// Payloads shaped like the vendors' hook docs, with synthetic values.
final class HookTests: XCTestCase {
    func cc(_ event: String, _ extra: [String: Any] = [:]) -> HookEvent? {
        var p: [String: Any] = ["session_id": "s1", "transcript_path": "/tmp/s1.jsonl", "cwd": "/tmp/widget",
                                "permission_mode": "default", "hook_event_name": event]
        p.merge(extra) { $1 }
        return HookMapping.map(provider: "claude-code", payload: p)
    }

    func testClaudeCodeMapping() {
        XCTAssertEqual(cc("SessionStart", ["source": "startup"])?.state, .idle)
        XCTAssertEqual(cc("UserPromptSubmit", ["prompt": "go"])?.state, .running)
        let n = cc("Notification", ["notification_type": "permission_prompt", "message": "Claude needs your permission to use Bash"])
        XCTAssertEqual(n?.state, .needsInput)
        XCTAssertEqual(n?.ask, "Claude needs your permission to use Bash")
        XCTAssertEqual(cc("Notification", ["notification_type": "elicitation_dialog", "message": "Pick one"])?.state, .needsInput)
        XCTAssertEqual(cc("Notification", ["notification_type": "idle_prompt", "message": "waiting"])?.state, .waiting)
        XCTAssertNil(cc("Notification", ["notification_type": "auth_success"]))
        let pr = cc("PermissionRequest", ["tool_name": "Bash", "tool_input": ["command": "make"]])
        XCTAssertEqual(pr?.state, .needsInput); XCTAssertEqual(pr?.ask, "Allow Bash")
        let post = cc("PostToolUse", ["tool_name": "Edit"])
        XCTAssertEqual(post?.state, .running); XCTAssertEqual(post?.detail, "Edit")
        let stop = cc("Stop", ["stop_hook_active": false, "last_assistant_message": String(repeating: "x", count: 600)])
        XCTAssertEqual(stop?.state, .waiting); XCTAssertEqual(stop?.detail?.count, 500)
        XCTAssertEqual(cc("StopFailure")?.state, .blocked)
        XCTAssertEqual(cc("SessionEnd", ["reason": "logout"])?.state, .done)
        XCTAssertNil(cc("SubagentStart"), "deferred")
        XCTAssertEqual(cc("Stop")?.cwd, "/tmp/widget")
        XCTAssertEqual(cc("Stop")?.transcriptPath, "/tmp/s1.jsonl")
        XCTAssertNil(HookMapping.map(provider: "claude-code", payload: ["hook_event_name": "Stop"]), "no session")
    }

    func testCodexMapping() {
        func cx(_ event: String, _ extra: [String: Any] = [:]) -> HookEvent? {
            var p: [String: Any] = ["session_id": "t1", "transcript_path": "/tmp/r.jsonl", "cwd": "/tmp/w", "hook_event_name": event, "model": "gpt-test"]
            p.merge(extra) { $1 }
            return HookMapping.map(provider: "codex", payload: p)
        }
        XCTAssertEqual(cx("SessionStart")?.state, .idle)
        XCTAssertEqual(cx("UserPromptSubmit")?.state, .running)
        XCTAssertEqual(cx("PermissionRequest", ["tool_name": "shell", "tool_input": ["description": "Run make"]])?.ask, "Run make")
        XCTAssertEqual(cx("PermissionRequest", ["tool_name": "shell"])?.ask, "Allow shell")
        XCTAssertEqual(cx("PostToolUse", ["tool_name": "shell"])?.state, .running)
        XCTAssertEqual(cx("Stop")?.state, .waiting)
        XCTAssertEqual(cx("Stop")?.model, "gpt-test")

        let n = HookMapping.map(provider: "codex-notify", payload: [
            "type": "agent-turn-complete", "thread-id": "th-1", "turn-id": "u1",
            "input-messages": ["hi"], "last-assistant-message": "Done.",
        ])
        XCTAssertEqual(n, HookEvent(source: "codex", sessionID: "th-1", state: .waiting, detail: "Done."))
        XCTAssertNil(HookMapping.map(provider: "codex-notify", payload: ["type": "other", "thread-id": "x"]))
    }

    func testGeminiMapping() {
        func g(_ event: String, _ extra: [String: Any] = [:]) -> ActivityItem.State? {
            var p: [String: Any] = ["session_id": "g1", "transcript_path": "/tmp/g.json", "cwd": "/tmp", "hook_event_name": event]
            p.merge(extra) { $1 }
            return HookMapping.map(provider: "gemini-cli", payload: p)?.state
        }
        XCTAssertEqual(g("SessionStart"), .idle)
        XCTAssertEqual(g("BeforeAgent"), .running)
        XCTAssertEqual(g("AfterAgent"), .waiting)
        XCTAssertEqual(g("Notification", ["message": "Allow tool?"]), .needsInput)
        XCTAssertEqual(g("SessionEnd"), .done)
        XCTAssertNil(HookMapping.map(provider: "nope", payload: ["session_id": "x"]))
    }

    func testEndpointAlways200AndAppliesAfter() throws {
        let store = ActivityStore(origin: "m")
        let server = IngestServer(store: store, listen: .init())
        server.hookSinks = ["codex": HookSessions(source: "codex", store: store)]
        func post(_ p: String, _ body: String) -> IngestServer.Response {
            server.handle(HTTPRequest(method: "POST", path: "/v1/hooks/\(p)", body: Data(body.utf8)))
        }
        let r = post("codex", #"{"session_id":"t1","cwd":"/tmp/widget","hook_event_name":"PermissionRequest","tool_name":"shell"}"#)
        XCTAssertEqual(r.status, 200)
        XCTAssertEqual(String(decoding: r.body, as: UTF8.self), "{}")
        XCTAssertEqual(post("codex", "not json").status, 200, "a bad payload still answers 200")
        XCTAssertEqual(post("gemini-cli", #"{"session_id":"g"}"#).status, 200, "known provider without a sink")
        XCTAssertEqual(post("nope", "{}").status, 404)
        server.drainHooks()
        let item = try XCTUnwrap(store.visible().first)
        XCTAssertEqual(item.key, "m/codex/t1")
        XCTAssertEqual(item.state, .needsInput)
        XCTAssertEqual(item.ask, "Allow shell")
        XCTAssertEqual(item.title, "widget")

        _ = post("codex-notify", #"{"type":"agent-turn-complete","thread-id":"t1","last-assistant-message":"ok"}"#)
        server.drainHooks()
        XCTAssertEqual(store.visible().first?.state, .waiting)
        XCTAssertNil(store.visible().first?.ask)
    }

    func testEndpointRefusesBrowsers() {
        let server = IngestServer(store: ActivityStore(), listen: .init())
        let r = server.handle(HTTPRequest(method: "POST", path: "/v1/hooks/claude-code",
                                          headers: ["origin": "https://evil.example", "host": "127.0.0.1:7531"], body: Data("{}".utf8)))
        XCTAssertEqual(r.status, 403)
    }

    func testClaudeHookReachesTheProvider() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("visor-hooks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".claude/projects"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let store = ActivityStore(origin: "m")
        let p = ClaudeCodeProvider(home: home, env: [:])
        let host = ProviderHost(store: store, providers: [p])
        host.start()
        defer { host.stop() }
        let server = IngestServer(store: store, listen: .init())
        server.hookSinks = ["claude-code": p]
        _ = server.handle(HTTPRequest(method: "POST", path: "/v1/hooks/claude-code", body: Data(
            #"{"session_id":"s9","cwd":"/tmp/widget","hook_event_name":"Notification","notification_type":"permission_prompt","message":"Allow Bash?"}"#.utf8)))
        server.drainHooks()
        let item = try XCTUnwrap(store.visible().first)
        XCTAssertEqual(item.source, "claude-code")
        XCTAssertEqual(item.state, .needsInput)
        XCTAssertEqual(item.ask, "Allow Bash?")
    }

    // MARK: Installer, on a temporary home only

    func tempHome() throws -> URL {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("visor-install-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: home) }
        return home
    }

    func json(_ f: URL) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: f)) as? [String: Any])
    }

    func testInstallClaudeCodeIsIdempotentAndRemovable() throws {
        let home = try tempHome()
        let root = home.appendingPathComponent(".claude-seat")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("projects"), withIntermediateDirectories: true)
        let settings = root.appendingPathComponent("settings.json")
        let original = #"{"model":"opus","hooks":{"Stop":[{"hooks":[{"type":"command","command":"say done"}]}]}}"#
        try Data(original.utf8).write(to: settings)
        let inst = HookInstaller(home: home, port: 7599, env: [:])

        XCTAssertEqual(try inst.run("install", tool: "claude-code"), [settings.path])
        let once = try Data(contentsOf: settings)
        try inst.run("install", tool: "claude-code")
        XCTAssertEqual(try Data(contentsOf: settings), once, "installing twice changes nothing")

        let o = try json(settings)
        XCTAssertEqual(o["model"] as? String, "opus")
        let hooks = try XCTUnwrap(o["hooks"] as? [String: Any])
        XCTAssertEqual(Set(hooks.keys), Set(HookInstaller.claudeEvents))
        let stop = try XCTUnwrap(hooks["Stop"] as? [[String: Any]])
        XCTAssertEqual(stop.count, 2, "the user's own Stop hook stays")
        let ours = try XCTUnwrap((stop[1]["hooks"] as? [[String: Any]])?.first)
        XCTAssertEqual(ours["url"] as? String, "http://127.0.0.1:7599/v1/hooks/claude-code")
        XCTAssertEqual(ours["type"] as? String, "http")
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("settings.json.visor-backup"), encoding: .utf8), original)

        try inst.run("remove", tool: "claude-code")
        let back = try json(settings)
        XCTAssertEqual((back["hooks"] as? [String: Any])?.keys.sorted(), ["Stop"])
        XCTAssertEqual(((back["hooks"] as? [String: Any])?["Stop"] as? [[String: Any]])?.count, 1)
        XCTAssertThrowsError(try HookInstaller(home: try tempHome(), env: [:]).run("install", tool: "claude-code"), "no root")
        XCTAssertThrowsError(try inst.run("install", tool: "vim"))
    }

    func testInstallCodexAndGemini() throws {
        let home = try tempHome()
        XCTAssertThrowsError(try HookInstaller(home: home, env: [:]).run("install", tool: "codex"), "not installed")
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".codex"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".gemini"), withIntermediateDirectories: true)
        let toml = home.appendingPathComponent(".codex/config.toml")
        try "model = \"gpt\"\n\n[profiles.x]\nmodel = \"y\"\n".write(to: toml, atomically: true, encoding: .utf8)
        let inst = HookInstaller(home: home, env: [:])
        try inst.run("install", tool: "codex")
        try inst.run("install", tool: "codex")
        let t = try String(contentsOf: toml, encoding: .utf8)
        XCTAssertEqual(t.components(separatedBy: "notify =").count, 2, "once")
        XCTAssertLessThan(t.range(of: "notify")!.lowerBound, t.range(of: "[profiles")!.lowerBound, "top level")
        let hj = try json(home.appendingPathComponent(".codex/hooks.json"))
        let stop = ((hj["hooks"] as? [String: Any])?["Stop"] as? [[String: Any]])?.first?["hooks"] as? [[String: Any]]
        XCTAssertEqual(stop?.first?["command"] as? String, "visor-hook codex")
        XCTAssertEqual(stop?.first?["async"] as? Bool, true)

        // A notify the user set is left alone.
        XCTAssertEqual(HookInstaller.setCodexNotify("notify = [\"mine\"]\n", install: true), "notify = [\"mine\"]\n")

        try inst.run("remove", tool: "codex")
        XCTAssertFalse(try String(contentsOf: toml, encoding: .utf8).contains("visor-hook"))
        XCTAssertNil(try json(home.appendingPathComponent(".codex/hooks.json"))["hooks"])

        try inst.run("install", tool: "gemini-cli")
        let g = try json(home.appendingPathComponent(".gemini/settings.json"))
        XCTAssertEqual((g["hooksConfig"] as? [String: Any])?["enabled"] as? Bool, true)
        XCTAssertEqual(Set(((g["hooks"] as? [String: Any]) ?? [:]).keys), Set(HookInstaller.geminiEvents))
    }

    func testRefusesAFileThatIsNotJSON() throws {
        let home = try tempHome()
        let root = home.appendingPathComponent(".claude")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("projects"), withIntermediateDirectories: true)
        try Data("{ broken".utf8).write(to: root.appendingPathComponent("settings.json"))
        XCTAssertThrowsError(try HookInstaller(home: home, env: [:]).run("install", tool: "claude-code"))
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("settings.json"), encoding: .utf8), "{ broken")
    }
}
