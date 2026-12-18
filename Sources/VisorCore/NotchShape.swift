import CoreGraphics

/// The closed notch's side as numbers, so every state is a set of parameters and a change of
/// state interpolates them: the slant, the radii and the smoothing all move together, rather than
/// one fixed curve fading into another.
///
/// The left side runs along the screen edge, turns down at the ear, runs straight at `slant`, and
/// turns into the flat bottom at the corner. Both turns are smoothed corners in the way design
/// tools draw them (Figma's corner smoothing): a circular arc in the middle and a curve each side
/// easing from the straight edge into it, `smoothing` of the turn spent on the easing. A corner
/// that hasn't room for its full radius gives up smoothing first, then radius.
///
/// The presets reproduce the drawings in `docs/images/`; `NotchShapeTests` checks each against
/// its SVG.
public struct NotchShape: Equatable, Sendable {
    /// How far in from the shape's edge, along the screen edge, the ear's two straight edges
    /// would meet with no rounding.
    public var inset: CGFloat
    /// The straight side's run per point of depth; 0 is vertical.
    public var slant: CGFloat
    public var earRadius: CGFloat
    public var cornerRadius: CGFloat
    /// 0 draws plain circular corners; 1 eases over the whole turn.
    public var smoothing: CGFloat
    /// How far the shape's top corners sit outside the hardware notch.
    public var outset: CGFloat

    public init(inset: CGFloat, slant: CGFloat, earRadius: CGFloat, cornerRadius: CGFloat, smoothing: CGFloat, outset: CGFloat) {
        self.inset = inset; self.slant = slant; self.earRadius = earRadius
        self.cornerRadius = cornerRadius; self.smoothing = smoothing; self.outset = outset
    }

    /// `notch-curve.svg`, drawn 48 points tall: the ear's edges meet 8 points in, the side runs
    /// 18 across over the 48 down, an 8 point ear and a 14 point corner at 60% smoothing. The ear
    /// has 8 points of screen edge to ease along, so it draws with less.
    public static let tall = NotchShape(inset: 8, slant: 18.0 / 48, earRadius: 8, cornerRadius: 14, smoothing: 0.6, outset: 23)
    /// `notch-curve-small.svg`, drawn 16 points tall: the same radii, the side running 18 across
    /// over 16 down.
    public static let small = NotchShape(inset: 8, slant: 18.0 / 16, earRadius: 8, cornerRadius: 14, smoothing: 0.6, outset: 0)
    /// `notch-curve-standin.svg`, drawn 4 points tall: the stand-in on a display without a
    /// notch. The ear's edges meet 4 points in and the side runs 9 across over the 4 down.
    public static let standin = NotchShape(inset: 4, slant: 9.0 / 4, earRadius: 8, cornerRadius: 14, smoothing: 0.6, outset: 0)
    /// Straight sides with a 6 point ear and 8 point bottom corners, 6 points past the notch.
    public static let flat = NotchShape(inset: 6, slant: 0, earRadius: 6, cornerRadius: 8, smoothing: 0, outset: 6)

    /// The hardware notch exactly: straight sides from the screen edge with no ear, and round
    /// bottom corners `corner` points in radius.
    public static func hardware(corner: CGFloat) -> NotchShape {
        NotchShape(inset: 0, slant: 0, earRadius: 0, cornerRadius: corner, smoothing: 0.6, outset: 0)
    }

    /// A rectangle hanging from the top edge with round bottom corners.
    public static func rounded(_ corner: CGFloat) -> NotchShape {
        NotchShape(inset: 0, slant: 0, earRadius: 0, cornerRadius: corner, smoothing: 0, outset: 0)
    }

    /// `t` of the way from this shape to `o`, every parameter at once.
    public func mix(_ o: NotchShape, _ t: CGFloat) -> NotchShape {
        func m(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * t }
        return NotchShape(inset: m(inset, o.inset), slant: m(slant, o.slant), earRadius: max(0, m(earRadius, o.earRadius)),
                          cornerRadius: max(0, m(cornerRadius, o.cornerRadius)), smoothing: min(1, max(0, m(smoothing, o.smoothing))),
                          outset: m(outset, o.outset))
    }

