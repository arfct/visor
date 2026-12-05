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
}

/// One outline the panel can take: a rect hanging from the top edge, the "ears" where it meets the
/// screen edge, and the radius of its bottom corners. `NotchShapeView` morphs between outlines by
/// interpolating these numbers.
struct NotchOutline: Equatable {
    var rect: CGRect
    var ear: CGFloat
    var bottom: CGFloat

    func mix(_ o: NotchOutline, _ t: CGFloat) -> NotchOutline {
        func m(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * t }
        return NotchOutline(rect: CGRect(x: m(rect.minX, o.rect.minX), y: m(rect.minY, o.rect.minY),
                                         width: max(0, m(rect.width, o.rect.width)), height: max(0, m(rect.height, o.rect.height))),
                            ear: max(0, m(ear, o.ear)), bottom: max(0, m(bottom, o.bottom)))
    }

    /// The path in flipped coordinates (y grows downward from the screen edge).
    var path: CGPath {
        let r = rect
        let e = max(0.01, min(ear, r.width / 4, r.height / 2))
        let b = max(0.01, min(bottom, (r.width - 2 * e) / 2, r.height - e))
        let p = CGMutablePath()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.minX + e, y: r.minY + e), control: CGPoint(x: r.minX + e, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX + e, y: r.maxY - b))
        p.addQuadCurve(to: CGPoint(x: r.minX + e + b, y: r.maxY), control: CGPoint(x: r.minX + e, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - e - b, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.maxX - e, y: r.maxY - b), control: CGPoint(x: r.maxX - e, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - e, y: r.minY + e))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY), control: CGPoint(x: r.maxX - e, y: r.minY))
        p.closeSubpath()
        return p
    }
}

/// The panel's body: dark Liquid Glass (a dark vibrancy material before macOS 26) in the outline,
/// under a black gradient that runs from the notch down a long way into the panel, content clipped
/// to the same outline, and a layer for LEDs above it all. `setOutline` morphs between outlines.
final class NotchShapeView: NSView {
    let content = NSView()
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
    private var masks: [CAShapeLayer] { [shadeMask, contentMask, rim, rimClip] }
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
        content.wantsLayer = true
        addSubview(content)
        ledLayer.zPosition = 10
        layer?.addSublayer(ledLayer)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func mouseUp(with event: NSEvent) { onClick?(convert(event.locationInWindow, from: nil)) }

    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        material.frame = materialFrame(outline)
        content.frame = bounds
        // AppKit may replace a view's layer mask during layout; set the masks again each pass.
        content.layer?.mask = contentMask
        for l in [shade, ledLayer] + masks as [CALayer] { l.frame = bounds }
        shade.zPosition = 1
        rim.zPosition = 2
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
        material.frame = materialFrame(o)
        // The glass draws an edge outside its frame that darkens half a point below the black.
        // While the outline is no deeper than the LED strip the black covers the glass anyway,
        // so it hides.
        material.isHidden = o.rect.maxY <= notch.maxY + NotchLEDs.rim + 0.5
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
