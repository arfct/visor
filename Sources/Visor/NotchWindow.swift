import AppKit

/// A borderless panel above the menu bar that can take keyboard focus without activating Visor,
/// so the app you were in stays frontmost while you type into the terminal.
final class NotchWindow: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        // A floating panel, first: setting `isFloatingPanel` resets the level to `.floating`.
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        worksWhenModal = true
        // Above the menu bar, its status items, and the menus they open, so the notch area is
        // always this panel's to hover and click.
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.popUpMenuWindow)) + 1)
        // A non-key window in an inactive app gets no mouse-moved events unless it asks, and the
        // hover tracking needs them while the pointer is over the panel.
        acceptsMouseMovedEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isMovable = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        appearance = NSAppearance(named: .darkAqua)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }


    /// Logs each press and release that reaches the panel, with what it hit, so a click that
    /// does nothing can be traced in the unified log.
    override func sendEvent(_ e: NSEvent) {
        if [.leftMouseDown, .leftMouseUp, .rightMouseDown].contains(e.type) {
            let p = e.locationInWindow
            let hit = contentView?.hitTest(p).map { String(describing: type(of: $0)) } ?? "nothing"
            Log.input.notice("panel \(String(describing: e.type), privacy: .public) at \(Int(p.x), privacy: .public),\(Int(p.y), privacy: .public) key \(self.isKeyWindow, privacy: .public) active \(NSApp.isActive, privacy: .public) hit \(hit, privacy: .public)")
        }
        super.sendEvent(e)
    }
}

/// The closed notch's sides: `angled` follows `NotchProfile`, the notch's own slanted shape;
/// `flat` keeps the sides straight, with a small ear and rounded bottom corners. Chosen in
/// Settings and kept in the `NotchEdges` default, so `-NotchEdges flat` at launch overrides it.
enum NotchEdges: String, CaseIterable {
    case angled, flat
    static let key = "NotchEdges"
    static var current: NotchEdges {
        get { NotchEdges(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .angled }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
    }
    var title: String { self == .angled ? "Angled" : "Flat" }
}

/// The closed outline around the hardware notch in the current `NotchEdges` style. Its width
/// follows the measured notch; only the curves at its sides are fixed.
enum NotchStyle {
    /// The flat style's ear and bottom corner radius.
    static let flatEar: CGFloat = 6
    static let flatBottom: CGFloat = 8
    /// Whether the LEDs hang from a stand-in on a display without a notch; set by the panel
    /// whenever it moves to a display. The stand-in takes the small curve, whatever the edge style.
    static var bare = false

    /// How far the black reaches past each side of the hardware notch, along the screen edge.
    static var reach: CGFloat {
        if bare { return NotchProfile.small.outset }
        return NotchEdges.current == .angled ? NotchProfile.tall.outset : flatEar
    }
    /// How far in from each side of the hardware notch the flat bottom starts.
    static var flatStart: CGFloat {
        if bare { return NotchProfile.small.foot }
        return NotchEdges.current == .angled ? NotchProfile.tall.foot - NotchProfile.tall.outset : flatBottom
    }

    /// The hardware notch's bottom corner radius, as the launch morph draws it. Unmeasured: the
    /// shape sits behind the camera housing, so only the morph's first frames show it.
    static let hardwareCorner: CGFloat = 8

    /// The hardware notch as it is: exactly its rect, straight sides, no ear, round bottom
    /// corners. At launch the black starts here and morphs out to `outline(around:depth:)`.
    static func hardware(_ notch: CGRect) -> NotchOutline {
        NotchOutline(rect: notch, ear: 0.01, bottom: hardwareCorner, flare: 0)
    }

