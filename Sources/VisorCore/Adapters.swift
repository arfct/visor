import Foundation

/// Turns a source's response body into activity items.
/// To support a new format, add a type here and list it in `ActivityAdapters.all`.
public protocol ActivityAdapter: Sendable {
    static var format: String { get }
    func items(from data: Data) throws -> [ActivityItem]
}

public enum ActivityAdapters {
    public static let all: [String: any ActivityAdapter] = [
        VisorAdapter.format: VisorAdapter(),
        MultiplexerAdapter.format: MultiplexerAdapter(),
    ]

    public static func named(_ format: String) -> (any ActivityAdapter)? { all[format] }

    /// Reads `data` with whichever format parses it, trying `preferred` first, then the board's
    /// format (it needs a `hosts` list, so it can't misread Visor's own), then Visor's. Returns
    /// the format that worked; throws the preferred format's error when none does.
    public static func items(from data: Data, preferred: String? = nil) throws -> (items: [ActivityItem], format: String) {
        var order = [MultiplexerAdapter.format, VisorAdapter.format]
        for f in all.keys.sorted() where !order.contains(f) { order.append(f) }
        if let preferred, all[preferred] != nil { order.removeAll { $0 == preferred }; order.insert(preferred, at: 0) }
        var first: Error?
        for f in order {
            do { return (try all[f]!.items(from: data), f) } catch { if first == nil { first = error } }
        }
        throw first!
    }
}

/// Visor's own format: one item, an array, or `{"items": [...]}`. See README.
public struct VisorAdapter: ActivityAdapter {
    public static let format = "visor"
    public init() {}
    public func items(from data: Data) throws -> [ActivityItem] { try VisorJSON.decodeItems(data) }
}

/// The multiplexer board's `GET /api/fleet` (arfct/multiplexer, schema 1).
public struct MultiplexerAdapter: ActivityAdapter {
    public static let format = "multiplexer"
    public init() {}

    struct Fleet: Decodable {
        struct Host: Decodable {
            var name: String
            var ok: Bool?
            var snapshot: Snapshot?
        }
        struct Snapshot: Decodable { var agents: [Agent]? }
        struct Agent: Decodable {
            var id: String
            var kind: String?
            var state: String?
            var title: String?
            var detail: String?
            var project: String?
            var platform: String?
            var link: String?
            var app_link: String?
            /// Set when the board points `link` at a wrap post; the conversation's own thread.
            var thread_link: String?
            var last_activity: Double?
        }
        struct Project: Decodable {
            /// The app's icon, as a path on the board (`icon/<repo>`), when the repo has one.
            var icon: String?
            /// The project's line-drawn symbol, as a path on the board.
            var symbol: String?
        }
        var hosts: [Host]
        var projects: [String: Project]?
    }

    public func items(from data: Data) throws -> [ActivityItem] {
        let fleet = try JSONDecoder().decode(Fleet.self, from: data)
        var out: [ActivityItem] = []
        for host in fleet.hosts where host.ok != false {
            for a in host.snapshot?.agents ?? [] {
                let state = Self.state(a.state)
                // An item opens its conversation in Discord or Slack, even after it was wrapped.
                let thread = a.thread_link.map { (app: Self.appLink($0), web: Optional($0)) } ?? (app: a.app_link, web: a.link)
                // Scheduled jobs between runs are noise; show them only while they run.
                if a.kind == "cron" && state != .running { continue }
                var item = ActivityItem(
                    id: a.id,
                    source: "",
                    title: Self.clean(a.title) ?? a.id,
                    detail: Self.clean(a.detail),
                    project: Self.clean(a.project),
                    state: state,
                    url: thread.app ?? thread.web,
                    webURL: thread.web,
                    updatedAt: a.last_activity.map { Date(timeIntervalSince1970: $0) } ?? Date(),
                    origin: OriginID.sanitize(host.name)
                )
                item.icon = Self.icon(fleet.projects?[a.project ?? ""])
                out.append(item)
            }
        }
        return out
    }

    /// Table 3.1, with the aliases of 3.2; anything unknown is idle.
    static func state(_ s: String?) -> ActivityItem.State { ActivityItem.State(parsing: s ?? "") }

    /// The project's app icon (real), or its line symbol (template) when it has none, as a path
    /// from the board's root.
    static func icon(_ p: Fleet.Project?) -> ActivityIcon? {
        let root = { (path: String) in path.contains("://") || path.hasPrefix("/") ? path : "/" + path }
        if let i = clean(p?.icon) { return ActivityIcon(url: root(i), template: false) }
        if let s = clean(p?.symbol) { return ActivityIcon(url: root(s), template: true) }
        return nil
    }

    /// The Discord app's link for a Discord web link; nil for anything else.
    static func appLink(_ web: String) -> String? {
        let prefix = "https://discord.com/channels/"
        return web.hasPrefix(prefix) ? "discord://-/channels/" + web.dropFirst(prefix.count) : nil
    }

    static func clean(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }
}
