import AppKit
import VisorCore

/// `--demo`: sample items in place of the configured sources, for screenshots and trying the UI.
enum Demo {
    static func seed(_ store: ActivityStore) {
        let now = Date()
        store.upsert(items(now), defaultSource: "demo")
        store.setStatus(SourceStatus(id: "multiplexer", health: .ok, lastOK: now))
        store.setStatus(SourceStatus(id: "ci", health: .ok, lastOK: now))
        store.setStatus(SourceStatus(id: "claude-code", health: .unavailable, message: "not running"))
    }

    static func items(_ now: Date) -> [ActivityItem] {
        [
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
        ]
    }
}

/// Pictures of the panel without Screen Recording permission, which `screencapture` needs: an app
/// may image its own windows. `--backdrop <image>` composites the panel over a picture in the place
/// of the desktop, so its transparency shows.
///
/// - `--snapshot <png> [--state open|leds|closed]`: one picture. `closed` opens the panel, then
///   closes it back to the LEDs.
/// - `--record <dir>`: numbered frames at 30 per second of items arriving, the panel opening,
///   and the panel closing back into the notch.
enum Snapshot {
    static func run(panel: PanelController, terminal: TerminalEngine, to path: String, state: String, backdrop: String?) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            if state == "open" || state == "closed" {
                panel.open(on: NSScreen.main)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { typeDemoCommand(terminal) }
                if state == "closed" {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { panel.close() }
                }
            } else {
                panel.refresh()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                let canvas = canvasRect(for: panel, state: state)
                let ok = write(compose(panel.nsWindow, canvas: canvas, backdrop: backdrop), to: path)
                print(ok ? "wrote \(path)" : "capture failed")
                exit(ok ? 0 : 1)
            }
        }
    }

    static func record(panel: PanelController, store: ActivityStore, terminal: TerminalEngine, to dir: String, backdrop: String?) {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let canvas = canvasRect(for: panel, state: "open")
        // Frames stay in memory until the end, so writing PNGs doesn't slow the capture.
        let base = compose(nil, canvas: canvas, backdrop: backdrop)?.cgImage
        // Capturing a window takes longer than a frame, so the panel runs at a quarter speed and
        // each frame records when it was taken, in real-time seconds.
        let slow = 4.0
        panel.slowMotion = Float(slow)
        var frames: [(CGImage, Double)] = []
        let start = Date()
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { _ in
            if let img = compose(panel.nsWindow, canvas: canvas, base: base)?.cgImage {
                frames.append((img, Date().timeIntervalSince(start) / slow))
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        let now = Date()
        let items = Demo.items(now)
        func at(_ t: Double, _ f: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + t * slow, execute: f) }
        at(0.5) { store.upsert([items[0]], defaultSource: "demo") }
        at(1.1) { store.upsert([items[2]], defaultSource: "demo") }
        at(1.6) { store.upsert([items[1], items[3], items[4]], defaultSource: "demo") }
        at(2.6) { panel.open(on: NSScreen.main) }
        at(3.2) { typeDemoCommand(terminal) }
        at(4.6) { panel.close() }
        at(5.6) { store.upsert([ActivityItem(id: "1", source: "multiplexer", title: "Notch panel prototype", state: .done)], defaultSource: "demo") }
        at(6.1) { store.upsert([ActivityItem(id: "2", source: "claude-code", title: "Refactor tile cache", state: .done), ActivityItem(id: "3", source: "ci", title: "Build Quicksilver", state: .done)], defaultSource: "demo") }
        at(7.0) {
            timer.invalidate()
            // frames.txt is an ffmpeg concat list: ffmpeg -f concat -i frames.txt out.mp4
            var list = "ffconcat version 1.0\n"
            for (i, (img, t)) in frames.enumerated() {
                let name = String(format: "%04d.png", i)
                _ = write(NSBitmapImageRep(cgImage: img), to: (dir as NSString).appendingPathComponent(name))
                let next = i + 1 < frames.count ? frames[i + 1].1 : t + 1.0 / 30
                list += "file \(name)\nduration \(String(format: "%.4f", next - t))\n"
            }
            try? list.write(toFile: (dir as NSString).appendingPathComponent("frames.txt"), atomically: true, encoding: .utf8)
            print("wrote \(frames.count) frames to \(dir)")
            exit(0)
        }
    }

    private static func typeDemoCommand(_ terminal: TerminalEngine) {
        terminal.send("clear; printf 'Visor on %s\\n' \"$(sw_vers -productVersion)\"; ls -1 ~/Code | head -6\r")
    }

    /// The part of the screen a picture shows: the open panel's frame plus a margin, or less for the LEDs.
    private static func canvasRect(for panel: PanelController, state: String) -> NSRect {
        guard let screen = NSScreen.main else { return .zero }
        let g = NotchGeometry(screen: screen)
        if state == "leds" || state == "closed" {
            return NSRect(x: g.notch.midX - 160, y: g.notch.maxY - 90, width: 320, height: 90)
        }
        let f = g.openFrame(preferred: PanelController.openSize)
        return NSRect(x: f.minX - 40, y: f.minY - 40, width: f.width + 80, height: f.height + 40)
    }

    /// The window drawn at its place on `canvas` (screen coordinates), over `backdrop` scaled to fill the screen.
    private static func compose(_ w: NSWindow?, canvas: NSRect, backdrop: String? = nil, base: CGImage? = nil) -> NSBitmapImageRep? {
        guard canvas.width > 0, let screen = w?.screen ?? NSScreen.main,
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(canvas.width), pixelsHigh: Int(canvas.height),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        let origin = NSPoint(x: -canvas.minX, y: -canvas.minY)
        if let base {
            ctx.cgContext.draw(base, in: CGRect(origin: .zero, size: canvas.size))
        } else if let backdrop, let img = NSImage(contentsOfFile: backdrop) {
            // Aspect fill, like the desktop.
            let sf = screen.frame, s = max(sf.width / img.size.width, sf.height / img.size.height)
            let size = NSSize(width: img.size.width * s, height: img.size.height * s)
            img.draw(in: NSRect(x: sf.midX - size.width / 2 + origin.x, y: sf.midY - size.height / 2 + origin.y,
                                width: size.width, height: size.height))
            // The menu bar, so the notch has its usual surroundings.
            NSColor(white: 0, alpha: 0.18).setFill()
            NSRect(x: sf.minX + origin.x, y: screen.visibleFrame.maxY + origin.y, width: sf.width,
                   height: sf.maxY - screen.visibleFrame.maxY).fill()
        }
        if let w, w.isVisible, let img = windowImage(w) {
            let f = w.frame
            NSImage(cgImage: img, size: f.size).draw(in: NSRect(x: f.minX + origin.x, y: f.minY + origin.y, width: f.width, height: f.height))
        }
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }

    private static func write(_ rep: NSBitmapImageRep?, to path: String) -> Bool {
        guard let data = rep?.representation(using: .png, properties: [:]) else { return false }
        return (try? data.write(to: URL(fileURLWithPath: path))) != nil
    }

    private static func windowImage(_ w: NSWindow) -> CGImage? {
        typealias Fn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let lib = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_NOW),
              let sym = dlsym(lib, "CGWindowListCreateImage") else { return nil }
        let fn = unsafeBitCast(sym, to: Fn.self)
        return fn(.null, 8, UInt32(truncatingIfNeeded: w.windowNumber), 1 | 8)?.takeRetainedValue()
    }
}