    /// The outline around `notch` (flipped coordinates), `depth` deep from the screen edge.
    static func outline(around notch: CGRect, depth: CGFloat) -> NotchOutline {
        let r = CGRect(x: notch.minX - reach, y: notch.minY, width: notch.width + 2 * reach, height: depth)
        if bare {
            let p = NotchProfile.small
            return NotchOutline(rect: r, ear: p.earSize.width, bottom: p.cornerSize.width, flare: 1, profile: p)
        }
        switch NotchEdges.current {
        case .angled:
            let p = NotchProfile.tall
            return NotchOutline(rect: r, ear: p.earSize.width, bottom: p.cornerSize.width, flare: 1, profile: p)
        case .flat: return NotchOutline(rect: r, ear: flatEar, bottom: flatBottom, flare: 0)
        }
    }
}

/// One outline the panel can take: a rect hanging from the top edge, the "ears" where it meets the
/// screen edge, and the radius of its bottom corners. `NotchShapeView` morphs between outlines by
/// interpolating these numbers.
struct NotchOutline: Equatable {
    var rect: CGRect
    var ear: CGFloat
    var bottom: CGFloat
    /// 0 draws `ear` and `bottom` as quarter curves on vertical sides; 1 draws `profile`. Between
    /// the two, morphs blend the curves. Every field blends in `mix`, so any state animates into
    /// any other.
    var flare: CGFloat = 0
    /// The curve `flare` draws.
    var profile: NotchProfile = .small

    func mix(_ o: NotchOutline, _ t: CGFloat) -> NotchOutline {
        func m(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * t }
        return NotchOutline(rect: CGRect(x: m(rect.minX, o.rect.minX), y: m(rect.minY, o.rect.minY),
                                         width: max(0, m(rect.width, o.rect.width)), height: max(0, m(rect.height, o.rect.height))),
                            ear: max(0, m(ear, o.ear)), bottom: max(0, m(bottom, o.bottom)),
                            flare: min(1, max(0, m(flare, o.flare))),
                            // An outline that doesn't flare takes the other's curve, so the blend
                            // morphs only the flare, not a curve that isn't drawn.
                            profile: flare <= 0 ? o.profile : o.flare <= 0 ? profile : profile.mix(o.profile, t))
    }

    /// The path in flipped coordinates (y grows downward from the screen edge).
    var path: CGPath {
        let r = rect
        // The left side from the top corner down to the start of the flat bottom, as eight
        // cubic segments; the right side mirrors it.
        let side: [Cubic]
        switch flare {
        case ...0: side = classicSide()
        case 1...: side = profile.side(height: r.height, width: r.width)
        default: side = zip(classicSide(), profile.side(height: r.height, width: r.width)).map { $0.mix($1, flare) }
        }
        let p = CGMutablePath()
        func pt(_ q: CGPoint, mirror: Bool) -> CGPoint {
            CGPoint(x: mirror ? r.maxX - q.x : r.minX + q.x, y: r.minY + q.y)
        }
        p.move(to: pt(side[0].a, mirror: false))
        for c in side { p.addCurve(to: pt(c.d, mirror: false), control1: pt(c.b, mirror: false), control2: pt(c.c, mirror: false)) }
        p.addLine(to: pt(side.last!.d, mirror: true))
        for c in side.reversed() { p.addCurve(to: pt(c.a, mirror: true), control1: pt(c.c, mirror: true), control2: pt(c.b, mirror: true)) }
        p.closeSubpath()
        return p
    }

    /// The quarter-curve side: the ear, the vertical edge, and the bottom corner.
    private func classicSide() -> [Cubic] {
        let r = rect
        let e = max(0.01, min(ear, r.width / 4, r.height / 2))
        let b = max(0.01, min(bottom, (r.width - 2 * e) / 2, r.height - e))
        let ear = Cubic.quad(CGPoint(x: 0, y: 0), CGPoint(x: e, y: 0), CGPoint(x: e, y: e)).thirds()
        let edge = Cubic.line(CGPoint(x: e, y: e), CGPoint(x: e, y: r.height - b))
        let corner = Cubic.quad(CGPoint(x: e, y: r.height - b), CGPoint(x: e, y: r.height), CGPoint(x: e + b, y: r.height)).thirds()
        return [Cubic.line(.zero, .zero)] + ear + [edge] + corner
    }
}

/// A cubic Bézier segment.
struct Cubic: Equatable {
    var a, b, c, d: CGPoint

