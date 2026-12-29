import AppKit
import VisorCore

/// Visor's colours, all from the Euclid palette of arfct/quantum (`Euclid`, `StateLook.Tone.swatch`).
enum Palette {
    static func p3(_ c: Euclid.P3) -> NSColor {
        NSColor(displayP3Red: c.red, green: c.green, blue: c.blue, alpha: 1)
    }
    static func euclid(_ hue: Euclid.Hue, _ step: Int) -> NSColor { p3(Euclid.color(hue, step)) }
    /// A tone as an LED or status light.
    static func led(_ t: StateLook.Tone) -> NSColor { p3(t.led) }
    /// A tone as a symbol or text: its step on the dark panel, and on the light panel the step as
    /// far from white as that one is from black (a 400 becomes a 600).
    static func tone(_ t: StateLook.Tone) -> NSColor {
        let s = t.swatch
        return adaptive(dark: p3(t.text), light: euclid(s.hue, min(950, max(50, 1000 - s.text))))
    }

    /// `dark` in the dark appearance, `light` in the light one.
    static func adaptive(dark: NSColor, light: NSColor) -> NSColor {
        NSColor(name: nil) { $0.isLight ? light : dark }
    }
    /// White on the dark panel and black on the light one, at `alpha`: hairlines and fills.
    static func ink(_ alpha: CGFloat = 1) -> NSColor {
        adaptive(dark: NSColor(white: 1, alpha: alpha), light: NSColor(white: 0, alpha: alpha))
    }
    /// A state's colour with no reason: its LED colour when lit, else its row colour.
    static func color(_ s: ActivityItem.State) -> NSColor {
        let l = StateLook(state: s, reason: nil)
        return l.led.isLit ? led(l.ledTone) : tone(l.rowTone)
    }
    /// An item's row colour, from its state and reason.
    static func row(_ item: ActivityItem) -> NSColor { tone(StateLook(item).rowTone) }
    /// An item's LED color: its `color` hex read as Display P3 components, so `#ff0000` is the
    /// display's full red rather than sRGB red; otherwise the colour of its state and reason.
    static func led(_ item: ActivityItem) -> NSColor {
        guard let hex = item.color.flatMap(HexColor.init) else { return led(StateLook(item).ledTone) }
        return NSColor(displayP3Red: hex.red, green: hex.green, blue: hex.blue, alpha: hex.alpha)
    }
    /// An item's status light when its state lights no LED: the row's tone as a light.
    static func unlit(_ item: ActivityItem) -> NSColor { led(StateLook(item).rowTone) }

    /// `color` with its components multiplied by `factor`: mixed toward black, kept opaque.
    static func shaded(_ color: NSColor, _ factor: CGFloat) -> NSColor {
        let c = color.usingColorSpace(.displayP3) ?? color
        let f = max(0, factor)
        return NSColor(displayP3Red: c.redComponent * f, green: c.greenComponent * f, blue: c.blueComponent * f, alpha: c.alphaComponent)
    }

    /// A light with no colour of its own, off: neutral 800 at `StateLook.offMix` black. The dim
    /// LED between two groups, and the dim status light between two rows.
    static var off: NSColor { shaded(euclid(.neutral, 800), CGFloat(StateLook.shade(0))) }
    /// An unlit item's status light on the light panel.
    static let unlitOnLight = NSColor(white: 0, alpha: 0.05)

    /// The LED's core: near-white tinted with `color`, at `brightness` times SDR white. Above 1 it
    /// draws brighter than white on displays with EDR headroom, and clips to white elsewhere.
    static func ledCore(_ color: NSColor, brightness: CGFloat) -> CGColor {
        let c = color.usingColorSpace(.displayP3) ?? .white
        let mix = { (v: CGFloat) in (0.85 + 0.15 * v) * brightness }
        let space = CGColorSpace(name: CGColorSpace.extendedDisplayP3)!
        let rgb = [mix(c.redComponent), mix(c.greenComponent), mix(c.blueComponent)]
        // Core Animation renders a color in EDR only when it is tagged with headroom above 1.
        if let hdr = CGColor(headroom: Float(max(brightness, 1)), colorSpace: space, red: rgb[0], green: rgb[1], blue: rgb[2], alpha: 1) {
            return hdr
        }
        return CGColor(colorSpace: space, components: rgb + [1]) ?? NSColor.white.cgColor
    }

    /// The LED's diffuse light: `color`'s hue, scaled so its brightest component matches the
    /// brightest component of `ledCore` at the same `brightness`. Every color's glare then stands
    /// in the same proportion to its core. Tagged with headroom so it draws in EDR like the core.
    static func ledGlow(_ color: NSColor, brightness: CGFloat) -> CGColor {
        let c = color.usingColorSpace(.displayP3) ?? .white
        let space = CGColorSpace(name: CGColorSpace.extendedDisplayP3)!
        let parts = [c.redComponent, c.greenComponent, c.blueComponent]
        let peak = max(parts.max() ?? 1, 0.01)
        let rgb = parts.map { $0 / peak * (0.85 + 0.15 * peak) * brightness }
        if let hdr = CGColor(headroom: Float(max(brightness, 1)), colorSpace: space, red: rgb[0], green: rgb[1], blue: rgb[2], alpha: 1) {
            return hdr
        }
        return CGColor(colorSpace: space, components: rgb + [1]) ?? color.cgColor
    }

