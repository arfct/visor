import AppKit
import VisorCore

/// Settings' Done and input notices: a bubble drops out of the notch when a chat finishes its
/// turn or asks for something. On unless turned off; `-ChatNotices NO` at launch overrides it.
enum ChatNoticeSetting {
    static let key = "ChatNotices"
    static var isOn: Bool {
        get { UserDefaults.standard.object(forKey: key) == nil || UserDefaults.standard.bool(forKey: key) }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
}

/// The bubble: black, its sides in line with the notch outline's bottom corners, all four corners
/// smoothed as the notch's lower corners are, and `BubbleGoo.restGap` under the notch's black. It
/// comes out of the notch's flat bottom as wide as that bottom, joined to the notch by goo that
/// follows its speed, widens as it settles, holds, narrows, and rises back in. Its windows sit just
/// under the notch window, so while it is up its top is behind the notch's black. A click on it
/// opens the panel.
///
/// Two windows: `gooWindow` draws the black, a frame at a time from `BubbleGoo`, and lets clicks
/// through; `window` holds the text and takes the click.
final class NotchBubble {
    static let height: CGFloat = 46
    /// The corners' radius and smoothing: the notch's lower corners', set with each notice.
    static var corner: (radius: CGFloat, smoothing: CGFloat) {
        let s = NotchStyle.shape
        return (s.cornerRadius, max(s.smoothing, 0.6))
    }
    /// How long a notice stays down.
    static let hold: TimeInterval = 4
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
    private let gooWindow: NSPanel = {
        let w = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.ignoresMouseEvents = true
        // Under the text's window, so the text draws over the black.
        w.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.popUpMenuWindow)) - 1)
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        w.isReleasedWhenClosed = false
        w.animationBehavior = .none
        return w
    }()
    private let gooView = NSView()
    private let content = BubbleView()
    private var generation = 0
    /// The goo for the current notch, kept while the notch keeps its size and place.
    private var goo: BubbleGoo?
    private var gooKey: [CGFloat] = []
    private var motion: BubbleGoo.Motion?
    private var timer: Timer?
    /// Called when the bubble is clicked.
    var onClick: (() -> Void)?
    /// Called with the span, in screen x, where the bubble's black joins the notch's bottom, and
    /// with nil once they part: the notch's edge line stops there.
    var onNeck: ((ClosedRange<CGFloat>?) -> Void)?
    /// Slows the animations, for recordings.
    var slowMotion: Double = 1

    init() {
        window.contentView = content
        gooView.wantsLayer = true
        gooWindow.contentView = gooView
        content.onClick = { [weak self] in
            self?.dismiss()
            self?.onClick?()
        }
    }

    var nsWindow: NSWindow { window }
    var isShowing: Bool { window.isVisible }
    var gooNSWindow: NSWindow { gooWindow }

    /// Drops the bubble under `notch` (screen coordinates) with `notice`, or swaps the text of
    /// the one already down and holds it again. `projectIcon` is the chat's project's icon from
    /// the directory, which its row icon falls back to.
    func show(_ notice: ChatNotice, projectIcon: ActivityIcon? = nil, under notch: NSRect, holdFor hold: TimeInterval = NotchBubble.hold) {
        generation += 1
        let gen = generation
        let goo = goo(under: notch)
        let canvasLeft = notch.midX - goo.canvas.width / 2
        let frame = NSRect(x: canvasLeft + goo.bubble.minX, y: notch.maxY - goo.bubble.maxY,
                           width: goo.bubble.width, height: goo.bubble.height)
        content.set(notice, projectIcon: projectIcon)
        if window.isVisible, window.frame == frame, motion != nil, !rising {
            content.pulse()
        } else {
            window.setFrame(frame, display: false)
            content.frame = NSRect(origin: .zero, size: frame.size)
            content.layoutSubtreeIfNeeded()
            gooWindow.setFrame(NSRect(x: canvasLeft, y: notch.maxY - goo.canvas.height,
                                      width: goo.canvas.width, height: goo.canvas.height), display: false)
            gooView.frame = NSRect(origin: .zero, size: goo.canvas)
            gooWindow.orderFrontRegardless()
            window.orderFrontRegardless()
            content.slide(down: true, speed: 1 / slowMotion)
            animate(goo, rising: false, gen: gen)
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
        guard let goo else { window.orderOut(nil); return }
        animate(goo, rising: true, gen: gen)
        DispatchQueue.main.asyncAfter(deadline: .now() + BubbleGoo.widthLead * slowMotion) { [weak self] in
            guard let self, self.generation == gen else { return }
            self.content.slide(down: false, speed: 1 / self.slowMotion)
        }
    }

    private func goo(under notch: NSRect) -> BubbleGoo {
        let shape = NotchStyle.shape
        let depth = notch.height + (NotchStyle.bare ? 0 : NotchLEDs.rim)
        let scale = window.screen?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let c = Self.corner
        let key = [notch.minX, notch.maxY, notch.width, depth, shape.outset, shape.cornerRadius, scale, c.radius, c.smoothing]
        if let goo, key == gooKey { return goo }
        let width = notch.width + 2 * shape.outset + 40
        let black = CGRect(x: 20, y: 0, width: notch.width + 2 * shape.outset, height: depth)
        let v = shape.bottomVertex(height: depth, width: black.width)
        let bubble = CGRect(x: black.minX + v, y: depth + BubbleGoo.restGap, width: black.width - 2 * v, height: Self.height)
        let g = BubbleGoo(notch: black, shape: shape, bubble: bubble, corner: c.radius, smoothing: c.smoothing,
                          canvas: CGSize(width: width, height: bubble.maxY + 4), scale: scale)
        goo = g
        gooKey = key
        return g
    }

    /// Runs the black a frame at a time: the drop, or the narrowing and the rise.
    private func animate(_ goo: BubbleGoo, rising: Bool, gen: Int) {
        timer?.invalidate()
        self.rising = rising
        if !rising || motion == nil { motion = BubbleGoo.Motion(goo: goo) }
        let start = CACurrentMediaTime(), slow = slowMotion
        let from = rising ? (lastOffset ?? 0) : goo.travel
        var lastTime = start
        draw(goo, motion!.step(goo, offset: from, dt: 1.0 / 60, narrow: rising))
        let t = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] timer in
            guard let self, self.generation == gen, var m = self.motion else { timer.invalidate(); return }
            let now = CACurrentMediaTime()
            let s = (now - start) / slow, dt = (now - lastTime) / slow
            lastTime = now
            let offset: CGFloat
            if rising {
                let u = (s - BubbleGoo.widthLead) / Self.riseDuration
                offset = u <= 0 ? from : from + (goo.travel - from) * CGFloat(BubbleGoo.easeIn(min(1, u)))
            } else {
                offset = goo.travel * CGFloat(BubbleGoo.drop(s))
            }
            let f = m.step(goo, offset: offset, dt: max(1e-3, dt), narrow: rising)
            self.motion = m
            self.lastOffset = offset
            self.draw(goo, f)
            if rising, s >= BubbleGoo.widthLead + Self.riseDuration {
                timer.invalidate()
                self.finish()
            } else if !rising, s > 0.5, abs(offset) < 0.05, abs(f.half - goo.restHalf) < 0.05 {
                // Settled: the rest frame, the bubble exactly.
                timer.invalidate()
                m.settle(goo)
                self.motion = m
                self.lastOffset = 0
                self.draw(goo, BubbleGoo.Frame(offset: 0, half: goo.restHalf, reach: 0))
            }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
    private var lastOffset: CGFloat?
    private var rising = false

    private func draw(_ goo: BubbleGoo, _ f: BubbleGoo.Frame) {
        let img = goo.render(f)
        let provider = CGDataProvider(data: Data(img.pixels) as CFData)!
        let cg = CGImage(width: img.width, height: img.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: img.width * 4,
                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                         provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gooView.layer?.contents = cg
        gooView.layer?.contentsGravity = .resize
        CATransaction.commit()
        // The text shows as the bubble widens past the flat bottom, so none of it stands outside the black.
        let widened = max(0, min(1, (f.half - goo.flatHalf) / max(1, goo.restHalf - goo.flatHalf)))
        window.alphaValue = widened
        // At full width the body lies exactly over the goo's black and makes the whole bubble take the click.
        content.bodyShown = widened > 0.999
        let left = gooWindow.frame.minX
        onNeck?(img.neck.map { (left + $0.lowerBound)...(left + $0.upperBound) })
    }

    private func finish() {
        timer?.invalidate()
        timer = nil
        motion = nil
        lastOffset = nil
        rising = false
        window.orderOut(nil)
        gooWindow.orderOut(nil)
        gooView.layer?.contents = nil
        onNeck?(nil)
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
        body.isHidden = true
        layer?.addSublayer(body)
        dot.cornerRadius = 4
        dot.shadowOpacity = 0.9
        dot.shadowRadius = 4
        dot.shadowOffset = .zero
        layer?.addSublayer(dot)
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

    /// The black is the goo window's; this one's body shows only at full width, where the two
    /// match, so a click anywhere on the bubble lands here and not on what is behind it.
    var bodyShown: Bool {
        get { !body.isHidden }
        set {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            body.isHidden = !newValue
            CATransaction.commit()
        }
    }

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
    /// Everything in the view slides together, on the goo's curves: down from `BubbleGoo.travel`
    /// above, or back up. `speed` below 1 slows it, for recordings.
    func slide(down: Bool, speed: Double) {
        let layers = [body, dot] + [title, line, icon].compactMap { $0?.layer }
        let off = bounds.height + BubbleGoo.restGap
        CATransaction.begin()
        for l in layers {
            if down {
                let a = CASpringAnimation(keyPath: "transform.translation.y")
                a.fromValue = off; a.toValue = 0
                a.damping = 16; a.stiffness = 220; a.mass = 1; a.initialVelocity = 0
                a.duration = a.settlingDuration
                a.speed = Float(speed)
                l.add(a, forKey: "slide")
            } else {
                let b = CABasicAnimation(keyPath: "transform.translation.y")
                b.fromValue = 0; b.toValue = off
                b.duration = NotchBubble.riseDuration
                b.speed = Float(speed)
                b.timingFunction = CAMediaTimingFunction(controlPoints: 0.42, 0, 1, 1)
                b.fillMode = .forwards; b.isRemovedOnCompletion = false
                l.add(b, forKey: "slide")
            }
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