    static func line(_ p: CGPoint, _ q: CGPoint) -> Cubic {
        Cubic(a: p, b: p.lerp(q, 1.0 / 3), c: p.lerp(q, 2.0 / 3), d: q)
    }
    static func quad(_ p: CGPoint, _ ctl: CGPoint, _ q: CGPoint) -> Cubic {
        Cubic(a: p, b: p.lerp(ctl, 2.0 / 3), c: q.lerp(ctl, 2.0 / 3), d: q)
    }
    func mix(_ o: Cubic, _ t: CGFloat) -> Cubic {
        Cubic(a: a.lerp(o.a, t), b: b.lerp(o.b, t), c: c.lerp(o.c, t), d: d.lerp(o.d, t))
    }
    /// Splits at `t` (de Casteljau).
    func split(_ t: CGFloat) -> (Cubic, Cubic) {
        let ab = a.lerp(b, t), bc = b.lerp(c, t), cd = c.lerp(d, t)
        let abc = ab.lerp(bc, t), bcd = bc.lerp(cd, t), m = abc.lerp(bcd, t)
        return (Cubic(a: a, b: ab, c: abc, d: m), Cubic(a: m, b: bcd, c: cd, d: d))
    }
    /// The same curve as three segments, to line up with a three-segment curve in a blend.
    func thirds() -> [Cubic] {
        let (first, rest) = split(1.0 / 3)
        let (second, third) = rest.split(0.5)
        return [first, second, third]
    }
}

extension CGPoint {
    func lerp(_ o: CGPoint, _ t: CGFloat) -> CGPoint { CGPoint(x: x + (o.x - x) * t, y: y + (o.y - y) * t) }
}

/// The notch's side, from one of the canonical curves in `docs/images/`: the left side at 1:1 in
/// points, a flared ear at the screen edge, a side slanting inward, and a wide soft corner into
/// the flat bottom. The right side mirrors it. The ear and the corner keep their size; the slanted
/// edge between them takes up the rest of the height, and a shape shorter than the ear and corner
/// together scales down whole.
struct NotchProfile: Equatable {
    /// Where the ear starts along the screen edge (the small curve runs flat first).
    var lead: CGFloat
    var ear: [Cubic]
    /// The corner, starting where the slanted edge ends.
    var corner: [Cubic]
    /// How far the shape's top corners sit outside the notch it covers.
    var outset: CGFloat

    /// `notch-curve.svg`, 48 points tall: the hardware notch. Its top corners sit 23 points
    /// outside it, a 185 point notch inside a 231 point shape; `-NotchOutset <points>` at launch
    /// overrides the 23.
    static var tall: NotchProfile {
        let v = UserDefaults.standard.double(forKey: "NotchOutset")
        return NotchProfile(lead: 0, ear: [
            Cubic(a: CGPoint(x: 0, y: 0), b: CGPoint(x: 2.35757, y: 0), c: CGPoint(x: 3.53635, y: 0), d: CGPoint(x: 4.578, y: 0.286564)),
            Cubic(a: CGPoint(x: 4.578, y: 0.286564), b: CGPoint(x: 6.33045, y: 0.768669), c: CGPoint(x: 7.86649, y: 1.83315), d: CGPoint(x: 8.93323, y: 3.30474)),
            Cubic(a: CGPoint(x: 8.93323, y: 3.30474), b: CGPoint(x: 9.56729, y: 4.17945), c: CGPoint(x: 9.98119, y: 5.28318), d: CGPoint(x: 10.809, y: 7.49063)),
        ], corner: [
            Cubic(a: CGPoint(x: 20.5494, y: 33.4652), b: CGPoint(x: 22.5145, y: 38.7054), c: CGPoint(x: 23.4971, y: 41.3255), d: CGPoint(x: 25.1987, y: 43.2564)),
            Cubic(a: CGPoint(x: 25.1987, y: 43.2564), b: CGPoint(x: 26.7019, y: 44.9621), c: CGPoint(x: 28.598, y: 46.2761), d: CGPoint(x: 30.7229, y: 47.0847)),
            Cubic(a: CGPoint(x: 30.7229, y: 47.0847), b: CGPoint(x: 33.1283, y: 48), c: CGPoint(x: 35.9266, y: 48), d: CGPoint(x: 41.5232, y: 48)),
        ], outset: v > 0 ? CGFloat(v) : 23)
    }

