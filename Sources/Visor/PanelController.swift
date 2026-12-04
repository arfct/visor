import AppKit
import VisorCore

/// Owns the one notch window and moves it between three states:
/// hidden, peek (the notch widened to show a count while something runs), and open.
final class PanelController {
    enum Mode { case hidden, peek, open }

    static let openSize = NSSize(width: 820, height: 440)
    static let activityWidth: CGFloat = 270
    static let peekExtra: CGFloat = 34

    private let window = NotchWindow()
    private let shape = NotchShapeView()
    private let openContent = NSView()
    private let peekContent = NSView()
    private let peekCount = NSTextField(labelWithString: "")
    private let peekDot = NSView()
    private let headerTitle = NSTextField(labelWithString: "")
    let terminal: TerminalEngine
    let activity = ActivityListView()
    private let store: ActivityStore
    private(set) var mode: Mode = .hidden
    private var geometry: NotchGeometry?
    var pushAddress: String?

    init(store: ActivityStore, terminal: TerminalEngine) {
        self.store = store
        self.terminal = terminal
        window.contentView = shape
        build()
        store.observe { [weak self] in self?.refresh() }
    }

    private func build() {
        let c = shape.content
        for v in [openContent, peekContent] { v.translatesAutoresizingMaskIntoConstraints = false; c.addSubview(v) }
        NSLayoutConstraint.activate([openContent, peekContent].flatMap { v in [
            v.leadingAnchor.constraint(equalTo: c.leadingAnchor), v.trailingAnchor.constraint(equalTo: c.trailingAnchor),
            v.topAnchor.constraint(equalTo: c.topAnchor), v.bottomAnchor.constraint(equalTo: c.bottomAnchor),
        ] })

        // Peek: a count on the left of the notch, a status dot on the right.
        peekCount.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        peekCount.textColor = Palette.text
        peekDot.wantsLayer = true
        peekDot.layer?.cornerRadius = 4
        for v in [peekCount, peekDot] { v.translatesAutoresizingMaskIntoConstraints = false; peekContent.addSubview(v) }
        NSLayoutConstraint.activate([
            peekCount.centerXAnchor.constraint(equalTo: peekContent.leadingAnchor, constant: Self.peekExtra / 2 + 3),
            peekCount.centerYAnchor.constraint(equalTo: peekContent.centerYAnchor),
            peekDot.centerXAnchor.constraint(equalTo: peekContent.trailingAnchor, constant: -Self.peekExtra / 2 - 3),
            peekDot.centerYAnchor.constraint(equalTo: peekContent.centerYAnchor),
            peekDot.widthAnchor.constraint(equalToConstant: 8), peekDot.heightAnchor.constraint(equalToConstant: 8),
        ])
        let click = NSClickGestureRecognizer(target: self, action: #selector(peekClicked))
        peekContent.addGestureRecognizer(click)

        // Open: header strip at notch height, then terminal | activity.
        headerTitle.font = .systemFont(ofSize: 11, weight: .semibold)
        headerTitle.textColor = Palette.dim
        let tv = terminal.view
        let divider = NSView()
        divider.wantsLayer = true
        divider.layer?.backgroundColor = Palette.faint.cgColor
        for v in [headerTitle, tv, divider, activity] { v.translatesAutoresizingMaskIntoConstraints = false; openContent.addSubview(v) }
        topInset = tv.topAnchor.constraint(equalTo: openContent.topAnchor, constant: 32)
        NSLayoutConstraint.activate([
            headerTitle.leadingAnchor.constraint(equalTo: openContent.leadingAnchor, constant: 22),
            headerTitle.bottomAnchor.constraint(equalTo: tv.topAnchor, constant: -6),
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

    private var topInset: NSLayoutConstraint!

    // MARK: State changes

    func toggle() { mode == .open ? close() : open() }

    func open(on screen: NSScreen? = NotchGeometry.screenUnderPointer()) {
        guard let screen else { return }
        let g = NotchGeometry(screen: screen)
        geometry = g
        topInset.constant = g.notch.height + 6
        headerTitle.stringValue = g.hasHardwareNotch ? "" : "Visor"
        let start = mode == .peek ? window.frame : g.notch
        let end = g.openFrame(preferred: Self.openSize)
        mode = .open
        refresh()
        peekContent.isHidden = true
        openContent.isHidden = false
        openContent.alphaValue = 0
        shape.earRadius = 8
        shape.bottomRadius = 22
        window.setFrame(start, display: true)
        window.orderFrontRegardless()
        window.makeKey()
        terminal.focus(in: window)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.26
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)
            window.animator().setFrame(end, display: true)
            openContent.animator().alphaValue = 1
        }
    }

    func close() {
        guard mode == .open, let g = geometry else { return }
        mode = .hidden
        let peek = store.activeCount > 0
        let end = peek ? g.peekFrame(extra: Self.peekExtra) : g.notch
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.2
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            window.animator().setFrame(end, display: true)
            openContent.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, self.mode == .hidden else { return }
            self.window.resignKey()
            self.refresh()
        })
    }

    @objc private func peekClicked() { open(on: geometry?.screen ?? NSScreen.main) }

    /// Re-renders from the store and shows or hides the peek indicator.
    func refresh() {
        let items = store.visible()
        activity.update(items: items, statuses: store.allStatuses, pushAddress: pushAddress)
        guard mode != .open else { return }
        let active = items.filter { $0.state == .running || $0.state == .waiting }
        if active.isEmpty {
            if mode == .peek { window.orderOut(nil) }
            mode = .hidden
            return
        }
        let g = geometry ?? NSScreen.main.map(NotchGeometry.init(screen:))
        guard let g else { return }
        geometry = g
        peekCount.stringValue = "\(active.count)"
        peekDot.layer?.backgroundColor = Palette.color(active.contains { $0.state == .waiting } ? .waiting : .running).cgColor
        openContent.isHidden = true
        peekContent.isHidden = false
        shape.earRadius = 6
        shape.bottomRadius = 10
        window.setFrame(g.peekFrame(extra: Self.peekExtra), display: true)
        window.orderFrontRegardless()
        mode = .peek
    }

    var nsWindow: NSWindow { window }
}
