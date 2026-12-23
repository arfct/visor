import XCTest
@testable import VisorCore

final class NotchIndicatedItemsTests: XCTestCase {
    private func item(_ id: String, _ state: ActivityItem.State, unread: Bool = false, source: String = "test") -> ActivityItem {
        var item = ActivityItem(id: id, source: source, title: id, state: state)
        item.unread = unread
        return item
    }

    func testIndicatedItemsRespectOrderAndActualStripCapacity() {
        let sorted = [item("idle", .idle), item("unread", .done, unread: true), item("blocked", .blocked),
                      item("running", .running), item("queued", .queued)]
        let layout = NotchLEDLayout.single
        XCTAssertEqual(layout.indicatedItems(in: sorted, flatWidth: 42).map(\.id), ["unread", "blocked", "running"])
        XCTAssertTrue(layout.indicatedItems(in: sorted, flatWidth: 13).isEmpty)
        XCTAssertTrue(layout.indicatedItems(in: [], flatWidth: 185).isEmpty)
    }

    func testIndicatedItemsAreNotDuplicatedAndFiltersStillApplyToTheRest() {
        let sorted = [item("ci", .running, source: "ci"), item("read", .done), item("idle", .idle),
                      item("running", .running), item("queued", .queued)]
        let indicated = NotchLEDLayout.single.indicatedItems(in: sorted, flatWidth: 28)
        let filter = ActivityFilter()
        XCTAssertEqual(indicated.map(\.id), ["ci", "running"])
        XCTAssertEqual(filter.remainingItems(in: sorted, after: indicated).map(\.id), ["idle", "queued"])
        XCTAssertEqual(filter.remainingItems(in: sorted, after: []), filter.apply(sorted))
    }
}
