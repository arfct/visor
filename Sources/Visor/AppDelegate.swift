import AppKit
import VisorCore

final class AppDelegate: NSObject, NSApplicationDelegate {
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
        hub = ActivityHub(config: options.demo ? VisorConfig(listen: config.listen, sources: []) : config, store: store)
        let terminal = SwiftTermEngine()
        panel = PanelController(store: store, terminal: terminal)
        panel.pushAddress = "http://\(config.listen.host):\(config.listen.port)"
        hub.start()
        hub.problems.forEach { NSLog("Visor: \($0)") }
        terminal.start()

        if options.demo { Demo.seed(store) }
        if let shot = options.snapshot {
            Snapshot.run(panel: panel, terminal: terminal, to: shot, state: options.snapshotState)
            return
        }

        hotKey = HotKey { [weak self] in self?.panel.toggle() }
        installStatusItem()
    }

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "rectangle.topthird.inset.filled", accessibilityDescription: "Visor")
        let menu = NSMenu()
        menu.addItem(withTitle: "Toggle Visor  ⌃`", action: #selector(toggle), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Open config folder", action: #selector(openConfig), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Visor", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
        statusItem = item
    }

    @objc private func toggle() { panel.toggle() }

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

    init(arguments: [String]) {
        var it = arguments.dropFirst().makeIterator()
        while let a = it.next() {
            switch a {
            case "--snapshot": snapshot = it.next()
            case "--state": snapshotState = it.next() ?? "open"
            case "--demo": demo = true
            default: break
            }
        }
    }
}
