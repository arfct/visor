import XCTest
@testable import VisorCore

final class ClaudeCodeProviderTests: XCTestCase {
    static let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Fixtures/claude-code")
    static let t0 = ISO8601DateFormatter().date(from: "2026-12-05T12:00:00Z")!

    func summary(_ name: String) throws -> TranscriptSummary {
        var s = TranscriptSummary()
        s.read(try Data(contentsOf: Self.dir.appendingPathComponent(name)))
        return s
    }

    func infer(_ name: String, modified: Double, now: Double) throws -> ClaudeCodeProvider.Inference {
        ClaudeCodeProvider.infer(try summary(name), modified: Self.t0 + modified, now: Self.t0 + now)
    }

    func testRule1CostStateIsDone() throws {
        let i = try infer("rule1-done.jsonl", modified: 11, now: 60)
        XCTAssertEqual(i.state, .done); XCTAssertEqual(i.rule, 1)
    }

    func testRule2PendingQuestionNeedsInput() throws {
        let i = try infer("rule2-needs-input.jsonl", modified: 10, now: 5000)
        XCTAssertEqual(i.state, .needsInput); XCTAssertEqual(i.rule, 2)
        XCTAssertEqual(i.ask, "Clockwise or counter-clockwise?")
        XCTAssertEqual(i.reason, "question", "AskUserQuestion is reason question (V4)")
        let plan = try infer("rule2-plan.jsonl", modified: 10, now: 5000)
        XCTAssertEqual(plan.state, .needsInput); XCTAssertEqual(plan.rule, 2)
        XCTAssertEqual(plan.reason, "plan", "ExitPlanMode is reason plan (V4)")
    }

    func testRules3And4PendingTool() throws {
        let r = try infer("rule3-running-tool.jsonl", modified: 14, now: 60)
        XCTAssertEqual(r.state, .running); XCTAssertEqual(r.rule, 3); XCTAssertEqual(r.detail, "Bash")
        XCTAssertEqual(r.next, Self.t0 + 614, "a timer turns it to waiting after 600 s quiet")
        let w = try infer("rule3-running-tool.jsonl", modified: 14, now: 614)
        XCTAssertEqual(w.state, .waiting); XCTAssertEqual(w.rule, 4)
        XCTAssertEqual(w.detail, "quiet; may be waiting for permission")
    }

    func testRules5And6EndTurn() throws {
        let w = try infer("rule5-end-turn.jsonl", modified: 21, now: 60)
        XCTAssertEqual(w.state, .waiting); XCTAssertEqual(w.rule, 5)
        XCTAssertEqual(w.next, Self.t0 + 920)
        let i = try infer("rule5-end-turn.jsonl", modified: 21, now: 920)
        XCTAssertEqual(i.state, .idle); XCTAssertEqual(i.rule, 6)
    }

    func testRules7And8UserPrompt() throws {
        let r = try infer("rule7-user-prompt.jsonl", modified: 30, now: 60)
        XCTAssertEqual(r.state, .running); XCTAssertEqual(r.rule, 7)
        let i = try infer("rule7-user-prompt.jsonl", modified: 30, now: 150)
        XCTAssertEqual(i.state, .idle); XCTAssertEqual(i.rule, 8)
        let e = try infer("rule8-empty.jsonl", modified: 0, now: 1)
        XCTAssertEqual(e.state, .idle); XCTAssertEqual(e.rule, 8)
    }

    func testTitles() throws {
        XCTAssertEqual(try summary("rule1-done.jsonl").title(cwd: nil), "Spin the widget")
        XCTAssertEqual(try summary("rule7-user-prompt.jsonl").title(cwd: nil), "widget-agent")
        XCTAssertEqual(try summary("rule8-empty.jsonl").title(cwd: nil)?.count, 80, "last prompt clipped to 80")
        XCTAssertEqual(TranscriptSummary().title(cwd: "/a/b/widget"), "widget")
    }

    // MARK: The provider on a temporary home

    final class Clock: @unchecked Sendable { var t = ClaudeCodeProviderTests.t0 + 60 }

    func makeHome() throws -> URL {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("visor-home-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: home) }
        return home
    }

    func install(_ fixture: String, as name: String, in dir: URL, modified: Double) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.copyItem(at: Self.dir.appendingPathComponent(fixture), to: dest)
        try FileManager.default.setAttributes([.modificationDate: Self.t0 + modified], ofItemAtPath: dest.path)
    }

