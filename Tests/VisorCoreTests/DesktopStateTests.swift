import XCTest
@testable import VisorCore

/// The 4.3 desktop table, one synthetic `local_*.json` per row (Fixtures/claude-code/desktop).
final class DesktopStateTests: XCTestCase {
    static let dir = ClaudeCodeProviderTests.dir.appendingPathComponent("desktop")
    static let t0 = ClaudeCodeProviderTests.t0

    func session(_ name: String) throws -> DesktopSession {
        try XCTUnwrap(DesktopSession(try Data(contentsOf: Self.dir.appendingPathComponent(name + ".json"))))
    }

    /// The transcript's view: a finished turn (rule 5), or a fixture's rule.
    func base(_ fixture: String = "rule5-end-turn.jsonl", modified: Double = 21, now: Double = 60) throws -> ClaudeCodeProvider.Inference {
        var s = TranscriptSummary()
        s.read(try Data(contentsOf: ClaudeCodeProviderTests.dir.appendingPathComponent(fixture)))
        return ClaudeCodeProvider.infer(s, modified: Self.t0 + modified, now: Self.t0 + now)
    }

    func resolve(_ name: String, base b: ClaudeCodeProvider.Inference? = nil, pending: String? = nil,
                 modified: Double = 21, now: Double = 60, appRunning: Bool = true) throws -> DesktopSession.Resolved? {
        try session(name).resolve(base: b ?? base(), pending: pending, modified: Self.t0 + modified,
                                  now: Self.t0 + now, idleAfter: 900, appRunning: appRunning)
    }

    func check(_ name: String, _ state: ActivityItem.State, _ reason: String?, ask: String? = nil,
               base b: ClaudeCodeProvider.Inference? = nil, pending: String? = nil, now: Double = 60,
               appRunning: Bool = true, file: StaticString = #filePath, line: UInt = #line) throws {
        let r = try XCTUnwrap(resolve(name, base: b, pending: pending, now: now, appRunning: appRunning), file: file, line: line)
        XCTAssertEqual(r.state, state, name, file: file, line: line)
        XCTAssertEqual(r.reason, reason, name, file: file, line: line)
        if let ask { XCTAssertEqual(r.ask, ask, name, file: file, line: line) }
        if state != .needsInput { XCTAssertNil(r.ask, name, file: file, line: line) }
    }

    func testRow1PermissionCard() throws {
        try check("permission", .needsInput, "permission", ask: "Waiting on permission: Bash",
                  base: base("rule3-running-tool.jsonl", modified: 14), pending: "Bash")
    }

    func testRow1OpenQuestionFromTheTranscript() throws {
        let q = try base("rule2-needs-input.jsonl", modified: 10, now: 60)
        try check("open-turn", .needsInput, "question", ask: "Clockwise or counter-clockwise?", base: q, pending: "AskUserQuestion")
    }

    func testRow2OpenTurnRuns() throws {
        try check("open-turn", .running, nil)
        let r = try XCTUnwrap(resolve("open-turn"))
        XCTAssertEqual(r.since, Self.t0 + 10)
    }

    func testRow2OpenTurnGoesStale() throws {
        try check("open-turn", .idle, nil, now: 7 * 3600)
    }

    func testRow2OpenTurnAtTheEdgeRuns() throws {
        let s = try session("open-turn")
        XCTAssertEqual(s.turnOpenAt, s.lastTurnEdgeAt, "the fixture opens its turn at the last edge")
        try check("open-turn", .running, nil)
    }

    func testRow2IgnoresTurnOpenWhileTheAppIsNotRunning() throws {
        try check("open-turn", .waiting, nil, appRunning: false)
        let running = try base("rule7-user-prompt.jsonl", modified: 55, now: 60)
        let r = try XCTUnwrap(resolve("open-turn", base: running, modified: 55, appRunning: false))
        XCTAssertEqual(r.state, .running, "the transcript alone still shows a running turn")
    }

    func testRow2ClosedTurnDoesNotRun() throws {
        try check("closed-turn", .waiting, nil)
    }

    func testRow2FreshTranscriptRuns() throws {
        let running = try base("rule7-user-prompt.jsonl", modified: 55, now: 60)
        XCTAssertEqual(running.state, .running)
        let r = try XCTUnwrap(resolve("completed", base: running, modified: 55))
        XCTAssertEqual(r.state, .running)
    }

    func testRow3FailedTurnBlocks() throws {
        try check("failed", .blocked, "error")
        XCTAssertEqual(try resolve("failed")?.detail, "API error")
    }

    func testRow3FailedSummaryLapsesAfterAWeek() throws {
        try check("failed", .blocked, "error", now: 6 * 86400)
        try check("failed", .idle, nil, now: 8 * 86400)
    }

    func testRow3RecentErrorBlocksForAWeek() throws {
        try check("error", .blocked, "error")
        try check("error", .idle, nil, now: 8 * 86400)
    }

