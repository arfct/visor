import AppKit
import VisorCore

/// Settings, shown inside the open panel in place of the activity list: the notch's edge style,
/// which display shows the LEDs, and the sources Visor polls. The first two apply when the panel
/// next closes; a source change is saved to the config file and applies at once.
final class SettingsView: NSView {
    /// Reads and writes the config; the file at `VisorConfig.defaultURL` unless replaced (snapshots).
    var loadConfig: () -> VisorConfig = { (try? VisorConfig.load()) ?? .defaults }
    var saveConfig: (VisorConfig) -> Void = { config in
        do { try config.save() } catch { NSLog("Visor: couldn't save \(VisorConfig.defaultURL.path): \(error)") }
    }
    /// Called after the sources change, with the new list.
    var onSources: (([VisorConfig.Source]) -> Void)?

    private let scroll = NSScrollView()
    private let stack = NSStackView()
    private let edges = FirstClickSegments(labels: NotchEdges.allCases.map(\.title), trackingMode: .selectOne,
                                           target: nil, action: nil)
    private let display = FirstClickSegments(labels: LEDDisplay.allCases.map(\.title), trackingMode: .selectOne,
                                             target: nil, action: nil)
    private let sourceRows = NSStackView()
    private let newName = NSTextField()
    private let newURL = NSTextField()
    private let newFormat = NSPopUpButton()
    private let addButton = FirstClickButton()
    private var config = VisorConfig.defaults

    override init(frame: NSRect) {
        super.init(frame: frame)
        edges.target = self
        edges.action = #selector(edgesChanged)
        display.target = self
        display.action = #selector(displayChanged)

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 2, left: 10, bottom: 12, right: 10)
        stack.translatesAutoresizingMaskIntoConstraints = false

        add(heading("Settings"), after: 10)
        add(row(label("Notch edges"), edges))
        add(note("Angled follows the notch's slanted sides. Flat keeps them straight."), after: 14)
        add(row(label("LEDs on"), display))
        add(note("Notch uses the built-in display when it has one. Menu bar uses the display with the menu bar; without a notch, the LEDs hang from its top edge."), after: 16)

        add(heading("Sources"))
        sourceRows.orientation = .vertical
        sourceRows.alignment = .leading
        sourceRows.spacing = 4
        add(sourceRows, after: 10)
        buildAddForm()
        add(note("Visor polls each source's URL every few seconds. Multiplexer reads the board's /api/fleet; Visor reads Visor's own JSON, including another Visor's /v1/items."))

        let doc = FlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(stack)
        scroll.documentView = doc
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
            stack.topAnchor.constraint(equalTo: doc.topAnchor),
            stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    /// Shows the stored values; called each time the view appears.
    func reload() {
        edges.selectedSegment = NotchEdges.allCases.firstIndex(of: .current) ?? 0
        display.selectedSegment = LEDDisplay.allCases.firstIndex(of: .current) ?? 0
        config = loadConfig()
        rebuildSources()
        scroll.contentView.scroll(to: .zero)
    }