    static let text = adaptive(dark: euclid(.neutral, 150), light: euclid(.neutral, 900))
    static let dim = adaptive(dark: euclid(.neutral, 600), light: euclid(.neutral, 500))
    static let faint = adaptive(dark: euclid(.neutral, 950), light: euclid(.neutral, 150))
    /// Headings, labels and lit controls: white on dark, near black on light.
    static let strong = adaptive(dark: .white, light: euclid(.neutral, 950))
    /// Source health: answering, connecting, not answering.
    static let ok = led(.green)
    static let pending = led(.amber)
    static let down = led(.red)
}

/// Opens an item's source: its app link when an app handles it, otherwise the web link.
enum Opener {
    /// `elsewhere` names the machine a remote item comes from. A Claude desktop session opens
    /// only in the app on its own Mac, so a remote one's app link is skipped.
    /// Returns whether anything opened: false for an item with no link this Mac can open.
    @discardableResult
    static func open(_ item: ActivityItem, elsewhere: String? = nil) -> Bool {
        url(for: item, elsewhere: elsewhere).map { NSWorkspace.shared.open($0) } ?? false
    }

    /// The link `open` opens: the first this Mac can.
    static func url(for item: ActivityItem, elsewhere: String? = nil) -> URL? {
        let app = elsewhere != nil && item.tool == "claude-desktop" ? nil : item.url
        return [app, item.webURL].compactMap { $0 }.compactMap(URL.init(string:)).first {
            $0.isFileURL || $0.scheme == "http" || $0.scheme == "https"
                || NSWorkspace.shared.urlForApplication(toOpen: $0) != nil
        }
    }

    /// The running app a command-line session on this Mac is in: its terminal or editor. Nil for
    /// a session that ended, on another Mac, or in tmux, whose server belongs to no app.
    static func host(of item: ActivityItem, elsewhere: String? = nil) -> NSRunningApplication? {
        guard elsewhere == nil else { return nil }
        for lineage in SessionProcess.lineages(tool: item.tool, cwd: item.cwd) {
            for pid in lineage {
                if let app = NSRunningApplication(processIdentifier: pid), app.bundleIdentifier != nil,
                   app.activationPolicy == .regular || pid == getpid() { return app }
            }
        }
        return nil
    }
}

final class ActivityRow: NSView {
    let item: ActivityItem
    var onOpen: ((ActivityItem) -> Void)?
    /// Called on a click on a private row not yet revealed, in place of opening it.
    var onReveal: ((ActivityItem) -> Void)?
    /// The row's words, with a private item's hidden until revealed.
    let text: RowText
    /// Called on a click on the (x) that a blocked or failed row shows under the pointer.
    var onClear: ((ActivityItem) -> Void)?
    /// Whether the row has an (x).
    let clearable: Bool
    /// The state's symbol, and the (x) that takes its place under the pointer.
    private let mark = NSImageView()
    private let clear = NSImageView()
    /// How far in from the trailing edge a click counts as on the (x).
    static let clearWidth: CGFloat = 34
    private(set) var hovering = false {
        didSet {
            needsDisplay = true
            clear.isHidden = !(hovering && clearable)
            mark.isHidden = hovering && clearable
        }
    }
    /// The item's status: three lights that pulse in the same cascade as its LEDs under the notch.
    let lights: StatusLights

    /// Whether a private item's words were shown when the row was made.
    let revealed: Bool
    static let height: CGFloat = 44

    /// The machine the item comes from, when that isn't this Mac.
    let elsewhere: String?

    /// The icon of the item's project in the directory, drawn when the item has none of its own.
    let projectIcon: ActivityIcon?

    init(item: ActivityItem, revealed: Bool = false, elsewhere: String? = nil, projectIcon: ActivityIcon? = nil) {
        self.item = item
        self.revealed = revealed
        self.elsewhere = elsewhere
        self.projectIcon = projectIcon
        clearable = ActivityStore.clearable(item)
        text = RowText(item, revealed: revealed, elsewhere: elsewhere)
        lights = StatusLights(item: item)
        super.init(frame: NSRect(x: 0, y: 0, width: 260, height: 44))
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: Self.height).isActive = true

        let dot = lights
        dot.translatesAutoresizingMaskIntoConstraints = false

        // A leading emoji drawn as the row's icon leaves the title.
        let shownTitle = ItemIconView.emoji(for: item, revealed: revealed, projectIcon: projectIcon) != nil && !text.redacted
            ? RowText.prefixEmoji(text.title)?.rest ?? text.title : text.title
        let title = NSTextField(labelWithString: shownTitle)
        title.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        title.textColor = item.state == .idle ? Palette.dim : Palette.text
        title.lineBreakMode = .byTruncatingTail

        let sub = NSTextField(labelWithString: (text.parts + [Self.age(item.updatedAt)]).joined(separator: " · "))
        sub.font = .systemFont(ofSize: 10.5)
        sub.textColor = Palette.dim
        sub.lineBreakMode = .byTruncatingTail