    /// `notch-curve-standin.svg`, 4 points tall at 1:1: the stand-in on a display without a
    /// notch. It is the small curve at a quarter of its height with the corner stretched inward to
    /// twice the width. The stand-in has nothing to cover, so it sits exactly on its rect.
    static let small = NotchProfile(lead: 1.28365, ear: [
        Cubic(a: CGPoint(x: 1.28365, y: 0), b: CGPoint(x: 2.29776, y: 0), c: CGPoint(x: 2.80481, y: 0), d: CGPoint(x: 3.30339, y: 0.0628855)),
        Cubic(a: CGPoint(x: 3.30339, y: 0.0628855), b: CGPoint(x: 3.74625, y: 0.118743), c: CGPoint(x: 4.18365, y: 0.211567), d: CGPoint(x: 4.61103, y: 0.340385)),
        Cubic(a: CGPoint(x: 4.61103, y: 0.340385), b: CGPoint(x: 5.09218, y: 0.485411), c: CGPoint(x: 5.55553, y: 0.691345), d: CGPoint(x: 6.48223, y: 1.10321)),
    ], corner: [
        Cubic(a: CGPoint(x: 8.6561, y: 2.06938), b: CGPoint(x: 10.2778, y: 2.79015), c: CGPoint(x: 11.0887, y: 3.15053), d: CGPoint(x: 11.9307, y: 3.40433)),
        Cubic(a: CGPoint(x: 11.9307, y: 3.40433), b: CGPoint(x: 12.6786, y: 3.62976), c: CGPoint(x: 13.4441, y: 3.7922), d: CGPoint(x: 14.2191, y: 3.88995)),
        Cubic(a: CGPoint(x: 14.2191, y: 3.88995), b: CGPoint(x: 15.0916, y: 4), c: CGPoint(x: 15.9789, y: 4), d: CGPoint(x: 17.7536, y: 4)),
    ], outset: 0)

    /// `notch-curve-small.svg` at 1:1, 16 points tall.
    static let smallDrawing = NotchProfile(lead: 3.13345, ear: [
        Cubic(a: CGPoint(x: 3.13345, y: 0), b: CGPoint(x: 4.93371, y: 0), c: CGPoint(x: 5.83385, y: 0), d: CGPoint(x: 6.68857, y: 0.189331)),
        Cubic(a: CGPoint(x: 6.68857, y: 0.189331), b: CGPoint(x: 7.44664, y: 0.357255), c: CGPoint(x: 8.17624, y: 0.634645), d: CGPoint(x: 8.85439, y: 1.01278)),
        Cubic(a: CGPoint(x: 8.85439, y: 1.01278), b: CGPoint(x: 9.619, y: 1.43911), c: CGPoint(x: 10.2918, y: 2.03713), d: CGPoint(x: 11.6373, y: 3.23316)),
    ], corner: [
        Cubic(a: CGPoint(x: 19.6347, y: 10.342), b: CGPoint(x: 21.9894, y: 12.435), c: CGPoint(x: 23.1667, y: 13.4815), d: CGPoint(x: 24.5048, y: 14.2276)),
        Cubic(a: CGPoint(x: 24.5048, y: 14.2276), b: CGPoint(x: 25.6916, y: 14.8894), c: CGPoint(x: 26.9684, y: 15.3748), d: CGPoint(x: 28.295, y: 15.6687)),
        Cubic(a: CGPoint(x: 28.295, y: 15.6687), b: CGPoint(x: 29.7908, y: 16), c: CGPoint(x: 31.366, y: 16), d: CGPoint(x: 34.5165, y: 16)),
    ], outset: 0)

