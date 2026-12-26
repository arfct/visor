import Foundation
import Network

/// `~/.config/visor/config.json` (protocol section 8). Every field is optional; a missing file
/// means defaults. A version 1 file (no `version`) loads unchanged.
public struct VisorConfig: Codable, Equatable, Sendable {
    public struct Listen: Codable, Equatable, Sendable {
        /// Address the push API binds to. `127.0.0.1` keeps it on this Mac; a tailnet address exposes it as a webhook.
        public var host: String = "127.0.0.1"
        public var port: UInt16 = 7531
        /// When set, every request needs `Authorization: Bearer <token>`.
        public var token: String?
        /// Serve the remote protocol (section 5) on the same listener.
        public var serve: Bool = true
        /// Extra names accepted in the `Host` header (5.7), for a name this Mac is reached by.
        public var hosts: [String] = []

        /// Whether `host` is reachable from outside this Mac and the tailnet while no token is set.
        /// Visor doesn't listen then (protocol 5.7). A name other than `localhost` counts as outside,
        /// because what it resolves to can change.
        public var lacksToken: Bool {
            (token ?? "").trimmingCharacters(in: .whitespaces).isEmpty && !Self.isLoopbackOrTailnet(host)
        }

        /// Loopback, or Tailscale's ranges: `100.64.0.0/10` and `fd7a:115c:a1e0::/48`.
        static func isLoopbackOrTailnet(_ host: String) -> Bool {
            if host.lowercased() == "localhost" { return true }
            if let v4 = IPv4Address(host) {
                let b = [UInt8](v4.rawValue)
                return b[0] == 127 || (b[0] == 100 && b[1] & 0xC0 == 64)
            }
            if let v6 = IPv6Address(host) {
                let b = [UInt8](v6.rawValue)
                return v6 == .loopback || b.starts(with: [0xFD, 0x7A, 0x11, 0x5C, 0xA1, 0xE0])
            }
            return false
        }