    /// Scrolls to the bottom, where sources are added; used by `--state settings-sources`.
    func scrollToEnd() {
        layoutSubtreeIfNeeded()
        guard let doc = scroll.documentView else { return }
        scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, doc.frame.height - scroll.contentView.bounds.height)))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    // MARK: Sources

    private func buildAddForm() {
        newName.placeholderString = "Name"
        newURL.placeholderString = "https://host/api/fleet"
        for f in [newName, newURL] {
            f.controlSize = .small
            f.font = .systemFont(ofSize: 11)
            f.bezelStyle = .roundedBezel
            f.target = self
            f.action = #selector(addSource)
        }
        newFormat.controlSize = .small
        newFormat.font = .systemFont(ofSize: 11)
        newFormat.addItems(withTitles: ActivityAdapters.all.keys.sorted())
        newFormat.selectItem(withTitle: MultiplexerAdapter.format)
        addButton.title = "Add"
        addButton.controlSize = .small
        addButton.bezelStyle = .rounded
        addButton.target = self
        addButton.action = #selector(addSource)
        newName.widthAnchor.constraint(equalToConstant: 90).isActive = true
        let top = NSStackView(views: [newName, newFormat, NSView(), addButton])
        top.spacing = 6
        add(top, after: 4)
        add(newURL)
    }

    private func rebuildSources() {
        sourceRows.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if config.sources.isEmpty {
            sourceRows.addArrangedSubview(note("No sources. Add one below; until then the list shows only what's pushed to Visor."))
        }
        for (i, src) in config.sources.enumerated() {
            let on = FirstClickButton(checkboxWithTitle: "", target: self, action: #selector(toggleSource(_:)))
            on.tag = i
            on.state = src.enabled ? .on : .off
            on.toolTip = src.enabled ? "Stop polling \(src.id)" : "Poll \(src.id)"
            let name = label(src.id)
            if !src.enabled { name.textColor = Palette.dim }
            let format = note(src.format)
            let remove = FirstClickButton()
            remove.image = NSImage(systemSymbolName: "minus.circle", accessibilityDescription: "Remove \(src.id)")
            remove.isBordered = false
            remove.contentTintColor = Palette.dim
            remove.toolTip = "Remove \(src.id)"
            remove.tag = i
            remove.target = self
            remove.action = #selector(removeSource(_:))
            let top = NSStackView(views: [on, name, format, NSView(), remove])
            top.spacing = 6
            let url = note(src.url)
            url.lineBreakMode = .byTruncatingMiddle
            url.maximumNumberOfLines = 1
            url.cell?.truncatesLastVisibleLine = true
            let column = NSStackView(views: [top, url])
            column.orientation = .vertical
            column.alignment = .leading
            column.spacing = 1
            sourceRows.addArrangedSubview(column)
            column.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -20).isActive = true
            top.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
            url.widthAnchor.constraint(equalTo: column.widthAnchor, constant: -20).isActive = true
            url.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
    }

    private func commit() {
        saveConfig(config)
        rebuildSources()
        onSources?(config.sources)
    }

    @objc private func addSource() {
        let url = newURL.stringValue.trimmingCharacters(in: .whitespaces)
        guard let parsed = URL(string: url), parsed.scheme?.hasPrefix("http") == true, parsed.host != nil else {
            window?.makeFirstResponder(newURL)
            NSSound.beep()
            return
        }
        var name = newName.stringValue.trimmingCharacters(in: .whitespaces)
        if name.isEmpty { name = parsed.host ?? "source" }
        let base = name
        var n = 2
        while config.sources.contains(where: { $0.id == name }) { name = "\(base) \(n)"; n += 1 }
        config.sources.append(VisorConfig.Source(id: name, url: url, format: newFormat.titleOfSelectedItem ?? VisorAdapter.format))
        newName.stringValue = ""
        newURL.stringValue = ""
        commit()
    }

    @objc private func toggleSource(_ sender: NSButton) {
        guard config.sources.indices.contains(sender.tag) else { return }
        config.sources[sender.tag].enabled = sender.state == .on
        commit()
    }

    @objc private func removeSource(_ sender: NSButton) {
        guard config.sources.indices.contains(sender.tag) else { return }
        config.sources.remove(at: sender.tag)
        commit()
    }

    // MARK: Appearance

    @objc private func displayChanged() {
        LEDDisplay.current = LEDDisplay.allCases[max(0, display.selectedSegment)]
    }

    @objc private func edgesChanged() {
        NotchEdges.current = NotchEdges.allCases[max(0, edges.selectedSegment)]
    }

    // MARK: Building blocks

    private func add(_ v: NSView, after spacing: CGFloat? = nil) {
        stack.addArrangedSubview(v)
        if let spacing { stack.setCustomSpacing(spacing, after: v) }
        if v is NSStackView || (v as? NSTextField)?.cell?.wraps == true || v === newURL {
            v.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -20).isActive = true
        }
    }

    private func row(_ label: NSView, _ control: NSSegmentedControl) -> NSView {
        control.controlSize = .small
        let r = NSStackView(views: [label, NSView(), control])
        r.spacing = 6
        return r
    }

    private func heading(_ s: String) -> NSTextField {
        let t = NSTextField(labelWithString: s)
        t.font = .systemFont(ofSize: 11, weight: .semibold)
        t.textColor = Palette.dim
        return t
    }

    private func label(_ s: String) -> NSTextField {
        let t = NSTextField(labelWithString: s)
        t.font = .systemFont(ofSize: 12)
        t.textColor = .white
        return t
    }

    private func note(_ s: String) -> NSTextField {
        let t = NSTextField(wrappingLabelWithString: s)
        t.font = .systemFont(ofSize: 10)
        t.textColor = Palette.dim
        t.isSelectable = false
        return t
    }
}

/// Controls in the panel take the first click even while another app is active.
final class FirstClickSegments: NSSegmentedControl {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class FirstClickButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
