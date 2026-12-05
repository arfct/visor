import AppKit
import VisorCore

enum Palette {
    static func color(_ s: ActivityItem.State) -> NSColor {
        switch s {
        case .running: return .systemGreen
        case .waiting: return .systemOrange
        case .failed: return .systemRed
        case .done: return NSColor(white: 0.55, alpha: 1)
        case .idle: return NSColor(white: 0.32, alpha: 1)
        }
    }
    /// An item's LED color: its `color` hex read as Display P3 components, so `#ff0000` is the
    /// display's full red rather than sRGB red; otherwise the state's color.
    static func led(_ item: ActivityItem) -> NSColor {
        guard let hex = item.color.flatMap(HexColor.init) else { return color(item.state) }
        return NSColor(displayP3Red: hex.red, green: hex.green, blue: hex.blue, alpha: hex.alpha)
    }

    /// The LED's core: near-white tinted with `color`, at `brightness` times SDR white. Above 1 it
    /// draws brighter than white on displays with EDR headroom, and clips to white elsewhere.
    static func ledCore(_ color: NSColor, brightness: CGFloat) -> CGColor {
        let c = color.usingColorSpace(.displayP3) ?? .white
        let mix = { (v: CGFloat) in (0.85 + 0.15 * v) * brightness }
        let space = CGColorSpace(name: CGColorSpace.extendedDisplayP3)!
        let rgb = [mix(c.redComponent), mix(c.greenComponent), mix(c.blueComponent)]
        // Core Animation renders a color in EDR only when it is tagged with headroom above 1.
        if #available(macOS 26.0, *),
           let hdr = CGColor(headroom: Float(max(brightness, 1)), colorSpace: space, red: rgb[0], green: rgb[1], blue: rgb[2], alpha: 1) {
            return hdr
        }
        return CGColor(colorSpace: space, components: rgb + [1]) ?? NSColor.white.cgColor
    }

    /// The LED's diffuse light: `color` itself at `brightness` times its SDR value, tagged with
    /// headroom so it draws in EDR like the core.
    static func ledGlow(_ color: NSColor, brightness: CGFloat) -> CGColor {
        let c = color.usingColorSpace(.displayP3) ?? .white
        let space = CGColorSpace(name: CGColorSpace.extendedDisplayP3)!
        let rgb = [c.redComponent, c.greenComponent, c.blueComponent].map { $0 * brightness }
        if #available(macOS 26.0, *),
           let hdr = CGColor(headroom: Float(max(brightness, 1)), colorSpace: space, red: rgb[0], green: rgb[1], blue: rgb[2], alpha: 1) {
            return hdr
        }
        return CGColor(colorSpace: space, components: rgb + [1]) ?? color.cgColor
    }

    static let text = NSColor(white: 0.92, alpha: 1)
    static let dim = NSColor(white: 0.55, alpha: 1)
    static let faint = NSColor(white: 0.16, alpha: 1)
}

/// Opens an item's source: its app link when an app handles it, otherwise the web link.
enum Opener {
    static func open(_ item: ActivityItem) {
        let candidates = [item.url, item.webURL].compactMap { $0 }.compactMap(URL.init(string:))
        for url in candidates {
            if url.isFileURL || url.scheme == "http" || url.scheme == "https"
                || NSWorkspace.shared.urlForApplication(toOpen: url) != nil {
                NSWorkspace.shared.open(url)
                return
            }
        }
    }
}

final class ActivityRow: NSView {
    let item: ActivityItem
    var onOpen: ((ActivityItem) -> Void)?
    private var hovering = false { didSet { needsDisplay = true } }
    /// The item's status: three lights that pulse in the same cascade as its LEDs under the notch.
    let lights: StatusLights

    init(item: ActivityItem) {
        self.item = item
        lights = StatusLights(item: item)
        super.init(frame: NSRect(x: 0, y: 0, width: 260, height: 44))
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 44).isActive = true

        let dot = lights
        dot.translatesAutoresizingMaskIntoConstraints = false

        let title = NSTextField(labelWithString: item.title)
        title.font = .systemFont(ofSize: 12, weight: .medium)
        title.textColor = item.state == .idle ? Palette.dim : Palette.text
        title.lineBreakMode = .byTruncatingTail

        let sub = NSTextField(labelWithString: Self.subtitle(item))
        sub.font = .systemFont(ofSize: 10.5)
        sub.textColor = Palette.dim
        sub.lineBreakMode = .byTruncatingTail

