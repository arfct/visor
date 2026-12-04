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
            var last_activity: Double?
        }
        var hosts: [Host]
    }

    public func items(from data: Data) throws -> [ActivityItem] {
        let fleet = try JSONDecoder().decode(Fleet.self, from: data)
        var out: [ActivityItem] = []
        for host in fleet.hosts where host.ok != false {
            for a in host.snapshot?.agents ?? [] {
                let state = Self.state(a.state)
                // Scheduled jobs between runs are noise; show them only while they run.
                if a.kind == "cron" && state != .running { continue }
                out.append(ActivityItem(
                    id: "\(host.name)/\(a.id)",
                    source: "",
                    title: Self.clean(a.title) ?? a.id,
                    detail: Self.clean(a.detail),
                    project: Self.clean(a.project),
                    state: state,
                    url: a.app_link ?? a.link,
                    webURL: a.link,
                    updatedAt: a.last_activity.map { Date(timeIntervalSince1970: $0) } ?? Date()
                ))
            }
        }
        return out
    }

    static func state(_ s: String?) -> ActivityItem.State {
        switch s?.lowercased() {
        case "working", "running", "busy": return .running
        case "waiting", "blocked", "asking": return .waiting
        case "ended", "done", "finished": return .done
        case "error", "failed", "crashed": return .failed
        default: return .idle
        }
    }

    static func clean(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }
}