    func testRow4BlockedAndNeedInputNeedInput() throws {
        try check("blocked", .needsInput, "question", ask: "Add the key to the keychain")
        try check("need-input", .needsInput, "question", ask: "Pick a name")
    }

    func testAskFallsBackToDetailThenWrapUp() throws {
        try check("blocked-detail", .needsInput, "question", ask: "Needs a token")
        try check("wrap-empty-needs-user", .needsInput, "question", ask: "Ready to ship.")
    }

    func testRow5ReviewReadyWaitsForReview() throws {
        try check("review-ready", .waiting, "review")
        try check("review-ready", .idle, nil, now: 1000)
    }

    func testRow6TurnOverWaitsThenIdles() throws {
        try check("completed", .waiting, nil)
        try check("no-summary", .waiting, nil)
        try check("completed", .idle, nil, now: 1000)
    }

    func testRow7ArchivedDrops() throws {
        XCTAssertNil(try resolve("archived"))
    }

    func testWrapUpPrecedence() throws {
        try check("wrap-needs-user", .needsInput, "question", ask: "Merge it")
        try check("wrap-review", .waiting, "review")
        try check("wrap-failed", .blocked, "error")
        XCTAssertEqual(try session("wrap-needs-user").wrapUp, "Made it spin.")
    }

    func testEffectiveSummaryMatchesTheApp() {
        let e = DesktopSession.effectiveSummary
        XCTAssertEqual(e(["status_category": "need_input", "needs_action": "a"], nil).category, "need_input")
        XCTAssertEqual(e(["status_category": "need_input", "needs_action": "a"], ["description": "d"]).category, "review_ready")
        XCTAssertNil(e(["status_category": "need_input", "needs_action": "a"], ["description": "d"]).needsAction)
        XCTAssertEqual(e(nil, ["needsUser": ""]).category, "blocked", "an empty needsUser still blocks, as in the app")
        XCTAssertEqual(e(["status_category": "failed", "needs_action": "r"], ["needsUser": "u"]).needsAction, "u")
        XCTAssertEqual(e(["status_category": "failed", "needs_action": "r"], ["description": "d"]).needsAction, "r")
    }

    func testUnread() throws {
        XCTAssertTrue(try session("completed").unread, "turn edge after last focus")
        XCTAssertFalse(try session("review-ready").unread, "focused after the turn edge")
        XCTAssertFalse(try session("permission").unread)
        XCTAssertTrue(try session("wrap-empty-needs-user").unread, "no lastFocusedAt counts as 0")
    }

    func testUnreadEncodesOnlyWhenTrue() throws {
        var item = ActivityItem(id: "x", source: "claude-code", title: "t", state: .waiting, updatedAt: Self.t0)
        let plain = String(decoding: try VisorJSON.v1Encoder.encode(item), as: UTF8.self)
        XCTAssertFalse(plain.contains("unread"))
        item.unread = true
        let data = try VisorJSON.v1Encoder.encode(item)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("\"unread\":true"))
        XCTAssertTrue(try VisorJSON.decoder.decode(ActivityItem.self, from: data).unread)
        let odd = Data(#"{"id":"x","title":"t","state":"waiting","unread":"yes"}"#.utf8)
        XCTAssertFalse(try VisorJSON.decoder.decode(ActivityItem.self, from: odd).unread, "a non-boolean is ignored")
    }

    func testOldSessionNeedingInputIsListed() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("visor-home-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: home) }
        let proj = home.appendingPathComponent(".claude/projects/-tmp-visor-fixture-widget")
        let desk = home.appendingPathComponent("Library/Application Support/Claude/claude-code-sessions/u1/u2")
        for (dir, src, dst) in [(proj, ClaudeCodeProviderTests.dir.appendingPathComponent("rule5-end-turn.jsonl"), "blocked.jsonl"),
                                (proj, ClaudeCodeProviderTests.dir.appendingPathComponent("rule5-end-turn.jsonl"), "completed.jsonl"),
                                (desk, Self.dir.appendingPathComponent("blocked.json"), "local_blocked.json"),
                                (desk, Self.dir.appendingPathComponent("completed.json"), "local_completed.json")] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let d = dir.appendingPathComponent(dst)
            try FileManager.default.copyItem(at: src, to: d)
            try FileManager.default.setAttributes([.modificationDate: Self.t0 + 21], ofItemAtPath: d.path)
        }
        let p = ClaudeCodeProvider(home: home, env: [:], now: { Self.t0 + 2 * 86400 })
        p.rescan()
        let items = Dictionary(uniqueKeysWithValues: p.items().map { ($0.id, $0) })
        XCTAssertEqual(Set(items.keys), ["blocked"], "a two-day-old session stays only while it needs input")
        XCTAssertEqual(items["blocked"]?.state, .needsInput)
        XCTAssertEqual(items["blocked"]?.tool, "claude-desktop")
        let ttl = try XCTUnwrap(items["blocked"]?.ttl, "a ttl past the store's six-hour default")
        XCTAssertGreaterThan(ttl, 2 * 86400 - 21)
    }
}
