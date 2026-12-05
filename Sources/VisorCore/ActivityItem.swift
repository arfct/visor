import Foundation

/// One unit of work Visor shows: an agent turn, a build, a job.
/// Sources produce these; the store merges them by `source` and `id`.
public struct ActivityItem: Codable, Equatable, Sendable {
    /// Working (`running`), needs input (`waiting`), idle, idle with something new to read
    /// (`unread`), and error (`failed`). `done` is read as `unread`: a finished turn is new until
    /// it's read.
    public enum State: String, Codable, Sendable, CaseIterable {
        case running, waiting, idle, unread, failed

        public init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            guard let s = State(rawValue: raw == "done" ? "unread" : raw) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "unknown state \(raw)"))
            }
            self = s
        }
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
    /// The LED's color as a hex string (`#RGB`, `#RRGGBB` or `#RRGGBBAA`, `#` optional). When
    /// absent or unreadable, the LED takes the state's color.
    public var color: String?
    /// An image for the row: an https or file URL, or a path resolved against the source's URL.
    /// An SVG draws as a template, in the row's text color.
    public var icon: String?
    /// The machine the work runs on. Absent means this Mac; the list puts this Mac's items first.
    public var host: String?
    public var updatedAt: Date

    public init(id: String, source: String, title: String, detail: String? = nil, project: String? = nil,
                state: State, progress: Double? = nil, url: String? = nil, webURL: String? = nil,
                color: String? = nil, icon: String? = nil, host: String? = nil, updatedAt: Date = Date()) {
        self.id = id; self.source = source; self.title = title; self.detail = detail
        self.project = project; self.state = state; self.progress = progress
        self.url = url; self.webURL = webURL; self.color = color; self.icon = icon; self.host = host; self.updatedAt = updatedAt
    }

    public var key: String { "\(source)/\(id)" }

    /// Whether the item runs on the Mac named by `names` (lowercased short host names): it names
    /// no host, or one of them. A host is compared by its first label, so `Hg.local` is `hg`.
    public func isLocal(to names: Set<String>) -> Bool {
        guard let host, !host.isEmpty else { return true }
        return names.contains(Self.shortName(host))
    }

    public static func shortName(_ host: String) -> String {
        String(host.lowercased().split(separator: ".").first ?? "")
    }

    enum CodingKeys: String, CodingKey {
        case id, source, title, detail, project, state, progress, url, webURL = "web_url", color, icon, host, updatedAt = "updated_at"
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
        color = try c.decodeIfPresent(String.self, forKey: .color)
        icon = try c.decodeIfPresent(String.self, forKey: .icon)
        host = try c.decodeIfPresent(String.self, forKey: .host)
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

/// A color written as hex: `#RGB`, `#RRGGBB` or `#RRGGBBAA`, with or without the `#`.
/// Components are 0...1.
public struct HexColor: Equatable, Sendable {
    public var red: Double, green: Double, blue: Double, alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red; self.green = green; self.blue = blue; self.alpha = alpha
    }

    public init?(_ text: String) {
        var hex = text.trimmingCharacters(in: .whitespaces)
        if hex.hasPrefix("#") { hex.removeFirst() }
        guard hex.allSatisfy(\.isHexDigit) else { return nil }
        if hex.count == 3 { hex = hex.map { "\($0)\($0)" }.joined() }
        guard hex.count == 6 || hex.count == 8, let v = UInt64(hex, radix: 16) else { return nil }
        let n = hex.count == 8 ? v : v << 8 | 0xff
        func byte(_ shift: UInt64) -> Double { Double((n >> shift) & 0xff) / 255 }
        self.init(red: byte(24), green: byte(16), blue: byte(8), alpha: byte(0))
    }
}