    /// `t` of the way from this curve to `o`, point by point; every profile has the same segments,
    /// so any two blend, and a change of state animates the curve along with the rect.
    func mix(_ o: NotchProfile, _ t: CGFloat) -> NotchProfile {
        guard t > 0 else { return self }
        guard t < 1 else { return o }
        return NotchProfile(lead: lead + (o.lead - lead) * t,
                            ear: zip(ear, o.ear).map { $0.mix($1, t) },
                            corner: zip(corner, o.corner).map { $0.mix($1, t) },
                            outset: outset + (o.outset - outset) * t)
    }

    /// This curve `s` times its size.
    func scaled(by s: CGFloat) -> NotchProfile {
        func m(_ c: Cubic) -> Cubic {
            func p(_ q: CGPoint) -> CGPoint { CGPoint(x: q.x * s, y: q.y * s) }
            return Cubic(a: p(c.a), b: p(c.b), c: p(c.c), d: p(c.d))
        }
        return NotchProfile(lead: lead * s, ear: ear.map(m), corner: corner.map(m), outset: outset * s)
    }

    /// The profile for the current display: small on a stand-in, tall on a hardware notch.
    static var current: NotchProfile { NotchStyle.bare ? small : tall }

    private var earEnd: CGPoint { ear.last!.d }
    private var edgeEnd: CGPoint { corner[0].a }
    /// The ear's width and depth, and the corner's.
    var earSize: CGSize { CGSize(width: earEnd.x, height: earEnd.y) }
    var cornerSize: CGSize { CGSize(width: foot - edgeEnd.x, height: corner.last!.d.y - edgeEnd.y) }
    /// Each side's width at the bottom: where the flat part starts, from the shape's edge.
    var foot: CGFloat { corner.last!.d.x }
    /// The slanted edge's run per point of depth.
    var slant: CGFloat { (edgeEnd.x - earEnd.x) / (edgeEnd.y - earEnd.y) }

    /// The left side for a shape `height` tall, from the top corner to the flat bottom: a flat
    /// lead (zero long on the tall curve), three ear segments, the edge, three corner segments.
    func side(height: CGFloat, width: CGFloat) -> [Cubic] {
        let fixed = earSize.height + cornerSize.height
        let s = min(1, height / fixed, width / 2 / foot)
        let edge = max(0, height - fixed * s)
        func scaled(_ c: Cubic, by s: CGFloat, from o: CGPoint, to p: CGPoint) -> Cubic {
            func m(_ q: CGPoint) -> CGPoint { CGPoint(x: p.x + (q.x - o.x) * s, y: p.y + (q.y - o.y) * s) }
            return Cubic(a: m(c.a), b: m(c.b), c: m(c.c), d: m(c.d))
        }
        let earSegs = ear.map { scaled($0, by: s, from: .zero, to: .zero) }
        let top = earSegs.last!.d
        let bottom = CGPoint(x: top.x + edge * slant, y: top.y + edge)
        let cornerSegs = corner.map { scaled($0, by: s, from: edgeEnd, to: bottom) }
        return [Cubic.line(.zero, CGPoint(x: lead * s, y: 0))] + earSegs + [Cubic.line(top, bottom)] + cornerSegs
    }
}

/// Two elements in one window. The notch: a black shape that stays the notch's shape, growing a
/// little on hover and springing back on a click; `setOutline` morphs it. The body: the open
/// panel, a separate element over the notch with dark Liquid Glass (a dark vibrancy material
/// before macOS 26), a radial black gradient that covers the notch as the body fades in, and the
/// content, clipped to a rectangle with round bottom corners. `setBody` scales and fades it in or
/// out. A layer for LEDs sits above both.
final class NotchShapeView: NSView {
    /// The open panel; hidden while closed.
    let body = BodyView()
    let content = FirstMouseView()
    /// LEDs draw here, above the notch and the body.
    let ledLayer = CALayer()
    /// Called with the click's point in this view's flipped coordinates.
    var onClick: ((CGPoint) -> Void)?
    private let material: NSView
    private let shade = CAGradientLayer()
    private let shadeMask = CAShapeLayer()
    private let contentMask = CAShapeLayer()
    /// Clips the whole body; `setBody` grows it down and rolls it up.
    private let bodyMask = CAShapeLayer()
    private let rim = CAShapeLayer()
    /// Clips the rim's stroke to the inside of the body. A stroke is centered on its path, so
    /// unclipped its outer half reached half a point past the edge.
    private let rimClip = CAShapeLayer()
    /// The notch's black shape.
    private let tab = CAShapeLayer()
    private(set) var outline = NotchOutline(rect: .zero, ear: 0, bottom: 0)
    /// The hardware notch, in this view's coordinates. The shade is solid black over all of it.
    var notch: CGRect = .zero { didSet { needsLayout = true } }
    /// The shade's outer ellipse, centered on the top of the notch with its midline on the top edge
    /// of the screen: half its width, and its depth below that edge.
    var shadeRadii = CGSize(width: 760, height: 220) { didSet { needsLayout = true } }
    /// Where the body sits in this view; the whole view when nil.
    var bodyRect: CGRect? { didSet { needsLayout = true } }
    /// The body's bottom corner radius.
    static let bodyCorner: CGFloat = 24

