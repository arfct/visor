import CryptoKit
import Foundation
import VisorCore

/// Settings and the last board, in the app group, so the app and its widget read the same ones.
enum Prefs {
    static let group = "group.com.artifact.visor"
    static let defaultServer = "https://mux.blue-sun.ts.net"
    static var defaults: UserDefaults { UserDefaults(suiteName: group) ?? .standard }

    static var server: String {
        get { defaults.string(forKey: "server") ?? defaultServer }
        set { defaults.set(newValue, forKey: "server") }
    }
    /// The person whose items are shown, by directory id; nil shows everyone's.
    static var person: String? {
        get { defaults.string(forKey: "person") }
        set { defaults.set(newValue, forKey: "person") }
    }
    /// Whether someone has chosen whose items the server shows, everyone's included.
    static var personAsked: Bool {
        get { flag("personAsked", false) }
        set { defaults.set(newValue, forKey: "personAsked") }
    }
    static var sort: ActivitySort {
        get { defaults.string(forKey: "sort").flatMap(ActivitySort.init) ?? .status }
        set { defaults.set(newValue.rawValue, forKey: "sort") }
    }
    static func flag(_ key: String, _ fallback: Bool) -> Bool { defaults.object(forKey: key) as? Bool ?? fallback }
    static var showBackground: Bool { flag("showBackground", false) }
    static var showCI: Bool { flag("showCI", false) }
    static var liveActivity: Bool { flag("liveActivity", true) }
    static var filter: ActivityFilter {
        ActivityFilter(showCI: showCI, showBackground: showBackground, person: person)
    }

    static func source() -> VisorConfig.Source { .activity(id: "server", url: server) }
    static var serverHost: String { URL(string: server)?.host ?? server }

    /// The widget's push token, which only the widget extension is given.
    static var widgetToken: String? {
        get { defaults.string(forKey: "widgetToken") }
        set { defaults.set(newValue, forKey: "widgetToken") }
    }

    /// The board as last seen, for a widget that can't reach the server.
    static var board: Board? {
        get { defaults.data(forKey: "board").flatMap { try? JSONDecoder().decode(Board.self, from: $0) } }
        set { defaults.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: "board") }
    }
}

/// What the widget draws: the summary and the first rows, with private items' words hidden.
struct Board: Codable, Equatable {
    struct Row: Codable, Equatable, Identifiable {
        var id: String
        var title: String
        var line: String
        var light: String?
        /// How the light beats, a `StateLook.LED.name`.
        var beat: String?
        var tone: String
        var symbol: String?
        /// The icon's name in `IconFiles`, and whether it takes a tint.
        var icon: String?
        var template: Bool
        /// The template's own color; nil takes the text's.
        var tint: String?
        /// The title's leading emoji, drawn in place of a missing icon and gone from the title.
        var emoji: String?
        /// Where a tap goes. Nil for a private row, whose tap opens the board: it must be revealed
        /// there first (2.7).
        var url: String?
        var web: String?

        var led: StateLook.LED { light == nil ? .none : beat.flatMap(StateLook.LED.init(name:)) ?? .steady(brightness: 1) }

        /// The widget's link for this row.
        var link: URL? { url == nil && web == nil ? URL(string: "visor://open") : PhoneLink.item(id) }
    }
    var summary: BoardSummary
    var rows: [Row]
    var at: Date
    /// Demo items: the widget must not replace them with the server's.
    var demo = false

    static let maxRows = 8

    init(_ items: [ActivityItem], directory: ActivityDirectory, at: Date = Date(), demo: Bool = false) {
        summary = BoardSummary(items)
        // The most urgent first, then the rest in the list's order.
        let lit = BoardSummary.urgent(items.filter { StateLook($0).led.isLit })
        let keys = Set(lit.map(\.key))
        rows = (lit + items.filter { !keys.contains($0.key) }).prefix(Self.maxRows).map { item in
            let look = StateLook(item)
            let icon = RowIcon.of(item, directory: directory)
            let line = [item.project, BoardSummary.line(item) ?? item.state.rawValue].compactMap { $0 }.joined(separator: " · ")
            var tint: String?
            if case .hex(let h)? = icon?.tint(for: item) { tint = h }
            let emoji = icon == nil && !item.isPrivate ? RowText.prefixEmoji(item.title) : nil
            return Row(id: item.key, title: item.isPrivate ? RowText.privateTitle : emoji?.rest ?? item.title, line: line,
                       light: look.led.isLit ? look.ledTone.rawValue : nil, beat: look.led.name, tone: look.rowTone.rawValue,
                       symbol: look.symbol, icon: icon.map(\.file), template: icon?.templateFromURL ?? true,
                       tint: tint, emoji: emoji.map { String($0.emoji) },
                       url: item.isPrivate ? nil : item.url, web: item.isPrivate ? nil : item.webURL)
        }
        self.at = at; self.demo = demo
    }
}

/// Which icon a row draws: its own, else its agent's mark, else its project's (the Mac's
/// `ItemIconView` order).
enum RowIcon {
    static func of(_ item: ActivityItem, directory: ActivityDirectory) -> ActivityIcon? {
        if let i = item.icon { return i }
        if let m = AgentMark.match(item.source) { return mark(m) }
        guard let p = item.project.flatMap({ directory.projects[$0] }) else { return nil }
        if let i = p.icon { return i }
        return p.symbol.map { ActivityIcon(url: $0.url, template: true, color: $0.color ?? p.color) }
    }

    static func mark(_ m: AgentMark) -> ActivityIcon {
        ActivityIcon(url: "data:image/svg+xml;base64," + Data(m.svg.utf8).base64EncodedString(), template: true)
    }
}

extension ActivityIcon {
    /// The drawn icon's file name: a hash of its URL.
    var file: String { SHA256.hash(data: Data(url.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined() + ".png" }
}

/// Icons drawn by the app, as PNGs in the app group, where the widget finds them.
enum IconFiles {
    static let folder: URL? = {
        guard let u = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Prefs.group)?
            .appendingPathComponent("Library/Caches/icons", isDirectory: true) else { return nil }
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    static func url(_ name: String) -> URL? { folder?.appendingPathComponent(name) }
}
