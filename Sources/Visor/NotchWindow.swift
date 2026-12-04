import AppKit

/// A borderless panel above the menu bar that can take keyboard focus without activating Visor,
/// so the app you were in stays frontmost while you type into the terminal.
final class NotchWindow: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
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

/// Black fill in the notch's outline: square top edge with small flared "ears" where it meets
/// the screen edge, rounded bottom corners. Clips everything inside it.
final class NotchShapeView: NSView {
    var earRadius: CGFloat = 6 { didSet { needsLayout = true } }
    var bottomRadius: CGFloat = 10 { didSet { needsLayout = true } }
    let content = NSView()
    private let shape = CAShapeLayer()
    private let maskLayer = CAShapeLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(shape)
        shape.fillColor = NSColor.black.cgColor
        content.wantsLayer = true
        content.layer?.mask = maskLayer
        addSubview(content)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    /// Inset the content keeps from the edges, so nothing draws under the ears.
    var contentInsets: NSEdgeInsets { NSEdgeInsets(top: 0, left: earRadius, bottom: 0, right: earRadius) }

    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let path = Self.path(in: bounds, ear: earRadius, bottom: bottomRadius)
        shape.frame = bounds
        shape.path = path
        content.frame = bounds
        maskLayer.frame = bounds
        maskLayer.path = path
        CATransaction.commit()
    }

    /// The outline in flipped coordinates (y grows downward from the screen edge).
    static func path(in r: NSRect, ear: CGFloat, bottom: CGFloat) -> CGPath {
        let w = r.width, h = r.height
        let e = min(ear, w / 4, h / 2), b = min(bottom, (w - 2 * e) / 2, h - e)
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 0, y: 0))
        p.addQuadCurve(to: CGPoint(x: e, y: e), control: CGPoint(x: e, y: 0))
        p.addLine(to: CGPoint(x: e, y: h - b))
        p.addQuadCurve(to: CGPoint(x: e + b, y: h), control: CGPoint(x: e, y: h))
        p.addLine(to: CGPoint(x: w - e - b, y: h))
        p.addQuadCurve(to: CGPoint(x: w - e, y: h - b), control: CGPoint(x: w - e, y: h))
        p.addLine(to: CGPoint(x: w - e, y: e))
        p.addQuadCurve(to: CGPoint(x: w, y: 0), control: CGPoint(x: w - e, y: 0))
        p.closeSubpath()
        return p
    }
}
