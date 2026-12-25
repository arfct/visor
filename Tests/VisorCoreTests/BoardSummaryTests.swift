import XCTest
@testable import VisorCore

final class BoardSummaryTests: XCTestCase {
    private let t = Date(timeIntervalSince1970: 1_798_225_200)

    private func item(_ id: String, _ s: ActivityItem.State, reason: String? = nil, ago: TimeInterval = 0) -> ActivityItem {
        var i = ActivityItem(id: id, source: "s", title: "Title \(id)", state: s, updatedAt: t.addingTimeInterval(-ago))
        i.reason = reason
        i.stateSince = t
        return i
    }

    func testCountsLightsAndLead() {
        var ask = item("ask", .needsInput, reason: "question", ago: 90)
        ask.ask = "Which one?"
        let b = BoardSummary([item("a", .running), item("b", .running), item("c", .queued), item("d", .idle), ask])
        XCTAssertEqual(b.working, 3)
        XCTAssertEqual(b.needs, 1)
        XCTAssertEqual(b.lights, ["amber", "white", "white", "green"])
        XCTAssertEqual(b.beats, ["attention", "working", "working", "faint"])
        XCTAssertEqual(b.leds.map(\.led), [StateLook.flashing, StateLook.marquee, StateLook.marquee, .steady(brightness: 0.4)])
        XCTAssertEqual(b.title, "Title ask")
        XCTAssertEqual(b.line, "Which one?")
        XCTAssertEqual(b.symbol, "questionmark")
        XCTAssertEqual(b.since, 1_798_225_200)
        XCTAssertEqual(b.headline, "1 needs you")
    }

    func testPrivateItemKeepsItsWords() throws {
        var p = item("p", .needsInput, reason: "permission")
        p.isPrivate = true; p.ask = "Salary band?"; p.detail = "offer.md"
        let json = String(decoding: try JSONEncoder().encode(BoardSummary([p])), as: UTF8.self)
        XCTAssertTrue(json.contains("Private session"))
        XCTAssertTrue(json.contains("Needs permission"))
        for word in ["Salary", "offer", "Title p"] { XCTAssertFalse(json.contains(word), word) }
    }

    func testTheNewestStateLeads() {
        var old = item("old", .running), new = item("new", .running, ago: 60)
        old.stateSince = t.addingTimeInterval(-600)
        new.stateSince = t.addingTimeInterval(-60)
        XCTAssertEqual(BoardSummary([old, new]).title, "Title new")
    }

    func testQuietBoardAndLimits() {
        XCTAssertTrue(BoardSummary([item("d", .idle), item("e", .waiting)]).isQuiet)
        XCTAssertNil(BoardSummary([]).title)
        XCTAssertEqual(BoardSummary((0..<40).map { item("\($0)", .running) }).lights.count, BoardSummary.maxLights)
        var long = item("l", .running)
        long.title = String(repeating: "x", count: 200)
        XCTAssertEqual(BoardSummary([long]).title?.count, BoardSummary.maxText)
    }

    /// The push contract's example, as the relay sends it.
    func testDecodesThePushedState() throws {
        let json = #"{"working": 3, "needs": 1, "lights": ["amber", "white"], "title": "Fix it", "line": null, "tone": "amber", "symbol": "ellipsis.bubble", "since": 1798225200}"#
        let b = try JSONDecoder().decode(BoardSummary.self, from: Data(json.utf8))
        XCTAssertEqual(b.lightTones, [.amber, .white])
        XCTAssertEqual(b.since, 1_798_225_200)
        XCTAssertEqual(b.leds.map(\.led), [.steady(brightness: 1), StateLook.marquee], "without beats")
    }

    /// The relay names an LED for every lit state; the names must read back as the same LED.
    func testEveryLitStatesBeatReadsBack() {
        for (state, look) in StateLook.byState {
            XCTAssertEqual(look.led.name.flatMap(StateLook.LED.init(name:)), look.led.isLit ? look.led : nil, state.rawValue)
        }
    }
}
