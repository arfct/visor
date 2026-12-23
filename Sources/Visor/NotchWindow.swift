import AppKit
import VisorCore

/// A borderless panel above the menu bar that can take keyboard focus without activating Visor,
/// so the app you were in stays frontmost while you type into the terminal.
final class NotchWindow: NSPanel {
    /// The notch's edge and the pointer's light on it draw in this window, above the pointer's
    /// own window level, so the outline stays on top of everything on screen. It takes no
    /// clicks, and follows the panel's frame and its ordering in and out.
    let overlay: NSPanel = {
        let w = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.ignoresMouseEvents = true
        w.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.cursorWindow)) + 1)
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        w.isMovable = false
        w.hidesOnDeactivate = false
        w.isReleasedWhenClosed = false
        w.animationBehavior = .none
        w.appearance = NSAppearance(named: .darkAqua)
        return w
    }()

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
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        super.setFrame(frameRect, display: flag)
        overlay.setFrame(frameRect, display: flag)
    }

    override func orderFrontRegardless() {
        super.orderFrontRegardless()
        overlay.orderFrontRegardless()
    }

    override func orderOut(_ sender: Any?) {
        super.orderOut(sender)
        overlay.orderOut(sender)
    }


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

/// The closed notch's sides: `angled` is `NotchShape.tall`, the notch's own slanted shape;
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

/// Settings' Open on hover: the panel opens when the pointer rests on the notch, as a click
/// would open it. Off unless turned on; `-OpenOnHover YES` at launch overrides it.
enum OpenOnHover {
    static let key = "OpenOnHover"
    static var isOn: Bool {
        get { UserDefaults.standard.bool(forKey: key) }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
}

/// The closed outline around the hardware notch in the current `NotchEdges` style. Its width
/// follows the measured notch; the sides are a `NotchShape`, so every state is a set of numbers
/// and morphs between states interpolate them.
enum NotchStyle {
    /// Whether the LEDs hang from a stand-in on a display without a notch; set by the panel
    /// whenever it moves to a display. The stand-in takes the stand-in curve, whatever the edge style.
    static var bare = false

    /// The hardware notch's bottom corner radius. Unmeasured: the shape sits behind the camera
    /// housing, so only the launch morph's first frames show it.
    static let hardwareCorner: CGFloat = 8

    /// The sides for the current display and edge style. `-NotchOutset <points>` at launch
    /// overrides the angled shape's 23 point outset.
    static var shape: NotchShape { shape(bare: bare) }

    private static func shape(bare: Bool) -> NotchShape {
        if bare { return .standin }
        switch NotchEdges.current {
        case .angled:
            var s = NotchShape.tall
            let v = UserDefaults.standard.double(forKey: "NotchOutset")
            if v > 0 { s.outset = CGFloat(v) }
            return s
        case .flat: return .flat
        }
    }

    /// How far the black reaches past each side of the hardware notch, along the screen edge.
    static var reach: CGFloat { shape.outset }

    /// Width of the flat part of `notch`, where the LEDs sit. Settings can measure another
    /// screen's notch without changing the current panel's shape.
    static func flatWidth(_ notch: CGRect, bare: Bool = NotchStyle.bare) -> CGFloat {
        let s = shape(bare: bare)
        let width = notch.width + 2 * s.outset
        return width - 2 * s.foot(height: notch.height, width: width)
    }

    /// Where the outline's bottom corners sit, left and right, for `notch`: the vertices its
    /// lower corners round, in the same horizontal coordinates as `notch`.
    static func lowerSpan(_ notch: CGRect) -> (minX: CGFloat, maxX: CGFloat) {
        let s = shape, width = notch.width + 2 * s.outset
        let depth = notch.height + (bare ? 0 : NotchLEDs.rim)
        let v = s.bottomVertex(height: depth, width: width)
        return (notch.minX - s.outset + v, notch.maxX + s.outset - v)
    }

