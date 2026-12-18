@preconcurrency import CoreGraphics
import Foundation

/// The black between the notch and the notice bubble while the bubble drops out and rises back:
/// the two outlines as signed distance fields, merged with a smooth minimum whose radius follows
/// the bubble's speed. At rest the radius is zero and the black is the two shapes exactly.
///
/// The bubble comes out of the notch's flat bottom as wide as that bottom, so every contact
/// between the two is across straight edges that face each other; it widens to its rest width
/// once it has cleared the notch and narrows again before it goes back in. Where rounded corners
/// face each other, a smooth minimum swells the outline outward into a point, so the goo keeps to
/// the straight runs.
///
/// Immutable once made, so renders can run rows in parallel.
///
/// Coordinates are flipped points on a canvas whose top edge is the screen's top edge.
public final class BubbleGoo: @unchecked Sendable {
    /// The smooth minimum's radius at full speed, in points.
    public static let reach: CGFloat = 16
    /// The bubble's speed at which the goo is at full reach, points a second.
    public static let fullSpeed: CGFloat = 120
    /// Between the notch's black and the bubble at rest.
    public static let restGap: CGFloat = 2
    /// The width's spring period, and how long before a rise the bubble starts to narrow.
    public static let widthPeriod: Double = 0.3
    public static let widthLead: Double = 0.2

    public let canvas: CGSize
    public let scale: CGFloat
    /// The bubble at rest.
    public let bubble: CGRect
    /// How far above rest the bubble starts: its height and the gap.
    public var travel: CGFloat { bubble.height + Self.restGap }
    /// Half the width of the notch's flat bottom, and half the bubble's rest width.
    public let flatHalf: CGFloat, restHalf: CGFloat
    /// The notch's black's lowest point.
    public let clipY: CGFloat
    let cx: CGFloat
    let cornerSpan: CGFloat
    let notchField: Field
    let bubbleField: Field
    let notchHalf: [CGFloat]
    let bubbleRestHalf: [CGFloat]

    /// `notch` is the notch's black (its rect's top on the screen edge) and `bubble` the bubble's
    /// rect at rest, both on a canvas `canvas` points in size, rendered `scale` pixels a point.
    public init(notch: CGRect, shape: NotchShape, bubble: CGRect, corner: CGFloat, smoothing: CGFloat,
                canvas: CGSize, scale: CGFloat) {
        self.canvas = canvas
        self.scale = scale
        self.bubble = bubble
        cx = notch.midX
        clipY = notch.maxY
        flatHalf = notch.width / 2 - shape.foot(height: notch.height, width: notch.width)
        restHalf = bubble.width / 2
        cornerSpan = 1.6 * shape.cornerRadius
        let side = shape.side(height: notch.height, width: notch.width)
        let left = Self.flatten(side) { CGPoint(x: notch.minX + $0.x, y: notch.minY + $0.y) }
        let right = Self.flatten(side) { CGPoint(x: notch.maxX - $0.x, y: notch.minY + $0.y) }.reversed()
        let notchEdge = left + Array(right)
        let rect = NotchShape.continuousRect(width: bubble.width, height: bubble.height, radius: corner, smoothing: smoothing)
        let bubbleEdge = Self.flatten(rect) { CGPoint(x: bubble.minX + $0.x, y: bubble.minY + $0.y) }
        // The screen edge isn't an edge of the black, so the notch's outline stays open there.
        notchField = Field(edge: notchEdge, closed: false, region: CGRect(origin: .zero, size: canvas), scale: scale)
        bubbleField = Field(edge: bubbleEdge, closed: true, region: bubble.insetBy(dx: -30, dy: -30), scale: scale)
        notchHalf = Self.halfWidths(notchEdge, cx: notch.midX, from: 0, to: notch.maxY)
        bubbleRestHalf = Self.halfWidths(bubbleEdge, cx: notch.midX, from: bubble.minY, to: bubble.maxY)
    }

    // MARK: Motion

    /// The drop: CASpringAnimation's damping 16, stiffness 220, mass 1, from 1 to 0 at `s` seconds.
    public static func drop(_ s: Double) -> Double {
        let w0 = 220.0.squareRoot(), z = 16 / (2 * w0), wd = w0 * (1 - z * z).squareRoot()
        return exp(-z * w0 * s) * (cos(wd * s) + z * w0 / wd * sin(wd * s))
    }

