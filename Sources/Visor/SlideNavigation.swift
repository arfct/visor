import AppKit

/// Pushes and pops views the way a navigation controller does, which AppKit has none of: the two
/// views slide side by side, the new one from the right on a push and from the left on a pop. The
/// panel is glass, so they never overlap. Only animations move them; their frames stay put.
/// With Reduce Motion on they cross-fade instead.
final class SlideNavigation {
    static let duration = 0.35
    private static let key = "navigation"
    private var from: NSView?
    private var to: NSView?
    /// The view that stays when the transition ends, or is cut short.
    private var landing: NSView?
    private var generation = 0

    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// Shows `to` in place of `from`, sliding when `animated`.
    func go(from: NSView, to: NSView, forward: Bool, animated: Bool) {
        settle()
        guard from !== to else { to.isHidden = false; return }
        to.isHidden = false
        let w = from.superview?.bounds.width ?? 0
        guard animated, w > 0, let a = from.layer, let b = to.layer else { from.isHidden = true; return }
        self.from = from
        self.to = to
        landing = to
        generation += 1
        let gen = generation
        let side: CGFloat = forward ? 1 : -1
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            guard let self, self.generation == gen else { return }
            self.settle()
        }
        if reduceMotion {
            a.add(Self.move("opacity", 1, 0), forKey: Self.key)
            b.add(Self.move("opacity", 0, 1), forKey: Self.key)
        } else {
            a.add(Self.move("transform.translation.x", 0, -side * w), forKey: Self.key)
            b.add(Self.move("transform.translation.x", side * w, 0), forKey: Self.key)
        }
        CATransaction.commit()
    }

    /// Ends a transition at once, at the view it was going to; a swipe not let go yet stays where it began.
    func settle() {
        generation += 1
        for v in [from, to] { v?.layer?.removeAnimation(forKey: Self.key) }
        for v in [from, to] where v !== landing { v?.isHidden = true }
        from = nil
        to = nil
        landing = nil
    }

    /// Follows a two-finger swipe from `event` back to `to`, and calls `done` once it's let go far enough to go through.
    func track(_ event: NSEvent, from: NSView, to: NSView, done: @escaping () -> Void) {
        settle()
        let w = from.superview?.bounds.width ?? 0
        guard w > 0 else { return }
        to.isHidden = false
        self.from = from
        self.to = to
        landing = from
        generation += 1
        let gen = generation
        place(0, width: w)
        event.trackSwipeEvent(options: [.lockDirection, .clampGestureAmount], dampenAmountThresholdMin: 0, max: 1) { [weak self] amount, phase, complete, stop in
            guard let self, self.generation == gen else { stop.pointee = true; return }
            self.place(max(0, min(1, amount)), width: w)
            if phase == .ended, self.landing !== to {
                self.landing = to
                done()
            }
            if complete { self.settle() }
        }
    }

    /// Holds the views `amount` of the way through a pop.
    private func place(_ amount: CGFloat, width w: CGFloat) {
        if reduceMotion {
            from?.layer?.add(Self.hold("opacity", 1 - amount), forKey: Self.key)
            to?.layer?.add(Self.hold("opacity", amount), forKey: Self.key)
        } else {
            from?.layer?.add(Self.hold("transform.translation.x", amount * w), forKey: Self.key)
            to?.layer?.add(Self.hold("transform.translation.x", (amount - 1) * w), forKey: Self.key)
        }
    }

    private static func move(_ path: String, _ a: CGFloat, _ b: CGFloat) -> CABasicAnimation {
        let m = CABasicAnimation(keyPath: path)
        m.fromValue = a
        m.toValue = b
        m.duration = duration
        m.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1)
        // The completion block hides the old view; until then it stays where the slide left it.
        m.fillMode = .forwards
        m.isRemovedOnCompletion = false
        return m
    }

    private static func hold(_ path: String, _ value: CGFloat) -> CABasicAnimation { move(path, value, value) }
}

/// One page of Settings: its groups in a column that scrolls by itself, so a page keeps its place
/// while another one shows. Rows fade out under the band at the top that holds the round buttons.
final class SettingsPage: NSScrollView {
    let stack = NSStackView()
    private let fade = CAGradientLayer()

    var topInset: CGFloat = 32 {
        didSet {
            stack.edgeInsets.top = topInset
            updateFade()
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        let gutter = SettingsView.gutter
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = gutter
        stack.edgeInsets = NSEdgeInsets(top: topInset, left: gutter, bottom: gutter, right: gutter)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let doc = FlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(stack)
        documentView = doc
        drawsBackground = false
        wantsLayer = true
        // The page runs the panel's full height, so the scroller does too.
        verticalScroller = SlimScroller()
        hasVerticalScroller = true
        hasHorizontalScroller = false
        horizontalScrollElasticity = .none
        autohidesScrollers = true
        scrollerStyle = .overlay
        verticalScroller?.controlSize = .small
        scrollerInsets = NSEdgeInsets(top: 8, left: 0, bottom: 12, right: SettingsView.scrollerInset)
        NotificationCenter.default.addObserver(forName: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            self?.scrollerStyle = .overlay
            self?.verticalScroller?.controlSize = .small
        }
        contentView.wantsLayer = true
        contentView.layer?.mask = fade
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(updateFade), name: NSView.boundsDidChangeNotification,
                                               object: contentView)
        fade.colors = [NSColor.clear.cgColor, NSColor.black.cgColor]
        NSLayoutConstraint.activate([
            doc.widthAnchor.constraint(equalTo: contentView.widthAnchor),
            stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
            stack.topAnchor.constraint(equalTo: doc.topAnchor),
            stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    func scroll(toY y: CGFloat) {
        layoutSubtreeIfNeeded()
        let end = (documentView?.frame.height ?? 0) - contentView.bounds.height
        contentView.scroll(to: NSPoint(x: 0, y: max(0, min(y, end))))
        reflectScrolledClipView(contentView)
    }

    /// Sideways scrolls go up to Settings, which takes them as a swipe back.
    override func wantsForwardedScrollEvents(for axis: NSEvent.GestureAxis) -> Bool { axis == .horizontal }

    override func layout() {
        super.layout()
        updateFade()
    }

    /// Rows fade over the band's lower half, so nothing reads under the gear. The clip view's layer
    /// bounds move as it scrolls, so the mask follows them on every scroll.
    @objc private func updateFade() {
        let h = max(contentView.bounds.height, 1)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fade.frame = contentView.bounds
        // The clip view is flipped, and the mask with it: y 0 is the top.
        fade.startPoint = CGPoint(x: 0.5, y: topInset * 0.45 / h)
        fade.endPoint = CGPoint(x: 0.5, y: topInset * 0.95 / h)
        CATransaction.commit()
    }
}