    /// The hardware notch as it is: exactly its rect, straight sides, no ear, round bottom
    /// corners. At launch the black starts here and morphs out to `outline(around:depth:)`.
    static func hardware(_ notch: CGRect) -> NotchOutline {
        NotchOutline(rect: notch, shape: .hardware(corner: hardwareCorner))
    }

    /// The outline around `notch` (flipped coordinates), `depth` deep from the screen edge.
    static func outline(around notch: CGRect, depth: CGFloat) -> NotchOutline {
        let s = shape
        let r = CGRect(x: notch.minX - s.outset, y: notch.minY, width: notch.width + 2 * s.outset, height: depth)
        return NotchOutline(rect: r, shape: s)
    }
}

/// A soft dark ellipse behind the notch's black, so the LEDs and their glow stand out against a
/// light desktop. It is centered on the top of the black, reaches `spread` points past it below
/// and to each side, and fades out with a smoothstep: flat at the black's bottom edge and flat
/// again where it ends, with no visible rim at either end.
enum NotchShadow {
    /// How far past the black's bottom and sides the shadow reaches.
    static let spread: CGFloat = 44
    /// The shadow's opacity at the black's bottom edge; `-NotchShadow <n>` at launch overrides
    /// it, and 0 turns it off.
    static var opacity: CGFloat {
        guard UserDefaults.standard.object(forKey: "NotchShadow") != nil else { return 0.1 }
        return CGFloat(UserDefaults.standard.double(forKey: "NotchShadow"))
    }
    /// Samples of the falloff, enough that the gradient's linear steps read as a curve.
    private static let steps = 16

    static func make() -> CAGradientLayer {
        let l = CAGradientLayer()
        l.type = .radial
        l.startPoint = CGPoint(x: 0.5, y: 0.5)
        l.endPoint = CGPoint(x: 1, y: 1)
        let peak = opacity
        l.colors = (0...steps).map { i -> CGColor in
            let u = CGFloat(i) / CGFloat(steps)
            return NSColor(white: 0, alpha: peak * (1 - u * u * (3 - 2 * u))).cgColor
        }
        l.isHidden = peak <= 0
        return l
    }

    /// Fits `l` to `o`: an ellipse centered on the top middle of the outline, solid out to the
    /// black's bottom, then fading over `spread`.
    static func place(_ l: CAGradientLayer, around o: NotchOutline) {
        let r = o.rect
        guard r.width >= 1, r.height >= 1, opacity > 0 else { l.isHidden = true; return }
        l.isHidden = false
        let rx = r.width / 2 + spread, ry = r.height + spread
        l.frame = CGRect(x: r.midX - rx, y: r.minY - ry, width: 2 * rx, height: 2 * ry)
        // The fade starts at the black's bottom: a fraction of the way out along the vertical radius.
        let edge = r.height / ry
        l.locations = (0...steps).map { NSNumber(value: Double(edge + (1 - edge) * CGFloat($0) / CGFloat(steps))) }
    }
}

/// One outline the panel can take: a rect hanging from the top edge with its sides drawn as
/// `shape`. `NotchShapeView` morphs between outlines by interpolating the rect and the shape's
/// numbers together, so any state animates into any other.
struct NotchOutline: Equatable {
    var rect: CGRect
    var shape: NotchShape

    /// A rectangle with round bottom corners `corner` points in radius.
    init(rect: CGRect, corner: CGFloat) { self.init(rect: rect, shape: .rounded(corner)) }
    init(rect: CGRect, shape: NotchShape) { self.rect = rect; self.shape = shape }

    func mix(_ o: NotchOutline, _ t: CGFloat) -> NotchOutline {
        func m(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * t }
        return NotchOutline(rect: CGRect(x: m(rect.minX, o.rect.minX), y: m(rect.minY, o.rect.minY),
                                         width: max(0, m(rect.width, o.rect.width)), height: max(0, m(rect.height, o.rect.height))),
                            shape: shape.mix(o.shape, t))
    }

    /// The path in flipped coordinates (y grows downward from the screen edge).
    var path: CGPath { trace(closed: true) }

