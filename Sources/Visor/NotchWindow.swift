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
/// screen edge, and the radius of its bottom corners. Every outline has the same path elements, so
/// Core Animation can morph any one into any other.
struct NotchOutline: Equatable {
    var rect: CGRect
    var ear: CGFloat
    var bottom: CGFloat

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

/// The panel's body: a see-through dark fill in the outline, solid black along the top where it
/// meets the notch, content clipped to the same outline, and a layer for LEDs above it all.
/// `setOutline` morphs between outlines.
final class NotchShapeView: NSView {
    let content = NSView()
    /// LEDs draw here, above the fill and outside the clip.
    let ledLayer = CALayer()
    var onClick: (() -> Void)?
    private let fill = CAGradientLayer()
    private let fillMask = CAShapeLayer()
    private let contentMask = CAShapeLayer()
    private let rim = CAShapeLayer()
    private(set) var outline = NotchOutline(rect: .zero, ear: 0, bottom: 0)
    /// Height of the solid band at the top, normally the notch's height.
    var solidHeight: CGFloat = 32 { didSet { needsLayout = true } }
    /// Opacity of the fill below the solid band.
    var bodyOpacity: CGFloat = 0.5 { didSet { needsLayout = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        fill.mask = fillMask
        layer?.addSublayer(fill)
        rim.fillColor = nil
        rim.strokeColor = NSColor(white: 1, alpha: 0.12).cgColor
        rim.lineWidth = 1
        layer?.addSublayer(rim)
        content.wantsLayer = true
        content.layer?.mask = contentMask
        addSubview(content)
        ledLayer.zPosition = 10
        layer?.addSublayer(ledLayer)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func mouseUp(with event: NSEvent) { onClick?() }

    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for l in [fill, fillMask, contentMask, rim, ledLayer] as [CALayer] { l.frame = bounds }
        content.frame = bounds
        let h = max(bounds.height, 1)
        let solid = min(1, solidHeight / h)
        let body = NSColor(white: 0.03, alpha: bodyOpacity).cgColor
        fill.colors = [NSColor.black.cgColor, NSColor.black.cgColor, body, body]
        fill.locations = [0, NSNumber(value: Double(solid)), NSNumber(value: Double(min(1, solid + 28 / h))), 1]
        fill.startPoint = CGPoint(x: 0.5, y: 0)
        fill.endPoint = CGPoint(x: 0.5, y: 1)
        CATransaction.commit()
    }

    /// Moves to `outline`. With `animated`, morphs there: a spring on the way out of the notch,
    /// an ease-in of `duration` on the way back.
    func setOutline(_ o: NotchOutline, animated: Bool = false, spring: Bool = false, duration: CFTimeInterval = 0.2,
                    completion: (() -> Void)? = nil) {
        // Mid-morph, start from where the outline is on screen; otherwise from the model path, because
        // the presentation layer can lag a frame behind an outline set without animation.
        let inFlight = fillMask.animation(forKey: "morph") != nil
        let from = (inFlight ? fillMask.presentation()?.path : nil) ?? fillMask.path ?? o.path
        let to = o.path
        outline = o
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock(completion)
        for l in [fillMask, contentMask, rim] {
            l.removeAnimation(forKey: "morph")
            l.path = to
            guard animated else { continue }
            let a: CABasicAnimation
            if spring {
                let s = CASpringAnimation(keyPath: "path")
                s.mass = 1; s.stiffness = 240; s.damping = 24
                s.duration = s.settlingDuration
                a = s
            } else {
                a = CABasicAnimation(keyPath: "path")
                a.duration = duration
                a.timingFunction = CAMediaTimingFunction(controlPoints: 0.5, 0, 0.9, 0.5)
            }
            a.fromValue = from
            a.toValue = to
            l.add(a, forKey: "morph")
        }
        CATransaction.commit()
    }
}