    override init(frame: NSRect) {
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.style = .regular
            glass.cornerRadius = Self.bodyCorner
            glass.tintColor = NSColor(white: 0, alpha: 0.55)
            material = glass
        } else {
            let fx = NSVisualEffectView()
            fx.material = .hudWindow
            fx.blendingMode = .behindWindow
            fx.state = .active
            fx.wantsLayer = true
            fx.layer?.cornerRadius = Self.bodyCorner
            material = fx
        }
        super.init(frame: frame)
        wantsLayer = true
        tab.fillColor = NSColor.black.cgColor
        layer?.addSublayer(tab)
        body.wantsLayer = true
        body.isHidden = true
        addSubview(body)
        material.appearance = NSAppearance(named: .darkAqua)
        material.wantsLayer = true
        body.addSubview(material)
        shade.mask = shadeMask
        body.layer?.addSublayer(shade)
        rim.fillColor = nil
        rim.strokeColor = NSColor(white: 1, alpha: 0.10).cgColor
        rim.lineWidth = 1
        rim.mask = rimClip
        body.layer?.addSublayer(rim)
        content.wantsLayer = true
        body.addSubview(content)
        ledLayer.zPosition = 10
        layer?.addSublayer(ledLayer)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    // The notch acts on the press, and takes the first one even while another app is active;
    // otherwise that press only made the panel key, and the click seemed to miss.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onClick?(convert(event.locationInWindow, from: nil)) }

