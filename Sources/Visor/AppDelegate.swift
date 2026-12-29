import AppKit
import Revision
import VisorCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var hub: ActivityHub!
    private var panel: PanelController!
    private var hotKey: HotKey?
    private let options = LaunchOptions(arguments: CommandLine.arguments)
    private var links: LinkHandler?
    private var configWatcher: ConfigWatcher?
    /// `visor://` links that arrived before launch finished.
    private var pendingLinks: [String] = []
    private var reopens = ReopenGate()

    func applicationWillFinishLaunching(_ note: Notification) {
        // Registered before launch finishes so the link that launched Visor is delivered too.
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(handleURL(_:reply:)),
                                                     forEventClass: AEEventClass(kInternetEventClass),
                                                     andEventID: AEEventID(kAEGetURL))
    }

    @objc private func handleURL(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let link = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue else { return }
        if let links { links.handle(link) } else { pendingLinks.append(link) }
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        if options.printGeometry {
            NotchGeometry.describeScreens().forEach { print($0) }
            exit(0)
        }
        NotchGeometry.logScreens()
        PanelAppearance.apply()
        let config: VisorConfig
        do { config = try VisorConfig.load() } catch {
            NSLog("Visor: unreadable \(VisorConfig.defaultURL.path): \(error); using defaults")
            config = .defaults
        }
        let store = ActivityStore()
        if !options.demo && options.record == nil {
            // Errors cleared with a row's (x) stay cleared across launches.
            store.restoreCleared(UserDefaults.standard.dictionary(forKey: "ClearedErrors") as? [String: String] ?? [:])
            store.onCleared = { UserDefaults.standard.set($0, forKey: "ClearedErrors") }
            store.restoreSourcePeople(UserDefaults.standard.dictionary(forKey: "SourcePeople") as? [String: String] ?? [:])
            store.onSourcePeople = { UserDefaults.standard.set($0, forKey: "SourcePeople") }
        }
        ClaudeCodeProvider.desktopAppRunning = {
            !NSRunningApplication.runningApplications(withBundleIdentifier: ClaudeCodeProvider.desktopBundleID).isEmpty
        }
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: nil) { note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard app?.bundleIdentifier == ClaudeCodeProvider.desktopBundleID else { return }
                NotificationCenter.default.post(name: ClaudeCodeProvider.desktopAppChanged, object: nil)
            }
        }
        hub = ActivityHub(config: options.demo || options.record != nil ? .offline(listen: config.listen) : config, store: store)
        let terminal = SwiftTermEngine()
        panel = PanelController(store: store, terminal: terminal)
        panel.pushAddress = "http://\(config.listen.host):\(config.listen.port)"
        hub.start()
        hub.problems.forEach { NSLog("Visor: \($0)") }
        if options.demo || options.record != nil {
            // Demo pictures show sample sources and never touch the config file.
            var sample = [VisorConfig.Source(id: "multiplexer", url: "https://mux.blue-sun.ts.net/api/fleet", format: "multiplexer"),
                          VisorConfig.Source(id: "studio-mac", url: "http://studio.local:7531/v1/items")]
            sample[1].enabled = false
            var demoConfig = VisorConfig(listen: config.listen, sources: sample)
            panel.settings.loadConfig = { demoConfig }
            panel.settings.updateConfig = { $0(&demoConfig); return demoConfig }
        } else {
            panel.settings.onSources = { [weak self] sources in
                guard let self else { return }
                self.hub.setSources(sources)
                self.hub.problems.forEach { NSLog("Visor: \($0)") }
            }
        }
        if PanelController.showsTerminal { terminal.start() }

        if let dir = options.record, options.snapshotState == "led-detail" {
            Demo.seed(store)
            Snapshot.recordDir = dir
            Snapshot.ledDetail(store: store, to: "", backdrop: options.backdrop)
            return
        }
        if let dir = options.record, options.snapshotState == "leds" {
            Demo.seed(store)
            Snapshot.recordLEDs(panel: panel, to: dir, backdrop: options.backdrop)
            return
        }
        if let dir = options.record, options.snapshotState == "settings" {
            Demo.seed(store)
            Snapshot.recordSettings(panel: panel, to: dir, backdrop: options.backdrop)
            return
        }
        if let dir = options.record, options.snapshotState == "more" {
            Demo.seed(store)
            Snapshot.recordMore(panel: panel, to: dir, backdrop: options.backdrop)
            return
        }
        if let dir = options.record, options.snapshotState.hasPrefix("notice-") {
            Demo.seed(store)
            Snapshot.recordNotice(panel: panel, store: store, to: dir, backdrop: options.backdrop)
            return
        }
        if let dir = options.record {
            Snapshot.record(panel: panel, store: store, terminal: terminal, to: dir, backdrop: options.backdrop)
            return
        }
        Feedback.start()
        panel.settings.onFeedback = { [weak self] in self?.sendFeedback() }
        if options.demo { Demo.seed(store) }
        // Pictures show the prompt for a person only in `open-person`.
        if options.demo, options.snapshot != nil, options.snapshotState != "open-person" {
            for id in store.sourceUsers().keys { store.setPerson(options.snapshotState == "open-person-saved" ? "ben" : "", ofSource: id) }
        }
        if let shot = options.snapshot, options.snapshotState.hasPrefix("notification-") {
            Snapshot.notification(panel: panel, state: options.snapshotState, to: shot)
            return
        }
        if let shot = options.snapshot, options.snapshotState == "led-detail" {
            Snapshot.ledDetail(store: store, to: shot, backdrop: options.backdrop)
            return
        }
        if let shot = options.snapshot {
            Snapshot.run(panel: panel, terminal: terminal, to: shot, state: options.snapshotState, backdrop: options.backdrop)
            return
        }

        hotKey = HotKey { [weak self] in self?.panel.toggle() }
        installMainMenu()
        panel.standardNotices.onClick = { [weak self] at in
            let end = Date()
            self?.reopens.clicked(from: at, to: end)
            Log.input.notice("notification click handled in \(Int(end.timeIntervalSince(at) * 1000), privacy: .public) ms")
        }
        panel.standardNotices.start()
        panel.start()
        SidePulseDevice.shared.start()
        if !options.demo && options.record == nil {
            configWatcher = ConfigWatcher { [weak self] result in
                DispatchQueue.main.async { self?.configChanged(result) }
            }
        }
        links = LinkHandler(settings: panel.settings) { [weak self] in
            self?.openPanel()
        }
        pendingLinks.forEach { links?.handle($0) }
        pendingLinks = []
        Updates.shared.isInUse = { [weak self] in self?.panel.mode == .open || Revision.isPresented }
        if Updates.isAvailable { Updates.shared.start() }
    }

    /// Applies an edit to the config file. One that doesn't parse leaves the running config alone.
    private func configChanged(_ result: Result<VisorConfig, Error>) {
        switch result {
        case .failure(let error):
            NSLog("Visor: unreadable \(VisorConfig.defaultURL.path): \(error); keeping the last config")
        case .success(let config):
            guard config != hub.config else { return }
            hub.apply(config)
            hub.problems.forEach { NSLog("Visor: \($0)") }
            panel.pushAddress = "http://\(config.listen.host):\(config.listen.port)"
            panel.settings.configChanged()
        }
    }

    func applicationWillTerminate(_ note: Notification) {
        SidePulseDevice.shared.stop()
        // Nothing would clear them once Visor is gone.
        panel?.standardNotices.clearAll()
    }

    /// Visor has no menu bar item; opening the app again while it runs opens the panel. A click on
    /// a notification can reopen it too, and goes to the chat's app instead.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard ChatNoticeStyle.current == .standard else { openPanel(); return false }
        let at = Date()
        DispatchQueue.main.asyncAfter(deadline: .now() + ReopenGate.lead) { [weak self] in
            guard let self else { return }
            let clicked = self.reopens.isFromClick(reopenedAt: at)
            Log.input.notice("reopen \(clicked ? "from a notification click, ignored" : "opens the panel", privacy: .public)")
            guard !clicked else { return }
            self.openPanel()
        }
        return false
    }

    private func openPanel() {
        if panel.mode != .open { panel.open(on: NotchGeometry.preferred()?.screen ?? NSScreen.main) }
    }

    /// No menu bar shows for a UI element app, but its key equivalents work while the panel has the
    /// keyboard: ⌘, for Settings, ⌘[ to go back in it, ⇧⌘2 for feedback and ⌘Q to quit. The Edit menu's work in the
    /// feedback sheet's text fields.
    private func installMainMenu() {
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",").target = self
        appMenu.addItem(withTitle: "Back", action: #selector(PanelController.goBack), keyEquivalent: "[").target = panel
        let feedback = appMenu.addItem(withTitle: "Send Feedback…", action: #selector(sendFeedback), keyEquivalent: "2")
        feedback.keyEquivalentModifierMask = [.command, .shift]
        feedback.target = self
        appMenu.addItem(withTitle: "Quit Visor", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let top = NSMenuItem()
        top.submenu = appMenu
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let edit = NSMenuItem()
        edit.submenu = editMenu
        let main = NSMenu()
        main.addItem(top)
        main.addItem(edit)
        NSApp.mainMenu = main
    }

    @MainActor @objc private func sendFeedback() { Feedback.send(from: panel) }

    @objc private func openSettings() {
        openPanel()
        panel.showSettings(true, animated: true)
    }
}

struct LaunchOptions {
    var snapshot: String?
    var snapshotState = "open"
    var demo = false
    var backdrop: String?
    var record: String?
    var printGeometry = false

    init(arguments: [String]) {
        var it = arguments.dropFirst().makeIterator()
        while let a = it.next() {
            switch a {
            case "--snapshot": snapshot = it.next()
            case "--state": snapshotState = it.next() ?? "open"
            case "--demo": demo = true
            case "--backdrop": backdrop = it.next()
            case "--record": record = it.next()
            case "--print-geometry": printGeometry = true
            default: break
            }
        }
    }
}
