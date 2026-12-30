import AppKit
import Revision
import VisorCore

/// `--demo`: sample items in place of the configured sources, for screenshots and trying the UI.
enum Demo {
    static func seed(_ store: ActivityStore) {
        let now = Date()
        store.upsert(items(now), defaultSource: "demo")
        store.setStatus(SourceStatus(id: "multiplexer", health: .ok, lastOK: now))
        store.setStatus(SourceStatus(id: "ci", health: .ok, lastOK: now))
        store.setStatus(SourceStatus(id: "claude-code", health: .unavailable, message: "not running"))
        store.setOriginName("Studio", for: "studio")
        // Items without an icon of their own draw their project's (the CI rows in storefront).
        store.setDirectory(ActivityDirectory(projects: [
            "storefront": .init(symbol: ActivityIcon(url: symbol(hexagon), template: true, color: "#e8457a")),
            // A project icon wins over a title's emoji, which stays in the title ("🌙 Nightly …").
            "operations": .init(symbol: ActivityIcon(url: symbol(hexagon), template: true, color: "#5b8def")),
        ], people: [
            // The Person filter's choices (`-FilterPerson ana` at launch lists only Ana's items).
            "ana": .init(name: "Ana"), "ben": .init(name: "Ben"), "helper": .init(name: "Helper", agent: true),
        ]), path: "demo")
    }