    /// The outline's visible edge: the sides and the bottom, without the run along the top edge
    /// of the screen, which is the display's border rather than an edge of the black.
    var edgePath: CGPath { trace(closed: false) }

    private func trace(closed: Bool) -> CGPath {
        let r = rect
        // The left side from the top corner down to the start of the flat bottom, as eight
        // cubic segments; the right side mirrors it.
        let side = shape.side(height: r.height, width: r.width)
        let p = CGMutablePath()
        func pt(_ q: CGPoint, mirror: Bool) -> CGPoint {
            CGPoint(x: mirror ? r.maxX - q.x : r.minX + q.x, y: r.minY + q.y)
        }
        p.move(to: pt(side[0].a, mirror: false))
        for c in side { p.addCurve(to: pt(c.d, mirror: false), control1: pt(c.b, mirror: false), control2: pt(c.c, mirror: false)) }
        p.addLine(to: pt(side.last!.d, mirror: true))
        for c in side.reversed() { p.addCurve(to: pt(c.a, mirror: true), control1: pt(c.c, mirror: true), control2: pt(c.b, mirror: true)) }
        if closed { p.closeSubpath() }
        return p
    }
}

/// Two elements in one window. The notch: a black shape that stays the notch's shape, growing a
/// little on hover and springing back on a click; `setOutline` morphs it. The body: the open
/// panel, a separate element over the notch with dark Liquid Glass (a dark vibrancy material
/// before macOS 26), a radial black gradient that covers the notch as the body fades in, and the
/// content, clipped to a rectangle with round bottom corners. `setBody` scales and fades it in or
/// out. A layer for LEDs sits above both. The notch's edge and the glint draw in `overlay`, the
/// content of the panel's overlay window, above the pointer.
final class NotchShapeView: NSView {
    /// The open panel; hidden while closed.
    let body = BodyView()
    let content = FirstMouseView()
    /// LEDs draw here, above the notch and the body.
    let ledLayer = CALayer()
    /// The edge and the glint draw here: the content of `NotchWindow.overlay`, the same size as
    /// this view, above the pointer.
    let overlay = OverlayView()
    /// Called with the click's point in this view's flipped coordinates.
    var onClick: ((CGPoint) -> Void)?
    private let material: NSView
    private let shade = CAGradientLayer()
    private let shadeMask = CAShapeLayer()
    /// The notch's black shape inside the body, over the light shade; hidden when dark, where the
    /// shade's own black covers the notch.
    private let notchFill = CAShapeLayer()
    private let contentMask = CAShapeLayer()
    /// Clips the whole body; `setBody` grows it down and rolls it up.
    private let bodyMask = CAShapeLayer()
    private let rim = CAShapeLayer()
    /// Clips the rim's stroke to the inside of the body. A stroke is centered on its path, so
    /// unclipped its outer half reached half a point past the edge.
    private let rimClip = CAShapeLayer()
    /// The notch's black shape.
    private let tab = CAShapeLayer()
    /// The soft shadow around the black (`NotchShadow`), under it, only while LEDs are lit and the body is closed.
    private let notchShadow = NotchShadow.make()
    /// A faint white line just outside the black's edge, so the notch shows against a dark
    /// background, and over the open body, where it marks the press that closes the panel. In
    /// `overlay`, above the pointer.
    private let edge = CAShapeLayer()
    /// Clips `edge` to the outside of the black: the bounds less the outline, even-odd.
    private let edgeClip = CAShapeLayer()
    /// The edge line carried on along the top of the screen from each top corner of the outline to
    /// the side of the open panel, fading out, so the line ends where the panel would.
    /// Hidden while the panel is open, whose own top runs there.
    private let edgeWings = [CAGradientLayer(), CAGradientLayer()]
    private let edgeWingsLayer = CALayer()
    /// The glint: while the pointer is behind the hardware notch, where the system hides it, the
    /// black's edge catches its light, open or closed, so it shows where the pointer went. Two
    /// lights of EDR white centered on the pointer, each a radial fade showing through a soft band
    /// along the edge: a narrow bright one and a wide halo. Both are clipped to the outside of the
    /// black by `glintClip`, so the light sits behind the notch and none shows inside it. In
    /// `overlay`, above the pointer.
    private let glint = CALayer()
    /// The bounds less the outline, even-odd: the outside of the black.
    private let glintClip = CAShapeLayer()
    private let glintCore = CAGradientLayer()
    private let glintHalo = CAGradientLayer()
    /// Each light's band: strokes of the edge, nested from widest to narrowest, whose alphas
    /// stack to fall off smoothly from the edge outward (`softBand`).
    private let glintCoreBand = CALayer()
    private let glintHaloBand = CALayer()
    /// Where the glint is centered, in this view's coordinates; nil while it's out.
    private(set) var glintPoint: CGPoint?
    /// How far each band reaches past the edge, in points.
    static let glintCoreReach: CGFloat = 5
    static let glintHaloReach: CGFloat = 18
    /// The bright stroke's reach from the pointer, and the halo's.
    static let glintRadius: CGFloat = 64
    static let glintHaloRadius: CGFloat = 52
    /// The bright stroke's brightness and the halo's peak, relative to SDR white; above 1 draws
    /// in EDR where the display has headroom.
    static let glintBrightness: CGFloat = 2.5
    static let glintHaloBrightness: CGFloat = 1.2
    private(set) var outline = NotchOutline(rect: .zero, corner: 0)
    /// Where the notice bubble's black joins the notch's bottom, left to right in this view's
    /// coordinates: the edge line and the glint stop there, so no line crosses the black.
    var edgeGap: ClosedRange<CGFloat>? {
        didSet {
            guard edgeGap != oldValue else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            edgeClip.path = edgeClipPath(outline)
            glintClip.path = edgeClipPath(outline)
            CATransaction.commit()
        }
    }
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
        notchShadow.opacity = 0
        layer?.addSublayer(notchShadow)
        layer?.addSublayer(tab)
        edge.fillColor = nil
        edge.strokeColor = NSColor(white: 1, alpha: 0.22).cgColor
        // Centered on the edge and clipped to the outside, so one point shows.
        edge.lineWidth = 2
        edge.lineJoin = .round
        edgeClip.fillRule = .evenOdd
        edgeClip.fillColor = NSColor.black.cgColor
        edge.mask = edgeClip
        overlay.wantsLayer = true
        overlay.layer?.addSublayer(edge)
        for (i, w) in edgeWings.enumerated() {
            let c = NSColor(white: 1, alpha: 0.22).cgColor, clear = NSColor(white: 1, alpha: 0).cgColor
            // The left wing fades out to the left, the right one to the right.
            w.colors = i == 0 ? [clear, c] : [c, clear]
            w.startPoint = CGPoint(x: 0, y: 0.5)
            w.endPoint = CGPoint(x: 1, y: 0.5)
            edgeWingsLayer.addSublayer(w)
        }
        overlay.layer?.addSublayer(edgeWingsLayer)
        buildGlint()
        body.wantsLayer = true
        body.isHidden = true
        addSubview(body)
        material.wantsLayer = true
        body.addSubview(material)
        shade.mask = shadeMask
        body.layer?.addSublayer(shade)
        notchFill.fillColor = NSColor.black.cgColor
        body.layer?.addSublayer(notchFill)
        rim.fillColor = nil
        rim.lineWidth = 1
        rim.mask = rimClip
        body.layer?.addSublayer(rim)
        content.wantsLayer = true
        body.addSubview(content)
        ledLayer.zPosition = 10
        layer?.addSublayer(ledLayer)
        applyAppearance()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    /// Whether the body draws light: the app's appearance (`PanelAppearance`).
    private var light: Bool { effectiveAppearance.isLight }