        for v in [title, sub] {
            v.translatesAutoresizingMaskIntoConstraints = false
            v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        let icon = ItemIconView(item: item)
        icon.translatesAutoresizingMaskIntoConstraints = false
        [dot, icon, title, sub].forEach(addSubview)
        NSLayoutConstraint.activate([
            dot.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            dot.widthAnchor.constraint(equalToConstant: 8),
            dot.heightAnchor.constraint(equalToConstant: NotchLEDs.statusColumn),
            dot.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 7),
            icon.widthAnchor.constraint(equalToConstant: ItemIconView.side),
            icon.heightAnchor.constraint(equalToConstant: ItemIconView.side),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            title.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -10),
            title.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            sub.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            sub.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -10),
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
        toolTip = [item.title, item.detail, item.url].compactMap { $0 }.joined(separator: "\n")
    }

    required init?(coder: NSCoder) { fatalError() }

    static func subtitle(_ i: ActivityItem) -> String {
        var parts: [String] = []
        if let p = i.project { parts.append(p) }
        if let d = i.detail { parts.append(d) } else { parts.append(i.state.rawValue) }
        parts.append(age(i.updatedAt))
        return parts.joined(separator: " · ")
    }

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
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    // The row takes the click itself, labels and icon included, and takes the first one even
    // when the panel isn't key; otherwise that press only made the panel key and was lost.
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        Log.input.notice("row opened \(self.item.id, privacy: .public)")
        onOpen?(item)
    }
    override func resetCursorRects() {
        if item.url != nil || item.webURL != nil { addCursorRect(bounds, cursor: .pointingHand) }
    }
    override func draw(_ dirtyRect: NSRect) {
        guard hovering else { return }
        Palette.faint.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 1), xRadius: 6, yRadius: 6).fill()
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

/// The right-hand column: every visible item, then a line per source saying whether it answers.
final class ActivityListView: NSView {
    private let stack = NSStackView()
    private let scroll = NSScrollView()
    private let footer = NSTextField(wrappingLabelWithString: "")
    private let header = NSTextField(labelWithString: "Activity")

    override init(frame: NSRect) {
        super.init(frame: frame)
        header.font = .systemFont(ofSize: 11, weight: .semibold)
        header.textColor = Palette.dim
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        let doc = FlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(stack)
        scroll.documentView = doc
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        footer.font = .systemFont(ofSize: 10)
        footer.textColor = Palette.dim
        for v in [header, scroll, footer] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            header.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 4),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -6),
            footer.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            footer.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            footer.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
            doc.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            doc.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            doc.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
            stack.topAnchor.constraint(equalTo: doc.topAnchor),
            stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Each row's status light centers, in `view`'s coordinates, keyed by item id.
    func statusLights(in view: NSView) -> [String: [CGPoint]] {
        layoutSubtreeIfNeeded()
        var out: [String: [CGPoint]] = [:]
        for case let row as ActivityRow in stack.arrangedSubviews {
            out[row.item.id] = row.lights.centers.map { view.convert($0, from: row.lights) }
        }
        return out
    }

    /// Hides the rows' status lights while the LEDs fly in to take their place.
    func setStatusLightsHidden(_ hidden: Bool) {
        for case let row as ActivityRow in stack.arrangedSubviews { row.lights.isHidden = hidden }
    }

    /// Called after a row opens its item's source.
    var onOpen: ((ActivityItem) -> Void)?

    func update(items: [ActivityItem], statuses: [SourceStatus], pushAddress: String?) {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for item in items {
            let row = ActivityRow(item: item)
            row.onOpen = { [weak self] in
                Opener.open($0)
                self?.onOpen?($0)
            }
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        if items.isEmpty {
            let empty = NSTextField(wrappingLabelWithString: "Nothing running.")
            empty.font = .systemFont(ofSize: 11)
            empty.textColor = Palette.dim
            stack.addArrangedSubview(empty)
        }
        let active = items.filter { $0.state == .running || $0.state == .waiting }.count
        header.stringValue = active > 0 ? "Activity · \(active) active" : "Activity"
        var lines = statuses.filter { $0.id != "push" }.map { s -> String in
            switch s.health {
            case .ok: return "● \(s.id)"
            case .unavailable: return "○ \(s.id) unavailable"
            case .unknown: return "◌ \(s.id) connecting"
            }
        }
        if let pushAddress { lines.append("POST \(pushAddress)/v1/items") }
        footer.stringValue = lines.joined(separator: "\n")
    }
}

/// Three status lights in a column filling the row's height, one per LED the item has under the notch.
final class StatusLights: NSView {
    private let layers: [CALayer]

    init(item: ActivityItem) {
        let color = NotchLEDs.shown([item]).isEmpty ? Palette.color(item.state) : Palette.led(item)
        layers = (0..<NotchLEDs.perItem).map { _ in NotchLEDs.statusLight(color) }
        super.init(frame: .zero)
        wantsLayer = true
        layers.enumerated().forEach { k, l in
            if item.state == .idle || item.state == .done { l.opacity = 0.55 }
            layer?.addSublayer(l)
            NotchLEDs.cascade(l, state: item.state, slot: Double(k))
        }
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    /// Centers of the lights in this view's coordinates: a column, top to bottom, matching the
    /// strip's LEDs left to right after the sweep turns them a quarter turn.
    var centers: [CGPoint] {
        NotchLEDs.offsets(spacing: NotchLEDs.statusLength + NotchLEDs.statusGap).map { CGPoint(x: bounds.midX, y: bounds.midY + $0) }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        zip(layers, centers).forEach { $0.position = $1 }
        CATransaction.commit()
    }
}

final class FlippedView: NSView { override var isFlipped: Bool { true } }