    static func items(_ now: Date) -> [ActivityItem] {
        // Everyday work a person hands to agents, builds and services: a template symbol with its
        // own tint, and a real (raster) app icon.
        var tinted = ActivityItem(id: "6", source: "claude-code", title: "Fix the checkout bug", detail: "Claude Code asks",
                                  project: "storefront", state: .needsInput, updatedAt: now.addingTimeInterval(-20))
        tinted.icon = ActivityIcon(url: symbol(hexagon), template: true, color: "#e8457a")
        tinted.ask = "Allow it to run the tests?"
        tinted.reason = "permission"
        var real = ActivityItem(id: "7", source: "github", title: "Add dark mode to settings",
                                project: "mobile app", state: .blocked, updatedAt: now.addingTimeInterval(-45))
        real.icon = ActivityIcon(url: appIcon(), template: false)
        real.reason = "checks"
        // The extended states and a few reasons (protocol 3.2), so the panel shows every state.
        func with(_ i: ActivityItem, _ reason: String) -> ActivityItem { var i = i; i.reason = reason; return i }
        func resuming(_ i: ActivityItem, at t: Date) -> ActivityItem { var i = i; i.resumeAt = t; return i }
        let reasoned = [
            resuming(with(ActivityItem(id: "8", source: "codex", title: "Translate the help center", project: "support", state: .blocked,
                                       updatedAt: now.addingTimeInterval(-70)), "rate_limit"), at: now.addingTimeInterval(40 * 60)),
            with(ActivityItem(id: "9", source: "ci", title: "Run the test suite", project: "storefront", state: .queued,
                              updatedAt: now.addingTimeInterval(-15)), "starting"),
            with(ActivityItem(id: "10", source: "claude-code", title: "Tidy the onboarding emails", project: "marketing", state: .waiting,
                              updatedAt: now.addingTimeInterval(-120)), "interrupted"),
            with(ActivityItem(id: "11", source: "ci", title: "🌙 Nightly database backup", project: "operations", state: .failed,
                              updatedAt: now.addingTimeInterval(-400)), "timeout"),
            with(ActivityItem(id: "12", source: "ci", title: "Build version 2.3", project: "mobile app", state: .cancelled,
                              updatedAt: now.addingTimeInterval(-500)), "superseded"),
        ]
        // Claude desktop app sessions (4.3): a question from the post-turn summary, and a turn
        // that ended after the person last looked (unread).
        var question = ActivityItem(id: "13", source: "claude-code", title: "Plan the photo upload flow", project: "mobile app",
                                    state: .needsInput, updatedAt: now.addingTimeInterval(-300))
        question.tool = "claude-desktop"; question.platform = "desktop"; question.reason = "question"
        question.ask = "Resize photos on the phone or the server?"; question.unread = true
        var review = ActivityItem(id: "14", source: "claude-code", title: "Summarize customer feedback", project: "research",
                                  state: .waiting, updatedAt: now.addingTimeInterval(-20))
        review.tool = "claude-desktop"; review.platform = "desktop"; review.reason = "review"; review.unread = true
        review.origin = "studio"   // from another Mac: its row says "Claude desktop on Studio"
        // A finished job nobody has read, titled with an emoji its row draws as its icon.
        var digest = ActivityItem(id: "17", source: "cron", title: "📬 Send the weekly digest", project: "marketing",
                                  state: .waiting, updatedAt: now.addingTimeInterval(-60))
        digest.unread = true
        // A private session: the row shows a generic title until clicked.
        var secret = ActivityItem(id: "15", source: "claude-code", title: "Draft the offer letter", detail: "editing offer.md",
                                  project: "hiring", state: .running, updatedAt: now.addingTimeInterval(-30))
        secret.isPrivate = true
        secret.ask = "Salary band?"
        // A pinned coordinator that points at the items it is deciding on: first in every sort.
        var coordinator = ActivityItem(id: "16", source: "claude-code", title: "Launch checklist", project: "storefront",
                                       state: .needsInput, updatedAt: now.addingTimeInterval(-900))
        coordinator.ask = "3 decisions pending"; coordinator.pinned = true
        coordinator.refs = [.init(source: "claude-code", id: "13"), .init(source: "codex", id: "8")]
        // A P0 `user-action` issue: a to-do for a person, outside any agent (state `user_action`).
        let todo = ActivityItem(id: "issue:ops#120", source: "github", title: "Add the API token for the nightly report",
                                detail: "#120 · P0 · user-action", project: "operations", state: .userAction,
                                updatedAt: now.addingTimeInterval(-3600))
        // People in the items' threads, for the Person filter.
        coordinator.people = ["ana", "ben", "helper"]
        tinted.people = ["ana", "helper"]
        question.people = ["ben"]
        real.people = ["ben", "ana"]
        return [coordinator, todo, tinted, real, question, digest, review, secret] + reasoned + [
            ActivityItem(id: "1", source: "multiplexer", title: "Write the launch announcement", detail: "drafting the FAQ",
                         project: "marketing", state: .running, url: "https://example.com/launch",
                         updatedAt: now, origin: "studio"),
            ActivityItem(id: "2", source: "claude-code", title: "Update the pricing page", detail: "waiting for approval",
                         project: "website", state: .waiting, url: "https://example.com/pricing",
                         updatedAt: now.addingTimeInterval(-90)),
            ActivityItem(id: "3", source: "ci", title: "Build the iPhone app", project: "mobile app", state: .running,
                         progress: 0.62, url: "https://example.com/builds", color: "#00c8ff", icon: symbol(bubble),
                         updatedAt: now.addingTimeInterval(-200)),
            ActivityItem(id: "4", source: "ci", title: "Deploy the website", project: "website", state: .done,
                         icon: symbol(layout), updatedAt: now.addingTimeInterval(-600)).unreadCopy,
            ActivityItem(id: "5", source: "multiplexer", title: "Plan next week's newsletter", project: "marketing", state: .idle,
                         icon: symbol(bubble), updatedAt: now.addingTimeInterval(-3 * 3600), origin: "studio"),
            // Idle for more than an hour, as the newsletter is: under the More line.
            ActivityItem(id: "18", source: "claude-code", title: "Rename the image folders", project: "website", state: .idle,
                         updatedAt: now.addingTimeInterval(-2 * 3600)),
            ActivityItem(id: "19", source: "codex", title: "Compare the hosting plans", project: "operations", state: .idle,
                         updatedAt: now.addingTimeInterval(-5 * 3600)),
            // Idle for less: still in the list.
            ActivityItem(id: "20", source: "claude-code", title: "Sort the support inbox", project: "support", state: .idle,
                         updatedAt: now.addingTimeInterval(-40 * 60)),
            ActivityItem(id: "6", source: "ci", title: "Check the API status", project: "operations", state: .failed,
                         url: "https://example.com/status", updatedAt: now.addingTimeInterval(-300)),
        ]
    }

