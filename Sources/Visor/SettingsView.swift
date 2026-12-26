import AppKit
import VisorCore

/// Settings, shown inside the open panel in place of the activity list, as System Settings-style
/// sections. The first page opens the others and holds updates and the app's own rows. Notch has the
/// closed notch's shape and LEDs, what it does, and the panel's theme; while it shows, the panel
/// lights simulated sessions on the real notch, so a change shows there at once. Activity has the
/// list's person and CI filters and the sources: polled, detected, the add form, and the guide
/// for connecting a tool. Hardware has the devices Visor lights. A source change is saved to the config file and applies at once.
final class SettingsView: NSView {
    /// Reads and writes the config; the file at `VisorConfig.defaultURL` unless replaced (snapshots).
    var loadConfig: () throws -> VisorConfig = { try VisorConfig.load() }
    var updateConfig: ((inout VisorConfig) -> Void) throws -> VisorConfig = { try VisorConfig.update($0) }
    /// Called after the sources change, with the new list.
    var onSources: (([VisorConfig.Source]) -> Void)?

    enum Page: CaseIterable { case main, notch, activity, hardware }
    private(set) var page = Page.main
    /// Called after another page shows.
    var onPage: (() -> Void)?
    /// Called after the notch's style or its LEDs per session change.
    var onNotch: (() -> Void)?
    /// Called when Send Feedback is clicked.
    var onFeedback: (@MainActor () -> Void)?

    /// Called after LED motion changes.
    var onMotion: (() -> Void)?

    /// The list's filter, the people it can be set to, and what to do when it changes here.
    var filter: () -> ActivityFilter = { ActivityFilter() }
    var people: () -> [ActivityFilter.Person] = { [] }
    var onFilter: ((ActivityFilter) -> Void)?

    /// Whose items a source can show, and whose it does ("" for everyone's).
    struct PersonChoice: Equatable {
        var people: [ActivityFilter.Person]
        var chosen: String
    }
    /// Called with a person's id ("" for everyone, nil to forget the choice) and the source's id.
    var onPerson: ((String?, String) -> Void)?
    private var sourcePeople: [String: PersonChoice] = [:]

    private let scroll = NSScrollView()
    private let fade = CAGradientLayer()

    /// Height of the band at the top that holds the gear; the rows start below it.
    var topInset: CGFloat = 32 {
        didSet {
            stack.edgeInsets.top = topInset
            needsLayout = true
        }
    }
    /// Holds the pages, one of them shown at a time.
    private let stack = NSStackView()
    private let pages = Dictionary(uniqueKeysWithValues: Page.allCases.map { ($0, NSStackView()) })
    private let sourcesHeading = NSTextField(labelWithString: "Sources")
    private let edges = FirstClickPopUp(titles: NotchEdges.allCases.map(\.title))
    private let display = FirstClickPopUp(titles: LEDDisplay.allCases.map(\.title))
    private let sessionFit = FirstClickPopUp(titles: NotchFit.allCases.map(\.title))
    private let motion = FirstClickPopUp(titles: LEDWave.Motion.allCases.map(\.title))
    private let appearancePopUp = FirstClickPopUp(titles: PanelAppearance.allCases.map(\.title))
    private let sourcesGroup = SettingsGroup()
    private let detectedHeading = NSTextField(labelWithString: "")
    private let detectedGroup = SettingsGroup()
    private let newName = NSTextField()
    private let newURL = NSTextField()
    private let addButton = FirstClickButton()
    private let updates = FirstClickPopUp(titles: ["Automatic", "Manual"])
    private var config = VisorConfig.defaults
    private var statuses: [String: SourceStatus] = [:]
    /// Every source with a status or an item on this Mac, by name, with its item count; those
    /// Visor doesn't poll are listed below the polled ones, as pushing to it, watched here or
    /// discovered, by their status's kind.
    private var detected: [(id: String, items: Int)] = []
    private let person = FirstClickPopUp(titles: [])
    private let showCI = FirstClickSwitch()
    private let hoverOpen = FirstClickSwitch()
    private let sidePulse = FirstClickSwitch()
    private let chatNotices = FirstClickSwitch()

