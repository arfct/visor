import AppKit

/// The Settings window, from the menu bar item: the notch's edge style, for now.
final class SettingsWindow: NSObject {
    /// Called after a setting changes.
    var onChange: (() -> Void)?
    private(set) lazy var window: NSWindow = build()
    private let edges = NSSegmentedControl(labels: NotchEdges.allCases.map(\.title), trackingMode: .selectOne,
                                           target: nil, action: nil)

    func show() {
        edges.selectedSegment = NotchEdges.allCases.firstIndex(of: .current) ?? 0
        // Visor has no Dock icon, so the window comes forward only if the app does.
        NSApp.activate(ignoringOtherApps: true)
        if !window.isVisible { window.center() }
        window.makeKeyAndOrderFront(nil)
    }

    private func build() -> NSWindow {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 80), styleMask: [.titled, .closable],
                         backing: .buffered, defer: false)
        w.title = "Visor Settings"
        w.isReleasedWhenClosed = false
        edges.target = self
        edges.action = #selector(edgesChanged)
        edges.selectedSegment = NotchEdges.allCases.firstIndex(of: .current) ?? 0
        let label = NSTextField(labelWithString: "Notch edges:")
        let grid = NSGridView(views: [[label, edges]])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.translatesAutoresizingMaskIntoConstraints = false
        let root = NSView()
        root.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            grid.centerYAnchor.constraint(equalTo: root.centerYAnchor),
        ])
        w.contentView = root
        return w
    }

    @objc private func edgesChanged() {
        NotchEdges.current = NotchEdges.allCases[max(0, edges.selectedSegment)]
        onChange?()
    }
}