    /// CAMediaTimingFunction's ease-in, (0.42, 0, 1, 1), at `u` from 0 to 1.
    public static func easeIn(_ u: Double) -> Double {
        var lo = 0.0, hi = 1.0
        for _ in 0..<40 {
            let m = (lo + hi) / 2, x = 3 * (1 - m) * (1 - m) * m * 0.42 + 3 * (1 - m) * m * m + m * m * m
            if x < u { lo = m } else { hi = m }
        }
        let m = (lo + hi) / 2
        return 3 * (1 - m) * m * m + m * m * m
    }

    /// One frame of the bubble: how far above rest its top is, its half width, and the goo's reach.
    public struct Frame: Equatable, Sendable {
        public var offset: CGFloat, half: CGFloat, reach: CGFloat
        public init(offset: CGFloat, half: CGFloat, reach: CGFloat) { self.offset = offset; self.half = half; self.reach = reach }
    }

    /// Steps the width and the goo along with the bubble's offset, frame by frame.
    public struct Motion {
        public private(set) var half: CGFloat
        var velocity: CGFloat = 0
        var cleared = false
        var last: CGFloat?

        public init(goo: BubbleGoo) { half = goo.flatHalf }

        /// The frame at `offset`, `dt` seconds after the last, narrowing ahead of a rise when `narrow`.
        public mutating func step(_ goo: BubbleGoo, offset: CGFloat, dt: Double, narrow: Bool) -> Frame {
            let speed = last.map { abs(offset - $0) / CGFloat(max(1e-4, dt)) } ?? 0
            last = offset
            let k = BubbleGoo.reach * min(1, speed / BubbleGoo.fullSpeed)
            let top = goo.bubble.minY - offset
            // Widening waits for the neck to thin, so the bubble's top corners never pass the
            // notch's while the goo between them is strong.
            if top >= goo.clipY + BubbleGoo.restGap - 0.01 && k < 4 { cleared = true }
            let target = cleared && !narrow ? goo.restHalf : goo.flatHalf
            // Substeps keep the spring stable when frames come late.
            let w0 = CGFloat(2 * Double.pi / BubbleGoo.widthPeriod)
            let n = max(1, Int((dt * 240).rounded(.up))), h = CGFloat(dt) / CGFloat(n)
            for _ in 0..<n {
                velocity += (w0 * w0 * (target - half) - 2 * w0 * velocity) * h
                half += velocity * h
            }
            return Frame(offset: offset, half: min(half, goo.emergingHalf(top: top)), reach: k)
        }

        /// Puts the bubble at rest, full width.
        public mutating func settle(_ goo: BubbleGoo) {
            half = goo.restHalf; velocity = 0; cleared = true; last = 0
        }
    }

    /// The bubble's half width with its top at `top`: its rest width, narrowed just enough that no
    /// part of it above the notch's bottom stands outside the notch's black.
    func emergingHalf(top: CGFloat) -> CGFloat {
        var h = restHalf
        var y = max(0, top)
        while y <= clipY {
            let ni = Int((y * 20).rounded()), bi = Int(((y - top) * 20).rounded())
            if ni < notchHalf.count, bi >= 0, bi < bubbleRestHalf.count {
                h = min(h, notchHalf[ni] + (restHalf - bubbleRestHalf[bi]))
            }
            y += 0.05
        }
        return h
    }

    // MARK: Rendering

    /// One rendered frame: the black past the notch's own, premultiplied RGBA rows, and how far
    /// the black reaches along the notch's bottom edge, where the notch's edge line has to stop.
    public struct Image {
        public let width: Int, height: Int
        public var pixels: [UInt8]
        public var neck: ClosedRange<CGFloat>?
    }