    override init(frame: NSRect) {
        super.init(frame: frame)
        edges.target = self
        edges.action = #selector(edgesChanged)
        display.target = self
        display.action = #selector(displayChanged)
        sessionFit.target = self
        sessionFit.action = #selector(sessionFitChanged)
        motion.target = self
        motion.action = #selector(motionChanged)
        appearancePopUp.target = self
        appearancePopUp.action = #selector(appearanceChanged)

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Self.gutter
        stack.edgeInsets = NSEdgeInsets(top: 32, left: Self.gutter, bottom: Self.gutter, right: Self.gutter)
        stack.translatesAutoresizingMaskIntoConstraints = false
        for p in [edges, display, sessionFit, motion, appearancePopUp, updates, person] {
            p.isBordered = true
            (p.cell as? NSPopUpButtonCell)?.arrowPosition = .arrowAtCenter
        }

        hoverOpen.target = self
        hoverOpen.action = #selector(hoverOpenChanged)
        hoverOpen.controlSize = .small
        hoverOpen.state = OpenOnHover.isOn ? .on : .off
        sidePulse.target = self
        sidePulse.action = #selector(sidePulseChanged)
        sidePulse.controlSize = .small
        sidePulse.state = SidePulseSetting.isOn ? .on : .off
        chatNotices.target = self
        chatNotices.action = #selector(chatNoticesChanged)
        chatNotices.controlSize = .small
        chatNotices.state = ChatNoticeSetting.isOn ? .on : .off
        for page in Page.allCases {
            let v = pages[page]!
            v.orientation = .vertical
            v.alignment = .leading
            v.spacing = Self.gutter
            v.isHidden = page != .main
            stack.addArrangedSubview(v)
            v.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -2 * Self.gutter).isActive = true
        }
        buildMainPage()
        buildNotchPage()
        buildActivityPage()
        buildHardwarePage()