        for v in [title, sub] {
            v.translatesAutoresizingMaskIntoConstraints = false
            v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        let icon = ItemIconView(item: item, projectIcon: projectIcon)
        icon.translatesAutoresizingMaskIntoConstraints = false
        // The state's symbol, picked by the reason (V3), at the row's trailing edge.
        mark.translatesAutoresizingMaskIntoConstraints = false
        if let name = StateLook(item).symbol,
           let img = NSImage(systemSymbolName: name, accessibilityDescription: item.knownReason?.rawValue ?? item.state.rawValue) {
            mark.image = img.withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
            mark.contentTintColor = Palette.row(item)
        }
        clear.translatesAutoresizingMaskIntoConstraints = false
        clear.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "clear")?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .semibold))
        clear.contentTintColor = Palette.text
        clear.isHidden = true
        // Unread (new output since the person last looked): a small green dot after the title,
        // pulsing with the item's lights.
        let unread = UnreadDot()
        unread.translatesAutoresizingMaskIntoConstraints = false
        unread.isHidden = !item.unread
        unread.setAccessibilityLabel("unread")
        // Pinned: a small dim pin after the title (and the unread dot).
        let pin = NSImageView()
        pin.translatesAutoresizingMaskIntoConstraints = false
        pin.image = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: "pinned")?
            .withSymbolConfiguration(.init(pointSize: 8, weight: .semibold))
        pin.contentTintColor = Palette.dim
        pin.isHidden = !item.pinned
        [dot, icon, title, sub, mark, clear, unread, pin].forEach(addSubview)
        let after = (item.unread ? 11 : 0) + (item.pinned ? 13 : 0)
        NSLayoutConstraint.activate([
            // The lights sit centered in a column `lightColumn` wide at the row's leading edge.
            dot.centerXAnchor.constraint(equalTo: leadingAnchor, constant: ActivityListView.lightColumn / 2),
            dot.widthAnchor.constraint(equalToConstant: 8),
            dot.heightAnchor.constraint(equalToConstant: NotchLEDs.statusColumn),
            dot.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: ActivityListView.lightColumn + 2),
            icon.widthAnchor.constraint(equalToConstant: ItemIconView.side),
            icon.heightAnchor.constraint(equalToConstant: ItemIconView.side),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            title.trailingAnchor.constraint(lessThanOrEqualTo: mark.leadingAnchor, constant: CGFloat(-6 - after)),
            unread.leadingAnchor.constraint(equalTo: title.trailingAnchor, constant: 5),
            unread.centerYAnchor.constraint(equalTo: title.centerYAnchor),
            unread.widthAnchor.constraint(equalToConstant: 6),
            unread.heightAnchor.constraint(equalToConstant: 6),
            pin.leadingAnchor.constraint(equalTo: item.unread ? unread.trailingAnchor : title.trailingAnchor, constant: item.unread ? 4 : 5),
            pin.centerYAnchor.constraint(equalTo: title.centerYAnchor),
            pin.widthAnchor.constraint(equalToConstant: 8),
            title.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            sub.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            sub.trailingAnchor.constraint(lessThanOrEqualTo: mark.leadingAnchor, constant: -6),
            mark.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            mark.centerYAnchor.constraint(equalTo: centerYAnchor),
            mark.widthAnchor.constraint(equalToConstant: 14),
            clear.centerXAnchor.constraint(equalTo: mark.centerXAnchor),
            clear.centerYAnchor.constraint(equalTo: mark.centerYAnchor),
            sub.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 2),
        ])
        if let p = item.progress {
            let bar = ProgressLine(fraction: p, color: Palette.led(item))
            bar.translatesAutoresizingMaskIntoConstraints = false
            addSubview(bar)
            NSLayoutConstraint.activate([
                bar.leadingAnchor.constraint(equalTo: title.leadingAnchor),
                bar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
                bar.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
                bar.heightAnchor.constraint(equalToConstant: 2),
            ])
        }
        toolTip = text.tooltip.joined(separator: "\n")
        if clearable {
            setAccessibilityCustomActions([NSAccessibilityCustomAction(name: "Clear") { [weak self] in
                guard let self, let onClear = self.onClear else { return false }
                onClear(self.item)
                return true
            }])
        }
    }

    /// Shows the row as it is under the pointer; snapshots call it.
    func showHover() { hovering = true }

    /// A click on the (x), through `mouseUp`; snapshots call it.
    func clickClear() {
        let p = convert(NSPoint(x: clear.frame.midX, y: clear.frame.midY), to: nil)
        guard let w = window, let e = NSEvent.mouseEvent(with: .leftMouseUp, location: p, modifierFlags: [], timestamp: 0,
                                                         windowNumber: w.windowNumber, context: nil, eventNumber: 0,
                                                         clickCount: 1, pressure: 0) else { return }
        mouseUp(with: e)
    }

    required init?(coder: NSCoder) { fatalError() }

    static func age(_ d: Date) -> String {
        let s = max(0, Int(Date().timeIntervalSince(d)))
        if s < 60 { return "now" }
        if s < 3600 { return "\(s / 60)m" }
        if s < 86400 { return "\(s / 3600)h" }
        return "\(s / 86400)d"
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { trackPointer() }
    override func mouseExited(with event: NSEvent) { hovering = false }
    /// Lights the row only while the pointer is over the part of it that shows. A row that scrolls
    /// under a still pointer gets no exit event.
    func trackPointer() {
        let over = isUnderPointer
        if over != hovering { hovering = over }
    }
    // The row takes the click itself, labels and icon included, and takes the first one even
    // when the panel isn't key; otherwise that press only made the panel key and was lost.
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard bounds.contains(p) else { return }
        if clearable, let onClear, p.x >= bounds.maxX - Self.clearWidth {
            Log.input.notice("row cleared \(self.item.id, privacy: .public)")
            return onClear(item)
        }
        if text.redacted, let onReveal {
            Log.input.notice("row revealed \(self.item.id, privacy: .public)")
            return onReveal(item)
        }
        Log.input.notice("row opened \(self.item.id, privacy: .public)")
        onOpen?(item)
    }
    override func resetCursorRects() {
        if clearable || text.redacted || item.url != nil || item.webURL != nil { addCursorRect(bounds, cursor: .pointingHand) }
    }
    override func draw(_ dirtyRect: NSRect) {
        guard hovering else { return }
        Palette.faint.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 1), xRadius: 6, yRadius: 6).fill()
    }
}

extension NSView {
    /// Whether the pointer is over the part of the view that shows, wherever its events went.
    var isUnderPointer: Bool {
        guard let window, window.isVisible else { return false }
        // A view that doesn't clip can report a visible rect larger than its bounds.
        return visibleRect.intersection(bounds).contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }
}

