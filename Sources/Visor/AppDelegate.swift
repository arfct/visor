import AppKit
import VisorCore

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private var hub: ActivityHub!
    private var panel: PanelController!
    private var hotKey: HotKey?
    private var statusItem: NSStatusItem?
    private let options = LaunchOptions(arguments: CommandLine.arguments)
    private var links: LinkHandler?
    /// `visor://` links that arrived before launch finished.
    private var pendingLinks: [String] = []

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
        let config: VisorConfig
        do { config = try VisorConfig.load() } catch {
            NSLog("Visor: unreadable \(VisorConfig.defaultURL.path): \(error); using defaults")
            config = .defaults
        }
        let store = ActivityStore()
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
            panel.settings.saveConfig = { demoConfig = $0 }
        } else {
            panel.settings.onSources = { [weak self] sources in
                guard let self else { return }
                self.hub.setSources(sources)
                self.hub.problems.forEach { NSLog("Visor: \($0)") }
            }
        }
        if PanelController.showsTerminal { terminal.start() }

        if let dir = options.record {
            Snapshot.record(panel: panel, store: store, terminal: terminal, to: dir, backdrop: options.backdrop)
            return
        }
        if options.demo { Demo.seed(store) }
        if let shot = options.snapshot, options.snapshotState == "led-detail" {
            Snapshot.ledDetail(store: store, to: shot, backdrop: options.backdrop)
            return
        }
        if let shot = options.snapshot {
            Snapshot.run(panel: panel, terminal: terminal, to: shot, state: options.snapshotState, backdrop: options.backdrop)
            return
        }

        hotKey = HotKey { [weak self] in self?.panel.toggle() }
        installStatusItem()
        panel.start()
        links = LinkHandler(settings: panel.settings) { [weak self] in
            guard let self, self.panel.mode != .open else { return }
            self.panel.open(on: NotchGeometry.preferred()?.screen ?? NSScreen.main)
        }
        pendingLinks.forEach { links?.handle($0) }
        pendingLinks = []
        Updates.shared.isInUse = { [weak self] in self?.panel.mode == .open }
        if Updates.isAvailable { Updates.shared.start() }
    }

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "rectangle.topthird.inset.filled", accessibilityDescription: "Visor")
        let menu = NSMenu()
        menu.addItem(withTitle: "Toggle Visor  ⌃`", action: #selector(toggle), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",").target = self
        menu.addItem(withTitle: "Open config folder", action: #selector(openConfig), keyEquivalent: "").target = self
        if Updates.isAvailable {
            menu.addItem(.separator())
            menu.addItem(withTitle: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "").target = self
            menu.addItem(withTitle: "Install Updates Automatically", action: #selector(toggleAutomaticUpdates(_:)), keyEquivalent: "").target = self
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Visor", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
        statusItem = item
    }

    @objc private func toggle() { panel.toggle() }
    @objc private func openSettings() {
        if panel.mode != .open { panel.open(on: NotchGeometry.preferred()?.screen ?? NSScreen.main) }
        panel.showSettings(true)
    }

    @objc private func checkForUpdates() { Updates.shared.checkNow() }

    @objc private func toggleAutomaticUpdates(_ sender: NSMenuItem) {
        Updates.shared.updatesAutomatically.toggle()
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(toggleAutomaticUpdates(_:)) {
            item.state = Updates.shared.updatesAutomatically ? .on : .off
        }
        return true
    }

    @objc private func openConfig() {
        let dir = VisorConfig.defaultURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dir)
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