        let doc = FlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(stack)
        scroll.documentView = doc
        scroll.drawsBackground = false
        // The view runs the panel's full height, so the scroller does too; the rows start below the
        // gear (topInset) and fade out under it as they scroll.
        scroll.verticalScroller = SlimScroller()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.verticalScroller?.controlSize = .small
        scroll.scrollerInsets = NSEdgeInsets(top: 8, left: 0, bottom: 12, right: Self.scrollerInset)
        NotificationCenter.default.addObserver(forName: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            self?.scroll.scrollerStyle = .overlay
            self?.scroll.verticalScroller?.controlSize = .small
        }
        scroll.contentView.wantsLayer = true
        scroll.contentView.layer?.mask = fade
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(updateFade), name: NSView.boundsDidChangeNotification,
                                               object: scroll.contentView)
        fade.colors = [NSColor.clear.cgColor, NSColor.black.cgColor]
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

    private func buildMainPage() {
        add(SettingsGroup(rows: [
            NavigationRow("Notch") { [weak self] in self?.show(.notch) },
            NavigationRow("Activity") { [weak self] in self?.show(.activity) },
            NavigationRow("Hardware") { [weak self] in self?.show(.hardware) },
        ]), to: .main)

        var app: [NSView] = []
        if Updates.isAvailable {
            updates.target = self
            updates.action = #selector(updatesChanged)
            let controls = NSStackView(views: [button("Check Now", action: #selector(checkForUpdates)), updates])
            controls.spacing = 8
            app.append(SettingsGroup.row("Updates", controls))
        }
        app.append(SettingsGroup.row("Feedback", button("Send Feedback", action: #selector(sendFeedback))))
        app.append(SettingsGroup.row("Config file", button("Show in Finder", action: #selector(openConfig))))
        app.append(SettingsGroup.row("Quit Visor", button("Quit", action: #selector(quit))))
        section("Visor", SettingsGroup(rows: app), to: .main)
    }

    private func buildNotchPage() {
        // The first heading names the page: the notch covers the space beside the back button.
        section("Notch", SettingsGroup(rows: [
            SettingsGroup.row("Style", edges),
            SettingsGroup.row("Show on screen", display),
            SettingsGroup.row("Panel theme", appearancePopUp),
        ]), to: .notch)
        section("LEDs", SettingsGroup(rows: [
            SettingsGroup.row("Sessions on notch", sessionFit),
            SettingsGroup.row("Motion", motion),
        ]), to: .notch)
        section("Behavior", SettingsGroup(rows: [
            SettingsGroup.row("Open on hover", hoverOpen),
            SettingsGroup.row("Done and input notices", chatNotices),
        ]), to: .notch)
    }

    private func buildHardwarePage() {
        section("Hardware", SettingsGroup(rows: [SettingsGroup.row("SidePulse", sidePulse)]), to: .hardware)
    }

    private func buildActivityPage() {
        person.target = self
        person.action = #selector(personChanged)
        person.widthAnchor.constraint(lessThanOrEqualToConstant: 180).isActive = true
        showCI.target = self
        showCI.action = #selector(showCIChanged)
        showCI.controlSize = .small
        section("Activity", SettingsGroup(rows: [
            SettingsGroup.row("Person", person),
            SettingsGroup.row("Show CI", showCI),
        ]), to: .activity)

        section(sourcesHeading, sourcesGroup, to: .activity)
        detectedHeading.stringValue = "Detected"
        section(detectedHeading, detectedGroup, to: .activity)
        section("Add a source", addForm(), to: .activity)
        section("Connect a tool", SettingsGroup(rows: [
            SettingsGroup.row("Setup guide", button("Open", action: #selector(openConnectGuide))),
            SettingsGroup.row("Agent prompt", button(Self.copyPromptTitle, action: #selector(copyAgentPrompt(_:)))),
        ]), to: .activity)
    }

    /// Switches to `page`, from its top.
    func show(_ page: Page) {
        self.page = page
        for (p, v) in pages { v.isHidden = p != page }
        layoutSubtreeIfNeeded()
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
        onPage?()
    }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        updateFade()
    }

    /// Rows fade over the band's lower half, so nothing reads under the gear. The clip view's layer
    /// bounds move as it scrolls, so the mask follows them on every scroll.
    @objc private func updateFade() {
        let h = max(scroll.contentView.bounds.height, 1)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fade.frame = scroll.contentView.bounds
        // The clip view is flipped, and the mask with it: y 0 is the top.
        fade.startPoint = CGPoint(x: 0.5, y: topInset * 0.45 / h)
        fade.endPoint = CGPoint(x: 0.5, y: topInset * 0.95 / h)
        CATransaction.commit()
    }

    /// Shows the stored values; called each time the view appears.
    func reload() {
        edges.selectItem(at: NotchEdges.allCases.firstIndex(of: .current) ?? 0)
        display.selectItem(at: LEDDisplay.allCases.firstIndex(of: .current) ?? 0)
        sessionFit.selectItem(at: NotchFit.allCases.firstIndex(of: .current) ?? 0)
        motion.selectItem(at: LEDWave.Motion.allCases.firstIndex(of: .current) ?? 0)
        appearancePopUp.selectItem(at: PanelAppearance.allCases.firstIndex(of: .current) ?? 0)
        updates.selectItem(at: Updates.shared.updatesAutomatically ? 0 : 1)
        reloadFilter()
        config = (try? loadConfig()) ?? config
        rebuildSources()
        show(.main)
    }

    /// Shows the sources of a config file edited outside Settings, leaving the page as it is.
    func configChanged() {
        guard !isHidden else { return }
        config = (try? loadConfig()) ?? config
        rebuildSources()
    }

    /// Each source's connection, shown as a light beside its row, and the sources found pushing
    /// to Visor: every source with a status or a local item that isn't one Visor polls.
    /// Which ones Visor polls is decided when the list is drawn, so a config loaded later counts.
    func update(statuses list: [SourceStatus], localItems: [ActivityItem], people: [String: PersonChoice]) {
        let next = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var counts: [String: Int] = [:]
        for (id, st) in next where id != "push" && st.listed { counts[id, default: 0] += 0 }
        for item in localItems { counts[item.source, default: 0] += 1 }
        let found = counts.sorted { $0.key < $1.key }.map { (id: $0.key, items: $0.value) }
        guard next.mapValues(\.health) != statuses.mapValues(\.health) || next.mapValues(\.kind) != statuses.mapValues(\.kind)
                || next.mapValues(\.message) != statuses.mapValues(\.message)
                || people != sourcePeople || found.map(\.id) != detected.map(\.id) || found.map(\.items) != detected.map(\.items) else { return }
        statuses = next
        detected = found
        sourcePeople = people
        if !isHidden { rebuildSources() }
    }

    /// Shows Activity, scrolled to Sources, just under the gear's band; used by the source lights
    /// and `--state settings-sources`.
    func scrollToSources() {
        show(.activity)
        layoutSubtreeIfNeeded()
        guard let doc = scroll.documentView else { return }
        let y = sourcesHeading.convert(sourcesHeading.bounds, to: doc).minY - topInset
        scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, min(y, doc.frame.height - scroll.contentView.bounds.height))))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    // MARK: Sources

    /// Name and URL fields in their own rows, then Add Source, enabled once the URL is a valid
    /// address.
    private func addForm() -> SettingsGroup {
        newName.placeholderString = "Optional"
        newURL.placeholderString = "https://host/api/fleet"
        for f in [newName, newURL] {
            f.controlSize = .regular
            f.font = .systemFont(ofSize: 13)
            f.bezelStyle = .roundedBezel
            f.target = self
            f.action = #selector(addSource)
            f.delegate = self
            f.widthAnchor.constraint(equalToConstant: 200).isActive = true
        }
        addButton.title = "Add Source"
        addButton.controlSize = .regular
        addButton.bezelStyle = .push
        addButton.target = self
        addButton.action = #selector(addSource)
        addButton.isEnabled = false
        return SettingsGroup(rows: [SettingsGroup.row("Name", newName), SettingsGroup.row("URL", newURL),
                                    SettingsGroup.row("", addButton)])
    }

    /// The URL in the add form, when it is an http(s) address with a host.
    private var validNewURL: URL? {
        let url = newURL.stringValue.trimmingCharacters(in: .whitespaces)
        guard let parsed = URL(string: url), parsed.scheme == "http" || parsed.scheme == "https",
              let host = parsed.host, !host.isEmpty else { return nil }
        return parsed
    }

    private func updateAddButton() { addButton.isEnabled = validNewURL != nil }

    private func rebuildSources() {
        var rows: [NSView] = []
        var found: [NSView] = []
        for (i, src) in config.sources.enumerated() {
            let on = FirstClickSwitch()
            on.controlSize = .small
            on.tag = i
            on.state = src.enabled ? .on : .off
            on.target = self
            on.action = #selector(toggleSource(_:))
            on.toolTip = src.enabled ? "Stop polling \(src.id)" : "Poll \(src.id)"
            let remove = FirstClickButton()
            remove.image = NSImage(systemSymbolName: "minus.circle.fill", accessibilityDescription: "Remove \(src.id)")
            remove.isBordered = false
            remove.contentTintColor = Palette.dim
            remove.toolTip = "Remove \(src.id)"
            remove.tag = i
            remove.target = self
            remove.action = #selector(removeSource(_:))
            let kind = src.kind == "activity" ? "activity" : "poll"
            let row = SourceRow(icon: icon(for: src.id, kind: kind), name: src.id, detail: src.redactedURL,
                                light: ConnectionLight(status: statuses[src.id], enabled: src.enabled),
                                dim: !src.enabled, trailing: [remove, on], revealOnHover: remove)
            rows.append(row)
            if src.enabled, let p = personRow(src.id) { rows.append(p) }
        }
        // Sources found pushing to this Mac: no switch or remove, because Visor doesn't poll them;
        // they leave the list once their items expire.
        let polled = Set(config.sources.map(\.id))
        for src in detected where !polled.contains(src.id) {
            let status = statuses[src.id] ?? SourceStatus(id: src.id, health: .ok)
            // What it is: a tool watched on this Mac, an activity server, or a source pushing to
            // the API, with the error its own status report (PUT /v1/sources/<id>/status) gives.
            let kind = status.kind == "provider" ? "Watched on this Mac" : status.kind == "activity" ? "Activity server" : "Pushes to Visor"
            let count = src.items == 0 ? nil : src.items == 1 ? "1 item" : "\(src.items) items"
            let problem = status.health == .unavailable ? status.message : nil
            let row = SourceRow(icon: icon(for: src.id, kind: status.kind ?? "push"), name: src.id,
                                detail: ([kind] + [count, problem].compactMap { $0 }).joined(separator: ", "),
                                light: ConnectionLight(status: status, enabled: true), dim: false, trailing: [], revealOnHover: nil)
            found.append(row)
            if let p = personRow(src.id) { found.append(p) }
        }
        if rows.isEmpty { rows = [SettingsGroup.row("None yet. Add one below.", NSView())] }
        sourcesGroup.setRows(rows)
        detectedGroup.setRows(found)
        detectedGroup.isHidden = found.isEmpty
        detectedHeading.isHidden = found.isEmpty
    }

    /// Whose items the source above it shows, its label under the source's name; nil for a source
    /// with one person's items.
    private func personRow(_ id: String) -> NSView? {
        guard let choice = sourcePeople[id] else { return nil }
        let p = FirstClickPopUp(titles: [])
        p.isBordered = true
        (p.cell as? NSPopUpButtonCell)?.arrowPosition = .arrowAtCenter
        p.widthAnchor.constraint(lessThanOrEqualToConstant: 180).isActive = true
        p.setPeople(choice.people, selected: choice.chosen)
        p.identifier = NSUserInterfaceItemIdentifier(id)
        p.setAccessibilityLabel("Show items from \(id) for")
        p.target = self
        p.action = #selector(sourcePersonChanged(_:))
        let row = SettingsGroup.row("Show items for", p) as! NSStackView
        row.edgeInsets.left = 44
        return row
    }

    @objc private func sourcePersonChanged(_ sender: NSPopUpButton) {
        guard let id = sender.identifier?.rawValue else { return }
        onPerson?(sender.selectedPerson, id)
    }

    /// The agent's mark when the name matches one, else a symbol for how Visor reaches the source.
    private func icon(for id: String, kind: String) -> NSImage? {
        if let mark = AgentMark.match(id)?.image { return mark }
        let symbol: String
        switch kind {
        case "provider": symbol = "desktopcomputer"
        case "activity": symbol = "dot.radiowaves.left.and.right"
        case "poll": symbol = "globe"
        default: symbol = "tray.and.arrow.down"
        }
        return NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    }

    /// The configured sources as the file has them now, or as last read when it can't be read.
    func currentSources() -> [VisorConfig.Source] { ((try? loadConfig()) ?? config).sources }

    /// Rereads the config, applies `change`, then saves and applies it. When the file can't be read
    /// or written, nothing changes and an alert says so. Returns whether the change was saved.
    @discardableResult
    func changeConfig(_ change: (inout VisorConfig) -> Void) -> Bool {
        do { config = try updateConfig(change) } catch {
            NSLog("Visor: couldn't update \(VisorConfig.defaultURL.path): \(error)")
            rebuildSources()
            // After the click that led here has finished.
            DispatchQueue.main.async { [weak self] in self?.showConfigProblem() }
            return false
        }
        rebuildSources()
        onSources?(config.sources)
        return true
    }

    private func showConfigProblem() {
        let a = NSAlert()
        a.messageText = "Visor couldn’t change config.json"
        a.informativeText = "The file can’t be read or saved, so it was left as it is. Check it for a typo, then try again."
        a.addButton(withTitle: "Show in Finder")
        a.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        NSApp.activate(ignoringOtherApps: true)
        a.window.level = .floating
        if a.runModal() == .alertFirstButtonReturn { openConfig() }
    }

    @objc private func addSource() {
        let url = newURL.stringValue.trimmingCharacters(in: .whitespaces)
        guard let parsed = validNewURL else {
            window?.makeFirstResponder(newURL)
            NSSound.beep()
            return
        }
        var name = newName.stringValue.trimmingCharacters(in: .whitespaces)
        if name.isEmpty { name = parsed.host ?? "source" }
        let added = changeConfig { c in
            let base = name
            var n = 2
            while c.sources.contains(where: { $0.id == name }) { name = "\(base) \(n)"; n += 1 }
            c.sources.append(VisorConfig.Source(id: name, url: url))
        }
        guard added else { return }
        newName.stringValue = ""
        newURL.stringValue = ""
        updateAddButton()
    }

    @objc private func toggleSource(_ sender: NSSwitch) {
        guard config.sources.indices.contains(sender.tag) else { return }
        let id = config.sources[sender.tag].id, on = sender.state == .on
        changeConfig { c in
            if let i = c.sources.firstIndex(where: { $0.id == id }) { c.sources[i].enabled = on }
        }
    }

    @objc private func removeSource(_ sender: NSButton) {
        guard config.sources.indices.contains(sender.tag) else { return }
        let id = config.sources[sender.tag].id
        let removed = changeConfig { c in
            if let i = c.sources.firstIndex(where: { $0.id == id }) { c.sources.remove(at: i) }
        }
        // Another source added under this name is asked about again.
        if removed { onPerson?(nil, id) }
    }

    // MARK: Appearance

    @objc private func displayChanged() {
        LEDDisplay.current = LEDDisplay.allCases[max(0, display.indexOfSelectedItem)]
    }

    @objc private func sessionFitChanged() {
        NotchFit.current = NotchFit.allCases[max(0, sessionFit.indexOfSelectedItem)]
        onNotch?()
    }

    @objc private func motionChanged() {
        LEDWave.Motion.current = LEDWave.Motion.allCases[max(0, motion.indexOfSelectedItem)]
        onMotion?()
    }

    @objc private func appearanceChanged() {
        PanelAppearance.current = PanelAppearance.allCases[max(0, appearancePopUp.indexOfSelectedItem)]
    }

    /// Fills Person with Everyone, then each person in the items, by id, because two can share a name.
    private func reloadFilter() {
        let f = filter()
        person.menu?.removeAllItems()
        person.menu?.addItem(NSMenuItem(title: "Everyone", action: nil, keyEquivalent: ""))
        let list = people()
        if !list.isEmpty { person.menu?.addItem(.separator()) }
        for p in list {
            let item = NSMenuItem(title: p.name, action: nil, keyEquivalent: "")
            item.representedObject = p.id
            person.menu?.addItem(item)
        }
        person.select(person.itemArray.first { $0.representedObject as? String == f.person && !$0.isSeparatorItem })
        showCI.state = f.showCI ? .on : .off
    }

    @objc private func personChanged() {
        var f = filter()
        f.person = person.selectedItem?.representedObject as? String
        onFilter?(f)
    }

    @objc private func showCIChanged() {
        var f = filter()
        f.showCI = showCI.state == .on
        onFilter?(f)
    }

    @objc private func hoverOpenChanged() { OpenOnHover.isOn = hoverOpen.state == .on }

    @objc private func chatNoticesChanged() { ChatNoticeSetting.isOn = chatNotices.state == .on }

    @objc private func sidePulseChanged() {
        SidePulseSetting.isOn = sidePulse.state == .on
        SidePulseDevice.shared.settingChanged()
    }

    @objc private func edgesChanged() {
        NotchEdges.current = NotchEdges.allCases[max(0, edges.indexOfSelectedItem)]
        onNotch?()
    }

    // MARK: App

    /// Automatic: Sparkle checks, downloads and installs without asking. Manual: only Check now.
    @objc private func updatesChanged() {
        Updates.shared.updatesAutomatically = updates.indexOfSelectedItem == 0
    }

    @objc private func checkForUpdates() { Updates.shared.checkNow() }

    @objc private func sendFeedback() { onFeedback?() }

    @objc private func openConfig() {
        let file = VisorConfig.defaultURL
        do { try VisorConfig.createIfMissing() } catch { NSLog("Visor: couldn't create \(file.path): \(error)") }
        NSWorkspace.shared.activateFileViewerSelecting([file])
    }

    @objc private func quit() { NSApp.terminate(nil) }

    // MARK: Connecting a tool

    /// docs/connect.md: how a person or an agent connects another tool to Visor. The button opens it
    /// on GitHub; the prompt points at the copy inside the app, which an agent can read without
    /// access to the repo.
    static let connectGuide = URL(string: "https://github.com/arfct/visor/blob/main/docs/connect.md")!
    static var agentPrompt: String {
        let guide = Bundle.main.url(forResource: "connect", withExtension: "md", subdirectory: "docs")?.path
            ?? connectGuide.absoluteString
        return "Follow \(guide) to connect to Visor on this Mac: install its hooks for yourself if the guide lists you, and make the builds, jobs or services of the project you are in report to it. Do not ask which. Run the guide's check when done."
    }
    private static let copyPromptTitle = "Copy"

    @objc private func openConnectGuide() { NSWorkspace.shared.open(Self.connectGuide) }

    /// Copies a one-line prompt that points an agent at the guide; the button reads Copied for a moment.
    @objc private func copyAgentPrompt(_ sender: NSButton) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(Self.agentPrompt, forType: .string)
        setTitle(sender, "Copied")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.setTitle(sender, Self.copyPromptTitle) }
    }

    private func setTitle(_ b: NSButton, _ title: String) { b.title = title }

    // MARK: Building blocks

    /// A standard small push button.
    private func button(_ title: String, action: Selector) -> NSButton {
        let b = FirstClickButton(title: title, target: self, action: action)
        b.bezelStyle = .push
        b.controlSize = .small
        b.font = .systemFont(ofSize: NSFont.systemFontSize(for: .small))
        b.setContentHuggingPriority(.required, for: .horizontal)
        return b
    }

    private func add(_ v: NSView, after spacing: CGFloat? = nil, to page: Page) {
        let page = pages[page]!
        page.addArrangedSubview(v)
        if let spacing { page.setCustomSpacing(spacing, after: v) }
        if v is SettingsGroup { v.widthAnchor.constraint(equalTo: page.widthAnchor).isActive = true }
    }

    /// A section: its heading, then its group.
    private func section(_ title: String, _ group: SettingsGroup, to page: Page) {
        section(NSTextField(labelWithString: title), group, to: page)
    }

    private func section(_ heading: NSTextField, _ group: SettingsGroup, to page: Page) {
        styleHeading(heading)
        add(heading, after: 6, to: page)
        add(group, to: page)
    }

    private func styleHeading(_ t: NSTextField) {
        t.font = .systemFont(ofSize: 13, weight: .semibold)
        t.textColor = Palette.strong
    }

    /// The scroller's gutter: the overlay scroller's width and its inset from the edge. The rows'
    /// side margins and the gaps between groups match it.
    static let gutter: CGFloat = NSScroller.scrollerWidth(for: .small, scrollerStyle: .overlay) + scrollerInset
    static let scrollerInset: CGFloat = 2
}

extension SettingsView: NSTextFieldDelegate {
    func controlTextDidChange(_ obj: Notification) { updateAddButton() }
}

/// A borderless pop-up menu showing its choice and a chevron, in the panel's text style.
/// Controls in the panel take the first click even while another app is active.
final class FirstClickPopUp: NSPopUpButton {
    init(titles: [String]) {
        super.init(frame: .zero, pullsDown: false)
        addItems(withTitles: titles)
        isBordered = false
        controlSize = .small
        font = .systemFont(ofSize: 12)
        contentTintColor = Palette.strong
        (cell as? NSPopUpButtonCell)?.arrowPosition = .arrowAtBottom
    }
    required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Opens the choices below the button, the current one checked. A pop-up button's own
    /// placement puts the current choice over the button, which near the panel's top pushes the
    /// first choices into the menu bar and opens the menu scrolled.
    override func mouseDown(with event: NSEvent) {
        guard isEnabled, let menu else { return super.mouseDown(with: event) }
        for item in menu.items { item.state = item == selectedItem ? .on : .off }
        menu.minimumWidth = bounds.width
        menu.popUp(below: self)
    }
}

/// A source's connection: green when it answers, orange while connecting, red when it doesn't,
/// a dim ring while polling is off. The tooltip says which, with the reason.
final class ConnectionLight: NSView {
    private let color: NSColor?
    init(status: SourceStatus?, enabled: Bool) {
        let tip: String
        switch (enabled, status?.health) {
        case (false, _): color = nil; tip = "Off"
        case (true, .ok?): color = Palette.ok; tip = "Connected" + (status?.message.map { ", \($0) format" } ?? "")
        case (true, .unavailable?): color = Palette.down; tip = "Unavailable" + (status?.message.map { " (\($0))" } ?? "")
        default: color = Palette.pending; tip = "Connecting"
        }
        super.init(frame: .zero)
        toolTip = tip
        setAccessibilityLabel(tip)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: NSSize { NSSize(width: ConnectionsView.light, height: ConnectionsView.light) }
    override func draw(_ dirtyRect: NSRect) {
        let r = NSRect(x: bounds.midX - ConnectionsView.light / 2, y: bounds.midY - ConnectionsView.light / 2,
                       width: ConnectionsView.light, height: ConnectionsView.light)
        guard let color else {
            let ring = NSBezierPath(ovalIn: r.insetBy(dx: 0.5, dy: 0.5))
            Palette.dim.setStroke(); ring.lineWidth = 1; ring.stroke()
            return
        }
        color.setFill()
        NSBezierPath(ovalIn: r).fill()
    }
}

final class FirstClickButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// A 24 point symbol in a 40 point circle: the panel's settings and sort buttons.
final class RoundButton: NSButton {
    static let size: CGFloat = 40
    private let disc = FillView(fill: Palette.ink(0.08))

    init(symbol: String, label: String) {
        super.init(frame: .zero)
        // At 20 points both symbols in use are 24 points wide, to within one.
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
            .withSymbolConfiguration(.init(pointSize: 20, weight: .regular))
        isBordered = false
        imagePosition = .imageOnly
        contentTintColor = Palette.dim
        wantsLayer = true
        disc.layer?.cornerRadius = Self.size / 2
        disc.translatesAutoresizingMaskIntoConstraints = false
        addSubview(disc, positioned: .below, relativeTo: nil)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Self.size), heightAnchor.constraint(equalToConstant: Self.size),
            disc.leadingAnchor.constraint(equalTo: leadingAnchor), disc.trailingAnchor.constraint(equalTo: trailingAnchor),
            disc.topAnchor.constraint(equalTo: topAnchor), disc.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    /// The disc takes no clicks of its own.
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
}

final class FirstClickSwitch: NSSwitch {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// A source in Settings: its icon on a tile two lines tall, its name and connection light over a
/// line of detail, then its controls on the right. `revealOnHover` shows only under the pointer.
final class SourceRow: NSView {
    private let reveal: NSView?

    init(icon: NSImage?, name: String, detail: String, light: ConnectionLight, dim: Bool,
         trailing: [NSView], revealOnHover: NSView?) {
        reveal = revealOnHover
        super.init(frame: .zero)
        let tile = FillView(fill: Palette.ink(0.08))
        tile.layer?.cornerRadius = 8
        let image = NSImageView(image: icon ?? NSImage())
        image.symbolConfiguration = .init(pointSize: 15, weight: .regular)
        image.imageScaling = .scaleProportionallyUpOrDown
        image.contentTintColor = dim ? Palette.dim : Palette.strong
        image.translatesAutoresizingMaskIntoConstraints = false
        tile.addSubview(image)
        NSLayoutConstraint.activate([
            tile.widthAnchor.constraint(equalToConstant: 32), tile.heightAnchor.constraint(equalToConstant: 32),
            image.widthAnchor.constraint(equalToConstant: 18), image.heightAnchor.constraint(equalToConstant: 18),
            image.centerXAnchor.constraint(equalTo: tile.centerXAnchor), image.centerYAnchor.constraint(equalTo: tile.centerYAnchor),
        ])

        let title = NSTextField(labelWithString: name)
        title.font = .systemFont(ofSize: 13, weight: .medium)
        title.textColor = dim ? Palette.dim : Palette.strong
        title.lineBreakMode = .byTruncatingTail
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let top = NSStackView(views: [title, light])
        top.spacing = 6
        let sub = NSTextField(labelWithString: detail)
        sub.font = .systemFont(ofSize: 11)
        sub.textColor = Palette.dim
        sub.lineBreakMode = .byTruncatingMiddle
        sub.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let text = NSStackView(views: [top, sub])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let line = NSStackView(views: [tile, text, NSView()] + trailing)
        line.spacing = 10
        line.setCustomSpacing(12, after: tile)
        line.translatesAutoresizingMaskIntoConstraints = false
        addSubview(line)
        NSLayoutConstraint.activate([
            line.leadingAnchor.constraint(equalTo: leadingAnchor),
            line.trailingAnchor.constraint(equalTo: trailingAnchor),
            line.topAnchor.constraint(equalTo: topAnchor),
            line.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        reveal?.alphaValue = 0
    }
    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { reveal?.animator().alphaValue = 1 }
    override func mouseExited(with event: NSEvent) { reveal?.animator().alphaValue = 0 }
}

/// An overlay scroller with no track: only the knob shows, and only while scrolling.
final class SlimScroller: NSScroller {
    override class var isCompatibleWithOverlayScrollers: Bool { true }
    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}
}

/// A group of settings rows, in the System Settings style: a rounded box with a hairline between
/// rows. Each row is a label on the left and its control on the right, or any view.
final class SettingsGroup: FillView {
    private let rows = NSStackView()
    static let inset: CGFloat = 10

    init(rows list: [NSView] = []) {
        super.init(fill: Palette.ink(0.06), border: Palette.ink(0.08))
        layer?.cornerRadius = 10
        layer?.borderWidth = 0.5
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 0
        rows.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rows)
        NSLayoutConstraint.activate([
            rows.leadingAnchor.constraint(equalTo: leadingAnchor),
            rows.trailingAnchor.constraint(equalTo: trailingAnchor),
            rows.topAnchor.constraint(equalTo: topAnchor),
            rows.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        setRows(list)
    }
    required init?(coder: NSCoder) { fatalError() }

    func setRows(_ list: [NSView]) {
        rows.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (i, v) in list.enumerated() {
            if i > 0 {
                let line = NSBox()
                line.boxType = .custom
                line.borderWidth = 0
                line.fillColor = Palette.ink(0.08)
                rows.addArrangedSubview(line)
                NSLayoutConstraint.activate([
                    line.heightAnchor.constraint(equalToConstant: 1),
                    line.leadingAnchor.constraint(equalTo: rows.leadingAnchor, constant: Self.inset),
                    line.trailingAnchor.constraint(equalTo: rows.trailingAnchor, constant: -Self.inset),
                ])
            }
            let cell = NSView()
            v.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(v)
            rows.addArrangedSubview(cell)
            // A row that is itself a button takes clicks over the whole cell.
            let inset = v is NavigationRow ? 0 : Self.inset
            NSLayoutConstraint.activate([
                cell.widthAnchor.constraint(equalTo: rows.widthAnchor),
                cell.heightAnchor.constraint(greaterThanOrEqualToConstant: 36),
                v.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: inset),
                v.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -inset),
                v.topAnchor.constraint(greaterThanOrEqualTo: cell.topAnchor, constant: v is NavigationRow ? 0 : 7),
                v.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
        }
    }

    /// A row: `title` on the left, `control` on the right.
    static func row(_ title: String, _ control: NSView) -> NSView {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 13)
        label.textColor = Palette.strong
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let r = NSStackView(views: [label, NSView(), control])
        r.spacing = 8
        return r
    }
}

/// A settings row that opens another page: its title, and a chevron on the right.
final class NavigationRow: NSView {
    private let action: () -> Void

    init(_ title: String, action: @escaping () -> Void) {
        self.action = action
        super.init(frame: .zero)
        let chevron = NSImageView(image: NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil) ?? NSImage())
        chevron.symbolConfiguration = .init(pointSize: 11, weight: .semibold)
        chevron.contentTintColor = Palette.dim
        let row = SettingsGroup.row(title, chevron)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 36),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: SettingsGroup.inset),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -SettingsGroup.inset),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { action() }
    }
    override func accessibilityPerformPress() -> Bool { action(); return true }
}