    /// The black of `f` that the notch's own black doesn't already cover, as alpha over black: the
    /// notch draws above it, and the two stack to the merged shape's coverage.
    public func render(_ f: Frame) -> Image {
        let pw = Int(canvas.width * scale), ph = Int(canvas.height * scale)
        var px = [UInt8](repeating: 0, count: pw * ph * 4)
        let narrow = restHalf - f.half
        let gooEdge = gooReach(f)
        let neckRow = Int((clipY + 0.5) * scale)
        var neckLo = CGFloat.infinity, neckHi = -CGFloat.infinity
        px.withUnsafeMutableBufferPointer { buf in
            let base = buf.baseAddress!
            DispatchQueue.concurrentPerform(iterations: ph) { j in
                let y = (CGFloat(j) + 0.5) / scale
                for i in 0..<pw {
                    let x = (CGFloat(i) + 0.5) / scale
                    let dn = notchField.sample(x, y)
                    // Narrowed by moving each side in: exact, as the bubble's top and bottom
                    // straight runs are longer than the narrowing.
                    let db = bubbleField.sample(cx + abs(x - cx) + narrow, y + f.offset)
                    let reach = 1 - Self.smooth(gooEdge - 8, gooEdge, abs(x - cx))
                    let d = Self.smin(dn, db, f.reach * reach)
                    let a = Self.coverage(d, scale), an = Self.coverage(dn, scale)
                    let extra = an >= 1 ? 0 : max(0, (a - an) / (1 - an))
                    base[(j * pw + i) * 4 + 3] = UInt8((255 * extra).rounded())
                }
            }
        }
        if neckRow < ph {
            for i in 0..<pw where Self.coverage(mergedDistance(f, gooEdge: gooEdge, x: (CGFloat(i) + 0.5) / scale, y: clipY + 0.5), scale) > 0.1 {
                let x = (CGFloat(i) + 0.5) / scale
                neckLo = min(neckLo, x); neckHi = max(neckHi, x)
            }
        }
        return Image(width: pw, height: ph, pixels: px, neck: neckLo <= neckHi ? (neckLo - 1)...(neckHi + 1) : nil)
    }

    /// The merged distance at a point, negative inside the black.
    func mergedDistance(_ f: Frame, gooEdge: CGFloat, x: CGFloat, y: CGFloat) -> CGFloat {
        let dn = notchField.sample(x, y)
        let db = bubbleField.sample(cx + abs(x - cx) + restHalf - f.half, y + f.offset)
        return Self.smin(dn, db, f.reach * (1 - Self.smooth(gooEdge - 8, gooEdge, abs(x - cx))))
    }

    /// How far out from the middle the goo reaches: past the bubble's sides into the corners while
    /// it is as narrow as the notch's flat bottom, in to the straight runs once its rounded top
    /// corners come out under the notch's or it widens.
    func gooReach(_ f: Frame) -> CGFloat {
        let top = bubble.minY - f.offset
        let widened = max(0, min(1, (f.half - flatHalf) / max(1, restHalf - flatHalf)))
        let narrowGoo = max(widened, Self.smooth(clipY - cornerSpan / 2, clipY + Self.restGap, top))
        let far = canvas.width
        return far + (flatHalf - cornerSpan - far) * narrowGoo
    }

    /// Pixels of `f` that are black outside the notch's black and outside the bubble's rest
    /// column: what reads as a bump. For tests.
    public func strayPixels(_ f: Frame) -> Int {
        let gooEdge = gooReach(f)
        var n = 0
        let pw = Int(canvas.width * scale), ph = Int(canvas.height * scale)
        for j in 0..<ph {
            for i in 0..<pw {
                let x = (CGFloat(i) + 0.5) / scale, y = (CGFloat(j) + 0.5) / scale
                let dn = notchField.sample(x, y)
                guard dn > 0.5 / scale, abs(x - cx) - restHalf > 0.5 / scale else { continue }
                if Self.coverage(mergedDistance(f, gooEdge: gooEdge, x: x, y: y), scale) > 0.5 { n += 1 }
            }
        }
        return n
    }

    static func coverage(_ d: CGFloat, _ scale: CGFloat) -> CGFloat { max(0, min(1, 0.5 - d * scale)) }

    static func smooth(_ e0: CGFloat, _ e1: CGFloat, _ x: CGFloat) -> CGFloat {
        let u = max(0, min(1, (x - e0) / (e1 - e0)))
        return u * u * (3 - 2 * u)
    }

