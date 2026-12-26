import AppKit
import VisorCore

/// Settings' picture of the closed notch, at full size over a stand-in desktop, with three
/// simulated sessions lit: one running, one that needs input and one queued. `NotchLEDs` draws
/// them, so the style, the LEDs per session and the motion show as they will on the notch. It
/// takes the shape of the display the LEDs are set to show on, a stand-in where there is no notch.
final class NotchPreview: NSView {
    private static let items: [ActivityItem] = [
        ActivityItem(id: "running", source: "preview", title: "Running", state: .running),
        ActivityItem(id: "input", source: "preview", title: "Needs input", state: .needsInput),
        ActivityItem(id: "queued", source: "preview", title: "Queued", state: .queued),
    ]
    /// Room for the notch and the whole glow under it.
    private static let height: CGFloat = 72

    private let desktop = CAGradientLayer()
    private let shade = NotchShadow.make()
    private let black = CAShapeLayer()
    private let leds = CALayer()

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.masksToBounds = true
        desktop.colors = [NSColor(srgbRed: 0.27, green: 0.34, blue: 0.48, alpha: 1).cgColor,
                          NSColor(srgbRed: 0.16, green: 0.19, blue: 0.29, alpha: 1).cgColor]
        black.fillColor = NSColor.black.cgColor
        for l in [desktop, shade, black, leds] { layer?.addSublayer(l) }
        heightAnchor.constraint(equalToConstant: Self.height).isActive = true
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Preview of the notch with three simulated sessions")
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        refresh()
    }
    override func viewDidUnhide() { super.viewDidUnhide(); refresh() }
    /// Nothing animates while the page is hidden.
    override func viewDidHide() {
        super.viewDidHide()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        leds.sublayers = nil
        CATransaction.commit()
    }

    /// Draws the notch as Settings has it now.
    func refresh() {
        guard !isHiddenOrHasHiddenAncestor, window != nil, bounds.width > 0, let g = NotchGeometry.preferred() else { return }
        let size = g.notch.size
        let notch = CGRect(x: bounds.midX - size.width / 2, y: 0, width: size.width, height: size.height)
        // The panel sets `bare` for the display it is on, which may not be the one drawn here.
        let bare = NotchStyle.bare
        NotchStyle.bare = !g.hasHardwareNotch
        defer { NotchStyle.bare = bare }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for l in [desktop, black, leds] { l.frame = bounds }
        let outline = NotchStyle.outline(around: notch, depth: notch.height + (NotchStyle.bare ? 0 : NotchLEDs.rim))
        black.path = outline.path
        NotchShadow.place(shade, around: outline)
        shade.opacity = Float(NotchLEDs.shadowLevel(Self.items))
        NotchLEDs.render(Self.items, notch: notch, into: leds)
        CATransaction.commit()
    }
}
