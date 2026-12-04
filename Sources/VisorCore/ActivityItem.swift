import Foundation

/// One unit of work Visor shows: an agent turn, a build, a job.
/// Sources produce these; the store merges them by `source` and `id`.
public struct ActivityItem: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable, CaseIterable {
        case running, waiting, idle, done, failed
    }

    public var id: String
    /// The source that produced the item. Set by the store for pushed items when absent.
    public var source: String
    public var title: String
    public var detail: String?
    public var project: String?
    public var state: State
    /// 0...1 when the source knows it.
    public var progress: Double?
    /// Opened when the item is clicked: an app deep link, https URL, or file URL.
    public var url: String?
    /// Fallback when `url` can't be opened (an app link with the app missing).
    public var webURL: String?
    public var updatedAt: Date

    public init(id: String, source: String, title: String, detail: String? = nil, project: String? = nil,
                state: State, progress: Double? = nil, url: String? = nil, webURL: String? = nil,
                updatedAt: Date = Date()) {
        self.id = id; self.source = source; self.title = title; self.detail = detail
        self.project = project; self.state = state; self.progress = progress
        self.url = url; self.webURL = webURL; self.updatedAt = updatedAt
    }

    public var key: String { "\(source)/\(id)" }

    enum CodingKeys: String, CodingKey {
        case id, source, title, detail, project, state, progress, url, webURL = "web_url", updatedAt = "updated_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        source = try c.decodeIfPresent(String.self, forKey: .source) ?? ""
        title = try c.decode(String.self, forKey: .title)
        detail = try c.decodeIfPresent(String.self, forKey: .detail)
        project = try c.decodeIfPresent(String.self, forKey: .project)
        state = try c.decodeIfPresent(State.self, forKey: .state) ?? .running
        progress = try c.decodeIfPresent(Double.self, forKey: .progress)
        url = try c.decodeIfPresent(String.self, forKey: .url)
        webURL = try c.decodeIfPresent(String.self, forKey: .webURL)
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }
}

public enum VisorJSON {
    public static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { dec in
            let c = try dec.singleValueContainer()
            if let n = try? c.decode(Double.self) { return Date(timeIntervalSince1970: n) }
            let s = try c.decode(String.self)
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let d = f.date(from: s) { return d }
            f.formatOptions = [.withInternetDateTime]
            if let d = f.date(from: s) { return d }
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "date must be epoch seconds or ISO 8601")
        }
        return d
    }()

    public static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        return e
    }()

    /// Accepts one item, an array of items, or `{"items": [...]}`.
    public static func decodeItems(_ data: Data) throws -> [ActivityItem] {
        if let one = try? decoder.decode(ActivityItem.self, from: data) { return [one] }
        if let many = try? decoder.decode([ActivityItem].self, from: data) { return many }
        struct Wrapped: Decodable { var items: [ActivityItem] }
        return try decoder.decode(Wrapped.self, from: data).items
    }
}
