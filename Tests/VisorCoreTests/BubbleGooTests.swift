import CoreGraphics
import XCTest
@testable import VisorCore

/// The goo between the notch and the notice bubble, on the two notches the app draws: a 185 by 32
/// hardware notch with its 1 point LED rim, and the 200 by 4 stand-in on a display without one.
final class BubbleGooTests: XCTestCase {
    private func goo(standin: Bool) -> BubbleGoo {
        let shape = standin ? NotchShape.standin : NotchShape.tall
        let hw = standin ? CGSize(width: 200, height: 4) : CGSize(width: 185, height: 32)
        let width: CGFloat = 300
        let notch = CGRect(x: (width - hw.width) / 2 - shape.outset, y: 0, width: hw.width + 2 * shape.outset,
                           height: hw.height + (standin ? 0 : 1))
        let v = shape.bottomVertex(height: notch.height, width: notch.width)
        let bubble = CGRect(x: notch.minX + v, y: notch.maxY + BubbleGoo.restGap, width: notch.width - 2 * v, height: 46)
        return BubbleGoo(notch: notch, shape: shape, bubble: bubble, corner: shape.cornerRadius, smoothing: max(shape.smoothing, 0.6),
                         canvas: CGSize(width: width, height: bubble.maxY + 4), scale: 2)
    }

    /// The whole drop, a hold, and the rise at 60 frames a second, as the app runs them.
    private func frames(_ g: BubbleGoo) -> [BubbleGoo.Frame] {
        var m = BubbleGoo.Motion(goo: g)
        var out: [BubbleGoo.Frame] = []
        let dt = 1.0 / 60
        for i in 0..<120 { out.append(m.step(g, offset: g.travel * CGFloat(BubbleGoo.drop(Double(i) * dt)), dt: dt, narrow: false)) }
        let from = out.last!.offset
        for _ in 0..<Int(BubbleGoo.widthLead * 60) { out.append(m.step(g, offset: from, dt: dt, narrow: true)) }
        for i in 0...15 {
            let u = BubbleGoo.easeIn(Double(i) / 15)
            out.append(m.step(g, offset: from + (g.travel - from) * CGFloat(u), dt: dt, narrow: true))
        }
        return out
    }

    func testNoBlackStandsOutsideTheNotchOrTheBubbleAtAHardwareNotch() {
        let g = goo(standin: false)
        let stray = frames(g).enumerated().filter { g.strayPixels($0.element) > 0 }.map(\.offset)
        XCTAssertEqual(stray, [])
    }

    func testTheBubbleComesOutAsWideAsTheFlatBottomAndWidensToRest() {
        for standin in [false, true] {
            let g = goo(standin: standin)
            let f = frames(g)
            XCTAssertLessThan(g.flatHalf, g.restHalf)
            // Coming out: no wider than the flat bottom.
            for x in f.prefix(10) { XCTAssertLessThanOrEqual(x.half, g.flatHalf + 0.01) }
            // Down and settled: full width, no goo.
            XCTAssertEqual(f[119].half, g.restHalf, accuracy: 0.3)
            XCTAssertLessThan(f[119].reach, 0.5)
        }
    }

    func testAtRestTheBlackIsTheBubbleAloneWithItsGap() {
        for standin in [false, true] {
            let g = goo(standin: standin)
            let img = g.render(BubbleGoo.Frame(offset: 0, half: g.restHalf, reach: 0))
            func alpha(_ x: CGFloat, _ y: CGFloat) -> UInt8 { img.pixels[(Int(y * g.scale) * img.width + Int(x * g.scale)) * 4 + 3] }
            let mid = g.bubble.midX
            XCTAssertEqual(alpha(mid, g.bubble.midY), 255)
            XCTAssertEqual(alpha(mid, g.clipY + 1), 0, "the gap is clear")
            XCTAssertEqual(alpha(mid, g.clipY - 2), 0, "the notch's own black is left to the notch")
            XCTAssertNil(img.neck)
        }
    }

    func testTheNeckSpansTheBlackUnderTheNotchWhileTheyTouch() throws {
        let g = goo(standin: false)
        let img = g.render(BubbleGoo.Frame(offset: g.travel - 6, half: g.flatHalf, reach: BubbleGoo.reach))
        let neck = try XCTUnwrap(img.neck)
        XCTAssertLessThan(neck.lowerBound, g.bubble.midX - g.flatHalf + 4)
        XCTAssertGreaterThan(neck.upperBound, g.bubble.midX + g.flatHalf - 4)
    }
}
