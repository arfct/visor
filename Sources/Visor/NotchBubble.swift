import AppKit
import VisorCore

/// Settings' Done and input notices: a bubble drops out of the notch when a chat finishes its
/// turn or asks for something. Off unless turned on; `-ChatNotices YES` at launch overrides it.
enum ChatNoticeSetting {
    static let key = "ChatNotices"
    static var isOn: Bool {
        get { UserDefaults.standard.bool(forKey: key) }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
}

/// The bubble: black, its sides in line with the notch outline's bottom corners, and all four
/// corners smoothed as the notch's lower corners are. It hangs from under the notch, slides down
/// out of it, holds, and slides back up. Its window sits just under the notch
/// window, so while it is up its top is behind the notch's black. A click on it opens the panel.
final class NotchBubble {
    static let height: CGFloat = 46
    /// The corners' radius and smoothing: the notch's lower corners', set with each notice.
    static var corner: (radius: CGFloat, smoothing: CGFloat) {
        let s = NotchStyle.shape
        return (s.cornerRadius, max(s.smoothing, 0.6))
    }
    /// How long a notice stays down.
    static let hold: TimeInterval = 4
    static let dropDuration: CFTimeInterval = 0.45
    static let riseDuration: CFTimeInterval = 0.25

    private let window: NSPanel = {
        let w = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.isFloatingPanel = true
        w.becomesKeyOnlyIfNeeded = true
        // One below the notch window, so the notch's black covers the bubble as it slides.
        w.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.popUpMenuWindow)))
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        w.isMovable = false
        w.hidesOnDeactivate = false
        w.isReleasedWhenClosed = false
        w.animationBehavior = .none
        w.appearance = NSAppearance(named: .darkAqua)
        return w
    }()
    private let content = BubbleView()
    private var generation = 0
    /// Called when the bubble is clicked.
    var onClick: (() -> Void)?
    /// Slows the animations, for recordings.
    var slowMotion: Double = 1

    init() {
        window.contentView = content
        content.onClick = { [weak self] in
            self?.dismiss()
            self?.onClick?()
        }
    }

    var nsWindow: NSWindow { window }
    var isShowing: Bool { window.isVisible }

    /// Drops the bubble under `notch` (screen coordinates) with `notice`, or swaps the text of
    /// the one already down and holds it again. `projectIcon` is the chat's project's icon from
    /// the directory, which its row icon falls back to.
    func show(_ notice: ChatNotice, projectIcon: ActivityIcon? = nil, under notch: NSRect, holdFor hold: TimeInterval = NotchBubble.hold) {
        generation += 1
        let gen = generation
        let span = NotchStyle.lowerSpan(notch)
        let width = span.maxX - span.minX
        let frame = NSRect(x: span.minX, y: notch.minY - Self.height, width: width, height: Self.height)
        content.set(notice, projectIcon: projectIcon)
        if window.isVisible, window.frame == frame {
            content.pulse()
        } else {
            window.setFrame(frame, display: false)
            content.frame = NSRect(origin: .zero, size: frame.size)
            content.layoutSubtreeIfNeeded()
            window.orderFrontRegardless()
            content.slide(down: true, duration: Self.dropDuration * slowMotion)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + hold * slowMotion) { [weak self] in
            guard let self, self.generation == gen else { return }
            self.dismiss()
        }
    }

    /// Slides the bubble back up into the notch.
    func dismiss() {
        guard window.isVisible else { return }
        generation += 1
        let gen = generation
        content.slide(down: false, duration: Self.riseDuration * slowMotion) { [weak self] in
            guard let self, self.generation == gen else { return }
            self.window.orderOut(nil)
        }
    }
}

