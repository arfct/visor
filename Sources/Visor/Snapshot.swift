import AppKit
import VisorCore

/// `--demo`: sample items in place of the configured sources, for screenshots and trying the UI.
enum Demo {
    static func seed(_ store: ActivityStore) {
        let now = Date()
        store.upsert([
            ActivityItem(id: "1", source: "multiplexer", title: "Notch panel prototype", detail: "running terminal",
                         project: "visor", state: .running, url: "https://github.com/arfct/visor/issues/1", updatedAt: now),
            ActivityItem(id: "2", source: "claude-code", title: "Refactor tile cache", detail: "waiting for approval",
                         project: "exo-space", state: .waiting, updatedAt: now.addingTimeInterval(-90)),
            ActivityItem(id: "3", source: "ci", title: "Build Quicksilver", project: "alchemy", state: .running,
                         progress: 0.62, updatedAt: now.addingTimeInterval(-200)),
            ActivityItem(id: "4", source: "ci", title: "Deploy size.fyi", project: "size.fyi", state: .done,
                         updatedAt: now.addingTimeInterval(-600)),
            ActivityItem(id: "5", source: "multiplexer", title: "Marketing page copy", project: "alchemy", state: .idle,
                         updatedAt: now.addingTimeInterval(-3 * 3600)),
        ], defaultSource: "demo")
        store.setStatus(SourceStatus(id: "multiplexer", health: .ok, lastOK: now))
        store.setStatus(SourceStatus(id: "ci", health: .ok, lastOK: now))
        store.setStatus(SourceStatus(id: "claude-code", health: .unavailable, message: "not running"))
    }
}

/// `--snapshot <png> [--state open|peek]`: shows the panel on the main screen, runs a command in the
/// shell, saves the panel's own pixels, and quits. An app may image its own windows without
/// Screen Recording permission, which `screencapture` needs.
enum Snapshot {
    static func run(panel: PanelController, terminal: TerminalEngine, to path: String, state: String) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            if state == "open" || state == "closed" {
                panel.open(on: NSScreen.main)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    terminal.send("clear; printf 'Visor on %s\\n' \"$(sw_vers -productVersion)\"; ls -1 ~/Code | head -6\r")
                }
                if state == "closed" {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { panel.close() }
                }
            } else {
                panel.refresh()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                let ok = capture(panel.nsWindow, to: path)
                print(ok ? "wrote \(path)" : "capture failed")
                exit(ok ? 0 : 1)
            }
        }
    }

    static func capture(_ w: NSWindow, to path: String) -> Bool {
        typealias Fn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let lib = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_NOW),
              let sym = dlsym(lib, "CGWindowListCreateImage") else { return false }
        let fn = unsafeBitCast(sym, to: Fn.self)
        guard let img = fn(.null, 8, UInt32(truncatingIfNeeded: w.windowNumber), 1 | 8)?.takeRetainedValue() else { return false }
        let rep = NSBitmapImageRep(cgImage: img)
        guard let data = rep.representation(using: .png, properties: [:]) else { return false }
        return (try? data.write(to: URL(fileURLWithPath: path))) != nil
    }
}