    /// The left side of a shape `height` deep and `width` wide, in flipped coordinates from its
    /// top left corner: the screen edge up to the ear, the ear's three curves, the straight side,
    /// and the corner's three curves, ending where the flat bottom starts. Always eight segments.
    public func side(height: CGFloat, width: CGFloat) -> [Cubic] {
        let h = max(0, height)
        let half = max(0, width / 2)
        let a = min(max(0, inset), half)
        let s = max(0, slant)
        let top = CGPoint(x: a, y: 0)
        let bottom = CGPoint(x: min(a + h * s, half), y: h)
        let down = (bottom - top).unit ?? CGPoint(x: 0, y: 1)
        let along = CGPoint(x: 1, y: 0)
        let edge = (bottom - top).length
        // Each corner's room on the straight side, shared in proportion to what each asks for.
        let earWant = Corner.extent(radius: earRadius, smoothing: smoothing, from: along, to: down)
        let cornerWant = Corner.extent(radius: cornerRadius, smoothing: smoothing, from: down, to: along)
        let share = earWant + cornerWant > edge && earWant + cornerWant > 0 ? edge / (earWant + cornerWant) : 1
        let ear = Corner(vertex: top, from: along, to: down, radius: earRadius, smoothing: smoothing,
                         room: min(a, earWant * share))
        let corner = Corner(vertex: bottom, from: down, to: along, radius: cornerRadius, smoothing: smoothing,
                            room: min(half - bottom.x, cornerWant * share))
        return [Cubic.line(.zero, ear.start)] + ear.curves + [Cubic.line(ear.end, corner.start)] + corner.curves
    }

    /// Where the flat bottom starts, in from the shape's edge, for a shape `height` deep and
    /// `width` wide.
    public func foot(height: CGFloat, width: CGFloat) -> CGFloat { side(height: height, width: width).last!.d.x }

    /// Where the straight side meets the bottom, in from the shape's edge, for a shape `height`
    /// deep and `width` wide: the vertex the bottom corner rounds.
    public func bottomVertex(height: CGFloat, width: CGFloat) -> CGFloat {
        min(min(max(0, inset), max(0, width / 2)) + max(0, height) * max(0, slant), max(0, width / 2))
    }

    /// A rectangle `width` by `height` with all four corners smoothed as the shape's corners are,
    /// `radius` points in radius with `smoothing`, from the top left corner clockwise in flipped
    /// coordinates. Twelve corner curves joined by four straight edges.
    public static func continuousRect(width: CGFloat, height: CGFloat, radius: CGFloat, smoothing: CGFloat) -> [Cubic] {
        let w = max(0, width), h = max(0, height)
        let room = min(w, h) / 2
        let right = CGPoint(x: 1, y: 0), down = CGPoint(x: 0, y: 1), left = CGPoint(x: -1, y: 0), up = CGPoint(x: 0, y: -1)
        let corners = [
            Corner(vertex: CGPoint(x: w, y: 0), from: right, to: down, radius: radius, smoothing: smoothing, room: room),
            Corner(vertex: CGPoint(x: w, y: h), from: down, to: left, radius: radius, smoothing: smoothing, room: room),
            Corner(vertex: CGPoint(x: 0, y: h), from: left, to: up, radius: radius, smoothing: smoothing, room: room),
            Corner(vertex: .zero, from: up, to: right, radius: radius, smoothing: smoothing, room: room),
        ]
        var out: [Cubic] = []
        for (i, c) in corners.enumerated() {
            out.append(Cubic.line(corners[(i + 3) % 4].end, c.start))
            out += c.curves
        }
        return out
    }
}

/// One smoothed corner: a turn from heading `from` to heading `to` at `vertex`.
struct Corner {
    var start: CGPoint
    var end: CGPoint
    var curves: [Cubic]

