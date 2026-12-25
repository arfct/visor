import CoreGraphics
import XCTest
@testable import VisorCore

final class NotchLEDLayoutTests: XCTestCase {
    func testDensitiesOnBuiltInNotch() {
        let notchWidth: CGFloat = 185
        let shape = NotchShape.tall
        let flatWidth = notchWidth + 2 * (shape.outset - shape.foot(height: 32, width: notchWidth + 2 * shape.outset))

        XCTAssertEqual(NotchLEDLayout.allCases.map { $0.capacity(flatWidth: flatWidth) }, [5, 7, 11])
        XCTAssertEqual(NotchLEDLayout.allCases.map { $0.centers(count: 30, flatWidth: flatWidth).count }, [5, 7, 11])
        XCTAssertEqual(NotchLEDLayout.allCases.map { $0.capacity(flatWidth: 185) }, [6, 8, 13])
    }

    func testGroupsAreCenteredAndSeparated() {
        XCTAssertEqual(NotchLEDLayout.comfortable.offsets, [-8, 0, 8])
        XCTAssertEqual(NotchLEDLayout.comfortable.centers(count: 3, flatWidth: 160), [-28, 0, 28])
        XCTAssertEqual(NotchLEDLayout.cozy.offsets, [-4, 4])
        XCTAssertEqual(NotchLEDLayout.cozy.centers(count: 2, flatWidth: 160), [-11, 11])
        XCTAssertEqual(NotchLEDLayout.compact.offsets, [0])
        XCTAssertEqual(NotchLEDLayout.compact.centers(count: 4, flatWidth: 160), [-21, -7, 7, 21])

        for layout in NotchLEDLayout.allCases {
            let gap = layout.pitch - (layout.offsets.last! - layout.offsets.first!)
            XCTAssertGreaterThan(gap, NotchLEDLayout.spacing)
        }
    }

    func testGroupsFitWithoutClipping() {
        for layout in NotchLEDLayout.allCases {
            let extent = layout.offsets.last! * 2 + 14
            XCTAssertEqual(layout.centers(count: 1, flatWidth: extent - 0.5), [])
            XCTAssertEqual(layout.centers(count: 0, flatWidth: extent), [])
            XCTAssertEqual(layout.centers(count: 2, flatWidth: extent), [0])
            XCTAssertEqual(layout.centers(count: 2, flatWidth: extent + layout.pitch), [-layout.pitch / 2, layout.pitch / 2])
        }
    }

    func testStripLightsLandOnMatchingListLights() {
        XCTAssertEqual(NotchLEDLayout.comfortable.statusIndices, [0, 1, 2])
        XCTAssertEqual(NotchLEDLayout.cozy.statusIndices, [0, 2])
        XCTAssertEqual(NotchLEDLayout.compact.statusIndices, [1])
    }

    func testAutoKeepsTheMostLEDsThatFit() {
        // Room for 5 comfortable, 7 cozy or 11 compact groups.
        let width: CGFloat = 160
        XCTAssertEqual(NotchLEDLayout.allCases.map { $0.capacity(flatWidth: width) }, [5, 7, 11])
        XCTAssertEqual([0, 1, 5].map { NotchFit.auto.layout(count: $0, flatWidth: width) }, [.comfortable, .comfortable, .comfortable])
        XCTAssertEqual([6, 7].map { NotchFit.auto.layout(count: $0, flatWidth: width) }, [.cozy, .cozy])
        XCTAssertEqual([8, 11, 30].map { NotchFit.auto.layout(count: $0, flatWidth: width) }, [.compact, .compact, .compact])
    }

    func testFixedFitsIgnoreTheCount() {
        for count in [1, 30] {
            XCTAssertEqual(NotchFit.comfortable.layout(count: count, flatWidth: 160), .comfortable)
            XCTAssertEqual(NotchFit.cozy.layout(count: count, flatWidth: 160), .cozy)
            XCTAssertEqual(NotchFit.compact.layout(count: count, flatWidth: 160), .compact)
        }
    }

    func testSavedValuesKeepTheirLayout() {
        XCTAssertEqual([0, 3, 2, 1].map(NotchFit.init(rawValue:)), NotchFit.allCases)
    }
}
