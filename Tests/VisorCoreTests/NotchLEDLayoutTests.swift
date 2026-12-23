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

    func testAutomaticUsesLargestGroupsThatFit() {
        let counts = [0, 5, 6, 7, 8, 11, 12]
        XCTAssertEqual(counts.map { NotchLEDLayout.automatic(litCount: $0, flatWidth: 160) },
                       [.standard, .standard, .compact, .compact, .single, .single, .single])
        XCTAssertEqual(NotchLEDLayout.automatic(litCount: 6, flatWidth: 185), .standard)
        XCTAssertEqual(NotchLEDLayout.automatic(litCount: 1, flatWidth: 21), .single)
    }

    func testGroupsAreCenteredAndSeparated() {
        XCTAssertEqual(NotchLEDLayout.standard.offsets, [-8, 0, 8])
        XCTAssertEqual(NotchLEDLayout.standard.centers(count: 3, flatWidth: 160), [-28, 0, 28])
        XCTAssertEqual(NotchLEDLayout.compact.offsets, [-4, 4])
        XCTAssertEqual(NotchLEDLayout.compact.centers(count: 2, flatWidth: 160), [-11, 11])
        XCTAssertEqual(NotchLEDLayout.single.offsets, [0])
        XCTAssertEqual(NotchLEDLayout.single.centers(count: 4, flatWidth: 160), [-21, -7, 7, 21])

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
        XCTAssertEqual(NotchLEDLayout.standard.statusIndices, [0, 1, 2])
        XCTAssertEqual(NotchLEDLayout.compact.statusIndices, [0, 2])
        XCTAssertEqual(NotchLEDLayout.single.statusIndices, [1])
    }
}
