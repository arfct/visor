import XCTest
@testable import VisorCore

final class PanelFitTests: XCTestCase {
    func testHeightFollowsTheRowsUpToTheLimit() {
        XCTAssertEqual(PanelFit.height(content: 142, chrome: 56, limit: 340), 198)
        XCTAssertEqual(PanelFit.height(content: 900, chrome: 56, limit: 340), 340)
    }

    func testDraggingBelowTheRowsSetsTheLimit() {
        XCTAssertEqual(PanelFit.limit(dragged: 250, from: 340, natural: 500), 250)
        XCTAssertEqual(PanelFit.limit(dragged: 420, from: 340, natural: 500), 420)
    }

    func testDraggingPastTheRowsNeverLowersTheLimit() {
        XCTAssertEqual(PanelFit.limit(dragged: 210, from: 340, natural: 198), 340)
        XCTAssertEqual(PanelFit.limit(dragged: 400, from: 340, natural: 198), 400)
    }

    func testRevealShowsTheEndWhenItFits() {
        XCTAssertEqual(PanelFit.offset(revealing: 400, content: 600, viewport: 280), 320)
    }

    func testRevealKeepsTheTopRowWhenTheRestIsTooTall() {
        XCTAssertEqual(PanelFit.offset(revealing: 132, content: 900, viewport: 280), 132)
    }

    func testRevealDoesNotScrollContentThatFits() {
        XCTAssertEqual(PanelFit.offset(revealing: 132, content: 200, viewport: 280), 0)
    }
}