    static func smin(_ a: CGFloat, _ b: CGFloat, _ k: CGFloat) -> CGFloat {
        guard k > 1e-3 else { return min(a, b) }
        let h = max(0, min(1, 0.5 + 0.5 * (b - a) / k))
        return b + (a - b) * h - k * h * (1 - h)
    }

    // MARK: Fields

    static func flatten(_ cubics: [Cubic], steps: Int = 16, map: (CGPoint) -> CGPoint) -> [CGPoint] {
        var pts: [CGPoint] = []
        for c in cubics {
            for i in 0..<steps {
                let t = CGFloat(i) / CGFloat(steps), u = 1 - t
                pts.append(map(c.a * (u * u * u) + c.b * (3 * u * u * t) + c.c * (3 * u * t * t) + c.d * (t * t * t)))
            }
        }
        pts.append(map(cubics.last!.d))
        return pts
    }

    /// The outline's half width about `cx` at each depth from `y0` to `y1`, every 1/20 point.
    static func halfWidths(_ edge: [CGPoint], cx: CGFloat, from y0: CGFloat, to y1: CGFloat) -> [CGFloat] {
        let n = Int(((y1 - y0) * 20).rounded()) + 1
        return (0..<n).map { i in
            let y = y0 + CGFloat(i) / 20
            var best: CGFloat = 0
            for (a, b) in zip(edge, edge.dropFirst() + [edge[0]]) where (a.y - y) * (b.y - y) <= 0 && a.y != b.y {
                best = max(best, abs(a.x + (b.x - a.x) * (y - a.y) / (b.y - a.y) - cx))
            }
            return best
        }
    }

    /// Distances to a polyline on a grid, negative inside, sampled bilinearly.
    struct Field: Sendable {
        let origin: CGPoint, w: Int, h: Int, scale: CGFloat
        var d: [Float]

        init(edge: [CGPoint], closed: Bool, region: CGRect, scale: CGFloat) {
            origin = region.origin
            self.scale = scale
            w = max(2, Int(region.width * scale)); h = max(2, Int(region.height * scale))
            let path = CGMutablePath()
            path.addLines(between: edge)
            path.closeSubpath()
            let segs = (0..<(edge.count - (closed ? 0 : 1))).map { (edge[$0], edge[($0 + 1) % edge.count]) }
            var out = [Float](repeating: 0, count: w * h)
            let (w, h, origin) = (w, h, origin)
            out.withUnsafeMutableBufferPointer { buf in
                let base = buf.baseAddress!
                DispatchQueue.concurrentPerform(iterations: h) { j in
                    for i in 0..<w {
                        let p = CGPoint(x: origin.x + (CGFloat(i) + 0.5) / scale, y: origin.y + (CGFloat(j) + 0.5) / scale)
                        var best = CGFloat.greatestFiniteMagnitude
                        for (a, b) in segs {
                            let ab = b - a, ap = p - a
                            let t = max(0, min(1, ap.dot(ab) / max(1e-12, ab.dot(ab))))
                            let q = a + ab * t
                            best = min(best, (p.x - q.x) * (p.x - q.x) + (p.y - q.y) * (p.y - q.y))
                        }
                        base[j * w + i] = Float((path.contains(p) ? -1 : 1) * best.squareRoot())
                    }
                }
            }
            d = out
        }

        func sample(_ x: CGFloat, _ y: CGFloat) -> CGFloat {
            let fx = (x - origin.x) * scale - 0.5, fy = (y - origin.y) * scale - 0.5
            let x0 = Int(floor(fx)), y0 = Int(floor(fy))
            guard x0 >= 0, y0 >= 0, x0 + 1 < w, y0 + 1 < h else { return 1e3 }
            let tx = Float(fx - CGFloat(x0)), ty = Float(fy - CGFloat(y0))
            let a = d[y0 * w + x0], b = d[y0 * w + x0 + 1], c = d[(y0 + 1) * w + x0], e = d[(y0 + 1) * w + x0 + 1]
            return CGFloat((a * (1 - tx) + b * tx) * (1 - ty) + (c * (1 - tx) + e * tx) * ty)
        }
    }
}
