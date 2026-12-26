import AppKit
import VisorCore

/// Settings, shown inside the open panel in place of the activity list, as System Settings-style
/// sections. The first page has a row that opens Appearance, then Behavior, the list's person and
/// CI filters, the sources (polled, detected, the add form, the guide for connecting a tool), and
/// the app's own rows. Appearance is a page of its own: the panel's theme, the notch and its LEDs,
/// under a preview that draws them as they are set. The notch's choices apply when the panel next
/// closes, except LED motion, which applies at once, as does a source change, saved to the config
/// file.
final class SettingsView: NSView {
    /// Reads and writes the config; the file at `VisorConfig.defaultURL` unless replaced (snapshots).
    var loadConfig: () -> VisorConfig = { (try? VisorConfig.load()) ?? .defaults }
    var saveConfig: (VisorConfig) -> Void = { config in
        do { try config.save() } catch { NSLog("Visor: couldn't save \(VisorConfig.defaultURL.path): \(error)") }
    }
    /// Called after the sources change, with the new list.
    var onSources: (([VisorConfig.Source]) -> Void)?

    /// Called after LED motion changes.
    var onMotion: (() -> Void)?

    /// The list's filter, the people it can be set to, and what to do when it changes here.
    var filter: () -> ActivityFilter = { ActivityFilter() }
    var people: () -> [ActivityFilter.Person] = { [] }
    var onFilter: ((ActivityFilter) -> Void)?

    private let scroll = NSScrollView()
    private let fade = CAGradientLayer()