    func testProviderItemsSeatsSubagentsAndDesktop() throws {
        let home = try makeHome()
        let proj = home.appendingPathComponent(".claude-danvers/projects/-tmp-visor-fixture-widget")
        try install("rule2-needs-input.jsonl", as: "aaaa.jsonl", in: proj, modified: 10)
        try install("rule5-end-turn.jsonl", as: "rule5-end-turn.jsonl", in: proj, modified: 21)
        try install("subagent.jsonl", as: "agent-1.jsonl", in: proj.appendingPathComponent("aaaa/subagents"), modified: 5)
        try install("rule1-done.jsonl", as: "old.jsonl", in: home.appendingPathComponent(".claude/projects/-x"), modified: -7 * 3600)
        let desk = home.appendingPathComponent("Library/Application Support/Claude/claude-code-sessions/u1/u2")
        try install("local_session.json", as: "local_session.json", in: desk, modified: 30)
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".claude-empty"), withIntermediateDirectories: true)

        let clock = Clock()
        let p = ClaudeCodeProvider(home: home, env: [:], now: { clock.t })
        XCTAssertEqual(p.roots().map(\.lastPathComponent), [".claude", ".claude-danvers"], "a root needs projects/")
        p.rescan()
        let items = Dictionary(uniqueKeysWithValues: p.items().map { ($0.id, $0) })
        XCTAssertEqual(Set(items.keys), ["aaaa", "rule5-end-turn", "agent-1"], "transcripts older than 6 hours give no item")

        let a = try XCTUnwrap(items["aaaa"])
        XCTAssertEqual(a.state, .needsInput)
        XCTAssertEqual(a.kind, "session")
        XCTAssertEqual(a.meta?["seat"], .string("danvers"))
        XCTAssertEqual(a.title, "Spin the widget")
        XCTAssertEqual(a.cwd, "/tmp/visor-fixture/widget")
        XCTAssertEqual(a.project, "widget")
        XCTAssertEqual(a.branch, "main")
        XCTAssertEqual(a.model, "claude-test-1")
        XCTAssertEqual(a.source, "claude-code")

        let sub = try XCTUnwrap(items["agent-1"])
        XCTAssertEqual(sub.kind, "subagent")
        XCTAssertEqual(sub.parent, "aaaa")
        XCTAssertEqual(sub.title, "widget", "a subagent has no title of its own, so it takes its folder's name")
        XCTAssertFalse(ActivityFilter().keeps(sub))

        let d = try XCTUnwrap(items["rule5-end-turn"])
        XCTAssertEqual(d.title, "Widget in the app")
        XCTAssertEqual(d.tool, "claude-desktop")
        XCTAssertEqual(d.platform, "desktop")
        XCTAssertEqual(d.url, "claude://code/continue?session=local_x&source=visor")
        XCTAssertEqual(d.state, .needsInput, "the app lists a blocked summary under Needs input")
        XCTAssertEqual(d.reason, "question")
        XCTAssertTrue(d.unread, "the turn ended after the session was last focused")
        XCTAssertEqual(d.detail, "Needs a signing key")
        XCTAssertEqual(d.ask, "Add the key to the keychain")
        XCTAssertEqual(d.summary, ["Made the widget spin."])
        XCTAssertEqual(d.startedAt, Date(timeIntervalSince1970: 1796472000))
    }

    func testHookHoldsUntilANewerUserRecord() throws {
        let home = try makeHome()
        let proj = home.appendingPathComponent(".claude/projects/-w")
        try install("rule5-end-turn.jsonl", as: "s1.jsonl", in: proj, modified: 21)
        let clock = Clock()
        let p = ClaudeCodeProvider(home: home, env: [:], now: { clock.t })
        p.rescan()
        XCTAssertEqual(p.items().first?.state, .waiting)
        p.applyHook(sessionID: "s1", state: .needsInput, detail: nil, ask: "Allow Bash", cwd: nil, transcriptPath: nil)
        XCTAssertEqual(p.items().first?.state, .needsInput)
        XCTAssertEqual(p.items().first?.ask, "Allow Bash")

        // The user types again: a user record newer than the hook releases it.
        clock.t = Self.t0 + 100
        let h = try FileHandle(forWritingTo: proj.appendingPathComponent("s1.jsonl"))
        h.seekToEndOfFile()
        h.write(Data(#"{"type":"user","timestamp":"2026-12-05T12:01:30.000Z","message":{"role":"user","content":"again"}}"#.utf8 + [0x0A]))
        try h.close()
        try FileManager.default.setAttributes([.modificationDate: Self.t0 + 90], ofItemAtPath: proj.appendingPathComponent("s1.jsonl").path)
        p.rescan()
        XCTAssertEqual(p.items().first?.state, .running)

        p.applyHook(sessionID: "fresh", state: .running, detail: nil, ask: nil, cwd: "/tmp/new-thing", transcriptPath: nil)
        XCTAssertEqual(p.items().first { $0.id == "fresh" }?.title, "new-thing", "a hook alone makes an item")
    }

    /// FSEvents end to end: a line appended to a transcript shows within a couple of seconds.
    func testWatcherSeesAppends() throws {
        let home = try makeHome()
        let proj = home.appendingPathComponent(".claude/projects/-live")
        try FileManager.default.createDirectory(at: proj, withIntermediateDirectories: true)
        let store = ActivityStore(origin: "m")
        let p = ClaudeCodeProvider(home: home, env: [:])
        let host = ProviderHost(store: store, providers: [p])
        host.start()
        defer { host.stop() }
        XCTAssertEqual(store.status(of: "claude-code")?.health, .ok)
        let f = proj.appendingPathComponent("live-1.jsonl")
        let iso = ISO8601DateFormatter().string(from: Date())
        try Data(#"{"type":"user","timestamp":"\#(iso)","cwd":"/tmp/live","message":{"role":"user","content":"go"}}"#.utf8 + [0x0A]).write(to: f)
        XCTAssertTrue(eventually(5) { store.visible().first?.state == .running }, "\(store.visible())")
        let h = try FileHandle(forWritingTo: f)
        h.seekToEndOfFile()
        h.write(Data(#"{"type":"assistant","timestamp":"\#(iso)","message":{"role":"assistant","stop_reason":"end_turn","content":[{"type":"text","text":"ok"}]}}"#.utf8 + [0x0A]))
        try h.close()
        XCTAssertTrue(eventually(5) { store.visible().first?.state == .waiting }, "\(store.visible().map(\.state))")
    }

    func testProbeAbsentThenInstalled() throws {
        let home = try makeHome()
        let store = ActivityStore(origin: "m")
        let host = ProviderHost(store: store, providers: [ClaudeCodeProvider(home: home, env: [:])])
        host.start()
        defer { host.stop() }
        XCTAssertEqual(store.status(of: "claude-code")?.health, .absent)
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".claude/projects"), withIntermediateDirectories: true)
        XCTAssertTrue(eventually(5) { store.status(of: "claude-code")?.health == .ok }, "re-probed when ~ changed")

        let off = ActivityStore()
        ProviderHost(store: off, providers: [ClaudeCodeProvider(home: home, env: [:])], disabled: ["claude-code"]).start()
        XCTAssertEqual(off.status(of: "claude-code")?.health, .disabled)
    }

    func testTransitionTimerFires() {
        let q = DispatchQueue(label: "t")
        let timers = TransitionTimers(queue: q)
        final class Flag: @unchecked Sendable { var fired = false }
        let flag = Flag()
        q.sync { timers.set("k", at: Date().addingTimeInterval(0.1)) { flag.fired = true } }
        XCTAssertTrue(eventually(2) { q.sync { flag.fired } })
        q.sync { timers.set("k", at: Date().addingTimeInterval(0.1)) { XCTFail("cancelled") }; timers.set("k", at: nil) {} }
        Thread.sleep(forTimeInterval: 0.3)
    }

    func testConfigRootsAndIdleAfter() throws {
        let json = #"{"idle_after": 60, "providers": {"claude-code": {"roots": ["/tmp/a", "~/.seat-*"]}, "disabled": ["codex"]}}"#
        let c = try JSONDecoder().decode(VisorConfig.self, from: Data(json.utf8))
        let p = ClaudeCodeProvider(config: c)
        XCTAssertEqual(p.patterns, ["/tmp/a", "~/.seat-*"])
        XCTAssertEqual(p.idleAfter, 60)
        XCTAssertEqual(c.providers.disabled, ["codex"])
        XCTAssertFalse(VisorConfig.offline(listen: .init()).providers.auto)
    }
}
