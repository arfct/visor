import AppKit
import VisorCore

/// Handles `visor://` links (docs/protocol.md 5.10). A page can open a link without the user
/// asking, so `add` only asks: an alert shows the name, URL and kind, and the source is added
/// (through Settings, so it is saved and started like one added by hand) only on Add.
final class LinkHandler: NSObject {
    private let settings: SettingsView
    private let openPanel: () -> Void
    private var asking = false

    init(settings: SettingsView, openPanel: @escaping () -> Void) {
        self.settings = settings
        self.openPanel = openPanel
    }

    func handle(_ link: String) {
        NSLog("Visor: link %@", String(AddLink.redacted(link).prefix(300)))
        let action: AddLink.Action
        do { action = try AddLink.parse(link, existing: settings.currentSources()) } catch {
            refuse(link, error)
            return
        }
        switch action {
        case .open: openPanel()
        case .add(let p): propose(p)
        }
    }

    private func refuse(_ link: String, _ error: Error) {
        guard !asking else { return }
        let a = NSAlert()
        a.messageText = "Visor can't use this link"
        a.informativeText = "\(error)\n\n\(AddLink.redacted(link).prefix(300))"
        a.alertStyle = .warning
        run(a)
    }

    private func propose(_ p: AddLink.Proposal) {
        // One question at a time: a page that opens the link repeatedly gets one alert.
        guard !asking else { return }
        asking = true
        Task { @MainActor in
            let d = p.source.kind == "activity" ? await AddLink.describe(p.source.url) : nil
            self.asking = false
            self.ask(p, descriptor: d)
        }
    }

    private func ask(_ p: AddLink.Proposal, descriptor d: AddLink.Descriptor?) {
        let a = NSAlert()
        let kinds = ["activity": "activity server", "poll": "polled URL", "paseo": "Paseo daemon"]
        var lines = ["Name: \(p.name)", "URL: \(p.source.redactedURL)", "Kind: \(kinds[p.source.kind] ?? p.source.kind)"]
        if let m = p.maskedPassword {
            let host = URL(string: p.source.url)?.host ?? "this host"
            lines.append("Password: \(m) (sent only to \(host))")
        }
        if p.source.kind == "activity" {
            if let d {
                let who = [d.name, d.originID.map { "(\($0))" }].compactMap { $0 }.joined(separator: " ")
                lines.append("Server: answers as \(who.isEmpty ? "an activity server" : who)")
            } else {
                lines.append("Server: didn't answer at /.well-known/activity. You can add it anyway; Visor keeps trying.")
            }
        }
        if let i = p.existing {
            let src = settings.currentSources()[i]
            if src.enabled {
                a.messageText = "“\(src.id)” is already in Visor"
                a.informativeText = lines.joined(separator: "\n")
                run(a)
                return
            }
            a.messageText = "“\(src.id)” is in Visor but switched off"
            a.informativeText = lines.joined(separator: "\n") + "\n\nA web page asked Visor to show it. Turn it on?"
            a.addButton(withTitle: "Turn On")
            a.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
            guard run(a) == .alertFirstButtonReturn else { return }
            settings.changeConfig { c in
                if let j = c.sources.firstIndex(where: { $0.id == src.id }) { c.sources[j].enabled = true }
            }
            return
        }
        a.messageText = "Add “\(p.name)” to Visor?"
        a.informativeText = lines.joined(separator: "\n")
            + "\n\nA web page asked to add this source. Add it only if you trust the site."
        a.addButton(withTitle: "Add")
        a.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        guard run(a) == .alertFirstButtonReturn else {
            NSLog("Visor: link cancelled %@", p.source.redactedURL)
            return
        }
        let saved = settings.changeConfig { c in
            // Recheck against the file as it is now, in case it changed while the alert was up.
            if c.sources.contains(where: { $0.kind == p.source.kind && AddLink.sameURL($0.url, p.source.url) }) { return }
            var s = p.source
            if c.sources.contains(where: { $0.id.lowercased() == s.id }) { s.id += "-\(c.sources.count + 1)" }
            c.sources.append(s)
        }
        guard saved else { return }
        NSLog("Visor: link added %@ %@", p.source.id, p.source.redactedURL)
    }

    @discardableResult
    private func run(_ a: NSAlert) -> NSApplication.ModalResponse {
        if a.buttons.isEmpty { a.addButton(withTitle: "OK") }
        asking = true
        defer { asking = false }
        NSApp.activate(ignoringOtherApps: true)
        a.window.level = .floating
        return a.runModal()
    }
}