final class ProgressLine: NSView {
    let fraction: Double, color: NSColor
    init(fraction: Double, color: NSColor) { self.fraction = max(0, min(1, fraction)); self.color = color; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        Palette.faint.setFill(); bounds.fill()
        color.setFill(); NSRect(x: 0, y: 0, width: bounds.width * fraction, height: bounds.height).fill()
    }
}

/// The list below the notch: every visible item, in one scroll view whose top edge
/// fades the content out as it scrolls away. Source health is shown by `ConnectionsView`.
final class ActivityListView: NSView {
    private let stack = RowColumn()
    private let scroll = NSScrollView()
    private let fade = CAGradientLayer()
    /// The column at each row's leading edge that centers its status lights.
    static let lightColumn: CGFloat = 24
    /// How far the fade reaches down from the top edge once the content has scrolled that far.
    static let fadeDepth: CGFloat = 22

    override init(frame: NSRect) {
        super.init(frame: frame)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let doc = FlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(stack)
        scroll.documentView = doc
        scroll.drawsBackground = false
        // A small overlay scroller, hidden until the list scrolls. The overlay style is set again
        // whenever the system's preference changes, so "Show scroll bars: Always" (or a mouse
        // plugged in) doesn't bring back the legacy scroller.
        scroll.verticalScroller = QuietScroller()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.verticalScroller?.controlSize = .small
        scroll.scrollerStyle = .overlay
        scroll.verticalScroller?.alphaValue = 0
        for name in [NSScrollView.willStartLiveScrollNotification, NSScrollView.didLiveScrollNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(liveScrolled), name: name, object: scroll)
        }
        NotificationCenter.default.addObserver(forName: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            self?.scroll.scrollerStyle = .overlay
            self?.scroll.verticalScroller?.controlSize = .small
        }
        scroll.wantsLayer = true
        scroll.layer?.mask = fade
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification,
                                               object: scroll.contentView)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            doc.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            doc.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            doc.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
            stack.topAnchor.constraint(equalTo: doc.topAnchor),
            stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
        ])
    }

    override func layout() {
        super.layout()
        updateFade()
    }

    @objc private func scrolled() {
        updateFade()
        for v in stack.arrangedSubviews {
            (v as? ActivityRow)?.trackPointer()
            (v as? MoreRow)?.trackPointer()
        }
    }

    /// Shows the scroller while the user scrolls the list, and fades it out a moment after.
    /// Programmatic scrolls, such as back to the top on open, don't show it.
    @objc private func liveScrolled() {
        guard let s = scroll.verticalScroller else { return }
        hideScroller?.cancel()
        if s.alphaValue < 1 {
            NSAnimationContext.runAnimationGroup { $0.duration = 0.1; s.animator().alphaValue = 1 }
        }
        let hide = DispatchWorkItem { [weak s] in
            NSAnimationContext.runAnimationGroup { $0.duration = 0.3; s?.animator().alphaValue = 0 }
        }
        hideScroller = hide
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: hide)
    }
    private var hideScroller: DispatchWorkItem?

    /// The mask: clear at the top edge, opaque `fadeDepth` below it. The ramp grows with the
    /// scroll offset, so the list at rest isn't faded.
    private func updateFade() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let b = scroll.bounds
        fade.frame = b
        fade.colors = [NSColor.clear.cgColor, NSColor.black.cgColor, NSColor.black.cgColor]
        let depth = min(max(scroll.contentView.bounds.minY, 0), Self.fadeDepth)
        let stop = b.height > 0 ? Double(depth / b.height) : 0
        // CALayer's y runs up in an unflipped view: the top edge is end point 1.
        fade.startPoint = CGPoint(x: 0.5, y: 1)
        fade.endPoint = CGPoint(x: 0.5, y: 0)
        fade.locations = [0, NSNumber(value: stop), 1]
        CATransaction.commit()
    }

    /// Scrolls down `dy` points, as far as the content allows; used by `--state open-scrolled`.
    func scroll(by dy: CGFloat) {
        layoutSubtreeIfNeeded()
        let max = (scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.height
        scroll.contentView.scroll(to: NSPoint(x: 0, y: Swift.max(0, Swift.min(dy, max))))
        scroll.reflectScrolledClipView(scroll.contentView)
        updateFade()
    }

    /// Scrolls to the top; the panel does this each time it opens.
    func scrollToTop() {
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Each row's status light centers used by the sweep, in `view`'s coordinates, by item key.
    func statusLights(in view: NSView, layout: NotchLEDLayout) -> [String: [CGPoint]] {
        layoutSubtreeIfNeeded()
        var out: [String: [CGPoint]] = [:]
        for case let row as ActivityRow in stack.arrangedSubviews {
            let centers = row.lights.centers
            out[row.item.key] = layout.statusIndices.map { view.convert(centers[$0], from: row.lights) }
        }
        return out
    }

    /// Hides or reveals the lights used by the sweep. Without `ids`, it affects every light,
    /// including the dim lights between rows.
    func setStatusLightsHidden(_ hidden: Bool, only ids: Set<String>? = nil, layout: NotchLEDLayout = .comfortable) {
        for case let row as ActivityRow in stack.arrangedSubviews {
            if ids?.contains(row.item.key) ?? true { row.lights.setHidden(lights: hidden, indices: layout.statusIndices) }
            if ids == nil { row.lights.setHidden(gap: hidden) }
        }
    }

    /// Fades in, one after another top to bottom, every status light still hidden: those no LED
    /// flew in to replace. Each light starts `step` seconds after the one above it.
    func revealStatusLights(step: CFTimeInterval = 0.035) {
        var order = 0
        for case let row as ActivityRow in stack.arrangedSubviews {
            order = row.lights.reveal(from: order, step: step)
        }
    }

    /// Called after a row opens its item's source.
    var onOpen: ((ActivityItem) -> Void)?
    /// Called on a click on a row's (x).
    var onClear: ((ActivityItem) -> Void)?
    /// Shows the first row that has an (x) as it is under the pointer; used by `--state open-clear`.
    func hoverFirstClearable() { firstClearable?.showHover() }
    /// Clicks that row's (x), with a real mouse event; used by `--state open-cleared`.
    func clearFirstClearable() { firstClearable?.clickClear() }
    private var firstClearable: ActivityRow? {
        stack.arrangedSubviews.lazy.compactMap { $0 as? ActivityRow }.first { $0.clearable }
    }
    /// Private items clicked open while the panel is open, by key. Not saved.
    private var revealed: Set<String> = []
    /// Names the machine an item comes from when that isn't this Mac. Set by the panel.
    var elsewhere: (ActivityItem) -> String? = { _ in nil }
    /// The directory's projects, read once per update for their icons. Set by the panel.
    var directoryProjects: () -> [String: ActivityDirectory.Project] = { [:] }
    private var shownProjects: [String: ActivityDirectory.Project] = [:]
    private var shown: [ActivityItem] = []
    private var shownSlots: [String: Double] = [:]
    private var shownRevealed: Set<String> = []
    private var shownSplit = ActivitySplit()
    /// Whether the rows under the More line are on show. Not saved.
    private var expanded = false
    private var shownExpanded = false
    /// Whether the rows under More are in the list: while expanded, and until the panel has rolled
    /// up over them once collapsed.
    private var holdsOlder = false
    private var shownHoldsOlder = false
    /// Called when the More line is clicked, after the list changes. The panel fits its height and
    /// scrolls, then calls `finishCollapse`.
    var onToggleMore: (() -> Void)?

    /// The list's height with the rows it is settling to, without those a collapse is about to drop.
    var contentHeight: CGFloat {
        let leaving = shownHoldsOlder && !expanded ? CGFloat(shownSplit.older.count) * ActivityRow.height : 0
        return stack.intrinsicContentSize.height - leaving
    }

    /// Where the list is scrolled to, from the top.
    var scrollOffset: CGFloat { scroll.contentView.bounds.minY }

    /// Where to scroll in a list `viewport` points tall: to the rows More just showed, or where it
    /// is (or `from`, where a scroll in progress is going), as far as the content allows.
    func targetOffset(viewport: CGFloat, revealing: Bool, from: CGFloat? = nil) -> CGFloat {
        let above = shownAsking == nil ? 0 : PersonPrompt.height
        let top = revealing && expanded ? above + CGFloat(shownSplit.current.count) * ActivityRow.height : from ?? scrollOffset
        return PanelFit.offset(revealing: top, content: contentHeight, viewport: viewport)
    }

    /// Scrolls to `y` points from the top.
    func setScrollOffset(_ y: CGFloat) {
        guard y != scrollOffset else { return }
        scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// Drops the rows a collapse left in place while the panel rolled up over them.
    func finishCollapse() {
        guard holdsOlder, !expanded else { return }
        holdsOlder = false
        update(items: shown, slots: shownSlots)
    }
    private let more = MoreRow()
    /// The source to ask about above the rows, or nil. Set by the panel before each update.
    var asking: PersonPrompt.Question?
    private var shownAsking: PersonPrompt.Question?
    private let prompt = PersonPrompt()
    /// Called on Save in the prompt, with a person's id ("" for everyone) and the source's id.
    var onPerson: ((String, String) -> Void)? {
        get { prompt.onSave }
        set { prompt.onSave = newValue }
    }
    /// The rows on show by item key.
    private var rows: [String: ActivityRow] = [:]

    /// Hides private items and the rows under More again from the next update; the panel calls
    /// this when it closes and rebuilds the rows when it opens.
    func forgetReveals() {
        revealed = []
        expanded = false
        holdsOlder = false
    }

    /// Shows the rows under the More line, or hides them; a click on it, and `--state open-more`.
    func toggleMore() {
        expanded.toggle()
        holdsOlder = true
        update(items: shown, slots: shownSlots)
        onToggleMore?()
    }

    /// Builds every row again on the next update: rows bake their tinted icons in the appearance
    /// they were built in.
    func rebuildRows() {
        rows = [:]
        shown = []
    }

    /// Shows `items` in the order given: the sort's, with those idle for more than an hour under
    /// the More line at the end (`ActivitySplit`). The strip lights the lit ones in the same order,
    /// and `slots` is their place in its beat (`NotchLEDs.slots`), so the rows' lights keep it.
    func update(items: [ActivityItem], slots: [String: Double]) {
        // A refresh comes several times a second with hundreds of items, and building a row
        // costs about a millisecond on a MacBook. Rows whose item, reveal and neighbour are
        // unchanged are kept, and the stack is touched only when its order changes.
        let projects = directoryProjects()
        let split = ActivitySplit(items)
        if asking == shownAsking, items == shown, split == shownSplit, expanded == shownExpanded, holdsOlder == shownHoldsOlder, slots == shownSlots, revealed == shownRevealed, projects == shownProjects, !stack.arrangedSubviews.isEmpty { return }
        shown = items
        shownSplit = split
        shownExpanded = expanded
        shownHoldsOlder = holdsOlder
        shownSlots = slots
        shownRevealed = revealed
        shownProjects = projects
        shownAsking = asking
        var views: [NSView] = []
        var kept: [String: ActivityRow] = [:]
        let listed = split.current + (holdsOlder ? split.older : [])
        for (k, item) in listed.enumerated() {
            let isRevealed = revealed.contains(item.key)
            // The More line stands between the two parts, so no dim light joins them.
            let next = k + 1 < listed.count && k + 1 != split.current.count ? listed[k + 1] : nil
            let row: ActivityRow
            let projectIcon = item.project.flatMap { projects[$0] }.flatMap { $0.icon ?? $0.symbol }
            if kept[item.key] == nil, let old = rows[item.key], old.item == item, old.revealed == isRevealed,
               old.projectIcon == projectIcon {
                row = old
                row.lights.setSlot(slots[item.key] ?? 0)
                row.lights.setGap(before: next, slot: next.flatMap { slots[$0.key] } ?? 0)
            } else {
                row = ActivityRow(item: item, revealed: isRevealed, elsewhere: elsewhere(item), projectIcon: projectIcon)
                row.onReveal = { [weak self] in
                    guard let self else { return }
                    self.revealed.insert($0.key)
                    self.update(items: self.shown, slots: self.shownSlots)
                }
                row.onClear = { [weak self] in self?.onClear?($0) }
                row.onOpen = { [weak self, weak row] in
                    Opener.open($0, elsewhere: row?.elsewhere)
                    self?.onOpen?($0)
                }
                row.lights.setSlot(slots[item.key] ?? 0)
                row.lights.setGap(before: next, slot: next.flatMap { slots[$0.key] } ?? 0)
            }
            if kept[item.key] == nil { kept[item.key] = row }
            views.append(row)
        }
        rows = kept
        if !split.older.isEmpty {
            more.show(count: split.older.count, expanded: expanded)
            more.onClick = { [weak self] in self?.toggleMore() }
            views.insert(more, at: split.current.count)
        }
        if split.current.isEmpty {
            let empty = NSTextField(wrappingLabelWithString: "Nothing running.")
            empty.font = .systemFont(ofSize: 11)
            empty.textColor = Palette.dim
            views.insert(empty, at: 0)
        }
        if let asking {
            prompt.show(asking)
            views.insert(prompt, at: 0)
        }
        stack.setArrangedSubviews(views)
    }
}

/// The line above the rows that asks, once per source with items for two or more people, whose
/// to show. Everyone's show until Save.
final class PersonPrompt: NSView {
    struct Question: Equatable {
        var source: String
        var people: [ActivityFilter.Person]
    }
    static let height: CGFloat = 60
    var onSave: ((String, String) -> Void)?
    private var question: Question?
    private let label = NSTextField(labelWithString: "")
    private let choice = FirstClickPopUp(titles: [])
    private let save = FirstClickButton()

    init() {
        super.init(frame: .zero)
        label.font = .systemFont(ofSize: 12)
        label.textColor = Palette.text
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        choice.isBordered = true
        (choice.cell as? NSPopUpButtonCell)?.arrowPosition = .arrowAtCenter
        choice.widthAnchor.constraint(lessThanOrEqualToConstant: 180).isActive = true
        save.title = "Save"
        save.bezelStyle = .push
        save.controlSize = .small
        save.font = .systemFont(ofSize: 12)
        save.target = self
        save.action = #selector(saved)
        let controls = NSStackView(views: [choice, save])
        controls.spacing = 8
        let line = NSStackView(views: [label, controls])
        line.orientation = .vertical
        line.alignment = .leading
        line.spacing = 5
        line.translatesAutoresizingMaskIntoConstraints = false
        addSubview(line)
        NSLayoutConstraint.activate([
            line.leadingAnchor.constraint(equalTo: leadingAnchor, constant: ActivityListView.lightColumn + 2),
            line.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            line.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Keeps the person picked but not saved while the same source's people change.
    func show(_ q: Question) {
        guard q != question else { return }
        let picked = q.source == question?.source ? choice.selectedPerson : ""
        question = q
        label.stringValue = "Show items from \(q.source) for"
        choice.setPeople(q.people, selected: picked)
        choice.setAccessibilityLabel(label.stringValue)
    }

    @objc private func saved() {
        guard let q = question else { return }
        onSave?(choice.selectedPerson, q.source)
    }
}

extension NSPopUpButton {
    /// Fills the menu with Everyone, then `people`, by id because two can share a name.
    func setPeople(_ people: [ActivityFilter.Person], selected: String) {
        menu?.removeAllItems()
        for p in [ActivityFilter.Person(id: "", name: "Everyone")] + people {
            let item = NSMenuItem(title: p.name, action: nil, keyEquivalent: "")
            item.representedObject = p.id
            menu?.addItem(item)
            if p.id.isEmpty { menu?.addItem(.separator()) }
        }
        select(itemArray.first { $0.representedObject as? String == selected } ?? itemArray.first)
    }

    /// The id chosen in a menu `setPeople` filled, "" for everyone.
    var selectedPerson: String { selectedItem?.representedObject as? String ?? "" }
}

/// The line after the current rows that shows or hides the ones idle for more than an hour: a
/// chevron in the rows' icon column and the count where their titles start.
final class MoreRow: NSView {
    static let height: CGFloat = 32
    var onClick: (() -> Void)?
    private let chevron = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private var hovering = false { didSet { needsDisplay = true } }

    init() {
        super.init(frame: .zero)
        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.textColor = Palette.dim
        chevron.contentTintColor = Palette.dim
        for v in [chevron, label] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        let icon = ActivityListView.lightColumn + 2
        NSLayoutConstraint.activate([
            chevron.centerXAnchor.constraint(equalTo: leadingAnchor, constant: icon + ItemIconView.side / 2),
            chevron.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: icon + ItemIconView.side + 8),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        toolTip = "Idle for more than an hour"
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(count: Int, expanded: Bool) {
        label.stringValue = "\(count) more"
        chevron.image = NSImage(systemSymbolName: expanded ? "chevron.down" : "chevron.right", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
        setAccessibilityLabel("\(count) more, idle for more than an hour")
        setAccessibilityExpanded(expanded)
    }

    override func accessibilityPerformPress() -> Bool { onClick?(); return onClick != nil }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { trackPointer() }
    override func mouseExited(with event: NSEvent) { hovering = false }
    /// Lights the row only while the pointer is over the part of it that shows. A row that scrolls
    /// under a still pointer gets no exit event.
    func trackPointer() {
        let over = isUnderPointer
        if over != hovering { hovering = over }
    }
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func draw(_ dirtyRect: NSRect) {
        guard hovering else { return }
        Palette.faint.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 1), xRadius: 6, yRadius: 6).fill()
    }
}

/// Beside the settings button at the panel's top right: a light per source, green when it answers, amber while connecting, red
/// when it doesn't, and a red one when the push API isn't listening; a dim ring when there are none. The tooltip names each, and a click opens
/// Settings at the sources.
final class ConnectionsView: NSView {
    var onClick: (() -> Void)?
    private var lights: [NSColor] = []
    static let light: CGFloat = 6
    static let gap: CGFloat = 4

    func update(statuses: [SourceStatus], pushAddress: String?) {
        let polled = statuses.filter { $0.id != "push" }
        // A provider whose tool isn't installed, or that is switched off, gets no light; the
        // tooltip still names it.
        lights = polled.compactMap {
            switch $0.health {
            case .ok: return Palette.ok
            case .unknown: return Palette.pending
            case .unavailable: return Palette.down
            case .absent, .disabled: return nil
            }
        }
        let pushDown = statuses.first { $0.id == "push" && $0.health == .unavailable }
        if pushDown != nil { lights.append(Palette.down) }
        var lines = polled.map { s -> String in
            switch s.health {
            case .ok: return "\(s.id): connected" + (s.message.map { ", \($0) format" } ?? "")
            case .unavailable: return "\(s.id): unavailable" + (s.message.map { " (\($0))" } ?? "")
            case .unknown: return "\(s.id): connecting"
            case .absent: return "\(s.id): not installed"
            case .disabled: return "\(s.id): off"
            }
        }
        if polled.isEmpty { lines.append("No sources") }
        if let pushDown {
            lines.append("Push: off" + (pushDown.message.map { " (\($0))" } ?? ""))
        } else if let pushAddress { lines.append("Push: POST \(pushAddress)/v1/items") }
        toolTip = lines.joined(separator: "\n")
        setAccessibilityLabel(lines.joined(separator: ", "))
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    override var intrinsicContentSize: NSSize {
        let n = CGFloat(max(lights.count, 1))
        return NSSize(width: n * Self.light + (n - 1) * Self.gap + 8, height: 16)
    }

    override func draw(_ dirtyRect: NSRect) {
        let y = bounds.midY - Self.light / 2
        guard !lights.isEmpty else {
            let ring = NSBezierPath(ovalIn: NSRect(x: 4.5, y: y + 0.5, width: Self.light - 1, height: Self.light - 1))
            Palette.dim.setStroke()
            ring.lineWidth = 1
            ring.stroke()
            return
        }
        for (i, c) in lights.enumerated() {
            c.setFill()
            NSBezierPath(ovalIn: NSRect(x: 4 + CGFloat(i) * (Self.light + Self.gap), y: y, width: Self.light, height: Self.light)).fill()
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }
}

/// Three status lights in a column, one per LED the item has under the notch, and below them, on
/// the line between this row and the next, the dim light that stands for the gap between their
/// groups on the strip.
final class StatusLights: NSView {
    private let layers: [CALayer]
    private let item: ActivityItem
    /// Drawn as plain 5% black, with no lamp to dim: an unlit item on the light panel. Rows are
    /// built again when the appearance changes.
    private let flat: Bool
    /// The dim light below the row; nil on the last row.
    private(set) var gap: CALayer?
    /// The item's place in the strip's beat: its middle light's slot.
    private var slot: Double = 0
    /// What the dim light was last drawn for.
    private var gapKey: (next: ActivityItem?, slot: Double, nextSlot: Double)?

    init(item: ActivityItem) {
        self.item = item
        let flat = NSApp.effectiveAppearance.isLight && NotchLEDs.shown([item]).isEmpty
        self.flat = flat
        layers = (0..<NotchLEDs.statusCount).map { _ in
            let l = NotchLEDs.statusLight(flat ? Palette.unlitOnLight : Self.color(item))
            if flat { l.shadowOpacity = 0 }
            return l
        }
        super.init(frame: .zero)
        wantsLayer = true
        layers.enumerated().forEach { k, l in
            layer?.addSublayer(l)
            if !flat { NotchLEDs.cascade(l, item, slot: Double(k) - 1) }
        }
    }

    /// Moves the item's lights to `slot` in the beat, the place its LEDs have on the strip.
    func setSlot(_ slot: Double) {
        guard slot != self.slot else { return }
        self.slot = slot
        guard !flat else { return }
        for (k, l) in layers.enumerated() { NotchLEDs.cascade(l, item, slot: slot + Double(k) - 1) }
    }

    private static func color(_ item: ActivityItem) -> NSColor {
        NotchLEDs.shown([item]).isEmpty ? Palette.unlit(item) : Palette.led(item)
    }

    /// Puts the dim light between this row and `next`'s, tinted by the lit lights beside it.
    /// `nextSlot` is `next`'s place in the beat. Does nothing when neither has changed.
    func setGap(before next: ActivityItem?, slot nextSlot: Double) {
        if let k = gapKey, k.next == next, k.slot == slot, k.nextSlot == nextSlot { return }
        gapKey = (next, slot, nextSlot)
        let wasHidden = gap?.isHidden ?? false
        gap?.removeFromSuperlayer()
        gap = nil
        guard let next else { return }
        let lit = { (i: ActivityItem) in NotchLEDs.shown([i]).isEmpty ? nil : Palette.led(i) }
        let g = NotchLEDs.dimLight(above: lit(item), below: lit(next))
        layer?.addSublayer(g)
        for t in g.sublayers ?? [] {
            if t.name == "tintL" { NotchLEDs.follow(t, item, slot: slot + 1) }
            if t.name == "tintR" { NotchLEDs.follow(t, next, slot: nextSlot - 1) }
        }
        g.isHidden = wasHidden
        gap = g
        needsLayout = true
    }

    /// Hides the selected row lights, or the dim one below them, while LEDs fly in their place.
    func setHidden(lights: Bool? = nil, indices: [Int] = [], gap hidden: Bool? = nil) {
        if let lights { for index in indices { layers[index].isHidden = lights } }
        if let hidden { gap?.isHidden = hidden }
    }

    /// Shows the hidden lights in turn, the gap's after the item's three, each `step` seconds
    /// after the last, starting at `order`; returns the next order.
    func reveal(from order: Int, step: CFTimeInterval) -> Int {
        var n = order
        for l in layers + [gap].compactMap({ $0 }) where l.isHidden {
            l.isHidden = false
            NotchLEDs.fadeIn(l, duration: 0.22, delay: Double(n) * step)
            n += 1
        }
        return n
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    /// Centers of the list's three lights in this view's coordinates, from top to bottom.
    var centers: [CGPoint] {
        (0..<NotchLEDs.statusCount).map { CGPoint(x: bounds.midX, y: bounds.midY + CGFloat($0 - 1) * NotchLEDs.statusPitch) }
    }

    /// The dim light's center: a pitch past the last light, on the row's bottom edge.
    var gapCenter: CGPoint {
        CGPoint(x: bounds.midX, y: bounds.midY + CGFloat(NotchLEDs.statusCount + 1) / 2 * NotchLEDs.statusPitch)
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        zip(layers, centers).forEach { $0.position = $1 }
        gap?.position = gapCenter
        CATransaction.commit()
    }
}

final class FlippedView: NSView { override var isFlipped: Bool { true } }

/// The list's rows, top to bottom, the full width, placed by frame. An NSStackView re-solves its
/// constraints for every row moved, which took seconds on a list of 400 rows.
final class RowColumn: NSView {
    private(set) var arrangedSubviews: [NSView] = []
    private var heights: [ObjectIdentifier: CGFloat] = [:]
    static let bottomInset: CGFloat = 10
    override var isFlipped: Bool { true }

    /// Shows `views` in order, keeping the ones already shown where they are in the hierarchy.
    func setArrangedSubviews(_ views: [NSView]) {
        let keep = Set(views.map(ObjectIdentifier.init))
        for v in arrangedSubviews where !keep.contains(ObjectIdentifier(v)) {
            v.removeFromSuperview()
            heights[ObjectIdentifier(v)] = nil
        }
        for v in views where v.superview !== self {
            v.translatesAutoresizingMaskIntoConstraints = true
            v.autoresizingMask = []
            addSubview(v)
        }
        arrangedSubviews = views
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    /// A label starts where the rows' icons do; the rows leave that column for their lights.
    private func inset(_ v: NSView) -> CGFloat { v is NSTextField ? ActivityListView.lightColumn + 2 : 0 }

    private func height(_ v: NSView) -> CGFloat {
        if v is ActivityRow { return ActivityRow.height }
        if v is MoreRow { return MoreRow.height }
        if v is PersonPrompt { return PersonPrompt.height }
        if let h = heights[ObjectIdentifier(v)] { return h }
        let h: CGFloat
        if let label = v as? NSTextField {
            label.preferredMaxLayoutWidth = max(bounds.width - inset(v), 100)
            h = label.intrinsicContentSize.height
        } else {
            h = v.fittingSize.height
        }
        heights[ObjectIdentifier(v)] = h
        return h
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: arrangedSubviews.reduce(0) { $0 + height($1) } + Self.bottomInset)
    }

    override func layout() {
        super.layout()
        var y: CGFloat = 0
        for v in arrangedSubviews {
            let h = height(v)
            let x = inset(v)
            let frame = NSRect(x: x, y: y, width: bounds.width - x, height: h)
            if v.frame != frame { v.frame = frame }
            y += h
        }
    }
}

/// The unread mark after a row's title: a blue dot that pulses like an unread item's LEDs,
/// dimming toward black.
final class UnreadDot: NSView {
    private let dot = CALayer()
    init() {
        super.init(frame: .zero)
        wantsLayer = true
        dot.cornerRadius = 3
        dot.backgroundColor = Palette.led(.green).cgColor
        NotchLEDs.light(dot, .dot, Palette.led(.green))
        layer?.addSublayer(dot)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dot.frame = bounds
        CATransaction.commit()
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        NotchLEDs.cascade(dot, led: StateLook.flashing, slot: 0)
    }
}

/// A scroller that works as an overlay scroller even when the system prefers legacy ones.
final class QuietScroller: NSScroller {
    override class var isCompatibleWithOverlayScrollers: Bool { true }
}
