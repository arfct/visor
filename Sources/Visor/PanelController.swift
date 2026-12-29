import AppKit
import VisorCore

/// Owns the one notch window and moves it between three states: hidden (on a hardware notch, the
/// black in its closed shape with nothing lit; elsewhere, no window); LEDs (the black one point
/// below the notch, lit with three LEDs per running, waiting, or failed item); and open (terminal and activity).
/// The notch keeps its own shape, morphing only to grow on hover and spring back on a click; the
/// open panel is a separate element that scales and fades in over it.
final class PanelController {
    enum Mode { case hidden, leds, open }

    static let activityWidth: CGFloat = 290
    /// The terminal is hidden for now; `-ShowTerminal YES` at launch brings it back.
    static var showsTerminal: Bool { UserDefaults.standard.bool(forKey: "ShowTerminal") }
    static var defaultSize: NSSize {
        showsTerminal ? NSSize(width: 820, height: 440) : NSSize(width: activityWidth + 28, height: 340)
    }
    /// Wide enough for a `RoundButton` on each side of the notch.
    static let minSize = NSSize(width: 300, height: 160)
    /// The open panel's width and the most height it takes: the last size dragged to, kept across
    /// launches, or the default. With fewer rows than fill it, the panel is shorter (`fittedSize`).
    static var openSize: NSSize {
        get {
            let d = UserDefaults.standard
            let key = showsTerminal ? "PanelSizeTerminal" : "PanelSize"
            guard let s = d.string(forKey: key).map(NSSizeFromString), s.width > 0, s.height > 0 else { return defaultSize }
            return NSSize(width: max(minSize.width, s.width), height: max(minSize.height, s.height))
        }
        set {
            UserDefaults.standard.set(NSStringFromSize(newValue), forKey: showsTerminal ? "PanelSizeTerminal" : "PanelSize")
        }
    }

