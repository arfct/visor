import XCTest
@testable import VisorCore

final class ActivitySplitTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_000_000)

    private func item(_ id: String, _ state: ActivityItem.State, ago: TimeInterval) -> ActivityItem {
        ActivityItem(id: id, source: "s", title: id, state: state, updatedAt: now.addingTimeInterval(-ago))
    }

    func testOnlyIdleRowsOverAnHourOldMove() {
        let split = ActivitySplit([item("old", .idle, ago: 3601), item("hour", .idle, ago: 3600), item("new", .idle, ago: 60)], now: now)
        XCTAssertEqual(split.current.map(\.id), ["hour", "new"])
        XCTAssertEqual(split.older.map(\.id), ["old"])
    }

    func testActiveAndFailedRowsStayAtAnyAge() {
        let states = ActivityItem.State.allCases
        let split = ActivitySplit(states.map { item($0.rawValue, $0, ago: 7200) }, now: now)
        XCTAssertEqual(split.current.map(\.state), [.userAction, .needsInput, .blocked, .running, .queued, .waiting, .failed])
        XCTAssertEqual(split.older.map(\.state), [.cancelled, .done, .idle])
    }

    func testUnreadAndPinnedRowsStay() {
        var unread = item("unread", .idle, ago: 7200), pinned = item("pinned", .idle, ago: 7200)
        unread.unread = true
        pinned.pinned = true
        XCTAssertTrue(ActivitySplit([unread, pinned], now: now).older.isEmpty)
    }

    func testEachPartKeepsItsOrder() {
        let split = ActivitySplit([item("a", .idle, ago: 9000), item("b", .running, ago: 1), item("c", .idle, ago: 4000), item("d", .idle, ago: 2)], now: now)
        XCTAssertEqual(split.current.map(\.id), ["b", "d"])
        XCTAssertEqual(split.older.map(\.id), ["a", "c"])
    }
}