    /// A raster app icon drawn here, as a PNG data URL: a gradient squircle with a white ring.
    static func appIcon() -> String {
        let side = 96
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return "" }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        let r = NSRect(x: 0, y: 0, width: side, height: side)
        NSGradient(starting: .systemIndigo, ending: .systemTeal)?.draw(in: r, angle: 60)
        NSColor.white.setStroke()
        let ring = NSBezierPath(ovalIn: r.insetBy(dx: 26, dy: 26))
        ring.lineWidth = 9
        ring.stroke()
        NSGraphicsContext.restoreGraphicsState()
        guard let png = rep.representation(using: .png, properties: [:]) else { return "" }
        return "data:image/png;base64," + png.base64EncodedString()
    }

    /// A line symbol in the multiplexer board's format, as a data URL, so the demo needs no board.
    static func symbol(_ paths: String) -> String {
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="48" height="48" viewBox="32 32 192 192">"#
            + #"<g fill="none" stroke="currentColor" stroke-width="16" stroke-linecap="round" stroke-linejoin="round">"#
            + paths + "</g></svg>"
        return "data:image/svg+xml;base64," + Data(svg.utf8).base64EncodedString()
    }

    // Line symbols for the demo's projects.
    static let bubble = #"<path d="M68 116a60 60 0 1 0 120 0a60 60 0 1 0-120 0Z"/><path d="M136 160Q160 204 200 192"/>"#
    static let hexagon = #"<path d="M128 48L200 88V168L128 208L56 168V88Z"/><path d="M124 96a32 32 0 0 0 0 64"/>"#
        + #"<path d="M148 100V156M172 112V144"/>"#
    static let layout = #"<path d="M64 56H192a8 8 0 0 1 8 8V192a8 8 0 0 1-8 8H64a8 8 0 0 1-8-8V64a8 8 0 0 1 8-8Z"/>"#
        + #"<path d="M56 104H144a8 8 0 0 1 8 8V200"/><path d="M56 152H96a8 8 0 0 1 8 8V200"/>"#
}

/// Pictures of the panel without Screen Recording permission, which `screencapture` needs: an app
/// may image its own windows. `--backdrop <image>` puts a window showing the image behind the
/// panel, in place of the desktop, so the glass has something real to refract and blur.
///
/// - `--snapshot <png> [--state open|settings|settings-notch|settings-activity|settings-hardware|settings-sources|leds|idle|closed]`: one picture. `settings`
///   is the open panel showing Settings; `settings-notch` shows its Notch page, `settings-notifications` its Notifications page (with `-denied` or `-temporary`, as when macOS blocks notifications or takes them down by itself), `settings-activity` its Activity page, `settings-hardware` its Hardware page; `settings-sources` scrolls it to the sources; `open-scrolled` scrolls the list 60 points; `open-end` scrolls it to the end; `open-clear` puts the pointer on the first row with an (x), and `open-cleared` clears that row; `open-more` shows the rows under the More line and scrolls to them. `closed` opens the panel, then
///   closes it back to the LEDs.
/// - `--record <dir>`: numbered frames at 30 per second of the launch morph out of the notch,
///   items arriving, the panel opening, the panel closing back into the notch, and the items
///   finishing, leaving the closed shape with nothing lit. With `--state leds`, two periods of
///   the demo's LEDs under the closed notch instead.
enum Snapshot {
    /// `--state led-detail`: the LEDs under a 185 by 32 point notch, rendered off screen at `scale`
    /// pixels per point over `backdrop`, so the two-pixel strip shows as it does on a Retina display.
    /// `-LEDDetailAt <seconds>` draws the LEDs that far into their clock; with `--record <dir>`,
    /// `--state led-detail` writes one period of them at 30 frames a second.
    static func ledDetail(store: ActivityStore, to path: String, backdrop: String?, scale: CGFloat = 8) {
        if let dir = recordDir {
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            let n = Int((LEDWave.period * 30).rounded())
            for k in 0..<n {
                let name = (dir as NSString).appendingPathComponent(String(format: "%04d.png", k))
                guard write(ledDetailImage(store: store, backdrop: backdrop, scale: scale, at: Double(k) / 30), to: name) else { exit(1) }
            }
            print("wrote \(n) frames to \(dir)")
            exit(0)
        }
        let at = UserDefaults.standard.object(forKey: "LEDDetailAt") as? Double
            ?? Double(UserDefaults.standard.string(forKey: "LEDDetailAt") ?? "")
        let ok = write(ledDetailImage(store: store, backdrop: backdrop, scale: scale, at: at), to: path)
        print(ok ? "wrote \(path)" : "render failed")
        exit(ok ? 0 : 1)
    }

    /// Set by `--record` with `--state led-detail`.
    static var recordDir: String?

    /// Sets every clocked keyframe animation under `layer` (the LED beat) to its value `t`
    /// seconds into the clock, so `render(in:)`, which draws model values, shows that moment.
    private static func freeze(_ layer: CALayer, at t: Double) {
        for l in [layer, layer.mask].compactMap({ $0 }) {
            for key in l.animationKeys() ?? [] {
                guard let a = l.animation(forKey: key) as? CAKeyframeAnimation, let path = a.keyPath,
                      let values = a.values as? [Double], values.count > 1, a.duration > 0 else { continue }
                let x = (t / a.duration - (t / a.duration).rounded(.down)) * Double(values.count - 1)
                let i = min(Int(x), values.count - 2), f = x - Double(i)
                l.setValue(values[i] + (values[i + 1] - values[i]) * f, forKeyPath: path)
            }
            l.removeAllAnimations()
        }
        layer.sublayers?.forEach { freeze($0, at: t) }
    }