    private let window = NotchWindow()
    private let shape = NotchShapeView()
    private let openContent = NSView()
    /// Source health, below the notch and left of the settings button.
    let connections = ConnectionsView()
    let terminal: TerminalEngine
    private var appearanceWatch: NSKeyValueObservation?
    let activity = ActivityListView()
    let settings = SettingsView()
    private let gear = RoundButton(symbol: "switch.2", label: "Settings")
    private let sortButton = RoundButton(symbol: "line.3.horizontal.decrease", label: "Sort and filter")
    /// In the sort button's place while Settings shows: to its first page, then to the list.
    private let backButton = RoundButton(symbol: "chevron.left", label: "Back")
    /// Whether Settings is in the list's place; both show while one slides over to the other.
    private(set) var showsSettings = false
    private let navigation = SlideNavigation()
    /// Whether the open panel's notch shows Settings' simulated LEDs.
    private var sampling = false
    /// From the panel's top and side edges to the round buttons.
    static let buttonInset: CGFloat = 8
    /// The list's order, kept across launches.
    var sort: ActivitySort {
        get { ActivitySort(rawValue: UserDefaults.standard.string(forKey: "ActivitySort") ?? "") ?? .status }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "ActivitySort") }
    }
    /// Whether pinned items lead the list and the strip, kept across launches (`-PinnedFirst NO` at
    /// launch overrides it). Off, they take their place in the sort.
    var pinnedFirst: Bool {
        get { UserDefaults.standard.object(forKey: "PinnedFirst") == nil || UserDefaults.standard.bool(forKey: "PinnedFirst") }
        set { UserDefaults.standard.set(newValue, forKey: "PinnedFirst") }
    }
    /// The list's filter, kept across launches (`-HideCompleted NO`, `-ShowCI YES`,
    /// `-ShowBackground YES` and `-FilterPerson <id>` at launch override it).
    var filter: ActivityFilter {
        get {
            let d = UserDefaults.standard
            // A launch argument arrives as a string, which `as? Bool` rejects and `bool(forKey:)` reads.
            func flag(_ key: String, _ standard: Bool) -> Bool { d.object(forKey: key) == nil ? standard : d.bool(forKey: key) }
            let person = d.string(forKey: "FilterPerson")
            return ActivityFilter(hideCompleted: flag("HideCompleted", true),
                                  showCI: flag("ShowCI", false),
                                  showBackground: flag("ShowBackground", false),
                                  person: person?.isEmpty == false ? person : nil)
        }
        set {
            UserDefaults.standard.set(newValue.hideCompleted, forKey: "HideCompleted")
            UserDefaults.standard.set(newValue.showCI, forKey: "ShowCI")
            UserDefaults.standard.set(newValue.showBackground, forKey: "ShowBackground")
            if let p = newValue.person { UserDefaults.standard.set(p, forKey: "FilterPerson") }
            else { UserDefaults.standard.removeObject(forKey: "FilterPerson") }
        }
    }
    let store: ActivityStore
    private(set) var mode: Mode = .hidden
    private var geometry: NotchGeometry?
    private var topInset: NSLayoutConstraint!
    /// Centers the connections between the notch's bottom (or the menu bar's) and the list.
    private var connectionsCenter: NSLayoutConstraint!
    /// Bumped on every change of state, so a finished animation from an earlier one does nothing.
    private var generation = 0
    var pushAddress: String?
    /// When the global monitor last opened the panel, so that click's mouse-up doesn't close it.
    private var openedByMonitor: CFTimeInterval = 0
    /// Whether the pointer is over the notch, which then stands `hoverGrowth` larger on each side.
    private var hovering = false
    /// Hides the pointer while it's over the black.
    private let cursor = CursorHider()
    static let hoverGrowth: CGFloat = 2
    /// With Open on hover on, how long the pointer rests on the notch before the panel opens.
    static let hoverOpenDelay: TimeInterval = 0.3
    /// Set when the panel closes with the pointer on the notch; Open on hover waits for the
    /// pointer to leave before it opens again.
    private var hoverOpenNeedsLeave = false
    /// How long each LED takes to sweep between the strip and its status light.
    static let flyDuration: CFTimeInterval = 0.32
    /// The time between one LED's sweep and the next.
    static let flyStep: CFTimeInterval = 0.012
    /// At launch, how long the black waits behind the hardware notch before it morphs out to the
    /// closed shape. The morph is the notch's spring, 0.6 seconds.
    static let introDelay: CFTimeInterval = 0.25
    static let introDuration: CFTimeInterval = 0.6
    /// Set by `start`; until then the store's changes only update the list.
    private var started = false
    /// While the launch morph runs, LEDs wait for it to finish.
    private var introducing = false
    /// Chats that finished or started asking since the last refresh, and the bubble that shows them.
    private let chatNotices = ChatNotices()
    let bubble = NotchBubble()
    /// The same notices as standard notifications, when Settings says so.
    let standardNotices = StandardNotices()

    init(store: ActivityStore, terminal: TerminalEngine) {
        self.store = store
        self.terminal = terminal
        // The panel follows Settings' Appearance; rows and the terminal take its colors when built,
        // so a change rebuilds them.
        appearanceWatch = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.terminal.applyAppearance()
                self.activity.rebuildRows()
                self.refresh()
            }
        }
        window.contentView = shape
        window.overlay.contentView = shape.overlay
        // A click on the notch toggles the panel. While the LEDs are lit, a click anywhere on
        // the black opens it; while it's open, a click on the notch's part of it closes it.
        shape.onClick = { [weak self] p in
            guard let self, CACurrentMediaTime() - self.openedByMonitor > 0.4 else { return }
            switch self.mode {
            case .leds, .hidden:
                // Only the black counts; the glow below it is light, not a control.
                guard self.grown(self.restingOutline()).path.contains(p) else {
                    Log.input.notice("click off the black at \(Int(p.x), privacy: .public),\(Int(p.y), privacy: .public)")
                    return
                }
                self.open(on: self.geometry?.screen ?? NSScreen.main)
            case .open where self.shape.notch.insetBy(dx: 0, dy: -NotchLEDs.rim).contains(p): self.close()
            // Below a body shorter than the window, a press that got there without a move event.
            case .open where !(self.shape.bodyRect ?? self.shape.bounds).contains(p): self.close()
            default: break
            }
        }
        build()
        store.observe { [weak self] in self?.refresh() }
        // Hide when focus goes elsewhere: another window takes key, or a click lands outside the
        // panel (a click in another app doesn't always take key from a non-activating panel).
        NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) {
            [weak self] _ in
            if self?.mode == .open { Log.input.notice("panel lost key; closing") }
            self?.closeIfOpen()
        }
        // A display came or went, or changed resolution: measure the notch again.
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) {
            [weak self] _ in self?.screensChanged()
        }
        // While nothing is lit the window is gone, so a click on the notch reaches the menu bar;
        // the global monitor sees it and opens the panel. Only a hardware notch counts, because
        // on other screens that spot is menu bar.
        // It also catches a press on the black that went past the panel because the pointer
        // got there without a move event to stop the click-through.
        NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] e in
            guard let self else { return }
            let p = NSEvent.mouseLocation
            if e.type == .leftMouseDown, let g = self.closedTarget(at: p) {
                Log.input.notice("monitor press on the notch at \(Int(p.x), privacy: .public),\(Int(p.y), privacy: .public); opening")
                self.openedByMonitor = CACurrentMediaTime()
                self.open(on: g.screen)
                return
            }
            if self.mode == .open { Log.input.notice("monitor press outside; closing") }
            self.closeIfOpen()
        }
        // Opening an unread item reads it: its dot clears until its source updates it again.
        activity.elsewhere = { [store] in store.elsewhere($0) }
        activity.directoryProjects = { [store] in store.directory().projects }
        activity.onToggleMore = { [weak self] in self?.fitHeight(revealing: true) }
        activity.onOpen = { [weak self] item in
            self?.store.markRead(item)
            self?.standardNotices.clear(item)
            self?.closeIfOpen()
        }
        // The (x) on a blocked or failed row: it leaves the list and the strip until it fails again.
        activity.onClear = { [store] in store.clearError($0) }
        activity.onPerson = { [store] person, source in store.setPerson(person, ofSource: source) }
        settings.onPerson = { [store] person, source in store.setPerson(person, ofSource: source) }
        shape.onPointer = { [weak self] in self?.trackHover() }
        bubble.onNeck = { [weak self] span in
            guard let self, let w = self.shape.window else { return }
            self.shape.edgeGap = span.map { s in
                func x(_ sx: CGFloat) -> CGFloat { self.shape.convert(w.convertPoint(fromScreen: NSPoint(x: sx, y: 0)), from: nil).x }
                return x(s.lowerBound)...x(s.upperBound)
            }
        }
        // A notice opens its chat's link, or the app a command-line session runs in. The panel
        // opens for a session in Visor's own terminal, and for a chat with neither.
        let openChat: (ActivityItem) -> Void = { [weak self] item in
            guard let self else { return }
            let elsewhere = self.store.elsewhere(item)
            if Opener.open(item, elsewhere: elsewhere) { self.store.markRead(item); return }
            if let app = Opener.host(of: item, elsewhere: elsewhere), app != .current, app.activate() {
                self.store.markRead(item)
                return
            }
            self.open(on: self.geometry?.screen ?? NSScreen.main)
        }
        bubble.onClick = openChat
        standardNotices.onOpen = openChat
        standardNotices.onShowPanel = { [weak self] in
            guard let self, self.mode != .open else { return }
            self.open(on: self.geometry?.screen ?? NSScreen.main)
        }
        standardNotices.onPermission = { [weak self] in self?.settings.noticePermission = $0 }
        settings.onNoticeStyle = { [weak self] in
            self?.bubble.dismiss()
            self?.standardNotices.styleChanged()
        }
        settings.onNoticePermission = { [weak self] in self?.standardNotices.checkPermission() }
        // The notch grows a little, with a bounce, while the pointer is over it.
        NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] _ in self?.trackHover() }
        NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] e in self?.trackHover(); return e }
    }

    /// While the pointer is over the black, the panel takes clicks and the notch grows; anywhere
    /// else the panel lets clicks through, so the glow and the window's empty margin never take a
    /// click meant for the app or menu bar underneath.
    private func trackHover() {
        let p = NSEvent.mouseLocation
        cursor.set(hidden: overNotchBlack(p))
        // Open, the pointer's light still follows it behind the notch.
        guard mode != .open else {
            // The window is as tall as the panel can get. Below the body, clicks go through to
            // what is under it, and the global monitor closes the panel. A drag keeps its events.
            if NSEvent.pressedMouseButtons == 0 { window.ignoresMouseEvents = !overBody(p) }
            glint(at: p)
            return
        }
        let g = closedTarget(at: p)
        window.ignoresMouseEvents = g == nil
        if g == nil { hoverOpenNeedsLeave = false }
        if let g { setHover(true, on: g) } else if hovering, let geo = geometry { setHover(false, on: geo) }
        glint(at: p)
    }

    /// Whether `p` (screen coordinates) is over the open body or the notch.
    private func overBody(_ p: NSPoint) -> Bool {
        let f = window.frame
        guard let b = shape.bodyRect else { return true }
        let body = NSRect(x: f.minX + b.minX, y: f.maxY - b.maxY, width: b.width, height: b.height)
        return NSMouseInRect(p, body, false) || (geometry.map { NSMouseInRect(p, $0.notch, false) } ?? false)
    }

    /// Where the pointer's light falls, from its hotspot: about the middle of the arrow, which
    /// hangs down and to the right of its tip.
    static let glintOffset = CGVector(dx: 4, dy: 7)

    /// Lights the black's edge near `p` (screen coordinates) while the pointer is behind the
    /// hardware notch, where the system hides it, open or closed, and puts the light out anywhere
    /// else.
    func glint(at p: NSPoint) {
        guard window.isVisible, let g = geometry,
              cursor.hidden || (g.hasHardwareNotch && NSMouseInRect(p, g.notch, false)) else {
            shape.setGlint(nil)
            return
        }
        let f = window.frame
        shape.setGlint(CGPoint(x: p.x - f.minX + Self.glintOffset.dx, y: max(0.5, f.maxY - p.y) + Self.glintOffset.dy))
    }

    /// The notch under `p` (screen coordinates) while the panel is closed: with nothing lit, the
    /// hardware notch; with LEDs lit, the black outline the pointer would grow. Nil elsewhere.
    private func closedTarget(at p: NSPoint) -> NotchGeometry? {
        switch mode {
        case .open:
            return nil
        case .leds:
            return overBlack(p)
        case .hidden where window.isVisible && (geometry.map(idles) ?? false):
            return overBlack(p)
        case .hidden:
            guard let screen = NSScreen.screens.first(where: { NSMouseInRect(p, $0.frame, false) }) else { return nil }
            let g = NotchGeometry(screen: screen)
            guard g.hasHardwareNotch else { return nil }
            var area = g.notch.insetBy(dx: -Self.hoverGrowth, dy: 0)
            area.origin.y -= Self.hoverGrowth; area.size.height += Self.hoverGrowth
            return NSMouseInRect(p, area, false) ? g : nil
        }
    }

    /// Whether `p` (screen coordinates) is over the black, where the pointer hides: the closed
    /// black or its LEDs, or the notch's shape over the open panel.
    private func overNotchBlack(_ p: NSPoint) -> Bool {
        guard window.isVisible, let g = geometry, NSMouseInRect(p, window.frame, false) else { return false }
        let q = CGPoint(x: p.x - window.frame.minX, y: max(0.5, window.frame.maxY - p.y))
        let o = mode == .open ? openOutline(g, in: window.frame) : (hovering ? grown(restingOutline()) : restingOutline())
        return o.path.contains(q)
    }

    /// The geometry while `p` (screen coordinates) is over the closed black the pointer would grow.
    private func overBlack(_ p: NSPoint) -> NotchGeometry? {
        // NSMouseInRect, not contains: on the screen's top row the pointer's y is the frame's
        // maxY, which contains() leaves out, so the top pixel took no hover or click.
        guard let g = geometry, window.isVisible, NSMouseInRect(p, window.frame, false) else { return nil }
        let q = CGPoint(x: p.x - window.frame.minX, y: max(0.5, window.frame.maxY - p.y))
        return grown(restingOutline()).path.contains(q) ? g : nil
    }

    /// Whether the black stays on screen with nothing lit: on a hardware notch it keeps the closed
    /// shape. A stand-in sits on the menu bar, so with nothing lit it goes.
    private func idles(_ g: NotchGeometry) -> Bool { g.hasHardwareNotch }

    private func screensChanged() {
        NotchGeometry.logScreens()
        guard mode != .open, let g = NotchGeometry.preferred() else { return }
        geometry = g
        if mode == .leds { showLEDs(g, animated: false) } else if started { showIdle(g) }
    }

    /// Grows the notch for the pointer, or lets it back; snapshots call it directly.
    func setHover(_ over: Bool, on g: NotchGeometry) {
        guard mode != .open, over != hovering else { return }
        hovering = over
        if over {
            if mode == .hidden && !window.isVisible {
                // Nothing is lit, so the window is gone; bring it back as the bare notch to grow from.
                generation += 1
                geometry = g
                let frame = panelFrame(g)
                place(frame, notchHeight: g.notch.height)
                shape.ledLayer.sublayers?.forEach { $0.removeFromSuperlayer() }
                shape.setOutline(notchOutline(g, in: frame))
                window.ignoresMouseEvents = false
                window.orderFrontRegardless()
            }
            shape.setOutline(grown(restingOutline()), animated: true, bouncy: true)
            if OpenOnHover.isOn && !hoverOpenNeedsLeave {
                let gen = generation
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.hoverOpenDelay) { [weak self] in
                    guard let self, self.hovering, self.mode != .open, self.generation == gen, !self.hoverOpenNeedsLeave else { return }
                    Log.input.notice("open on hover")
                    self.open(on: g.screen)
                }
            }
            // The LEDs follow the bottom edge down, or stay centered in a stand-in as it deepens.
            moveLEDs(by: NotchStyle.bare ? Self.hoverGrowth / 2 : Self.hoverGrowth)
        } else {
            moveLEDs(by: 0)
            let gen = generation
            let hidden = mode == .hidden && !idles(g)
            shape.setOutline(restingOutline(), animated: true, bouncy: true) { [weak self] in
                guard let self, hidden, self.mode == .hidden, !self.hovering, self.generation == gen else { return }
                self.window.orderOut(nil)
            }
        }
    }

    /// Moves the LEDs down by `dy` with the same bounce, so they stay on the grown edge.
    private func moveLEDs(by dy: CGFloat) {
        let l = shape.ledLayer
        let to = CATransform3DMakeTranslation(0, dy, 0)
        // sublayerTransform, because layout resets the layer's frame, which undoes a transform.
        let a = CASpringAnimation(keyPath: "sublayerTransform")
        a.stiffness = 320; a.damping = 11; a.mass = 1
        a.fromValue = l.presentation()?.sublayerTransform ?? l.sublayerTransform
        a.toValue = to
        a.duration = a.settlingDuration
        l.sublayerTransform = to
        l.add(a, forKey: "hover")
    }

    /// The outline for the current state with the pointer away: the LED strip, or the bare notch.
    private func restingOutline() -> NotchOutline {
        guard let g = geometry else { return shape.outline }
        return mode == .leds ? ledOutline(g, in: window.frame) : notchOutline(g, in: window.frame)
    }

    /// `o` grown by `hoverGrowth` to each side and below.
    private func grown(_ o: NotchOutline) -> NotchOutline {
        let d = Self.hoverGrowth
        return NotchOutline(rect: CGRect(x: o.rect.minX - d, y: o.rect.minY, width: o.rect.width + 2 * d, height: o.rect.height + d),
                            shape: o.shape)
    }

    private func closeIfOpen() {
        if mode == .open { close() }
    }

    /// Resizes the open panel to `size`, kept centered under the notch with its top on the
    /// screen's edge, and keeps the size for next time. Double-clicking an edge puts back the
    /// default size.
    func resize(to size: NSSize?) {
        guard mode == .open, let g = geometry else { return }
        let f = g.screen.frame
        let want = size ?? Self.defaultSize
        let s = NSSize(width: min(max(Self.minSize.width, want.width), f.width - 24),
                       height: min(max(Self.minSize.height, want.height), f.height - 24))
        Self.openSize = s
        stopFitting()
        let frame = panelFrame(g)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        place(frame, notchHeight: g.notch.height)
        shape.bodyRect = bodyRect(g, in: frame)
        shape.setOutline(openOutline(g, in: frame))
        shape.layoutSubtreeIfNeeded()
        if sampling { showSamples(animated: false) }
        CATransaction.commit()
    }

    /// Drag strips along the body's sides and bottom. The body stays centered under the notch, so
    /// a side grows it by twice the drag.
    private func addResizeEdges() {
        let t: CGFloat = 6
        for edge in ResizeEdge.Edge.allCases {
            let v = ResizeEdge(edge: edge)
            v.onDrag = { [weak self] start, dx, dy in
                var s = start
                if edge != .bottom { s.width += 2 * (edge == .left || edge == .bottomLeft ? -dx : dx) }
                guard let self else { return }
                if edge != .left && edge != .right {
                    // The drag starts at the bottom edge on screen, which can be above the limit.
                    s.height = PanelFit.limit(dragged: self.dragHeight - dy, from: start.height, natural: self.naturalHeight)
                }
                self.resize(to: s)
            }
            v.start = { [weak self] in
                guard let self else { return .zero }
                self.dragHeight = self.panelSize.height
                return NSSize(width: self.panelSize.width, height: Self.openSize.height)
            }
            v.onReset = { [weak self] in self?.resize(to: nil) }
            v.translatesAutoresizingMaskIntoConstraints = false
            openContent.addSubview(v)
            let o = openContent
            var cs: [NSLayoutConstraint] = []
            switch edge {
            case .left: cs = [v.leadingAnchor.constraint(equalTo: o.leadingAnchor), v.widthAnchor.constraint(equalToConstant: t),
                              v.topAnchor.constraint(equalTo: o.topAnchor, constant: 40), v.bottomAnchor.constraint(equalTo: o.bottomAnchor, constant: -2 * t)]
            case .right: cs = [v.trailingAnchor.constraint(equalTo: o.trailingAnchor), v.widthAnchor.constraint(equalToConstant: t),
                               v.topAnchor.constraint(equalTo: o.topAnchor, constant: 40), v.bottomAnchor.constraint(equalTo: o.bottomAnchor, constant: -2 * t)]
            case .bottom: cs = [v.leadingAnchor.constraint(equalTo: o.leadingAnchor, constant: 2 * t), v.trailingAnchor.constraint(equalTo: o.trailingAnchor, constant: -2 * t),
                                v.bottomAnchor.constraint(equalTo: o.bottomAnchor), v.heightAnchor.constraint(equalToConstant: t)]
            case .bottomLeft: cs = [v.leadingAnchor.constraint(equalTo: o.leadingAnchor), v.bottomAnchor.constraint(equalTo: o.bottomAnchor),
                                    v.widthAnchor.constraint(equalToConstant: 2 * t), v.heightAnchor.constraint(equalToConstant: 2 * t)]
            case .bottomRight: cs = [v.trailingAnchor.constraint(equalTo: o.trailingAnchor), v.bottomAnchor.constraint(equalTo: o.bottomAnchor),
                                     v.widthAnchor.constraint(equalToConstant: 2 * t), v.heightAnchor.constraint(equalToConstant: 2 * t)]
            }
            NSLayoutConstraint.activate(cs)
        }
    }

    /// The open panel's current size.
    var panelSize: NSSize { shape.bodyRect?.size ?? Self.openSize }

    // MARK: Fitting the rows

    /// How long the panel takes to change height.
    static let fitDuration: CFTimeInterval = 0.3
    /// The body's height when a drag of its bottom edge started.
    private var dragHeight: CGFloat = 0
    /// A change of height in progress, with the list's scroll moving in step.
    private struct Fit {
        var from: CGFloat, to: CGFloat
        var fromOffset: CGFloat, toOffset: CGFloat
        var start: CFTimeInterval
    }
    private var fit: Fit?
    private var fitLink: CADisplayLink?
    /// While the body unrolls its mask is set for the height it opened at; a change waits for it.
    private var unrolling = false
    /// More was clicked while the body unrolled; the rows it showed scroll into view after.
    private var revealAfterUnroll = false

    /// What the panel's height holds besides the rows: the band above them and the gap below.
    private var chrome: CGFloat { topInset.constant + 4 }

    /// The panel's height with every row in it: no limit but the rows. Settings and the terminal
    /// take the whole of `openSize`.
    private var naturalHeight: CGFloat {
        Self.showsTerminal || showsSettings ? .greatestFiniteMagnitude : chrome + activity.contentHeight
    }

    /// The open panel's size: `openSize`, no taller than the rows.
    private var fittedSize: NSSize {
        let s = Self.openSize
        return NSSize(width: s.width, height: min(s.height, naturalHeight))
    }

    /// The body in the coordinates of a window at `frame`.
    private func bodyRect(_ g: NotchGeometry, in frame: NSRect) -> CGRect {
        let open = g.openFrame(preferred: fittedSize)
        return CGRect(x: open.minX - frame.minX, y: frame.maxY - open.maxY, width: open.width, height: open.height)
    }

    /// Moves the open panel to the height its rows take, and with `revealing`, scrolls to those
    /// the More line just showed.
    private func fitHeight(revealing: Bool = false) {
        guard mode == .open, let g = geometry, let body = shape.bodyRect else { return }
        if unrolling { revealAfterUnroll = revealAfterUnroll || revealing; return }
        let height = bodyRect(g, in: window.frame).height
        let offset = activity.targetOffset(viewport: height - chrome, revealing: revealing, from: fit?.toOffset)
        // A refresh during a change that leads to the same place leaves it running.
        if let f = fit, f.to == height, !revealing { return }
        guard abs(height - body.height) > 0.5 || abs(offset - activity.scrollOffset) > 0.5 else {
            stopFitting()
            activity.finishCollapse()
            return
        }
        fit = Fit(from: body.height, to: height, fromOffset: activity.scrollOffset, toOffset: offset, start: CACurrentMediaTime())
        if fitLink == nil {
            fitLink = shape.displayLink(target: self, selector: #selector(stepFit))
            fitLink?.add(to: .main, forMode: .common)
        }
    }

    @objc private func stepFit() {
        guard let f = fit, var body = shape.bodyRect else { stopFitting(); return }
        let t = min(1, (CACurrentMediaTime() - f.start) / (Self.fitDuration * Double(slowMotion)))
        let e = CGFloat(1 - pow(1 - t, 3))
        body.size.height = f.from + (f.to - f.from) * e
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shape.bodyRect = body
        shape.layoutSubtreeIfNeeded()
        activity.setScrollOffset(f.fromOffset + (f.toOffset - f.fromOffset) * e)
        CATransaction.commit()
        guard t >= 1 else { return }
        stopFitting()
        activity.finishCollapse()
        trackHover()
    }

    /// Leaves the panel at the height it has.
    private func stopFitting() {
        fit = nil
        fitLink?.invalidate()
        fitLink = nil
    }

    /// Puts Settings in the activity list's place, or the list back, sliding when `animated`.
    func showSettings(_ on: Bool, animated: Bool = false) {
        if on && showsSettings { settings.show(.main, animated: animated); return }
        if on { settings.reload() }
        // With the terminal the list is a column, and Settings covers it without a slide.
        navigation.go(from: on ? activity : settings, to: on ? settings : activity, forward: on,
                      animated: animated && mode == .open && !Self.showsTerminal)
        settingsChanged(on)
    }

    private func settingsChanged(_ on: Bool) {
        showsSettings = on
        // Open, Settings shows each source's light beside its row instead.
        connections.isHidden = on
        sortButton.isHidden = on
        backButton.isHidden = !on
        gear.contentTintColor = on ? Palette.strong : Palette.dim
        gear.toolTip = on ? "Back to activity" : "Settings"
        fitHeight()
        showSamples()
    }

    /// Back a page in Settings, then to the list.
    @objc func goBack() {
        guard mode == .open, showsSettings else { return }
        if settings.page == .main { showSettings(false, animated: true) } else { settings.show(.main, animated: true) }
    }

    /// Lights the simulated sessions on the notch while Settings' Notch page shows, in the shape
    /// and layout Settings has now, or draws them back in once it doesn't.
    private func showSamples(animated: Bool = true) {
        guard mode == .open, let g = geometry else { return }
        let on = showsSettings && settings.page == .notch
        guard on || sampling else { return }
        if on && !sampling {
            // LEDs that flew to the list on opening are still in the layer, faded out.
            clearLEDs()
            fadeLEDs(to: 1, duration: 0)
        }
        sampling = on
        shape.setOutline(openOutline(g, in: window.frame), animated: animated, spring: true)
        NotchLEDs.render(on ? NotchLEDs.samples : [], notch: notchRect(g, in: window.frame), into: shape.ledLayer, animated: animated)
    }

    private func clearLEDs() {
        shape.ledLayer.removeAllAnimations()
        shape.ledLayer.sublayers?.forEach { $0.removeFromSuperlayer() }
    }

    @objc private func toggleSettings() { showSettings(!showsSettings, animated: true) }

    /// The sort menu, below its button, with the current order checked.
    @objc private func showSortMenu() {
        let menu = NSMenu()
        let title = NSMenuItem(title: "Sort by", action: nil, keyEquivalent: "")
        title.isEnabled = false
        menu.addItem(title)
        for option in ActivitySort.allCases {
            let item = NSMenuItem(title: option.title, action: #selector(pickSort(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = option.rawValue
            item.state = option == sort ? .on : .off
            menu.addItem(item)
        }
        let pins = NSMenuItem(title: "Pinned first", action: #selector(togglePinnedFirst), keyEquivalent: "")
        pins.target = self
        pins.state = pinnedFirst ? .on : .off
        menu.addItem(.separator())
        menu.addItem(pins)
        menu.addItem(.separator())
        let show = NSMenuItem(title: "Filter", action: nil, keyEquivalent: "")
        show.isEnabled = false
        menu.addItem(show)
        let completed = NSMenuItem(title: "Hide completed", action: #selector(toggleHideCompleted), keyEquivalent: "")
        completed.target = self
        completed.state = filter.hideCompleted ? .on : .off
        menu.addItem(completed)
        let background = NSMenuItem(title: "Show background tasks", action: #selector(toggleShowBackground), keyEquivalent: "")
        background.target = self
        background.state = filter.showBackground ? .on : .off
        menu.addItem(background)
        menu.popUp(below: sortButton)
    }

    @objc private func pickSort(_ item: NSMenuItem) {
        guard let raw = item.representedObject as? String, let next = ActivitySort(rawValue: raw), next != sort else { return }
        sort = next
        sortButton.toolTip = "Sorted by \(next.title.lowercased())"
        refresh()
    }

    /// Everyone the list can be filtered to, for Settings. A chosen person with no items left stays
    /// in it, so the filter can be seen and cleared.
    private func filterPeople() -> [ActivityFilter.Person] {
        var people = ActivityFilter.people(in: store.visible(sort: sort, pinnedFirst: pinnedFirst), directory: store.directory())
        if let current = filter.person, !people.contains(where: { $0.id == current }) {
            let entry = store.directory().people[current]
            people.insert(.init(id: current, name: entry?.name ?? current, agent: entry?.agent ?? false), at: 0)
        }
        return people
    }

    @objc private func togglePinnedFirst() {
        pinnedFirst.toggle()
        refresh()
    }

    @objc private func toggleShowBackground() {
        var f = filter
        f.showBackground.toggle()
        filter = f
        refresh()
    }

    @objc private func toggleHideCompleted() {
        var f = filter
        f.hideCompleted.toggle()
        filter = f
        refresh()
    }

    /// The settings button at the top right and the sort and filter button at the top left, either
    /// side of the notch, with the connections beside the first; Settings laid over the list.
    private func buildSettings() {
        connections.onClick = { [weak self] in
            guard let self else { return }
            self.showSettings(true, animated: true)
            self.settings.scrollToSources()
        }
        settings.onSwipeBack = { [weak self] event in
            guard let self, self.showsSettings, !Self.showsTerminal else { return }
            self.navigation.track(event, from: self.settings, to: self.activity) { [weak self] in self?.settingsChanged(false) }
        }
        settings.onMotion = { [weak self] in
            // Rows keep the motion they were built with; the strip's LEDs are made again on close.
            self?.activity.rebuildRows()
            self?.refresh()
            self?.showSamples()
            SidePulseDevice.shared.settingChanged()
        }
        settings.onPage = { [weak self] in
            self?.backButton.toolTip = self?.settings.page == .main ? "Back to activity" : "Back to Settings"
            self?.showSamples()
        }
        settings.onNotch = { [weak self] in self?.showSamples() }
        settings.filter = { [weak self] in self?.filter ?? ActivityFilter() }
        settings.people = { [weak self] in self?.filterPeople() ?? [] }
        settings.onFilter = { [weak self] in
            self?.filter = $0
            self?.refresh()
        }
        gear.target = self
        gear.action = #selector(toggleSettings)
        sortButton.toolTip = "Sorted by \(sort.title.lowercased())"
        sortButton.target = self
        sortButton.action = #selector(showSortMenu)
        backButton.target = self
        backButton.action = #selector(goBack)
        for v in [settings, gear, connections, sortButton, backButton] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; openContent.addSubview(v) }
        connectionsCenter = connections.centerYAnchor.constraint(equalTo: openContent.topAnchor, constant: 42)
        NSLayoutConstraint.activate([
            connectionsCenter,
            gear.topAnchor.constraint(equalTo: openContent.topAnchor, constant: Self.buttonInset),
            connections.trailingAnchor.constraint(equalTo: gear.leadingAnchor, constant: -2),
            sortButton.centerYAnchor.constraint(equalTo: gear.centerYAnchor),
            sortButton.leadingAnchor.constraint(equalTo: openContent.leadingAnchor, constant: Self.buttonInset),
            backButton.centerYAnchor.constraint(equalTo: sortButton.centerYAnchor),
            backButton.leadingAnchor.constraint(equalTo: sortButton.leadingAnchor),
            gear.trailingAnchor.constraint(equalTo: openContent.trailingAnchor, constant: -Self.buttonInset),
            settings.leadingAnchor.constraint(equalTo: activity.leadingAnchor),
            // Full height and to the panel's right edge, so its scroller runs the whole panel.
            settings.trailingAnchor.constraint(equalTo: openContent.trailingAnchor),
            settings.topAnchor.constraint(equalTo: openContent.topAnchor),
            settings.bottomAnchor.constraint(equalTo: openContent.bottomAnchor),
        ])
        showSettings(false)
    }

    private func build() {
        defer { buildSettings() }
        let c = shape.content
        openContent.translatesAutoresizingMaskIntoConstraints = false
        c.addSubview(openContent)
        defer { addResizeEdges() }
        guard Self.showsTerminal else {
            // The activity list alone, below the notch.
            for v in [activity] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; openContent.addSubview(v) }
            topInset = activity.topAnchor.constraint(equalTo: openContent.topAnchor, constant: 32)
            NSLayoutConstraint.activate([
                openContent.leadingAnchor.constraint(equalTo: c.leadingAnchor),
                openContent.trailingAnchor.constraint(equalTo: c.trailingAnchor),
                openContent.topAnchor.constraint(equalTo: c.topAnchor),
                openContent.bottomAnchor.constraint(equalTo: c.bottomAnchor),
                topInset,
                // The list runs to the panel's left edge, so its status lights center in the
                // 24 point column there.
                activity.leadingAnchor.constraint(equalTo: openContent.leadingAnchor),
                activity.trailingAnchor.constraint(equalTo: openContent.trailingAnchor, constant: -8),
                activity.bottomAnchor.constraint(equalTo: openContent.bottomAnchor, constant: -4),
            ])
            return
        }
        let tv = terminal.view
        let divider = FillView(fill: Palette.ink(0.12))
        for v in [tv, divider, activity] { v.translatesAutoresizingMaskIntoConstraints = false; openContent.addSubview(v) }
        topInset = tv.topAnchor.constraint(equalTo: openContent.topAnchor, constant: 32)
        NSLayoutConstraint.activate([
            openContent.leadingAnchor.constraint(equalTo: c.leadingAnchor),
            openContent.trailingAnchor.constraint(equalTo: c.trailingAnchor),
            openContent.topAnchor.constraint(equalTo: c.topAnchor),
            openContent.bottomAnchor.constraint(equalTo: c.bottomAnchor),
            topInset,
            tv.leadingAnchor.constraint(equalTo: openContent.leadingAnchor, constant: 18),
            tv.bottomAnchor.constraint(equalTo: openContent.bottomAnchor, constant: -14),
            tv.trailingAnchor.constraint(equalTo: divider.leadingAnchor, constant: -8),
            divider.widthAnchor.constraint(equalToConstant: 1),
            divider.topAnchor.constraint(equalTo: tv.topAnchor),
            divider.bottomAnchor.constraint(equalTo: tv.bottomAnchor),
            activity.leadingAnchor.constraint(equalTo: divider.trailingAnchor, constant: 4),
            activity.trailingAnchor.constraint(equalTo: openContent.trailingAnchor, constant: -14),
            activity.topAnchor.constraint(equalTo: tv.topAnchor),
            activity.bottomAnchor.constraint(equalTo: openContent.bottomAnchor),
            activity.widthAnchor.constraint(equalToConstant: Self.activityWidth),
        ])
    }

    // MARK: Frames and outlines

    /// The window while it shows LEDs: the notch plus the strip below it and room for the glow.
    /// The window's frame in every state: the open panel's frame and the strip's together, so the
    /// window never changes size between them and nothing in it jumps while it does.
    private func panelFrame(_ g: NotchGeometry) -> NSRect {
        g.openFrame(preferred: Self.openSize).union(ledFrame(g))
    }

    private func ledFrame(_ g: NotchGeometry) -> NSRect {
        let side = max(NotchLEDs.glowWidth + 4, NotchStyle.reach + PanelController.hoverGrowth + 2), down = NotchLEDs.rim + NotchLEDs.glowDepth
        return NSRect(x: g.notch.minX - side, y: g.notch.minY - down, width: g.notch.width + 2 * side, height: g.notch.height + down)
    }

    /// The notch in the window's flipped coordinates, for a window at `frame`.
    private func notchRect(_ g: NotchGeometry, in frame: NSRect) -> CGRect {
        CGRect(x: g.notch.minX - frame.minX, y: frame.maxY - g.notch.maxY, width: g.notch.width, height: g.notch.height)
    }

    /// The notch itself: where every state starts from and returns to.
    private func notchOutline(_ g: NotchGeometry, in frame: NSRect) -> NotchOutline {
        let n = notchRect(g, in: frame)
        return NotchStyle.outline(around: n, depth: n.height)
    }

    private func ledOutline(_ g: NotchGeometry, in frame: NSRect) -> NotchOutline {
        let n = notchRect(g, in: frame)
        // A stand-in holds its LEDs inside the bar, so it needs no rim below.
        return NotchStyle.outline(around: n, depth: n.height + (NotchStyle.bare ? 0 : NotchLEDs.rim))
    }

    /// The notch over the open panel: bare, or with the strip while Settings lights it.
    private func openOutline(_ g: NotchGeometry, in frame: NSRect) -> NotchOutline {
        sampling ? ledOutline(g, in: frame) : notchOutline(g, in: frame)
    }

    private func place(_ frame: NSRect, notchHeight: CGFloat) {
        NotchStyle.bare = !(geometry?.hasHardwareNotch ?? true)
        window.setFrame(frame, display: false)
        if let g = geometry { shape.notch = notchRect(g, in: frame) }
        shape.layoutSubtreeIfNeeded()
    }

    // MARK: State changes

    func toggle() { mode == .open ? close() : open() }

    func open(on screen: NSScreen? = NotchGeometry.screenUnderPointer()) {
        let wasHovering = hovering && mode != .open
        let began = CACurrentMediaTime()
        defer { Log.timing.notice("open took \(Int((CACurrentMediaTime() - began) * 1000), privacy: .public) ms") }
        hovering = false
        bubble.dismiss()
        shape.ledLayer.removeAnimation(forKey: "hover")
        shape.ledLayer.sublayerTransform = CATransform3DIdentity
        guard let screen else { return }
        let g = NotchGeometry(screen: screen)
        Log.input.notice("opening from \(String(describing: self.mode), privacy: .public)")
        window.ignoresMouseEvents = false
        let fromLEDs = mode == .leds && geometry?.screen == screen
        geometry = g
        started = true
        introducing = false
        sampling = false
        generation += 1
        mode = .open
        // The top band is the notch's height, or the menu bar's beside a stand-in tab. The list
        // starts below it and the round buttons, with the connections in the space between.
        let band = max(g.notch.height, NSStatusBar.system.thickness)
        let listTop = max(band + 4, Self.buttonInset + RoundButton.size + 4)
        topInset.constant = listTop
        settings.topInset = listTop + 2
        connectionsCenter.constant = (band + NotchLEDs.rim + listTop) / 2

        let frame = panelFrame(g)
        place(frame, notchHeight: g.notch.height)
        stopFitting()
        shape.bodyRect = bodyRect(g, in: frame)
        // The notch keeps its own shape under the body: a press over a hovered notch springs it
        // back from the grown shape, and the body scales up over it.
        let resting = fromLEDs ? ledOutline(g, in: frame) : notchOutline(g, in: frame)
        if wasHovering {
            shape.setOutline(grown(resting))
            shape.setOutline(resting, animated: true, bouncy: true)
        } else {
            shape.setOutline(resting)
        }
        openContent.isHidden = false
        openContent.alphaValue = 0
        let gen = generation
        var pending = fromLEDs ? 2 : 1
        let settled = { [weak self] in
            guard let self, self.generation == gen else { return }
            pending -= 1
            if pending == 0 { self.activity.revealStatusLights() }
        }
        // The window just changed size; put the LEDs back under the notch before it shows.
        let ledLayout = NotchLEDs.layout(stripItems, notch: g.notch)
        if fromLEDs { renderLEDs(g, layout: ledLayout) } else { fadeLEDs(to: 0) }
        window.orderFrontRegardless()
        window.makeKey()
        // The body starts opening now, and the list fills in on the next turn of the run loop,
        // so a slow list never holds back the first frame of the animation.
        unrolling = true
        revealAfterUnroll = false
        shape.setBody(open: true, animated: true) { [weak self] in
            settled()
            guard let self, self.generation == gen else { return }
            self.unrolling = false
            self.fitHeight(revealing: self.revealAfterUnroll)
        }
        CATransaction.flush()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == gen, self.mode == .open else { return }
            let filling = CACurrentMediaTime()
            self.updateLists(g)
            self.activity.scrollToTop()
            // Every status light starts hidden. Those the LEDs fly to show as they land; the
            // rest fade in one after another once the panel has opened and the LEDs have landed.
            self.activity.setStatusLightsHidden(true)
            if fromLEDs {
                // The notch's LEDs sweep into their matching status lights in the list.
                self.shape.layoutSubtreeIfNeeded()
                let targets = self.activity.statusLights(in: self.shape, layout: ledLayout)
                let flown = self.ledIDs()
                let pivot = CGPoint(x: self.shape.notch.minX, y: self.shape.notch.minY)
                NotchLEDs.fly(self.shape.ledLayer, to: targets, pivot: pivot, duration: Self.flyDuration, step: Self.flyStep) { [weak self] in
                    guard let self, self.generation == gen else { return }
                    self.activity.setStatusLightsHidden(false, only: flown, layout: ledLayout)
                    // Settings' Notch page may have taken the layer over while they flew.
                    if !self.sampling { self.fadeLEDs(to: 0, duration: 0) }
                    settled()
                }
            }
            if Self.showsTerminal { self.terminal.focus(in: self.window) }
            self.openContent.alphaValue = 1
            Log.timing.notice("open filled the list \(Int((CACurrentMediaTime() - filling) * 1000), privacy: .public) ms after the body started")
        }
    }

    func close() {
        guard mode == .open, let g = geometry else { return }
        // Closed with the pointer still on the notch, Open on hover waits for it to leave.
        hoverOpenNeedsLeave = NSMouseInRect(NSEvent.mouseLocation, g.notch.insetBy(dx: -Self.hoverGrowth, dy: -Self.hoverGrowth), false)
        activity.forgetReveals()
        generation += 1
        stopFitting()
        unrolling = false
        let gen = generation
        let items = stripItems
        let toLEDs = !NotchLEDs.shown(items).isEmpty
        // Items may have started or finished while the panel was open.
        shape.shadowLevel = NotchLEDs.shadowLevel(items)
        mode = toLEDs ? .leds : .hidden
        // The body fades out while the LEDs sweep from the status lights back to the strip; the
        // window shrinks to the strip once both are done.
        var pending = 1
        let finish = { [weak self] in
            pending -= 1
            guard let self, pending == 0, self.generation == gen else { return }
            self.openContent.isHidden = true
            self.showSettings(false)
            self.window.resignKey()
            // The LEDs go back to the display Settings names, which may not be this one.
            if toLEDs, let home = NotchGeometry.preferred(), home.screen != g.screen {
                self.window.orderOut(nil)
                self.geometry = home
                self.showLEDs(home, animated: true)
            } else if toLEDs { self.showLEDs(g, animated: false, keep: true) } else { self.showIdle(NotchGeometry.preferred() ?? g) }
        }
        let staying = toLEDs && NotchGeometry.preferred()?.screen ?? g.screen == g.screen
        if sampling && !staying {
            // Nothing real to light here: the simulated LEDs draw back in as the body rolls up.
            NotchLEDs.render([], notch: notchRect(g, in: window.frame), into: shape.ledLayer, animated: true)
            shape.setOutline(notchOutline(g, in: window.frame), animated: true)
        }
        sampling = false
        if staying {
            pending += 1
            clearLEDs()
            let ledLayout = NotchLEDs.layout(stripItems, notch: g.notch)
            renderLEDs(g, layout: ledLayout)
            let targets = activity.statusLights(in: shape, layout: ledLayout)
            // Only the lights that fly are hidden; the rest fade with the body.
            activity.setStatusLightsHidden(true, only: ledIDs(), layout: ledLayout)
            fadeLEDs(to: 1, duration: 0)
            let pivot = CGPoint(x: shape.notch.minX, y: shape.notch.minY)
            NotchLEDs.fly(shape.ledLayer, to: targets, pivot: pivot, duration: Self.flyDuration, back: true, step: Self.flyStep) { finish() }
        }
        // The body rolls up for as long as the last LED takes to land, so they arrive together.
        let leds = (shape.ledLayer.sublayers ?? []).reduce(0) { $0 + ($1.sublayers?.count ?? 0) }
        let roll = pending > 1 ? Self.flyDuration + Self.flyStep * Double(max(0, leds - 1)) : 0.24
        shape.setBody(open: false, animated: true, duration: roll) { finish() }
    }

    /// Re-renders from the store; moves between hidden and LEDs as items start and finish.
    /// The last `updateLists` split, for the slow-refresh log.
    private var lastLaps = ""

    func refresh() {
        let began = CACurrentMediaTime()
        defer {
            let ms = Int((CACurrentMediaTime() - began) * 1000)
            if ms >= 8 { Log.timing.notice("refresh took \(ms, privacy: .public) ms (\(self.lastLaps, privacy: .public))") }
        }
        let items = stripItems
        SidePulseDevice.shared.update(NotchLEDs.shown(items))
        updateLists(geometry ?? NotchGeometry.preferred())
        // Read on every refresh, so turning the setting on doesn't announce old changes.
        let notices = chatNotices.changes(in: items)
        standardNotices.sync(items, projectIcon: projectIcon, elsewhere: store.elsewhere)
        announce(notices)
        guard mode != .open, started, !introducing else { return }
        guard let g = geometry ?? NotchGeometry.preferred() else { return }
        geometry = g
        let lit = !NotchLEDs.shown(items).isEmpty
        switch (mode, lit) {
        case (.hidden, true): showLEDs(g, animated: true)
        case (.leds, true):
            let r = CACurrentMediaTime()
            renderLEDs(g, animated: true)
            lastLaps += ", leds \(Int((CACurrentMediaTime() - r) * 1000))"
        case (.leds, false): hideLEDs(g)
        default: break
        }
    }

    /// Shows `notices` while the panel is closed, as Settings' Done and input says: every
    /// one as a standard notification, or the last in the bubble. The bubble also stands in while
    /// macOS doesn't let Visor post notifications.
    func announce(_ notices: [ChatNotice]) {
        let style = ChatNoticeStyle.current
        guard let last = notices.last, style != .off, started, mode != .open else { return }
        if style == .standard, standardNotices.canPost {
            for n in notices { standardNotices.post(n, projectIcon: projectIcon(n.item), elsewhere: store.elsewhere(n.item)) }
        } else if let g = geometry ?? NotchGeometry.preferred() {
            bubble.show(last, projectIcon: projectIcon(last.item), under: g.notch)
        }
    }

    /// The icon of an item's project in the directory.
    func projectIcon(_ item: ActivityItem) -> ActivityIcon? {
        item.project.flatMap { store.directory().projects[$0] }.flatMap { $0.icon ?? $0.symbol }
    }

    /// The list in the strip's order, left to right becoming top to bottom, and the connections.
    private func updateLists(_ g: NotchGeometry?) {
        let notch = g?.notch ?? CGRect(x: 0, y: 0, width: 200, height: 32)
        // Sorted by status, the list follows the strip, lit items first; otherwise it keeps the
        // chosen order and the strip lights the lit ones in it, left to right.
        var t = CACurrentMediaTime()
        var parts: [String] = []
        func lap(_ name: String) {
            let now = CACurrentMediaTime()
            parts.append("\(name) \(Int((now - t) * 1000))")
            t = now
        }
        let items = filter.apply(store.visible(sort: sort, pinnedFirst: pinnedFirst))
        lap("visible(\(items.count))")
        let users = store.sourceUsers()
        // One source at a time, and none while the Person filter already picks someone.
        activity.asking = filter.person != nil ? nil : users.sorted { $0.key < $1.key }
            .first { $0.value.count > 1 && store.person(ofSource: $0.key) == nil }
            .map { PersonPrompt.Question(source: $0.key, people: $0.value) }
        activity.update(items: items, slots: NotchLEDs.slots(stripItems, notch: notch))
        lap("list")
        fitHeight()
        connections.update(statuses: store.allStatuses, pushAddress: pushAddress)
        lap("connections")
        // With the items a source's choice of person hides, so the source stays listed.
        settings.update(statuses: store.allStatuses, localItems: store.visible().filter(store.isLocal), people: sourceChoices(users))
        lap("settings")
        Log.timing.debug("updateLists ms: \(parts.joined(separator: ", "), privacy: .public)")
        lastLaps = parts.joined(separator: ", ")
    }

    /// Whose items each source can show, for Settings: sources with items for two or more people,
    /// and those someone has chosen a person for, who stays in the list with no items left.
    private func sourceChoices(_ users: [String: [ActivityFilter.Person]]) -> [String: SettingsView.PersonChoice] {
        let ids = Set(users.keys).union(store.allStatuses.map(\.id))
        var out: [String: SettingsView.PersonChoice] = [:]
        for id in ids {
            var people = users[id] ?? []
            let chosen = store.person(ofSource: id) ?? ""
            guard people.count > 1 || !chosen.isEmpty else { continue }
            if !chosen.isEmpty, !people.contains(where: { $0.id == chosen }) {
                people.insert(.init(id: chosen, name: store.directory().people[chosen]?.name ?? chosen), at: 0)
            }
            out[id] = .init(people: people, chosen: chosen)
        }
        return out
    }

    /// The items the strip draws from: all of them but the background tasks the filter hides.
    private var stripItems: [ActivityItem] {
        store.visible(sort: sort, pinnedFirst: pinnedFirst).filter(filter.lights)
    }

    /// The items with LEDs on the strip.
    private func ledIDs() -> Set<String> {
        Set((shape.ledLayer.sublayers ?? []).filter { $0.value(forKey: "leaving") == nil }.compactMap(\.name))
    }

    private func renderLEDs(_ g: NotchGeometry, layout: NotchLEDLayout? = nil, animated: Bool = false) {
        let items = stripItems
        NotchLEDs.render(items, notch: notchRect(g, in: window.frame), into: shape.ledLayer, layout: layout, animated: animated)
        shape.shadowLevel = NotchLEDs.shadowLevel(items)
    }

    /// At launch: on a hardware notch the black starts as the notch itself, straight sided and
    /// hidden behind it, then morphs out to the closed shape, its sides turning into the angled
    /// ones, and stays. LEDs for items already lit arrive once it has.
    func start() {
        guard !started else { return }
        started = true
        guard let g = NotchGeometry.preferred(), idles(g) else { refresh(); return }
        introducing = true
        showIdle(g, intro: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + (Self.introDelay + Self.introDuration) * Double(slowMotion)) { [weak self] in
            guard let self, self.introducing else { return }
            self.introducing = false
            self.refresh()
        }
    }

    /// Nothing lit: the black in its closed shape on a hardware notch, or no window on a stand-in.
    /// With `intro`, it morphs out from the hardware notch's own shape.
    private func showIdle(_ g: NotchGeometry, intro: Bool = false) {
        generation += 1
        mode = .hidden
        geometry = g
        guard idles(g) else { window.orderOut(nil); return }
        openContent.isHidden = true
        let frame = panelFrame(g)
        place(frame, notchHeight: g.notch.height)
        shape.ledLayer.sublayers?.forEach { $0.removeFromSuperlayer() }
        shape.shadowLevel = 0
        let rest = notchOutline(g, in: frame)
        if intro {
            shape.setOutline(NotchStyle.hardware(notchRect(g, in: frame)))
            let gen = generation
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.introDelay * Double(slowMotion)) { [weak self] in
                guard let self, self.generation == gen, !self.hovering else { return }
                self.shape.setOutline(rest, animated: true, spring: true)
            }
        } else {
            shape.setOutline(rest)
        }
        window.ignoresMouseEvents = closedTarget(at: NSEvent.mouseLocation) == nil
        window.orderFrontRegardless()
    }

    /// Grows the rim out of the notch and lights the LEDs.
    /// With `keep`, the LEDs already on the strip stay, as after they flew back to it on close.
    private func showLEDs(_ g: NotchGeometry, animated: Bool, keep: Bool = false) {
        generation += 1
        mode = .leds
        openContent.isHidden = true
        let frame = panelFrame(g)
        place(frame, notchHeight: g.notch.height)
        if animated && !window.isVisible { shape.setOutline(notchOutline(g, in: frame)) }
        shape.setOutline(ledOutline(g, in: frame), animated: animated, spring: true)
        // Start over, because LEDs that flew to the list are status lights now; then let each
        // group arrive in turn.
        if !keep { shape.ledLayer.sublayers?.forEach { $0.removeFromSuperlayer() } }
        renderLEDs(g, animated: animated)
        fadeLEDs(to: 1, duration: 0)
        window.ignoresMouseEvents = closedTarget(at: NSEvent.mouseLocation) == nil
        window.orderFrontRegardless()
    }

    /// Draws the last LEDs back into their centers, then the strip back into the notch.
    private func hideLEDs(_ g: NotchGeometry) {
        generation += 1
        let gen = generation
        mode = .hidden
        renderLEDs(g, animated: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4 * Double(slowMotion)) { [weak self] in
            guard let self, self.generation == gen else { return }
            self.shape.setOutline(self.notchOutline(g, in: self.window.frame), animated: true, duration: 0.2) { [weak self] in
                guard let self, self.generation == gen else { return }
                // On a hardware notch the closed shape stays; it takes clicks only under the pointer.
                if self.idles(g) {
                    self.window.ignoresMouseEvents = self.closedTarget(at: NSEvent.mouseLocation) == nil
                } else {
                    self.window.orderOut(nil)
                }
            }
        }
    }

    private func fadeLEDs(to opacity: Float, duration: CFTimeInterval = 0.12) {
        let l = shape.ledLayer
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = l.presentation()?.opacity ?? l.opacity
        a.toValue = opacity
        a.duration = duration
        l.opacity = opacity
        if duration > 0 { l.add(a, forKey: "fade") }
    }

    var nsWindow: NSWindow { window }
    /// The window above the pointer that holds the notch's edge and the glint.
    var overlayWindow: NSWindow { window.overlay }

    /// Slows every animation in the panel by this factor; recordings use it to sample the motion.
    var slowMotion: Float = 1 {
        didSet {
            shape.layer?.speed = 1 / slowMotion
            shape.overlay.layer?.speed = 1 / slowMotion
            shape.slowMotion = Double(slowMotion)
            bubble.slowMotion = Double(slowMotion)
        }
    }
}
