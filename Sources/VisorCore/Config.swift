import Foundation

/// `~/.config/visor/config.json`. Every field is optional; a missing file means defaults.
public struct VisorConfig: Codable, Equatable, Sendable {
    public struct Listen: Codable, Equatable, Sendable {
        /// Address the push API binds to. `127.0.0.1` keeps it on this Mac; a tailnet address exposes it as a webhook.
        public var host: String = "127.0.0.1"
        public var port: UInt16 = 7531
        /// When set, every request needs `Authorization: Bearer <token>`.
        public var token: String?
        public init() {}
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            host = try c.decodeIfPresent(String.self, forKey: .host) ?? "127.0.0.1"
            port = try c.decodeIfPresent(UInt16.self, forKey: .port) ?? 7531
            token = try c.decodeIfPresent(String.self, forKey: .token)
        }
    }

    public struct Source: Codable, Equatable, Sendable {
        /// `poll`: Visor fetches `url` every `interval` seconds and reads it in whichever format
        /// parses it, trying `format` first when it's set.
        public var id: String
        public var kind: String = "poll"
        public var url: String
        public var format: String?
        public var interval: Double = 5
        /// Extra request headers, for sources that need a key.
        public var headers: [String: String]?
        public var enabled: Bool = true

        public init(id: String, url: String, format: String? = nil, interval: Double = 5) {
            self.id = id; self.url = url; self.format = format; self.interval = interval
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "poll"
            url = try c.decode(String.self, forKey: .url)
            format = try c.decodeIfPresent(String.self, forKey: .format)
            interval = max(1, try c.decodeIfPresent(Double.self, forKey: .interval) ?? 5)
            headers = try c.decodeIfPresent([String: String].self, forKey: .headers)
            enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        }
    }

    public var listen = Listen()
    public var sources: [Source]

    public init(listen: Listen = Listen(), sources: [Source]) { self.listen = listen; self.sources = sources }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        listen = try c.decodeIfPresent(Listen.self, forKey: .listen) ?? Listen()
        sources = try c.decodeIfPresent([Source].self, forKey: .sources) ?? []
    }

    /// Used when there is no config file: no sources, only the push API. Sources are added in
    /// Settings or in the file.
    public static let defaults = VisorConfig(sources: [])

    public static var defaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/visor/config.json")
    }

    public static func load(from url: URL = defaultURL) throws -> VisorConfig {
        guard FileManager.default.fileExists(atPath: url.path) else { return defaults }
        return try JSONDecoder().decode(VisorConfig.self, from: Data(contentsOf: url))
    }

    /// Writes the config, creating its folder. Settings uses this when sources change.
    public func save(to url: URL = defaultURL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try e.encode(self).write(to: url, options: .atomic)
    }
}