    private static func ledDetailImage(store: ActivityStore, backdrop: String?, scale: CGFloat, at t: Double?) -> CGImage? {
        let size = CGSize(width: 260, height: 56)
        let notch = CGRect(x: 37.5, y: 0, width: 185, height: 32)
        let root = CALayer()
        root.frame = CGRect(origin: .zero, size: size)
        let black = CAShapeLayer()
        black.frame = root.bounds
        black.fillColor = NSColor.black.cgColor
        let outline = NotchStyle.outline(around: notch, depth: notch.height + NotchLEDs.rim)
        black.path = outline.path
        let shadow = NotchShadow.make()
        NotchShadow.place(shadow, around: outline)
        shadow.opacity = Float(NotchLEDs.shadowLevel(store.visible()))
        root.addSublayer(shadow)
        root.addSublayer(black)
        let leds = CALayer()
        leds.frame = root.bounds
        NotchLEDs.render(store.visible(sort: .status), notch: notch, into: leds)
        if let t { freeze(leds, at: t) } else { leds.sublayers?.forEach { $0.removeAllAnimations() } }
        root.addSublayer(leds)
        let px = (Int(size.width * scale), Int(size.height * scale))
        guard let ctx = CGContext(data: nil, width: px.0, height: px.1, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        // The top middle of the backdrop, as at the notch; then the layers, flipped to match the view.
        ctx.setFillColor(NSColor(calibratedRed: 0.55, green: 0.6, blue: 0.68, alpha: 1).cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: px.0, height: px.1))
        if let backdrop, let img = NSImage(contentsOfFile: backdrop)?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            let w = CGFloat(img.width) * 0.3, h = w * size.height / size.width
            if let crop = img.cropping(to: CGRect(x: (CGFloat(img.width) - w) / 2, y: 0, width: w, height: h)) {
                ctx.draw(crop, in: CGRect(x: 0, y: 0, width: px.0, height: px.1))
            }
        }
        ctx.translateBy(x: 0, y: CGFloat(px.1))
        ctx.scaleBy(x: scale, y: -scale)
        root.render(in: ctx)
        return ctx.makeImage()
    }

    static func run(panel: PanelController, terminal: TerminalEngine, to path: String, state: String, backdrop: String?) {
        showBackdrop(backdrop, under: panel.nsWindow)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            if ["open", "feedback", "feedback-settings", "open-glint", "open-scrolled", "open-end", "open-clear", "open-cleared", "open-more", "open-person", "open-person-saved", "closed", "settings", "settings-notch", "settings-notifications", "settings-notifications-denied", "settings-notifications-temporary", "settings-activity", "settings-hardware", "settings-sources"].contains(state) {
                panel.open(on: NSScreen.main)
                // `open-glint`: the open panel with the pointer behind the notch at `-GlintAt`.
                if state == "open-glint", let s = NSScreen.main {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { glint(panel, on: NotchGeometry(screen: s)) }
                }
                if state == "open-scrolled" {
                    // Enough older items to overflow the panel.
                    panel.store.upsert((1...4).map { ActivityItem(id: "old\($0)", source: "demo", title: "Earlier task \($0)", state: .done).unreadCopy },
                                 defaultSource: "demo")
                    panel.refresh()
                    panel.activity.scroll(by: 60)
                }
                // The list fills on the turn after the panel opens.
                if state.hasPrefix("open-clear") {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                        if state == "open-clear" { panel.activity.hoverFirstClearable() }
                        else { panel.activity.clearFirstClearable() }
                    }
                }
                if state == "open-more" {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                        panel.activity.toggleMore()
                    }
                }
                if state == "open-end" {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { panel.activity.scroll(by: .greatestFiniteMagnitude) }
                }
                if state.hasPrefix("settings") { panel.showSettings(true) }
                if state == "settings-sources" { panel.settings.scrollToSources() }
                if state == "settings-notch" { panel.settings.show(.notch) }
                if state.hasPrefix("settings-notifications") {
                    if state.hasSuffix("-denied") { panel.settings.noticePermission = .denied }
                    if state.hasSuffix("-temporary") { panel.settings.noticePermission = .allowed(persistent: false) }
                    panel.settings.show(.notifications)
                }
                if state == "settings-activity" { panel.settings.show(.activity) }
                if state == "settings-hardware" { panel.settings.show(.hardware) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { typeDemoCommand(terminal) }
                // `feedback` and `feedback-settings`: the sheet over the panel's picture.
                if state.hasPrefix("feedback") {
                    if state == "feedback-settings" { panel.showSettings(true) }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { Feedback.send(from: panel) }
                }
                if state == "closed" {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { panel.close() }
                }
            } else {
                // `leds`, `hover` and `idle`: the launch morph, then whatever the store lights.
                panel.start()
                // `notice-done` and `notice-input`: the bubble under the notch for a demo chat.
                if state.hasPrefix("notice-"), let s = NSScreen.main {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                        let n = demoNotice(state == "notice-input" ? .input : .done)
                        panel.bubble.show(n, projectIcon: panel.projectIcon(n.item), under: NotchGeometry(screen: s).notch, holdFor: 10)
                    }
                }
                if state == "hover" || state == "glint", let s = NSScreen.main {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                        let g = NotchGeometry(screen: s)
                        panel.setHover(true, on: g)
                        // `glint`: the pointer behind the notch at `-GlintAt x,y`, fractions of
                        // the notch's width from the left and height from the top.
                        if state == "glint" { glint(panel, on: g) }
                    }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                if state.hasPrefix("feedback") {
                    let sheet = NSApp.windows.first { $0.identifier == Revision.windowIdentifier }
                    let ok = sheet.map { write(capture([$0], canvas: $0.frame), to: path) } ?? false
                    print(ok ? "wrote \(path)" : "capture failed")
                    exit(ok ? 0 : 1)
                }
                let canvas = canvasRect(for: panel, state: state)
                let ok = write(capture([panel.overlayWindow, panel.nsWindow, panel.bubble.nsWindow, panel.bubble.gooNSWindow], canvas: canvas), to: path)
                print(ok ? "wrote \(path)" : "capture failed")
                exit(ok ? 0 : 1)
            }
        }
    }

    private static func demoNotice(_ change: ChatNotice.Change) -> ChatNotice {
        let items = Demo.items(Date())
        return change == .input
            ? ChatNotice(item: items.first { $0.state == .needsInput && $0.ask != nil }!, change: .input)
            : ChatNotice(item: { var i = items[0]; i.state = .waiting; i.reason = nil; i.ask = nil; return i }(), change: .done)
    }

    /// `--state notification-<item id>`: the picture a standard notification carries for that demo
    /// item, as an ask when it asks and as a finished turn otherwise.
    static func notification(panel: PanelController, state: String, to path: String) {
        let id = state.dropFirst("notification-".count)
        guard let item = Demo.items(Date()).first(where: { $0.id == id }) else { print("no demo item \(id)"); exit(1) }
        let asks = item.state == .needsInput || item.state == .userAction
        NoticeArt.image(for: ChatNotice(item: item, change: asks ? .input : .done), projectIcon: panel.projectIcon(item)) { image in
            let ok = write(image, to: path)
            print(ok ? "wrote \(path)" : "render failed")
            exit(ok ? 0 : 1)
        }
    }

    static func record(panel: PanelController, store: ActivityStore, terminal: TerminalEngine, to dir: String, backdrop: String?) {
        showBackdrop(backdrop, under: panel.nsWindow)
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        // Room for the panel to grow by 160 by 80 points in the resize step.
        let canvas = canvasRect(for: panel, state: "open").insetBy(dx: -80, dy: -40).offsetBy(dx: 0, dy: -40)
        // Frames stay in memory until the end, so writing PNGs doesn't slow the capture.
        // Capturing a window takes longer than a frame, so the panel runs at a quarter speed and
        // each frame records when it was taken, in real-time seconds.
        let slow = 4.0
        panel.slowMotion = Float(slow)
        var frames: [(CGImage, Double)] = []
        let start = Date()
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { _ in
            if let img = capture([panel.overlayWindow, panel.nsWindow, panel.bubble.nsWindow, panel.bubble.gooNSWindow], canvas: canvas) {
                frames.append((img, Date().timeIntervalSince(start) / slow))
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        let now = Date()
        let items = Demo.items(now)
        func at(_ t: Double, _ f: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + t * slow, execute: f) }
        // The launch: the black morphs out from the hardware notch before anything is lit.
        at(0) { panel.start() }
        at(1.1) { store.upsert([items[0]], defaultSource: "demo") }
        at(1.7) { store.upsert([items[2]], defaultSource: "demo") }
        at(2.2) { store.upsert([items[1], items[3], items[4], items[5]], defaultSource: "demo") }
        // The panel opens and holds, so the list can be read, then grows from the bottom right
        // corner and back, staying centered under the notch.
        at(3.2) { panel.open(on: NSScreen.main) }
        at(3.8) { typeDemoCommand(terminal) }
        let size = PanelController.openSize
        for k in 1...8 {
            at(6.4 + Double(k) * 0.08) { panel.resize(to: NSSize(width: size.width + CGFloat(k) * 20, height: size.height + CGFloat(k) * 10)) }
        }
        at(7.3) { panel.resize(to: size) }
        at(8.4) { panel.close() }
        at(9.4) { store.upsert([ActivityItem(id: "1", source: "multiplexer", title: "Write the launch announcement", state: .done)], defaultSource: "demo") }
        at(9.9) { store.upsert([ActivityItem(id: "2", source: "claude-code", title: "Update the pricing page", state: .done), ActivityItem(id: "3", source: "ci", title: "Build the iPhone app", state: .done)], defaultSource: "demo") }
        // The rest finish too, leaving the closed shape with nothing lit.
        at(10.5) { store.upsert(items.map { var i = $0; i.state = .done; i.unread = false; return i }, defaultSource: "demo") }
        at(11.6) {
            timer.invalidate()
            // frames.txt is an ffmpeg concat list: ffmpeg -f concat -i frames.txt out.mp4
            var list = "ffconcat version 1.0\n"
            for (i, (img, t)) in frames.enumerated() {
                let name = String(format: "%04d.png", i)
                _ = write(img, to: (dir as NSString).appendingPathComponent(name))
                let next = i + 1 < frames.count ? frames[i + 1].1 : t + 1.0 / 30
                list += "file \(name)\nduration \(String(format: "%.4f", next - t))\n"
            }
            try? list.write(toFile: (dir as NSString).appendingPathComponent("frames.txt"), atomically: true, encoding: .utf8)
            print("wrote \(frames.count) frames to \(dir)")
            exit(0)
        }
    }

    /// Settings opened, its Notch page pushed and popped, then the list again: `--record <dir> --state settings`.
    static func recordSettings(panel: PanelController, to dir: String, backdrop: String?) {
        showBackdrop(backdrop, under: panel.nsWindow)
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let canvas = canvasRect(for: panel, state: "open")
        let slow = 4.0
        panel.slowMotion = Float(slow)
        var frames: [(CGImage, Double)] = []
        func at(_ t: Double, _ f: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + t * slow, execute: f) }
        let start = Date()
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { _ in
            if let img = capture([panel.overlayWindow, panel.nsWindow], canvas: canvas) {
                frames.append((img, Date().timeIntervalSince(start) / slow))
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        panel.start()
        at(1.0) { panel.open(on: NSScreen.main) }
        at(2.0) { panel.showSettings(true, animated: true) }
        at(3.0) { panel.settings.show(.notch, animated: true) }
        at(4.0) { panel.goBack() }
        at(5.0) { panel.goBack() }
        at(6.0) {
            timer.invalidate()
            var list = "ffconcat version 1.0\n"
            for (i, (img, t)) in frames.enumerated() {
                let name = String(format: "%04d.png", i)
                _ = write(img, to: (dir as NSString).appendingPathComponent(name))
                let next = i + 1 < frames.count ? frames[i + 1].1 : t + 1.0 / 30
                list += "file \(name)\nduration \(String(format: "%.4f", next - t))\n"
            }
            try? list.write(toFile: (dir as NSString).appendingPathComponent("frames.txt"), atomically: true, encoding: .utf8)
            print("wrote \(frames.count) frames to \(dir)")
            exit(0)
        }
    }

    /// The open panel's More line clicked, then clicked again: `--record <dir> --state more`.
    static func recordMore(panel: PanelController, to dir: String, backdrop: String?) {
        showBackdrop(backdrop, under: panel.nsWindow)
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let canvas = canvasRect(for: panel, state: "open")
        let slow = 4.0
        panel.slowMotion = Float(slow)
        var frames: [(CGImage, Double)] = []
        func at(_ t: Double, _ f: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + t * slow, execute: f) }
        let start = Date()
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { _ in
            if let img = capture([panel.overlayWindow, panel.nsWindow], canvas: canvas) {
                frames.append((img, Date().timeIntervalSince(start) / slow))
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        panel.start()
        at(1.0) { panel.open(on: NSScreen.main) }
        at(2.5) { panel.activity.toggleMore() }
        at(4.0) { panel.activity.toggleMore() }
        at(5.2) {
            timer.invalidate()
            var list = "ffconcat version 1.0\n"
            for (i, (img, t)) in frames.enumerated() {
                let name = String(format: "%04d.png", i)
                _ = write(img, to: (dir as NSString).appendingPathComponent(name))
                let next = i + 1 < frames.count ? frames[i + 1].1 : t + 1.0 / 30
                list += "file \(name)\nduration \(String(format: "%.4f", next - t))\n"
            }
            try? list.write(toFile: (dir as NSString).appendingPathComponent("frames.txt"), atomically: true, encoding: .utf8)
            print("wrote \(frames.count) frames to \(dir)")
            exit(0)
        }
    }

    /// A notice bubble dropping out of the closed notch, holding, and rising back in, at 30 frames
    /// a second of panel time: `--record <dir> --state notice-done`.
    static func recordNotice(panel: PanelController, store: ActivityStore, to dir: String, backdrop: String?) {
        showBackdrop(backdrop, under: panel.nsWindow)
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let canvas = canvasRect(for: panel, state: "notice-done")
        let slow = 4.0
        panel.slowMotion = Float(slow)
        panel.bubble.slowMotion = slow
        panel.start()
        var frames: [(CGImage, Double)] = []
        func at(_ t: Double, _ f: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + t * slow, execute: f) }
        var timer: Timer?
        at(1.0) {
            let begun = Date()
            let t = Timer(timeInterval: 1.0 / 30, repeats: true) { _ in
                if let img = capture([panel.overlayWindow, panel.nsWindow, panel.bubble.nsWindow, panel.bubble.gooNSWindow], canvas: canvas) {
                    frames.append((img, Date().timeIntervalSince(begun) / slow))
                }
            }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
        at(1.2) {
            guard let s = NSScreen.main else { return }
            let n = demoNotice(.done)
            panel.bubble.show(n, projectIcon: panel.projectIcon(n.item), under: NotchGeometry(screen: s).notch, holdFor: 1.5)
        }
        at(3.6) {
            timer?.invalidate()
            var list = "ffconcat version 1.0\n"
            for (i, (img, t)) in frames.enumerated() {
                let name = String(format: "%04d.png", i)
                _ = write(img, to: (dir as NSString).appendingPathComponent(name))
                let next = i + 1 < frames.count ? frames[i + 1].1 : t + 1.0 / 30
                list += "file \(name)\nduration \(String(format: "%.4f", next - t))\n"
            }
            try? list.write(toFile: (dir as NSString).appendingPathComponent("frames.txt"), atomically: true, encoding: .utf8)
            print("wrote \(frames.count) frames to \(dir)")
            exit(0)
        }
    }

    /// Two periods of the LED clock under the closed notch, at 30 frames a second of panel time.
    static func recordLEDs(panel: PanelController, to dir: String, backdrop: String?) {
        showBackdrop(backdrop, under: panel.nsWindow)
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let canvas = canvasRect(for: panel, state: "leds")
        let slow = 4.0
        panel.slowMotion = Float(slow)
        panel.start()
        var frames: [(CGImage, Double)] = []
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5 * slow) {
            let start = Date()
            let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { _ in
                if let img = capture([panel.overlayWindow, panel.nsWindow], canvas: canvas) {
                    frames.append((img, Date().timeIntervalSince(start) / slow))
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            DispatchQueue.main.asyncAfter(deadline: .now() + LEDWave.period * slow) {
                timer.invalidate()
                var list = "ffconcat version 1.0\n"
                for (i, (img, t)) in frames.enumerated() {
                    let name = String(format: "%04d.png", i)
                    _ = write(img, to: (dir as NSString).appendingPathComponent(name))
                    let next = i + 1 < frames.count ? frames[i + 1].1 : t + 1.0 / 30
                    list += "file \(name)\nduration \(String(format: "%.4f", next - t))\n"
                }
                try? list.write(toFile: (dir as NSString).appendingPathComponent("frames.txt"), atomically: true, encoding: .utf8)
                print("wrote \(frames.count) frames to \(dir)")
                exit(0)
            }
        }
    }

    /// Puts the pointer's light behind the notch at `-GlintAt x,y`, fractions of the notch's
    /// width from the left and height from the top, default `0.2,0.75`.
    private static func glint(_ panel: PanelController, on g: NotchGeometry) {
        let f = (UserDefaults.standard.string(forKey: "GlintAt") ?? "0.2,0.75")
            .split(separator: ",").compactMap { Double($0) }.map { CGFloat($0) }
        let fx = f.first ?? 0.2, fy = f.count > 1 ? f[1] : 0.75
        let n = g.notch
        panel.glint(at: NSPoint(x: n.minX + n.width * fx, y: n.maxY - n.height * fy))
    }

    private static func typeDemoCommand(_ terminal: TerminalEngine) {
        terminal.send("clear; printf 'Visor on %s\\n' \"$(sw_vers -productVersion)\"; ls -1 ~/Code | head -6\r")
    }

    /// The part of the screen a picture shows: the open panel's frame plus a margin, or less for the LEDs.
    private static func canvasRect(for panel: PanelController, state: String) -> NSRect {
        guard let screen = NSScreen.main else { return .zero }
        let g = NotchGeometry(screen: screen)
        if ["leds", "closed", "hover", "glint", "idle"].contains(state) || state.hasPrefix("notice-") {
            // Wide enough for the edge line out to the open panel's sides.
            return NSRect(x: g.notch.midX - 240, y: g.notch.maxY - 120, width: 480, height: 120)
        }
        let f = g.openFrame(preferred: PanelController.openSize)
        return NSRect(x: f.minX - 40, y: f.minY - 40, width: f.width + 80, height: f.height + 40)
    }

    /// The open panel as the window server draws it, without the space around it or the desktop.
    static func panelPicture(_ panel: PanelController) -> CGImage? {
        capture([panel.overlayWindow, panel.nsWindow], canvas: panel.nsWindow.frame)
    }

    private static var backdropWindow: NSWindow?

    /// A window filling the main screen with `path`, aspect-filled like the desktop, just below the panel.
    private static func showBackdrop(_ path: String?, under panel: NSWindow) {
        guard let path, let img = NSImage(contentsOfFile: path), let screen = NSScreen.main else { return }
        let w = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        w.level = NSWindow.Level(rawValue: panel.level.rawValue - 1)
        w.isReleasedWhenClosed = false
        let view = NSImageView(frame: NSRect(origin: .zero, size: screen.frame.size))
        view.image = img
        view.imageScaling = .scaleAxesIndependently
        let s = max(screen.frame.width / img.size.width, screen.frame.height / img.size.height)
        let size = NSSize(width: img.size.width * s, height: img.size.height * s)
        view.frame = NSRect(x: (screen.frame.width - size.width) / 2, y: (screen.frame.height - size.height) / 2,
                            width: size.width, height: size.height)
        let bar = NSView(frame: NSRect(x: 0, y: screen.visibleFrame.maxY - screen.frame.minY, width: screen.frame.width,
                                       height: screen.frame.maxY - screen.visibleFrame.maxY))
        bar.wantsLayer = true
        bar.layer?.backgroundColor = NSColor(white: 0, alpha: 0.18).cgColor
        let root = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        root.addSubview(view)
        root.addSubview(bar)
        w.contentView = root
        w.setFrame(screen.frame, display: true)
        w.orderFrontRegardless()
        backdropWindow = w
    }

    /// The panel's windows (front first) and the backdrop, as the window server composites them,
    /// over `canvas` (screen coordinates).
    private static func capture(_ windows: [NSWindow], canvas: NSRect) -> CGImage? {
        typealias Fn = @convention(c) (CGRect, CFArray, UInt32) -> Unmanaged<CGImage>?
        guard let lib = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_NOW),
              let sym = dlsym(lib, "CGWindowListCreateImageFromArray"),
              let primary = NSScreen.screens.first else { return nil }
        let fn = unsafeBitCast(sym, to: Fn.self)
        var ids: [UInt32] = []
        for w in windows where w.isVisible { ids.append(UInt32(truncatingIfNeeded: w.windowNumber)) }
        if let b = backdropWindow { ids.append(UInt32(truncatingIfNeeded: b.windowNumber)) }
        guard !ids.isEmpty else { return nil }
        // The array holds the window IDs themselves in its pointer slots, not CFNumbers.
        var slots: [UnsafeRawPointer?] = ids.map { UnsafeRawPointer(bitPattern: UInt($0)) }
        guard let array = CFArrayCreate(nil, &slots, slots.count, nil) else { return nil }
        // Window server coordinates put the origin at the top left of the primary screen.
        let rect = CGRect(x: canvas.minX, y: primary.frame.maxY - canvas.maxY, width: canvas.width, height: canvas.height)
        return fn(rect, array, 1 | 8)?.takeRetainedValue()  // ignore framing, best resolution
    }

    private static func write(_ img: CGImage?, to path: String) -> Bool {
        guard let img, let data = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]) else { return false }
        return (try? data.write(to: URL(fileURLWithPath: path))) != nil
    }
}

private extension ActivityItem {
    /// The item with something new to read.
    var unreadCopy: ActivityItem { var i = self; i.unread = true; return i }
}