    /// The body's colors for the appearance. Dark: the glass tinted black, a white rim, and the
    /// black shade fading out from the notch. Light: the glass tinted white, a black rim, and a
    /// white shade, with the notch's own black shape over it so the notch stays black.
    private func applyAppearance() {
        if #available(macOS 26.0, *), let glass = material as? NSGlassEffectView {
            glass.tintColor = light ? NSColor(white: 1, alpha: 0.55) : NSColor(white: 0, alpha: 0.55)
        } else if let fx = material as? NSVisualEffectView {
            fx.material = light ? .popover : .hudWindow
        }
        rim.strokeColor = (light ? NSColor(white: 0, alpha: 0.10) : NSColor(white: 1, alpha: 0.10)).cgColor
        notchFill.isHidden = !light
        layoutShade()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    // The notch acts on the press, and takes the first one even while another app is active;
    // otherwise that press only made the panel key, and the click seemed to miss.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        // How long the press waited for the main thread: a busy main thread shows as a late open.
        let wait = (ProcessInfo.processInfo.systemUptime - event.timestamp) * 1000
        Log.input.notice("press on the notch, \(Int(wait), privacy: .public) ms after it happened")
        onClick?(convert(event.locationInWindow, from: nil))
    }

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
        overlay.frame = bounds
        edge.frame = bounds
        edgeWingsLayer.frame = bounds
        edgeClip.frame = bounds
        edgeClip.path = edgeClipPath(outline)
        placeEdgeWings()
        ledLayer.frame = bounds
        for l in glintLayers { l.frame = bounds }
        placeGlint()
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
        bodyMask.path = NotchOutline(rect: b, corner: Self.bodyCorner).path
        let path = NotchOutline(rect: b, corner: Self.bodyCorner).path
        for l in [shade, shadeMask, contentMask, rim, rimClip, notchFill] { l.frame = b }
        placeNotchFill()
        for l in [shadeMask, contentMask, rim, rimClip] { l.path = path }
        shade.zPosition = 1
        notchFill.zPosition = 1.5
        rim.zPosition = 2
        content.layer?.zPosition = 3
        layoutShade()
        CATransaction.commit()
    }

    /// A radial ellipse whose horizontal midline is the top edge of the screen, centered over the
    /// notch. Inside the smallest ellipse of the same proportions that holds the whole notch it is
    /// solid black, so the faded-in body covers the notch; from there it fades out to the outer
    /// ellipse.
    /// The notch's black, in the body's coordinates: the current outline.
    private func placeNotchFill() {
        var t = CGAffineTransform(translationX: -body.frame.minX, y: -body.frame.minY)
        notchFill.path = outline.path.copy(using: &t)
    }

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
        let ink = light ? NSColor.white : NSColor.black
        shade.colors = [ink.cgColor] + fade.map { ink.withAlphaComponent($0.alpha * (light ? 0.6 : 1)).cgColor }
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
        let full = NotchOutline(rect: b, corner: Self.bodyCorner).path
        let rolled = NotchOutline(rect: CGRect(x: b.minX, y: b.minY, width: b.width, height: Self.bodyCorner + 1),
                                  corner: Self.bodyCorner).path
        let from = bodyMask.presentation()?.path
        let fromOpacity = l.presentation()?.opacity
        bodyMask.removeAnimation(forKey: "roll")
        l.removeAnimation(forKey: "fade")
        bodyOpen = open
        fadeShadow(duration: animated ? 0.2 : 0)
        let wingsFrom = edgeWingsLayer.presentation()?.opacity
        edgeWingsLayer.removeAnimation(forKey: "fade")
        guard animated else {
            l.opacity = 1
            edgeWingsLayer.opacity = open ? 0 : 1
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
        // The edge's wings fade the other way on the same beat.
        let wings = fade.copy() as! CABasicAnimation
        wings.fromValue = wasHidden ? 1 : wingsFrom ?? (open ? 1 : 0)
        wings.toValue = open ? 0 : 1
        if !open { wings.beginTime = edgeWingsLayer.convertTime(CACurrentMediaTime(), from: nil) + max(0, roll.duration - 0.1) }
        edgeWingsLayer.opacity = open ? 0 : 1
        edgeWingsLayer.add(wings, forKey: "fade")
        bodyMask.add(roll, forKey: "roll")
        CATransaction.commit()
    }

    private var bodyToken = 0

    /// How strong the shadow is while the panel is closed, 0 to 1 (`NotchLEDs.shadowLevel`): 0 with
    /// nothing lit. A change fades in as the LEDs arrive, or out as they leave.
    var shadowLevel: Double = 0 {
        didSet { if shadowLevel != oldValue { fadeShadow(duration: 0.4) } }
    }
    private var bodyOpen = false

    /// Takes the shadow to `shadowLevel`, or to nothing under the open body, which brings its own shade.
    private func fadeShadow(duration: CFTimeInterval) {
        let to = bodyOpen ? 0 : Float(shadowLevel)
        guard notchShadow.opacity != to else { return }
        if duration > 0 {
            let a = CABasicAnimation(keyPath: "opacity")
            a.fromValue = notchShadow.presentation()?.opacity ?? notchShadow.opacity
            a.toValue = to
            a.duration = duration
            a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            notchShadow.add(a, forKey: "fade")
        } else {
            notchShadow.removeAnimation(forKey: "fade")
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        notchShadow.opacity = to
        CATransaction.commit()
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
        NotchShadow.place(notchShadow, around: o)
        edge.path = o.edgePath
        edgeClip.path = edgeClipPath(o)
        placeEdgeWings()
        glintClip.path = edgeClipPath(o)
        for band in [glintCoreBand, glintHaloBand] {
            for case let s as CAShapeLayer in band.sublayers ?? [] { s.path = o.edgePath }
        }
        placeNotchFill()
        CATransaction.commit()
    }

    /// One point tall along the top, as the edge line shows there, from the outline's top corners
    /// out to the open panel's sides; none where the outline is as wide as the panel.
    private func placeEdgeWings() {
        let r = outline.rect
        // The window is the open panel's width; `bodyRect` is that panel while it is open.
        let open = bodyRect ?? bounds
        let left = max(0, r.minX - open.minX), right = max(0, open.maxX - r.maxX)
        edgeWings[0].frame = CGRect(x: r.minX - left, y: r.minY, width: left, height: 1)
        edgeWings[1].frame = CGRect(x: r.maxX, y: r.minY, width: right, height: 1)
        for w in edgeWings { w.isHidden = w.frame.width < 1 || edge.isHidden }
    }

    private func edgeClipPath(_ o: NotchOutline) -> CGPath {
        let p = CGMutablePath()
        p.addRect(bounds.insetBy(dx: -4, dy: -4))
        p.addPath(o.path)
        // Under the flat bottom the gap is outside the black, so even-odd cuts it out.
        if let g = edgeGap { p.addRect(CGRect(x: g.lowerBound, y: o.rect.maxY, width: g.upperBound - g.lowerBound, height: 2)) }
        return p
    }

    private func buildGlint() {
        glint.opacity = 0
        glintClip.fillRule = .evenOdd
        glintClip.fillColor = NSColor.black.cgColor
        glint.mask = glintClip
        for (g, band, reach, peak) in [(glintHalo, glintHaloBand, Self.glintHaloReach, Self.glintHaloBrightness),
                                       (glintCore, glintCoreBand, Self.glintCoreReach, Self.glintBrightness)] {
            Self.softBand(band, reach: reach)
            g.type = .radial
            let fade: [(t: CGFloat, alpha: CGFloat)] = [(0, 1), (0.18, 0.85), (0.45, 0.4), (0.75, 0.1), (1, 0)]
            g.colors = fade.map { NSColor(white: 1, alpha: $0.alpha).cgColor }
            g.locations = fade.map { NSNumber(value: Double($0.t)) }
            // A gradient's colors are clamped to SDR, so the light is a solid layer of EDR white
            // shaped by the radial fade, inside a layer shaped by the stroke.
            let light = CALayer()
            light.backgroundColor = Palette.ledGlow(.white, brightness: peak)
            if #available(macOS 26.0, *) { light.preferredDynamicRange = .high } else { light.wantsExtendedDynamicRangeContent = true }
            light.mask = g
            let shaped = CALayer()
            shaped.mask = band
            shaped.addSublayer(light)
            glintLit.append(contentsOf: [light, shaped])
            glint.addSublayer(shaped)
        }
        overlay.layer?.addSublayer(glint)
    }

    /// Fills `band` with strokes of the edge, centered on it and `reach` points wide on each side
    /// at the widest, whose alphas stack to `(1 - d)²` at a fraction `d` of the way out: brightest
    /// at the edge, with no hard outer edge. Only the outside half shows, past `glintClip`.
    private static func softBand(_ band: CALayer, reach: CGFloat, steps: Int = 16) {
        let target = { (i: Int) -> CGFloat in
            let d = (CGFloat(i) - 0.5) / CGFloat(steps)
            return (1 - d) * (1 - d)
        }
        // Stroke i (1 is the narrowest) covers the rings 1...i; the alphas over ring i multiply
        // out to its target: (1 - target(i)) = Π over j ≥ i of (1 - alpha(j)).
        var alphas = [CGFloat](repeating: 0, count: steps + 1)
        for i in stride(from: steps, through: 1, by: -1) {
            let outer = i == steps ? 0 : target(i + 1)
            alphas[i] = 1 - (1 - target(i)) / (1 - outer)
        }
        band.sublayers = nil
        for i in stride(from: steps, through: 1, by: -1) {
            let s = CAShapeLayer()
            s.fillColor = nil
            s.strokeColor = NSColor(white: 0, alpha: alphas[i]).cgColor
            s.lineWidth = 2 * reach * CGFloat(i) / CGFloat(steps)
            s.lineCap = .round
            s.lineJoin = .round
            band.addSublayer(s)
        }
    }

    /// The layers that make up the glint, each the size of the view.
    private var glintLit: [CALayer] = []
    private var glintLayers: [CALayer] {
        [glint, glintClip, glintCore, glintHalo, glintCoreBand, glintHaloBand] + glintLit
            + (glintCoreBand.sublayers ?? []) + (glintHaloBand.sublayers ?? [])
    }

    /// Lights the edge around `p` (this view's coordinates), following it as it moves, or lets
    /// the light fade with nil.
    func setGlint(_ p: CGPoint?) {
        let wasOn = glintPoint != nil
        glintPoint = p
        if p != nil {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            placeGlint()
            CATransaction.commit()
        }
        // The gradients keep their last place while the light fades.
        guard (p != nil) != wasOn else { return }
        let on = p != nil
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = glint.presentation()?.opacity ?? glint.opacity
        a.toValue = on ? 1 : 0
        a.duration = on ? 0.12 : 0.25
        glint.opacity = on ? 1 : 0
        glint.add(a, forKey: "fade")
    }

    /// Centers both gradients on the glint's point, as circles in this view's points.
    private func placeGlint() {
        guard let p = glintPoint, bounds.width > 0, bounds.height > 0 else { return }
        let c = CGPoint(x: p.x / bounds.width, y: p.y / bounds.height)
        for (g, r) in [(glintCore, Self.glintRadius), (glintHalo, Self.glintHaloRadius)] {
            g.startPoint = c
            g.endPoint = CGPoint(x: c.x + r / bounds.width, y: c.y + r / bounds.height)
        }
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

/// The overlay window's content: flipped like the notch view, so the edge and the glint share
/// its coordinates.
final class OverlayView: NSView {
    override var isFlipped: Bool { true }
}

/// The open panel's element. Flipped like the notch view, so its content lays out the same; a press
/// on its background goes on to the notch view.
final class BodyView: FirstMouseView {
    override var isFlipped: Bool { true }
}
