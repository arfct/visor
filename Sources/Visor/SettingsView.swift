import AppKit

/// Settings, shown inside the open panel in place of the activity list: the notch's edge style,
/// for now. A change applies to the closed notch the next time the panel closes.
final class SettingsView: NSView {
    private let header = NSTextField(labelWithString: "Settings")
    private let edges = FirstClickSegments(labels: NotchEdges.allCases.map(\.title), trackingMode: .selectOne,
                                           target: nil, action: nil)

    override init(frame: NSRect) {
        super.init(frame: frame)
        header.font = .systemFont(ofSize: 11, weight: .semibold)
        header.textColor = Palette.dim
        let label = NSTextField(labelWithString: "Notch edges")
        label.font = .systemFont(ofSize: 12)
        label.textColor = .white
        edges.controlSize = .small
        edges.target = self
        edges.action = #selector(edgesChanged)
        let note = NSTextField(wrappingLabelWithString: "Angled follows the notch's slanted sides. Flat keeps them straight.")
        note.font = .systemFont(ofSize: 10)
        note.textColor = Palette.dim
        for v in [header, label, edges, note] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            header.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            label.centerYAnchor.constraint(equalTo: edges.centerYAnchor),
            edges.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 12),
            edges.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            note.topAnchor.constraint(equalTo: edges.bottomAnchor, constant: 8),
            note.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            note.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    /// Shows the stored values; called each time the view appears.
    func reload() {
        edges.selectedSegment = NotchEdges.allCases.firstIndex(of: .current) ?? 0
    }

    @objc private func edgesChanged() {
        NotchEdges.current = NotchEdges.allCases[max(0, edges.selectedSegment)]
    }
}

/// Controls in the panel take the first click even while another app is active.
final class FirstClickSegments: NSSegmentedControl {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class FirstClickButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