    /// Height of the band at the top that holds the gear; the rows start below it.
    var topInset: CGFloat = 32 {
        didSet { placeHeader(); needsLayout = true }
    }
    /// Holds the pages, one of them shown at a time.
    private let stack = NSStackView()
    private let mainPage = NSStackView()
    private let appearancePage = NSStackView()
    private let preview = NotchPreview()
    /// Appearance's back button and preview: above the scrolling rows, so the preview stays in
    /// view while a setting further down changes it.
    private let appearanceHeader = NSStackView()
    private lazy var headerTop = appearanceHeader.topAnchor.constraint(equalTo: topAnchor, constant: topInset)
    /// A panel shorter than this shows Appearance without the preview, to leave room for the rows.
    private static let previewMinHeight: CGFloat = 280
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
        for page in [mainPage, appearancePage] {
            page.orientation = .vertical
            page.alignment = .leading
            page.spacing = Self.gutter
            stack.addArrangedSubview(page)
            page.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -2 * Self.gutter).isActive = true
        }
        buildMainPage()
        buildAppearancePage()
        appearancePage.isHidden = true
        appearanceHeader.isHidden = true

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
        addSubview(appearanceHeader)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            headerTop,
            appearanceHeader.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.gutter),
            appearanceHeader.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.gutter),
            doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
            stack.topAnchor.constraint(equalTo: doc.topAnchor),
            stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    private func buildMainPage() {
        add(SettingsGroup(rows: [NavigationRow("Appearance") { [weak self] in self?.showAppearance(true) }]), to: mainPage)
        section("Behavior", SettingsGroup(rows: [
            SettingsGroup.row("Open on hover", hoverOpen),
            SettingsGroup.row("Done and input notices", chatNotices),
        ]), to: mainPage)

        person.target = self
        person.action = #selector(personChanged)
        person.widthAnchor.constraint(lessThanOrEqualToConstant: 180).isActive = true
        showCI.target = self
        showCI.action = #selector(showCIChanged)
        showCI.controlSize = .small
        section("Activity list", SettingsGroup(rows: [
            SettingsGroup.row("Person", person),
            SettingsGroup.row("Show CI", showCI),
        ]), to: mainPage)

        section(sourcesHeading, sourcesGroup, to: mainPage)
        detectedHeading.stringValue = "Detected"
        section(detectedHeading, detectedGroup, to: mainPage)
        section("Add a source", addForm(), to: mainPage)
        section("Connect a tool", SettingsGroup(rows: [
            SettingsGroup.row("Setup guide", button("Open", action: #selector(openConnectGuide))),
            SettingsGroup.row("Agent prompt", button(Self.copyPromptTitle, action: #selector(copyAgentPrompt(_:)))),
        ]), to: mainPage)

        var app: [NSView] = []
        if Updates.isAvailable {
            updates.target = self
            updates.action = #selector(updatesChanged)
            let controls = NSStackView(views: [button("Check Now", action: #selector(checkForUpdates)), updates])
            controls.spacing = 8
            app.append(SettingsGroup.row("Updates", controls))
        }
        app.append(SettingsGroup.row("Config folder", button("Show in Finder", action: #selector(openConfig))))
        app.append(SettingsGroup.row("Quit Visor", button("Quit", action: #selector(quit))))
        section("Visor", SettingsGroup(rows: app), to: mainPage)
    }

    private func buildAppearancePage() {
        let back = FirstClickButton(title: "Appearance", target: self, action: #selector(showMain))
        back.isBordered = false
        back.image = NSImage(systemSymbolName: "chevron.left", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .semibold))
        back.imagePosition = .imageLeading
        back.imageHugsTitle = true
        back.font = .systemFont(ofSize: 13, weight: .semibold)
        back.contentTintColor = Palette.strong
        back.toolTip = "Back to Settings"
        back.setAccessibilityLabel("Back to Settings")
        appearanceHeader.orientation = .vertical
        appearanceHeader.alignment = .leading
        appearanceHeader.spacing = 8
        appearanceHeader.translatesAutoresizingMaskIntoConstraints = false
        appearanceHeader.addArrangedSubview(back)
        appearanceHeader.addArrangedSubview(preview)
        preview.widthAnchor.constraint(equalTo: appearanceHeader.widthAnchor).isActive = true

        section("Notch", SettingsGroup(rows: [
            SettingsGroup.row("Style", edges),
            SettingsGroup.row("Show on screen", display),
        ]), to: appearancePage)
        section("LEDs", SettingsGroup(rows: [
            SettingsGroup.row("Sessions on notch", sessionFit),
            SettingsGroup.row("Motion", motion),
            SettingsGroup.row("SidePulse", sidePulse),
        ]), to: appearancePage)
        section("Panel", SettingsGroup(rows: [SettingsGroup.row("Theme", appearancePopUp)]), to: appearancePage)
    }

    /// Switches between the first page and Appearance, each from its top.
    func showAppearance(_ on: Bool) {
        mainPage.isHidden = on
        appearancePage.isHidden = !on
        appearanceHeader.isHidden = !on
        placeHeader()
        layoutSubtreeIfNeeded()
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// Starts the rows below the gear's band, or below Appearance's header when that shows.
    private func placeHeader() {
        headerTop.constant = topInset
        let short = bounds.height < Self.previewMinHeight
        if preview.isHidden != short { preview.isHidden = short }
        let top = appearanceHeader.isHidden ? topInset : topInset + appearanceHeader.fittingSize.height + Self.gutter
        if stack.edgeInsets.top != top { stack.edgeInsets.top = top }
    }

    @objc private func showMain() { showAppearance(false) }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        placeHeader()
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
        // Under Appearance's header they fade over the gap below it.
        let top = stack.edgeInsets.top
        let (from, to) = appearanceHeader.isHidden ? (topInset * 0.45, topInset * 0.95) : (top - Self.gutter, top)
        fade.startPoint = CGPoint(x: 0.5, y: from / h)
        fade.endPoint = CGPoint(x: 0.5, y: to / h)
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
        config = loadConfig()
        rebuildSources()
        showAppearance(false)
    }

    /// Each source's connection, shown as a light beside its row, and the sources found pushing
    /// to Visor: every source with a status or a local item that isn't one Visor polls.
    /// Which ones Visor polls is decided when the list is drawn, so a config loaded later counts.
    func update(statuses list: [SourceStatus], localItems: [ActivityItem]) {
        let next = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var counts: [String: Int] = [:]
        for (id, st) in next where id != "push" && st.listed { counts[id, default: 0] += 0 }
        for item in localItems { counts[item.source, default: 0] += 1 }
        let found = counts.sorted { $0.key < $1.key }.map { (id: $0.key, items: $0.value) }
        guard next.mapValues(\.health) != statuses.mapValues(\.health) || next.mapValues(\.kind) != statuses.mapValues(\.kind)
                || next.mapValues(\.message) != statuses.mapValues(\.message)
                || found.map(\.id) != detected.map(\.id) || found.map(\.items) != detected.map(\.items) else { return }
        statuses = next
        detected = found
        if !isHidden { rebuildSources() }
    }

    /// Scrolls the first page to Sources, just under the gear's band; used by the source lights
    /// and `--state settings-sources`.
    func scrollToSources() {
        showAppearance(false)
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
        }
        if rows.isEmpty { rows = [SettingsGroup.row("None yet. Add one below.", NSView())] }
        sourcesGroup.setRows(rows)
        detectedGroup.setRows(found)
        detectedGroup.isHidden = found.isEmpty
        detectedHeading.isHidden = found.isEmpty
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

    /// The configured sources as the file has them now.
    func currentSources() -> [VisorConfig.Source] { loadConfig().sources }

    /// Rereads the config, applies `change`, then saves and applies it the way an edit here does.
    func changeConfig(_ change: (inout VisorConfig) -> Void) {
        config = loadConfig()
        change(&config)
        commit()
    }

    private func commit() {
        saveConfig(config)
        rebuildSources()
        onSources?(config.sources)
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
        let base = name
        var n = 2
        while config.sources.contains(where: { $0.id == name }) { name = "\(base) \(n)"; n += 1 }
        config.sources.append(VisorConfig.Source(id: name, url: url))
        newName.stringValue = ""
        newURL.stringValue = ""
        updateAddButton()
        commit()
    }

    @objc private func toggleSource(_ sender: NSSwitch) {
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
        LEDDisplay.current = LEDDisplay.allCases[max(0, display.indexOfSelectedItem)]
        preview.refresh()
    }

    @objc private func sessionFitChanged() {
        NotchFit.current = NotchFit.allCases[max(0, sessionFit.indexOfSelectedItem)]
        preview.refresh()
    }

    @objc private func motionChanged() {
        LEDWave.Motion.current = LEDWave.Motion.allCases[max(0, motion.indexOfSelectedItem)]
        preview.refresh()
        onMotion?()
    }

    @objc private func appearanceChanged() {
        PanelAppearance.current = PanelAppearance.allCases[max(0, appearancePopUp.indexOfSelectedItem)]
    }

    /// Fills Person with Anyone and everyone in the items, by id, because two can share a name.
    private func reloadFilter() {
        let f = filter()
        person.menu?.removeAllItems()
        person.menu?.addItem(NSMenuItem(title: "Anyone", action: nil, keyEquivalent: ""))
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
        preview.refresh()
    }

    // MARK: App

    /// Automatic: Sparkle checks, downloads and installs without asking. Manual: only Check now.
    @objc private func updatesChanged() {
        Updates.shared.updatesAutomatically = updates.indexOfSelectedItem == 0
    }

    @objc private func checkForUpdates() { Updates.shared.checkNow() }

    @objc private func openConfig() {
        let dir = VisorConfig.defaultURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dir)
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

    private func add(_ v: NSView, after spacing: CGFloat? = nil, to page: NSStackView) {
        page.addArrangedSubview(v)
        if let spacing { page.setCustomSpacing(spacing, after: v) }
        if v is SettingsGroup { v.widthAnchor.constraint(equalTo: page.widthAnchor).isActive = true }
    }

    /// A section: its heading, then its group.
    private func section(_ title: String, _ group: SettingsGroup, to page: NSStackView) {
        section(NSTextField(labelWithString: title), group, to: page)
    }

    private func section(_ heading: NSTextField, _ group: SettingsGroup, to page: NSStackView) {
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