private final class BubbleView: NSView {
    private let body = CAShapeLayer()
    private let dot = CALayer()
    private let title = NSTextField(labelWithString: "")
    private let line = NSTextField(labelWithString: "")
    /// The chat's row icon, as its row in the list draws it; replaced with each notice.
    private var icon: ItemIconView?
    var onClick: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        body.fillColor = NSColor.black.cgColor
        layer?.addSublayer(body)
        dot.cornerRadius = 4
        dot.shadowOpacity = 0.9
        dot.shadowRadius = 4
        dot.shadowOffset = .zero
        body.addSublayer(dot)
        for (f, size, weight, color) in [(title, 12.0, NSFont.Weight.semibold, NSColor.white),
                                         (line, 11.0, .regular, NSColor(white: 1, alpha: 0.62))] {
            f.font = .systemFont(ofSize: size, weight: weight)
            f.textColor = color
            f.lineBreakMode = .byTruncatingTail
            f.maximumNumberOfLines = 1
            f.wantsLayer = true
            addSubview(f)
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onClick?() }

    func set(_ n: ChatNotice, projectIcon: ActivityIcon?) {
        let item = n.item
        // A leading emoji drawn as the icon leaves the title, as in the row.
        let drawsEmoji = ItemIconView.emoji(for: item, projectIcon: projectIcon) != nil
        title.stringValue = item.isPrivate ? "Private chat"
            : drawsEmoji ? RowText.prefixEmoji(item.title)?.rest ?? item.title : item.title
        icon?.removeFromSuperview()
        let view = ItemIconView(item: item, projectIcon: projectIcon)
        addSubview(view)
        icon = view
        line.stringValue = n.line
        let c = Palette.led(n.item).cgColor
        dot.backgroundColor = c
        dot.shadowColor = c
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let b = bounds, c = NotchBubble.corner
        // Flipped: the shape is drawn from the top left, and this view's y grows upward.
        let rect = NotchShape.continuousRect(width: b.width, height: b.height, radius: c.radius, smoothing: c.smoothing)
        func f(_ q: CGPoint) -> CGPoint { CGPoint(x: q.x, y: b.height - q.y) }
        let p = CGMutablePath()
        p.move(to: f(rect[0].a))
        for k in rect { p.addCurve(to: f(k.d), control1: f(k.b), control2: f(k.c)) }
        p.closeSubpath()
        body.frame = b
        body.path = p
        let inset: CGFloat = 16, side = ItemIconView.side
        dot.frame = CGRect(x: inset, y: b.height / 2 - 4, width: 8, height: 8)
        let iconX = inset + 8 + 9, textX = iconX + side + 8
        icon?.frame = NSRect(x: iconX, y: b.height / 2 - side / 2, width: side, height: side)
        let w = b.width - textX - inset
        title.frame = NSRect(x: textX, y: b.height / 2 - 1, width: w, height: 16)
        line.frame = NSRect(x: textX, y: b.height / 2 - 16, width: w, height: 15)
    }

    /// Everything in the view slides together: down from above its top edge, or back up.
    func slide(down: Bool, duration: CFTimeInterval, completion: (() -> Void)? = nil) {
        let layers = [body] + [title, line, icon].compactMap { $0?.layer }
        let off = bounds.height
        CATransaction.begin()
        CATransaction.setCompletionBlock(completion)
        for l in layers {
            let a = CASpringAnimation(keyPath: "transform.translation.y")
            if down {
                a.fromValue = off; a.toValue = 0
                a.damping = 16; a.stiffness = 220; a.mass = 1; a.initialVelocity = 0
                a.duration = a.settlingDuration * duration / NotchBubble.dropDuration
            } else {
                let b = CABasicAnimation(keyPath: "transform.translation.y")
                b.fromValue = 0; b.toValue = off
                b.duration = duration
                b.timingFunction = CAMediaTimingFunction(name: .easeIn)
                b.fillMode = .forwards; b.isRemovedOnCompletion = false
                l.add(b, forKey: "slide")
                continue
            }
            l.add(a, forKey: "slide")
        }
        CATransaction.commit()
    }

    /// A new notice on a bubble that is already down: its light flashes.
    func pulse() {
        let a = CAKeyframeAnimation(keyPath: "opacity")
        a.values = [1, 0.2, 1]
        a.duration = 0.4
        dot.add(a, forKey: "pulse")
    }
}
