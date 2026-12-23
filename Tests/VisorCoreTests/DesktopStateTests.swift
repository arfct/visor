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
    }

    func testRow5ReviewReadyDoesNotDecay() throws {
        try check("review-ready", .waiting, "review", now: 1000)
        try check("review-ready", .waiting, "review", now: 5 * 3600)
        try check("wrap-review", .waiting, "review", now: 1000)
        XCTAssertEqual(try resolve("review-ready", now: 1000)?.since, Self.t0 + 20)
    }

    func testReadSummariesIdleAsInTheSidebar() throws {
        for n in ["blocked", "need-input", "review-ready", "wrap-needs-user", "wrap-review"] {
            var s = try session(n)
            s.lastFocusedAt = Self.t0 + 30
            let r = try XCTUnwrap(s.resolve(base: base(), pending: nil, modified: Self.t0 + 21, now: Self.t0 + 1000, idleAfter: 900))
            XCTAssertEqual(r.state, .idle, n)
            XCTAssertNil(r.ask, n)
        }
    }

    func testReadPermissionCardStillAsks() throws {
        XCTAssertFalse(try session("permission").unread)
        try check("permission", .needsInput, "permission", base: base("rule3-running-tool.jsonl", modified: 14), pending: "Bash")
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
        XCTAssertFalse(try session("failed").unread, "focused after the turn edge")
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

    /// Items from a provider over a home holding the named desktop fixtures, each with a copy
    /// of a transcript: a finished turn written at t0 + 21, or for `permission` an open Bash
    /// call written at t0 + 14.
    func listed(_ names: [String], at now: TimeInterval) throws -> [String: ActivityItem] {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("visor-home-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: home) }
        let proj = home.appendingPathComponent(".claude/projects/-tmp-visor-fixture-widget")
        let desk = home.appendingPathComponent("Library/Application Support/Claude/claude-code-sessions/u1/u2")
        for dir in [proj, desk] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        for n in names {
            let tr = n == "permission" ? "rule3-running-tool.jsonl" : "rule5-end-turn.jsonl"
            let written: TimeInterval = n == "permission" ? 14 : 21
            let files: [(URL, URL, TimeInterval)] = [
                (ClaudeCodeProviderTests.dir.appendingPathComponent(tr), proj.appendingPathComponent(n + ".jsonl"), written),
                (Self.dir.appendingPathComponent(n + ".json"), desk.appendingPathComponent("local_\(n).json"), 21)]
            for (src, dst, m) in files {
                try FileManager.default.copyItem(at: src, to: dst)
                try FileManager.default.setAttributes([.modificationDate: Self.t0 + m], ofItemAtPath: dst.path)
            }
        }
        let p = ClaudeCodeProvider(home: home, env: [:], now: { Self.t0 + now })
        p.rescan()
        return Dictionary(uniqueKeysWithValues: p.items().map { ($0.id, $0) })
    }

    /// Opening a session in the app rewrites both files without a turn.
    func testOpeningAnOldSessionDoesNotListItAgain() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("visor-home-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: home) }
        let proj = home.appendingPathComponent(".claude/projects/-w")
        let desk = home.appendingPathComponent("Library/Application Support/Claude/claude-code-sessions/u1/u2")
        for dir in [proj, desk] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        let opened = Self.t0 + 2 * 86400
        let transcript = proj.appendingPathComponent("blocked.jsonl")
        try FileManager.default.copyItem(at: ClaudeCodeProviderTests.dir.appendingPathComponent("rule5-end-turn.jsonl"), to: transcript)
        try FileManager.default.setAttributes([.modificationDate: opened], ofItemAtPath: transcript.path)
        var o = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: Self.dir.appendingPathComponent("blocked.json"))) as? [String: Any])
        o["lastFocusedAt"] = opened.timeIntervalSince1970 * 1000
        o["lastActivityAt"] = opened.timeIntervalSince1970 * 1000
        try JSONSerialization.data(withJSONObject: o).write(to: desk.appendingPathComponent("local_blocked.json"))
        let p = ClaudeCodeProvider(home: home, env: [:], now: { opened + 60 })
        p.rescan()
        XCTAssertEqual(p.items().map(\.id), [])
    }

    static let all = ["blocked", "completed", "review-ready", "failed", "permission"]

    func testOldSessionNeedingInputIsListed() throws {
        let items = try listed(Self.all, at: 2 * 86400)
        XCTAssertEqual(Set(items.keys), ["blocked", "permission"], "a two-day-old session stays only while it needs input")
        XCTAssertEqual(items["blocked"]?.state, .needsInput)
        XCTAssertEqual(items["blocked"]?.reason, "question")
        XCTAssertEqual(items["blocked"]?.tool, "claude-desktop")
        XCTAssertEqual(items["permission"]?.state, .needsInput)
        XCTAssertEqual(items["permission"]?.reason, "permission")
    }

    func testNeedsInputTTLEndsAWeekAfterLastActivity() throws {
        for now: TimeInterval in [60, 2 * 86400] {
            let items = try listed(Self.all, at: now)
            XCTAssertEqual(items["blocked"]?.ttl, 7 * 86400, "updated_at is the turn's end, t0 + 20")
            XCTAssertEqual(items["permission"]?.ttl, 7 * 86400, "rule 1 too")
            for id in ["completed", "review-ready", "failed"] { XCTAssertNil(items[id]?.ttl, id) }
        }
        let s = try session("blocked")
        XCTAssertEqual(s.needsInputTTL(modified: Self.t0, updatedAt: Self.t0 + 7 * 86400), 6 * 3600,
                       "never shorter than the six hours every desktop session gets")
    }

    func testNeedsInputGoesAfterAWeek() throws {
        XCTAssertEqual(Set(try listed(Self.all, at: 7 * 86400 - 60).keys), ["blocked", "permission"])
        XCTAssertEqual(try listed(Self.all, at: 7 * 86400 + 60).count, 0)
    }

    func testOtherDesktopSessionsGoAfterSixHours() throws {
        let early = try listed(Self.all, at: 6 * 3600 - 60)
        XCTAssertEqual(Set(early.keys), Set(Self.all))
        XCTAssertEqual(early["review-ready"]?.state, .waiting)
        XCTAssertEqual(early["review-ready"]?.reason, "review")
        XCTAssertEqual(early["completed"]?.state, .idle)
        XCTAssertEqual(early["failed"]?.state, .blocked)
        XCTAssertEqual(Set(try listed(Self.all, at: 6 * 3600 + 60).keys), ["blocked", "permission"])
    }

    func testAppURLOpensTheSession() {
        func url(_ id: String?) -> String {
            var o: [String: Any] = ["cliSessionId": "c"]
            if let id { o["sessionId"] = id }
            return DesktopSession(try! JSONSerialization.data(withJSONObject: o))!.appURL
        }
        XCTAssertEqual(url("local_76010f90-d360-407e-8354-57b73a255c7c"),
                       "claude://code/continue?session=local_76010f90-d360-407e-8354-57b73a255c7c&source=visor")
        XCTAssertEqual(url(nil), "claude://", "no id opens the app")
        XCTAssertEqual(url("cse_abc"), "claude://", "the app takes only local_ ids on this link")
        XCTAssertEqual(url("local_a&b=c"), "claude://")
    }
}