    /// Called on every move, entry and exit over the view, whether or not Visor is active; the
    /// panel re-checks the hover from it, alongside its event monitors.
    var onPointer: (() -> Void)?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self))
    }
    override func mouseMoved(with event: NSEvent) { onPointer?() }
    override func mouseEntered(with event: NSEvent) { onPointer?() }
    override func mouseExited(with event: NSEvent) { onPointer?() }

    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        tab.frame = bounds
        ledLayer.frame = bounds
        body.frame = bodyRect ?? bounds
        let b = body.bounds
        // The glass's top corners sit above the window, so only its bottom corners show.
        let lift = Self.bodyCorner + 2
        material.frame = CGRect(x: 0, y: -lift, width: b.width, height: b.height + lift)
        content.frame = b
        // AppKit may replace a view's layer mask during layout; set the masks again each pass.
        content.layer?.mask = contentMask
        body.layer?.mask = bodyMask
        bodyMask.frame = b
        bodyMask.path = NotchOutline(rect: b, ear: 0.01, bottom: Self.bodyCorner).path
        let path = NotchOutline(rect: b, ear: 0.01, bottom: Self.bodyCorner).path
        for l in [shade, shadeMask, contentMask, rim, rimClip] { l.frame = b }
        for l in [shadeMask, contentMask, rim, rimClip] { l.path = path }
        shade.zPosition = 1
        rim.zPosition = 2
        content.layer?.zPosition = 3
        layoutShade()
        CATransaction.commit()
    }

    /// A radial ellipse whose horizontal midline is the top edge of the screen, centered over the
    /// notch. Inside the smallest ellipse of the same proportions that holds the whole notch it is
    /// solid black, so the faded-in body covers the notch; from there it fades out to the outer
    /// ellipse.
    private func layoutShade() {
        let size = body.bounds.size
        let notch = self.notch.offsetBy(dx: -body.frame.minX, dy: -body.frame.minY)
        guard size.width > 0, size.height > 0, notch.width > 0 else { return }
        let outer = shadeRadii
        let k = outer.width / outer.height
        // The notch's bottom corners on the ellipse x²/(k·b)² + y²/b² = 1.
        let inner = (pow(notch.width / 2 / k, 2) + pow(notch.height, 2)).squareRoot()
        let solid = min(0.95, inner / outer.height)
        let fade: [(t: CGFloat, alpha: CGFloat)] = [(0, 1), (0.25, 0.72), (0.5, 0.4), (0.75, 0.15), (1, 0)]
        shade.type = .radial
        shade.colors = [NSColor.black.cgColor] + fade.map { NSColor.black.withAlphaComponent($0.alpha).cgColor }
        shade.locations = [0] + fade.map { NSNumber(value: Double(solid + (1 - solid) * $0.t)) }
        // Unit coordinates of the layer; with a flipped view, y 0 is the top edge.
        // The notch's top is the screen's top edge.
        let c = CGPoint(x: notch.midX / size.width, y: notch.minY / size.height)
        shade.startPoint = c
        shade.endPoint = CGPoint(x: c.x + outer.width / size.width, y: c.y + outer.height / size.height)
    }

    /// Shows the body or hides it. Animated, it unrolls down from the top edge of the screen: a
    /// mask with the body's round bottom corners grows from `bodyCorner` deep to the body's full
    /// height, or rolls back up over `duration` on the way out. The content doesn't move or
    /// stretch; the mask reveals it. The notch doesn't change.
    func setBody(open: Bool, animated: Bool, duration: CFTimeInterval? = nil, completion: (() -> Void)? = nil) {
        guard let l = body.layer else { completion?(); return }
        bodyToken += 1
        let token = bodyToken
        layoutSubtreeIfNeeded()
        let b = body.bounds
        let full = NotchOutline(rect: b, ear: 0.01, bottom: Self.bodyCorner).path
        let rolled = NotchOutline(rect: CGRect(x: b.minX, y: b.minY, width: b.width, height: Self.bodyCorner + 1),
                                  ear: 0.01, bottom: Self.bodyCorner).path
        let from = bodyMask.presentation()?.path
        let fromOpacity = l.presentation()?.opacity
        bodyMask.removeAnimation(forKey: "roll")
        l.removeAnimation(forKey: "fade")
        guard animated else {
            l.opacity = 1
            body.isHidden = !open
            completion?()
            return
        }
        // A hidden body starts rolled up, whatever its mask last held.
        let wasHidden = body.isHidden
        body.isHidden = false
        let roll: CABasicAnimation
        if open {
            let s = CASpringAnimation(keyPath: "path")
            s.stiffness = 300; s.damping = 30; s.mass = 1
            s.duration = s.settlingDuration
            roll = s
        } else {
            roll = CABasicAnimation(keyPath: "path")
            roll.duration = duration ?? 0.24
            roll.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0, 0.6, 1)
        }
        roll.fromValue = wasHidden ? rolled : from ?? (open ? rolled : full)
        roll.toValue = open ? full : rolled
        roll.fillMode = .forwards
        roll.isRemovedOnCompletion = false
        // A short fade at the rolled-up end, so the first and last band of glass doesn't pop.
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = wasHidden ? 0 : fromOpacity ?? (open ? 0 : 1)
        fade.toValue = open ? 1 : 0
        fade.duration = 0.1
        if !open { fade.beginTime = l.convertTime(CACurrentMediaTime(), from: nil) + max(0, roll.duration - 0.1) }
        fade.fillMode = .backwards
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            // A later call replaced this one; its completion no longer applies.
            guard let self, self.bodyToken == token else { return }
            self.bodyMask.removeAnimation(forKey: "roll")
            if !open {
                self.body.isHidden = true
                l.opacity = 1
            }
            completion?()
        }
        l.opacity = open ? 1 : 0
        l.add(fade, forKey: "fade")
        bodyMask.add(roll, forKey: "roll")
        CATransaction.commit()
    }

    private var bodyToken = 0


    /// The morph in progress: where it started, where it ends, how it eases, and what runs after.
    private struct Morph {
        var from: NotchOutline, to: NotchOutline
        var start: CFTimeInterval, duration: CFTimeInterval, spring: Bool, bouncy: Bool
        var completion: (() -> Void)?
    }
    private var morph: Morph?
    private var link: CADisplayLink?
    /// Slows morphs by this factor; recordings use it to sample the motion.
    var slowMotion: Double = 1

    /// Moves the notch to `outline`. With `animated`, morphs there: a spring, a bounce, or an
    /// ease-in of `duration`. Every frame sets the path directly, so differing curves blend.
    func setOutline(_ o: NotchOutline, animated: Bool = false, spring: Bool = false, bouncy: Bool = false,
                    duration: CFTimeInterval = 0.2, completion: (() -> Void)? = nil) {
        // A replaced morph's completion is dropped: the state it was finishing no longer holds.
        morph = nil
        guard animated else {
            apply(o)
            completion?()
            return
        }
        morph = Morph(from: outline, to: o, start: CACurrentMediaTime(), duration: bouncy ? 0.9 : spring ? 0.6 : duration,
                      spring: spring || bouncy, bouncy: bouncy, completion: completion)
        if link == nil {
            link = displayLink(target: self, selector: #selector(step))
            link?.add(to: .main, forMode: .common)
        }
    }

    @objc private func step() {
        guard let m = morph else { link?.invalidate(); link = nil; return }
        let t = min(1, (CACurrentMediaTime() - m.start) / (m.duration * slowMotion))
        let e = m.bouncy ? Self.bounce(t * m.duration) : m.spring ? Self.spring(t * m.duration) : Self.easeIn(t)
        apply(m.from.mix(m.to, CGFloat(e)))
        if t >= 1 {
            apply(m.to)
            morph = nil
            link?.invalidate(); link = nil
            m.completion?()
        }
    }

    private func apply(_ o: NotchOutline) {
        outline = o
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tab.path = o.path
        CATransaction.commit()
    }

    /// A damped spring (stiffness 240, damping 24, mass 1) from 0 to 1, at `t` seconds; it overshoots by about 2%.
    private static func spring(_ t: Double) -> Double {
        let w = 240.0.squareRoot(), z = 24 / (2 * w), wd = w * (1 - z * z).squareRoot()
        return 1 - exp(-z * w * t) * (cos(wd * t) + z * w / wd * sin(wd * t))
    }

    /// A looser spring (stiffness 320, damping 11, mass 1): it overshoots by about 36% and settles in about 0.8 seconds.
    private static func bounce(_ t: Double) -> Double {
        let w = 320.0.squareRoot(), z = 11 / (2 * w), wd = w * (1 - z * z).squareRoot()
        return 1 - exp(-z * w * t) * (cos(wd * t) + z * w / wd * sin(wd * t))
    }

    private static func easeIn(_ t: Double) -> Double { t * t * t * 0.4 + t * t * 0.6 }
}

/// A view that takes the first click in an inactive window, rather than spending it on making the
/// window key. The panel's content covers the notch, so a plain view there swallowed that click.
class FirstMouseView: NSView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The open panel's element. Flipped like the notch view, so its content lays out the same; a press
/// on its background goes on to the notch view.
final class BodyView: FirstMouseView {
    override var isFlipped: Bool { true }
}