    /// How far from the vertex along each edge the corner reaches at full size.
    static func extent(radius: CGFloat, smoothing: CGFloat, from u: CGPoint, to w: CGPoint) -> CGFloat {
        let phi = acos(min(1, max(-1, u.dot(w))))
        return (1 + smoothing) * max(0, radius) * tan(phi / 2)
    }

    init(vertex v: CGPoint, from u: CGPoint, to w: CGPoint, radius: CGFloat, smoothing: CGFloat, room: CGFloat) {
        let phi = acos(min(1, max(-1, u.dot(w))))
        var r = max(0, radius), xi = min(1, max(0, smoothing))
        let room = max(0, room)
        guard phi > 1e-6, r > 0, let n = (w - u * u.dot(w)).unit else {
            start = v; end = v; curves = Array(repeating: Cubic.line(v, v), count: 3)
            return
        }
        // Out of room: give up smoothing, then radius.
        var q = r * tan(phi / 2)
        if (1 + xi) * q > room {
            if q <= room { xi = room / q - 1 } else { r = room / tan(phi / 2); q = room; xi = 0 }
        }
        let p = (1 + xi) * q
        let center = v - u * q + n * r
        func dir(_ al: CGFloat) -> CGPoint { u * cos(al) + n * sin(al) }
        func point(_ al: CGFloat) -> CGPoint { center + u * (r * sin(al)) - n * (r * cos(al)) }
        let beta = phi * xi / 2
        let ease = r * tan(beta / 2)
        // Easing in: along the edge, then onto the arc's tangent.
        let p0 = v - u * p, p3 = point(beta)
        let p2 = p3 - dir(beta) * ease
        let p1 = p0 + (p2 - p0) * (2.0 / 3)
        // The arc, as one cubic.
        let a3 = point(phi - beta)
        let k = 4.0 / 3 * tan((phi - 2 * beta) / 4) * r
        let arc = Cubic(a: p3, b: p3 + dir(beta) * k, c: a3 - dir(phi - beta) * k, d: a3)
        // Easing out, mirrored.
        let e3 = v + w * p
        let e1 = a3 + dir(phi - beta) * ease
        let e2 = e3 + (e1 - e3) * (2.0 / 3)
        start = p0; end = e3
        curves = [Cubic(a: p0, b: p1, c: p2, d: p3), arc, Cubic(a: a3, b: e1, c: e2, d: e3)]
    }
}

/// A cubic Bézier segment.
public struct Cubic: Equatable, Sendable {
    public var a, b, c, d: CGPoint

    public init(a: CGPoint, b: CGPoint, c: CGPoint, d: CGPoint) { self.a = a; self.b = b; self.c = c; self.d = d }

    public static func line(_ p: CGPoint, _ q: CGPoint) -> Cubic {
        Cubic(a: p, b: p.lerp(q, 1.0 / 3), c: p.lerp(q, 2.0 / 3), d: q)
    }
    public func mix(_ o: Cubic, _ t: CGFloat) -> Cubic {
        Cubic(a: a.lerp(o.a, t), b: b.lerp(o.b, t), c: c.lerp(o.c, t), d: d.lerp(o.d, t))
    }
}

extension CGPoint {
    public func lerp(_ o: CGPoint, _ t: CGFloat) -> CGPoint { CGPoint(x: x + (o.x - x) * t, y: y + (o.y - y) * t) }
    static func + (l: CGPoint, r: CGPoint) -> CGPoint { CGPoint(x: l.x + r.x, y: l.y + r.y) }
    static func - (l: CGPoint, r: CGPoint) -> CGPoint { CGPoint(x: l.x - r.x, y: l.y - r.y) }
    static func * (l: CGPoint, s: CGFloat) -> CGPoint { CGPoint(x: l.x * s, y: l.y * s) }
    func dot(_ o: CGPoint) -> CGFloat { x * o.x + y * o.y }
    var length: CGFloat { (x * x + y * y).squareRoot() }
    var unit: CGPoint? { length > 1e-9 ? self * (1 / length) : nil }
}
