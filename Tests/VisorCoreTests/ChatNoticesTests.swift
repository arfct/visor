import XCTest
@testable import VisorCore

final class ChatNoticesTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func chat(_ id: String, _ state: ActivityItem.State, kind: String? = "session", reason: String? = nil,
              ask: String? = nil, at t: Date? = nil) -> ActivityItem {
        var i = ActivityItem(id: id, source: "claude-code", title: "Chat \(id)", state: state, updatedAt: t ?? t0)
        i.kind = kind; i.reason = reason; i.ask = ask
        return i
    }

    func testTheFirstLookOnlyRecords() {
        let n = ChatNotices(now: { self.t0 })
        XCTAssertEqual(n.changes(in: [chat("a", .needsInput), chat("b", .waiting)]), [])
        XCTAssertEqual(n.changes(in: [chat("a", .needsInput), chat("b", .waiting)]), [])
    }

    func testAFinishedTurnIsDone() {
        let n = ChatNotices(now: { self.t0 })
        _ = n.changes(in: [chat("a", .running), chat("b", .queued)])
        let out = n.changes(in: [chat("a", .waiting), chat("b", .done)])
        XCTAssertEqual(out.map(\.change), [.done, .done])
        XCTAssertEqual(out.map(\.line), ["Done", "Ended"])
    }

    func testAnInterruptedTurnOrAnIdleSessionSaysNothing() {
        let n = ChatNotices(now: { self.t0 })
        _ = n.changes(in: [chat("a", .running), chat("b", .waiting)])
        XCTAssertEqual(n.changes(in: [chat("a", .waiting, reason: "interrupted"), chat("b", .idle)]), [])
    }

    func testAskingIsInputOnceWithTheQuestion() {
        let n = ChatNotices(now: { self.t0 })
        _ = n.changes(in: [chat("a", .running), chat("b", .waiting)])
        let out = n.changes(in: [chat("a", .needsInput, reason: "permission", ask: "Run the tests?"), chat("b", .userAction)])
        XCTAssertEqual(out.map(\.change), [.input, .input])
        XCTAssertEqual(out.map(\.line), ["Run the tests?", "Needs input"])
        // Moving between the two asking states, or staying, is not a new ask.
        XCTAssertEqual(n.changes(in: [chat("a", .userAction), chat("b", .userAction)]), [])
    }

    func testAPrivateChatKeepsItsQuestion() {
        let n = ChatNotices(now: { self.t0 })
        _ = n.changes(in: [chat("a", .running)])
        var a = chat("a", .needsInput, ask: "Delete the branch?")
        a.isPrivate = true
        XCTAssertEqual(n.changes(in: [a]).map(\.line), ["Needs input"])
    }

    func testOnlyChatsCount() {
        let n = ChatNotices(now: { self.t0 })
        var ci = chat("ci", .running, kind: nil); ci.source = "ci"
        let before = [chat("sub", .running, kind: "subagent"), chat("run", .running, kind: "run"), ci,
                      chat("board", .running, kind: nil), chat("conv", .running, kind: "conversation")]
        _ = n.changes(in: before)
        let after = before.map { i -> ActivityItem in var i = i; i.state = .waiting; return i }
        XCTAssertEqual(n.changes(in: after).map(\.item.id), ["board", "conv"])
    }

    func testANewItemCountsOnlyWhenFresh() {
        let n = ChatNotices(now: { self.t0 })
        _ = n.changes(in: [])
        let old = chat("old", .needsInput, at: t0.addingTimeInterval(-ChatNotices.freshFor - 1))
        let new = chat("new", .needsInput, at: t0.addingTimeInterval(-5))
        XCTAssertEqual(n.changes(in: [old, new]).map(\.item.id), ["new"])
    }

    func testAChatThatLeavesAndComesBackStartsOver() {
        let n = ChatNotices(now: { self.t0 })
        _ = n.changes(in: [chat("a", .running)])
        _ = n.changes(in: [])
        // Back without its old state: a turn's end isn't known, so only an ask would count.
        XCTAssertEqual(n.changes(in: [chat("a", .waiting)]), [])
    }
}