        public init() {}
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            host = try c.decodeIfPresent(String.self, forKey: .host) ?? "127.0.0.1"
            port = try c.decodeIfPresent(UInt16.self, forKey: .port) ?? 7531
            token = try c.decodeIfPresent(String.self, forKey: .token)
            serve = try c.decodeIfPresent(Bool.self, forKey: .serve) ?? true
            hosts = try c.decodeIfPresent([String].self, forKey: .hosts) ?? []
        }
    }

    public struct Origin: Codable, Equatable, Sendable {
        public var id: String?
        public var name: String?
        public init(id: String? = nil, name: String? = nil) { self.id = id; self.name = name }
    }

    public struct Discover: Codable, Equatable, Sendable {
        public var loopback: [UInt16] = [8920]
        public var tailscale = true
        public var rendezvous = "mux"
        public var tailscalePeers = false
        public init() {}
        enum CodingKeys: String, CodingKey { case loopback, tailscale, rendezvous, tailscalePeers = "tailscale_peers" }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            loopback = try c.decodeIfPresent([UInt16].self, forKey: .loopback) ?? [8920]
            tailscale = try c.decodeIfPresent(Bool.self, forKey: .tailscale) ?? true
            rendezvous = try c.decodeIfPresent(String.self, forKey: .rendezvous) ?? "mux"
            tailscalePeers = try c.decodeIfPresent(Bool.self, forKey: .tailscalePeers) ?? false
        }
    }

    /// `providers`: `auto`, `disabled`, and per-provider options keyed by provider id.
    public struct Providers: Codable, Equatable, Sendable {
        public var auto = true
        public var disabled: [String] = []
        public var options: [String: [String: JSONValue]] = [:]
        public init() {}

        struct Key: CodingKey {
            var stringValue: String
            var intValue: Int? { nil }
            init(stringValue: String) { self.stringValue = stringValue }
            init?(intValue: Int) { nil }
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Key.self)
            for k in c.allKeys {
                switch k.stringValue {
                case "auto": auto = (try? c.decode(Bool.self, forKey: k)) ?? true
                case "disabled": disabled = (try? c.decode([String].self, forKey: k)) ?? []
                default: options[k.stringValue] = try? c.decode([String: JSONValue].self, forKey: k)
                }
            }
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: Key.self)
            try c.encode(auto, forKey: Key(stringValue: "auto"))
            try c.encode(disabled, forKey: Key(stringValue: "disabled"))
            for (k, v) in options { try c.encode(v, forKey: Key(stringValue: k)) }
        }

        public func enabled(_ id: String) -> Bool { auto && !disabled.contains(id) }

        /// A string list option, e.g. `claude-code.roots`.
        public func strings(_ id: String, _ key: String) -> [String]? {
            guard case .array(let a)? = options[id]?[key] else { return nil }
            return a.compactMap(\.stringValue)
        }

        public func bool(_ id: String, _ key: String) -> Bool? {
            if case .bool(let b)? = options[id]?[key] { return b }
            return nil
        }
    }

    public struct Source: Codable, Equatable, Sendable {
        /// `poll`: Visor fetches `url` every `interval` seconds and reads it in whichever format
        /// parses it, trying `format` first when it's set.
        /// `activity`: Visor subscribes to the activity server at base `url` (section 5).
        public var id: String
        public var kind: String = "poll"
        public var url: String
        public var format: String?
        public var interval: Double = 5
        /// Extra request headers, for sources that need a key.
        public var headers: [String: String]?
        public var enabled: Bool = true
        /// `activity`: `all` (default) or `local`.
        public var scope: String = "all"
        /// `activity`: bearer token.
        public var token: String?
        /// `paseo`: the daemon password, sent only in the hello to the host in `url`. A password
        /// in `url` itself (`?password=` or `ws://:<pw>@host`) wins over this field.
        public var password: String?

        public init(id: String, url: String, format: String? = nil, interval: Double = 5) {
            self.id = id; self.url = url; self.format = format; self.interval = interval
        }

        public static func activity(id: String, url: String, scope: String = "all", token: String? = nil) -> Source {
            var s = Source(id: id, url: url)
            s.kind = "activity"; s.scope = scope; s.token = token
            return s
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "poll"
            url = try c.decodeIfPresent(String.self, forKey: .url) ?? ""
            format = try c.decodeIfPresent(String.self, forKey: .format)
            interval = max(1, try c.decodeIfPresent(Double.self, forKey: .interval) ?? 5)
            headers = try c.decodeIfPresent([String: String].self, forKey: .headers)
            enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
            scope = try c.decodeIfPresent(String.self, forKey: .scope) ?? "all"
            token = try c.decodeIfPresent(String.self, forKey: .token)
            password = try c.decodeIfPresent(String.self, forKey: .password)
        }

        public static func paseo(id: String, url: String, password: String? = nil) -> Source {
            var s = Source(id: id, url: url)
            s.kind = "paseo"; s.password = password
            return s
        }

        /// `url` with any password or token in it removed, for anything logged, shown or served.
        public var redactedURL: String { PaseoWire.redact(url) }
    }

    public var version = 1
    public var origin = Origin()
    public var listen = Listen()
    /// Seconds after a turn ends before `waiting` becomes `idle`.
    public var idleAfter: Double = 900
    public var providers = Providers()
    public var discover = Discover()
    public var sources: [Source]

    public init(listen: Listen = Listen(), sources: [Source]) { self.listen = listen; self.sources = sources }

    enum CodingKeys: String, CodingKey {
        case version, origin, listen, idleAfter = "idle_after", providers, discover, sources
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        origin = try c.decodeIfPresent(Origin.self, forKey: .origin) ?? Origin()
        listen = try c.decodeIfPresent(Listen.self, forKey: .listen) ?? Listen()
        idleAfter = try c.decodeIfPresent(Double.self, forKey: .idleAfter) ?? 900
        providers = try c.decodeIfPresent(Providers.self, forKey: .providers) ?? Providers()
        discover = try c.decodeIfPresent(Discover.self, forKey: .discover) ?? Discover()
        sources = try c.decodeIfPresent([Source].self, forKey: .sources) ?? []
    }

    /// This Mac's origin id: `origin.id`, else the host name rule of 5.2.
    public var originID: String { origin.id.map(OriginID.sanitize) ?? OriginID.system }
    public var originName: String { origin.name ?? OriginID.hostName.split(separator: ".").first.map(String.init) ?? originID }

    /// Used when there is no config file: providers probe, discovery finds the loopback board and
    /// the tailnet rendezvous, and the push API listens on loopback.
    public static let defaults = VisorConfig(sources: [])

    /// No sources, providers or discovery: the push API only (demo and recording).
    public static func offline(listen: Listen) -> VisorConfig {
        var c = VisorConfig(listen: listen, sources: [])
        c.discover.loopback = []
        c.discover.tailscale = false
        c.providers.auto = false
        return c
    }

    /// `$VISOR_CONFIG` when set, else `~/.config/visor/config.json`.
    public static var defaultURL: URL {
        if let p = ProcessInfo.processInfo.environment["VISOR_CONFIG"], !p.isEmpty {
            return URL(fileURLWithPath: (p as NSString).expandingTildeInPath)
        }
        // The app's container on iOS, where the file is never written.
        return URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".config/visor/config.json")
    }

    /// Loads the config and any `providers.d/*.json` drop-ins beside it, each one source entry.
    public static func load(from url: URL = defaultURL) throws -> VisorConfig {
        var config = FileManager.default.fileExists(atPath: url.path)
            ? try JSONDecoder().decode(VisorConfig.self, from: Data(contentsOf: url)) : defaults
        let dropins = url.deletingLastPathComponent().appendingPathComponent("providers.d")
        let files = (try? FileManager.default.contentsOfDirectory(at: dropins, includingPropertiesForKeys: nil)) ?? []
        for f in files.sorted(by: { $0.path < $1.path }) where f.pathExtension == "json" {
            if let s = try? JSONDecoder().decode(Source.self, from: Data(contentsOf: f)),
               !config.sources.contains(where: { $0.id == s.id }) {
                config.sources.append(s)
            }
        }
        return config
    }

    /// Writes a config with the default settings when there is no file, so there is one to edit.
    /// A file already there is never touched, readable or not.
    public static func createIfMissing(at url: URL = defaultURL) throws {
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        var c = defaults
        c.version = 2
        try c.save(to: url)
    }

    /// Rereads the config, applies `change` and saves it. A file that can't be read throws and is
    /// left as it is, so a typo in a hand edit doesn't cost the rest of the file.
    public static func update(at url: URL = defaultURL, _ change: (inout VisorConfig) -> Void) throws -> VisorConfig {
        var c = try load(from: url)
        change(&c)
        try c.save(to: url)
        return c
    }

    /// Writes the config, creating its folder. Settings uses this when sources change.
    public func save(to url: URL = defaultURL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try e.encode(self).write(to: url, options: .atomic)
    }
}
