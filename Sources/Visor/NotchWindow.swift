import AppKit

/// A borderless panel above the menu bar that can take keyboard focus without activating Visor,
/// so the app you were in stays frontmost while you type into the terminal.
final class NotchWindow: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 2)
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
    /// On a display without a notch, the stand-in tab's ear and bottom corner radius.
    static let bareCurve: CGFloat = 2

    /// Whether the LEDs hang from a stand-in on a display without a notch; set by the panel
    /// whenever it moves to a display. The stand-in is a thin tab with small curves, whatever
    /// the edge style.
    static var bare = false

    /// How far the black reaches past each side of the hardware notch, along the screen edge.
    static var reach: CGFloat {
        if bare { return bareCurve }
        return NotchEdges.current == .angled ? NotchProfile.outset : flatEar
    }
    /// How far in from each side of the hardware notch the flat bottom starts.
    static var flatStart: CGFloat {
        if bare { return bareCurve }
        return NotchEdges.current == .angled ? NotchProfile.foot - NotchProfile.outset : flatBottom
    }

    /// The outline around `notch` (flipped coordinates), `depth` deep from the screen edge.
    static func outline(around notch: CGRect, depth: CGFloat) -> NotchOutline {
        let r = CGRect(x: notch.minX - reach, y: notch.minY, width: notch.width + 2 * reach, height: depth)
        if bare { return NotchOutline(rect: r, ear: bareCurve, bottom: min(bareCurve, depth / 2), flare: 0) }
        switch NotchEdges.current {
        case .angled: return NotchOutline(rect: r, ear: NotchProfile.ear.width, bottom: NotchProfile.corner.width, flare: 1)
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
    /// 0 draws `ear` and `bottom` as quarter curves on vertical sides; 1 draws `NotchProfile`,
    /// the notch's own shape. Between the two, morphs blend the curves.
    var flare: CGFloat = 0

    func mix(_ o: NotchOutline, _ t: CGFloat) -> NotchOutline {
        func m(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * t }
        return NotchOutline(rect: CGRect(x: m(rect.minX, o.rect.minX), y: m(rect.minY, o.rect.minY),
                                         width: max(0, m(rect.width, o.rect.width)), height: max(0, m(rect.height, o.rect.height))),
                            ear: max(0, m(ear, o.ear)), bottom: max(0, m(bottom, o.bottom)),
                            flare: min(1, max(0, m(flare, o.flare))))
    }

    /// The path in flipped coordinates (y grows downward from the screen edge).
    var path: CGPath {
        let r = rect
        // The left side from the top corner down to the start of the flat bottom, as seven
        // cubic segments; the right side mirrors it.
        let side: [Cubic]
        switch flare {
        case ...0: side = classicSide()
        case 1...: side = NotchProfile.side(height: r.height, width: r.width)
        default: side = zip(classicSide(), NotchProfile.side(height: r.height, width: r.width)).map { $0.mix($1, flare) }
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
        return ear + [edge] + corner
    }
}

/// A cubic Bézier segment.
struct Cubic {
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

/// The notch's shape, from Nicholas's 231 by 33 point drawing: a flared ear at the screen edge,
/// a side slanting inward, and a wide soft corner into the flat bottom. Mirrored from its left
/// side so the two halves match. The ear and the corner keep their size; the slanted edge
/// between them takes up the rest of the height.
enum NotchProfile {
    /// How far the shape's top corners sit outside the hardware notch. In the drawing, 23 points:
    /// a 185 point notch inside a 231 point shape. It covers a notch whose bottom corners have a
    /// radius of 4 points or more; `-NotchOutset <points>` at launch overrides it.
    static var outset: CGFloat {
        let v = UserDefaults.standard.double(forKey: "NotchOutset")
        return v > 0 ? CGFloat(v) : 23
    }
    /// The ear's width and depth, and the corner's.
    static let ear = CGSize(width: 12.2185, height: 8.04791)
    static let corner = CGSize(width: 37.3788 - 16.5581, height: 32.9853 - 18.9015)
    /// Each side's width at the bottom: where the flat part starts, from the shape's edge.
    static let foot: CGFloat = 37.3788
    /// The slanted edge's run per point of depth.
    static let slant: CGFloat = (16.5581 - 12.2185) / (18.9015 - 8.04791)

    /// The left side for a shape `height` tall, from the top corner to the flat bottom.
    static func side(height: CGFloat, width: CGFloat) -> [Cubic] {
        // Shorter than the ear and corner together, or too narrow for both feet, the whole
        // profile scales down.
        let fixed = ear.height + corner.height
        let s = min(1, height / fixed, width / 2 / foot)
        let edge = max(0, height - fixed * s)
        func P(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * s, y: y * s) }
        let earSegs = [
            Cubic(a: P(0, 0), b: P(3.46273, 0), c: P(5.02744, 0), d: P(6.38024, 0.504775)),
            Cubic(a: P(6.38024, 0.504775), b: P(7.57556, 0.95079), c: P(8.64688, 1.67622), d: P(9.50479, 2.62053)),
            Cubic(a: P(9.50479, 2.62053), b: P(10.4757, 3.68925), c: P(11.0566, 5.14213), d: P(12.2185, 8.04791)),
        ]
        let top = earSegs[2].d
        let bottom = CGPoint(x: top.x + edge * slant, y: top.y + edge)
        // The corner in the drawing's coordinates, relative to where it starts.
        func C(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: bottom.x + (x - 16.5581) * s, y: bottom.y + (y - 18.9015) * s)
        }
        let cornerSegs = [
            Cubic(a: C(16.5581, 18.9015), b: C(18.5933, 23.9916), c: C(19.6109, 26.5366), d: C(21.3119, 28.4079)),
            Cubic(a: C(21.3119, 28.4079), b: C(22.815, 30.0614), c: C(24.692, 31.331), d: C(26.7861, 32.1108)),
            Cubic(a: C(26.7861, 32.1108), b: C(29.156, 32.9933), c: C(31.8969, 32.9906), d: C(37.3788, 32.9853)),
        ]
        return earSegs + [Cubic.line(top, bottom)] + cornerSegs
    }
}

/// The panel's body: dark Liquid Glass (a dark vibrancy material before macOS 26) in the outline,
/// under a black gradient that runs from the notch down a long way into the panel, content clipped
/// to the same outline, and a layer for LEDs above it all. `setOutline` morphs between outlines.
final class NotchShapeView: NSView {
    let content = FirstMouseView()
    /// LEDs draw here, above the fill and outside the clip.
    let ledLayer = CALayer()
    /// Called with the click's point in this view's flipped coordinates.
    var onClick: ((CGPoint) -> Void)?
    private let material: NSView
    private let shade = CAGradientLayer()
    private let shadeMask = CAShapeLayer()
    private let contentMask = CAShapeLayer()
    private let rim = CAShapeLayer()
    /// Clips the rim's stroke to the inside of the outline. A stroke is centered on its path, so
    /// unclipped its outer half reached half a point past the black.
    private let rimClip = CAShapeLayer()
    /// Clips the glass to the outline while it blends from the notch's slanted sides, which its
    /// straight ones would otherwise cross.
    private let glassMask = CAShapeLayer()
    private var masks: [CAShapeLayer] { [shadeMask, contentMask, rim, rimClip] }
    /// The notch's own shape, held still in black while the panel's rectangle grows out from
    /// under it and back.
    private let tab = CAShapeLayer()
    /// Solid black over the notch's own shape while it's closed. The shade fades out from an
    /// ellipse around the hardware notch, and the shape reaches past it, so the shade alone left
    /// its outer parts see-through.
    private let solid = CAShapeLayer()
    var tabOutline: NotchOutline? {
        didSet {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            tab.path = tabOutline?.path
            CATransaction.commit()
        }
    }
    private(set) var outline = NotchOutline(rect: .zero, ear: 0, bottom: 0)
    /// The hardware notch, in this view's coordinates. The shade is solid black over all of it.
    var notch: CGRect = .zero { didSet { needsLayout = true } }
    /// The shade's outer ellipse, centered on the top of the notch with its midline on the top edge
    /// of the screen: half its width, and its depth below that edge.
    var shadeRadii = CGSize(width: 760, height: 220) { didSet { needsLayout = true } }

    override init(frame: NSRect) {
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.style = .regular
            glass.cornerRadius = 0
            glass.tintColor = NSColor(white: 0, alpha: 0.55)
            material = glass
        } else {
            let fx = NSVisualEffectView()
            fx.material = .hudWindow
            fx.blendingMode = .behindWindow
            fx.state = .active
            material = fx
        }
        super.init(frame: frame)
        wantsLayer = true
        material.appearance = NSAppearance(named: .darkAqua)
        material.wantsLayer = true
        addSubview(material)
        shade.mask = shadeMask
        layer?.addSublayer(shade)
        rim.fillColor = nil
        rim.strokeColor = NSColor(white: 1, alpha: 0.10).cgColor
        rim.lineWidth = 1
        rim.mask = rimClip
        layer?.addSublayer(rim)
        tab.fillColor = NSColor.black.cgColor
        layer?.addSublayer(tab)
        solid.fillColor = NSColor.black.cgColor
        layer?.addSublayer(solid)
        content.wantsLayer = true
        addSubview(content)
        ledLayer.zPosition = 10
        layer?.addSublayer(ledLayer)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    // The notch acts on the press, and takes the first one even while another app is active;
    // otherwise that press only made the panel key, and the click seemed to miss.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onClick?(convert(event.locationInWindow, from: nil)) }

    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        material.frame = materialFrame(outline)
        maskGlass(outline, path: outline.path)
        content.frame = bounds
        // AppKit may replace a view's layer mask during layout; set the masks again each pass.
        content.layer?.mask = contentMask
        for l in [shade, ledLayer, tab, solid] + masks as [CALayer] { l.frame = bounds }
        solid.zPosition = 2.4
        shade.zPosition = 1
        rim.zPosition = 2
        tab.zPosition = 2.5
        layoutShade()
        content.layer?.zPosition = 3
        CATransaction.commit()
    }

    /// A radial ellipse whose horizontal midline is the top edge of the screen, centered over the notch. Inside the smallest ellipse of the
    /// same proportions that holds the whole notch it is solid black; from there it fades out to the
    /// outer ellipse.
    private func layoutShade() {
        let size = bounds.size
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

    /// The glass draws its own edge highlight around its frame, outside any mask, so rather than being
    /// masked it takes the outline's shape: its frame spans the outline inside the ears, its top
    /// corners sit above the window, and its corner radius is the outline's. The black band covers the ears.
    private func maskGlass(_ o: NotchOutline, path: CGPath) {
        guard o.flare > 0, let layer = material.layer else { material.layer?.mask = nil; return }
        var shift = CGAffineTransform(translationX: -material.frame.minX, y: -material.frame.minY)
        glassMask.frame = material.bounds
        glassMask.path = path.copy(using: &shift)
        layer.mask = glassMask
    }

    private func materialFrame(_ o: NotchOutline) -> CGRect {
        let e = max(0.01, min(o.ear, o.rect.width / 4, o.rect.height / 2))
        let lift = o.bottom + 2
        return CGRect(x: o.rect.minX + e, y: o.rect.minY - lift, width: max(0, o.rect.width - 2 * e),
                      height: o.rect.height + lift)
    }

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

    /// Moves to `outline`. With `animated`, morphs there: a spring on the way out of the notch, an
    /// ease-in of `duration` on the way back. The glass can't follow a Core Animation path or bounds
    /// animation, so every frame sets the paths and the glass frame directly.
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
        let path = o.path
        for l in masks { l.path = path }
        // Shallow enough to be the closed notch, hovered or not, in either edge style.
        let closed = o.rect.maxY <= notch.maxY + NotchLEDs.rim + PanelController.hoverGrowth + 0.5
        solid.path = o.flare > 0 || closed ? path : nil
        material.frame = materialFrame(o)
        maskGlass(o, path: path)
        // The glass draws an edge outside its frame that darkens half a point below the black.
        // While the outline is no deeper than the LED strip the black covers the glass anyway,
        // so it hides.
        // The notch's own shape is all black too, and its slanted sides would show the glass's
        // straight ones.
        material.isHidden = o.flare >= 1 || closed
        if #available(macOS 26.0, *), let glass = material as? NSGlassEffectView {
            glass.cornerRadius = max(0, min(o.bottom, materialFrame(o).width / 2))
        }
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
final class FirstMouseView: NSView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
