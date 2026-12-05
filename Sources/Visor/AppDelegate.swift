import AppKit
import VisorCore

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private var hub: ActivityHub!
    private var panel: PanelController!
    private var hotKey: HotKey?
    private var statusItem: NSStatusItem?
    private let options = LaunchOptions(arguments: CommandLine.arguments)

    func applicationDidFinishLaunching(_ note: Notification) {
        let config: VisorConfig
        do { config = try VisorConfig.load() } catch {
            NSLog("Visor: unreadable \(VisorConfig.defaultURL.path): \(error); using defaults")
            config = .defaults
        }
        let store = ActivityStore()
        hub = ActivityHub(config: options.demo || options.record != nil ? VisorConfig(listen: config.listen, sources: []) : config, store: store)
        let terminal = SwiftTermEngine()
        panel = PanelController(store: store, terminal: terminal)
        panel.pushAddress = "http://\(config.listen.host):\(config.listen.port)"
        hub.start()
        hub.problems.forEach { NSLog("Visor: \($0)") }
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
        Updates.shared.isInUse = { [weak self] in self?.panel.mode == .open }
        if Updates.isAvailable { Updates.shared.start() }
    }

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "rectangle.topthird.inset.filled", accessibilityDescription: "Visor")
        let menu = NSMenu()
        menu.addItem(withTitle: "Toggle Visor  ⌃`", action: #selector(toggle), keyEquivalent: "").target = self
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

    init(arguments: [String]) {
        var it = arguments.dropFirst().makeIterator()
        while let a = it.next() {
            switch a {
            case "--snapshot": snapshot = it.next()
            case "--state": snapshotState = it.next() ?? "open"
            case "--demo": demo = true
            case "--backdrop": backdrop = it.next()
            case "--record": record = it.next()
            default: break
            }
        }
    }
}
