import XCTest
@testable import VisorCore

final class NoticeLedgerTests: XCTestCase {
    func chat(_ state: ActivityItem.State, reason: String? = nil, ask: String? = nil, unread: Bool = false) -> ActivityItem {
        var i = ActivityItem(id: "a", source: "claude-code", title: "Chat", project: "visor", state: state)
        i.kind = "session"; i.reason = reason; i.ask = ask; i.unread = unread
        return i
    }

    func ledger(_ item: ActivityItem, _ change: ChatNotice.Change) -> NoticeLedger {
        var l = NoticeLedger()
        l.post(ChatNotice(item: item, change: change))
        return l
    }

    func testAnAskClearsOnceAnswered() {
        for next in [ActivityItem.State.running, .waiting, .done, .failed, .idle, .blocked] {
            var l = ledger(chat(.needsInput, ask: "Run it?"), .input)
            XCTAssertEqual(l.sync([chat(next)]).cleared, [chat(next).key], next.rawValue)
            XCTAssertTrue(l.keys.isEmpty)
            // Only once.
            XCTAssertEqual(l.sync([chat(next)]).cleared, [])
        }
    }

    func testAnAskStaysWhileAsking() {
        var l = ledger(chat(.needsInput), .input)
        XCTAssertEqual(l.sync([chat(.needsInput)]).cleared, [])
        XCTAssertEqual(l.sync([chat(.userAction)]).cleared, [])
    }

    func testANewQuestionReplacesTheOldOnce() {
        var l = ledger(chat(.needsInput, ask: "Run it?"), .input)
        let next = chat(.needsInput, ask: "Delete it?")
        let out = l.sync([next])
        XCTAssertEqual(out.cleared, [])
        XCTAssertEqual(out.changed.map(\.body), ["Delete it?"])
        XCTAssertEqual(l.sync([next]).changed, [])
    }

    func testADoneClearsWhenWorkStartsAgainButNotWhenItGoesIdle() {
        var l = ledger(chat(.waiting), .done)
        XCTAssertEqual(l.sync([chat(.idle)]).cleared, [])
        XCTAssertEqual(l.sync([chat(.running)]).cleared.count, 1)
        for next in [ActivityItem.State.needsInput, .failed, .queued] {
            var l = ledger(chat(.waiting), .done)
            XCTAssertEqual(l.sync([chat(next)]).cleared.count, 1, next.rawValue)
        }
    }

    func testADoneClearsWhenRead() {
        // The unread mark can come an update after the state.
        var l = ledger(chat(.waiting), .done)
        XCTAssertEqual(l.sync([chat(.waiting, unread: true)]).cleared, [])
        XCTAssertEqual(l.sync([chat(.waiting)]).cleared.count, 1)
    }

    func testAnItemThatIsGoneClears() {
        var l = ledger(chat(.needsInput), .input)
        XCTAssertEqual(l.sync([]).cleared.count, 1)
    }

    func testWords() {
        var ask = chat(.needsInput, reason: "permission", ask: "Run the tests?")
        ask.tool = "claude-desktop"
        var n = ChatNotice(item: ask, change: .input)
        XCTAssertEqual(n.subtitle(elsewhere: "Studio"), "Claude desktop on Studio · visor · Needs permission")
        XCTAssertEqual(n.body, "Run the tests?")
        XCTAssertEqual(n.look.symbol, "lock")
        XCTAssertEqual(n.look.tone, .amber)

        n = ChatNotice(item: { var i = chat(.waiting); i.summary = ["Fixed the login", "All tests pass"]; return i }(), change: .done)
        XCTAssertEqual(n.subtitle(), "visor")
        XCTAssertEqual(n.body, "Fixed the login\nAll tests pass")
        XCTAssertEqual(n.look.symbol, "checkmark")
        n.item.isPrivate = true
        XCTAssertEqual(n.body, "Done")
    }
}
