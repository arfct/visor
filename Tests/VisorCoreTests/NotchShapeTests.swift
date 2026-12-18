import CoreGraphics
import Foundation
import XCTest
@testable import VisorCore

/// Each preset against the drawing it reproduces in `docs/images/`.
final class NotchShapeTests: XCTestCase {
    /// The drawing's ear and corner: its two runs of cubics. The paths are absolute `M C H V L Z`.
    private func drawing(_ name: String) throws -> (ear: [Cubic], corner: [Cubic], height: CGFloat) {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../docs/images/\(name).svg").standardizedFileURL
        let svg = try String(contentsOf: url, encoding: .utf8)
        let d = try XCTUnwrap(svg.range(of: #" d="[^"]*""#, options: .regularExpression).map { String(svg[$0].dropFirst(4).dropLast()) })
        let height = try XCTUnwrap(svg.range(of: #"height="[0-9.]+""#, options: .regularExpression)
            .flatMap { Double(svg[$0].dropFirst(8).dropLast()) })
        let re = try NSRegularExpression(pattern: #"[A-Za-z]|-?\d*\.?\d+"#)
        let tokens = re.matches(in: d, range: NSRange(d.startIndex..., in: d)).map { String(d[Range($0.range, in: d)!]) }
        var runs: [[Cubic]] = [[]]
        var p = CGPoint.zero, i = 0, cmd = ""
        func n() -> CGFloat { i += 1; return CGFloat(Double(tokens[i - 1])!) }
        while i < tokens.count {
            if tokens[i].first!.isLetter { cmd = tokens[i]; i += 1 }
            switch cmd {
            case "M": p = CGPoint(x: n(), y: n())
            case "C":
                let c = Cubic(a: p, b: CGPoint(x: n(), y: n()), c: CGPoint(x: n(), y: n()), d: CGPoint(x: n(), y: n()))
                runs[runs.count - 1].append(c); p = c.d
            case "H": p.x = n(); if !runs.last!.isEmpty { runs.append([]) }
            case "V": p.y = n(); if !runs.last!.isEmpty { runs.append([]) }
            case "L": p = CGPoint(x: n(), y: n()); if !runs.last!.isEmpty { runs.append([]) }
            default: break
            }
        }
        runs = runs.filter { !$0.isEmpty }
        XCTAssertEqual(runs.count, 2)
        // The path starts at the corner and comes back round through the ear.
        return (runs[1], runs[0], CGFloat(height))
    }

    private func assertMatches(_ shape: NotchShape, _ name: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let d = try drawing(name)
        let side = shape.side(height: d.height, width: 400)
        XCTAssertEqual(side.count, 8, file: file, line: line)
        let drawn = Array(side[1...3]) + Array(side[5...7])
        for (got, want) in zip(drawn, d.ear + d.corner) {
            for (g, w) in [(got.a, want.a), (got.b, want.b), (got.c, want.c), (got.d, want.d)] {
                XCTAssertEqual(g.x, w.x, accuracy: 0.002, "\(name)", file: file, line: line)
                XCTAssertEqual(g.y, w.y, accuracy: 0.002, "\(name)", file: file, line: line)
            }
        }
        // The flat run along the screen edge before the ear.
        XCTAssertEqual(side[0].d.x, d.ear[0].a.x, accuracy: 0.002, "\(name)", file: file, line: line)
    }

    func testTallIsTheNotchCurve() throws { try assertMatches(.tall, "notch-curve") }
    func testSmallIsTheSmallCurve() throws { try assertMatches(.small, "notch-curve-small") }
    func testStandinIsTheStandinCurve() throws { try assertMatches(.standin, "notch-curve-standin") }

    /// The hardware notch: straight down from the screen edge, round at the bottom.
    func testHardwareIsTheBareRect() {
        let side = NotchShape.hardware(corner: 8).side(height: 32, width: 185)
        XCTAssertEqual(side[0].d, .zero)
        XCTAssertEqual(side[4].a.x, 0, accuracy: 1e-9)
        XCTAssertEqual(side[4].d.x, 0, accuracy: 1e-9)
        XCTAssertEqual(side[7].d.y, 32, accuracy: 1e-9)
        XCTAssertGreaterThan(side[7].d.x, 8)
    }

    /// Halfway between two states, every parameter is halfway, and the side stays one piece.
    func testMixingStatesInterpolatesTheParameters() {
        let mid = NotchShape.hardware(corner: 8).mix(.tall, 0.5)
        XCTAssertEqual(mid.slant, 18.0 / 96, accuracy: 1e-9)
        XCTAssertEqual(mid.earRadius, 4, accuracy: 1e-9)
        XCTAssertEqual(mid.cornerRadius, 11, accuracy: 1e-9)
        XCTAssertEqual(mid.outset, 11.5, accuracy: 1e-9)
        let side = mid.side(height: 32, width: 200)
        for (a, b) in zip(side, side.dropFirst()) {
            XCTAssertEqual(a.d.x, b.a.x, accuracy: 1e-9); XCTAssertEqual(a.d.y, b.a.y, accuracy: 1e-9)
        }
    }

    /// A shape too shallow for its corners shrinks them rather than overlapping them.
    func testShallowShapesShrinkTheirCorners() {
        let side = NotchShape.tall.side(height: 6, width: 200)
        XCTAssertLessThanOrEqual(side[3].d.y, side[5].a.y + 1e-9)
        XCTAssertEqual(side[7].d.y, 6, accuracy: 1e-9)
    }

    func testAContinuousRectClosesAndStaysInItsBounds() {
        let r = NotchShape.continuousRect(width: 190, height: 46, radius: 14, smoothing: 0.6)
        XCTAssertEqual(r.count, 16)
        for (k, next) in zip(r, r.dropFirst() + [r[0]]) {
            XCTAssertEqual(k.d.x, next.a.x, accuracy: 1e-9); XCTAssertEqual(k.d.y, next.a.y, accuracy: 1e-9)
        }
        let xs = r.flatMap { [$0.a.x, $0.b.x, $0.c.x, $0.d.x] }, ys = r.flatMap { [$0.a.y, $0.b.y, $0.c.y, $0.d.y] }
        XCTAssertEqual(xs.min()!, 0, accuracy: 1e-9); XCTAssertEqual(xs.max()!, 190, accuracy: 1e-9)
        XCTAssertEqual(ys.min()!, 0, accuracy: 1e-9); XCTAssertEqual(ys.max()!, 46, accuracy: 1e-9)
        // The corner leaves each edge 1.6 radii from the vertex, as the notch's does.
        XCTAssertEqual(r[0].a.x, 14 * 1.6, accuracy: 1e-9)
    }

    func testTheBottomVertexIsWhereTheSideMeetsTheBottom() {
        XCTAssertEqual(NotchShape.tall.bottomVertex(height: 33, width: 231), 8 + 33 * 18.0 / 48, accuracy: 1e-9)
        XCTAssertEqual(NotchShape.flat.bottomVertex(height: 33, width: 197), 6, accuracy: 1e-9)
    }
}
