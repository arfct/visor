import Foundation

/// The Paseo daemon WebSocket (protocol 4.10), as read from getpaseo/paseo at `f64d11a`.
/// Everything here is pure: parsing an endpoint, guarding what may be sent, building the few
/// frames Visor sends and folding the frames it receives into a list of agents. The socket lives
/// in `PaseoDaemonClient`.
public enum PaseoWire {
    /// Frames Visor may send: the handshake, the liveness ping, and the agent list with its
    /// subscription. Everything else (prompts, permission responses, stop, archive, delete, file
    /// and terminal access) is refused before it reaches the socket. Keys are the top-level
    /// `type`, or `session:` plus the inner `message.type` for session frames.
    public static let allowedOutgoing: Set<String> = ["hello", "ping", "session:fetch_agents_request"]

    /// The ceiling Visor asks the daemon to hold its session to (`hello.sessionPermissions`). The
    /// daemon intersects it with what the password grants (websocket-server.ts:4026), so even a
    /// frame that slipped past `allowedOutgoing` could not change an agent.
    public static let sessionPermissions = ["workspace.read"]

    public static let defaultPort = 6767
    public static let defaultLocalURL = "ws://127.0.0.1:6767/ws"
    /// The client's own heartbeat interval (client/src/daemon-client-core.ts:1452).
    public static let pingInterval: TimeInterval = 10
    public static let pageLimit = 200
    public static let subscriptionID = "visor"

    public enum Refused: Error, Equatable, CustomStringConvertible {
        case notAllowed(String)
        case unreadable
        public var description: String {
            switch self {
            case .notAllowed(let t): return "refused to send \(t): Visor only lists and subscribes"
            case .unreadable: return "refused to send a frame it can't read"
            }
        }
    }

    /// The allow-list key of a frame.
    public static func key(_ frame: [String: Any]) -> String? {
        guard let t = frame["type"] as? String else { return nil }
        guard t == "session" else { return t }
        guard let inner = (frame["message"] as? [String: Any])?["type"] as? String else { return nil }
        return "session:" + inner
    }

    /// Serialises `frame` if the allow-list lets it out, else throws.
    public static func encode(_ frame: [String: Any]) throws -> String {
        guard let k = key(frame) else { throw Refused.unreadable }
        guard allowedOutgoing.contains(k) else { throw Refused.notAllowed(k) }
        let d = try JSONSerialization.data(withJSONObject: frame, options: [.sortedKeys])
        return String(decoding: d, as: UTF8.self)
    }

    /// Checks serialised text the same way, for a transport handed raw text.
    public static func check(_ text: String) throws {
        guard let o = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else { throw Refused.unreadable }
        guard let k = key(o) else { throw Refused.unreadable }
        guard allowedOutgoing.contains(k) else { throw Refused.notAllowed(k) }
    }

    // MARK: Frames Visor sends

    /// messages.ts:9027. `auth` carries the password; it is never put in the URL or a header.
    public static func hello(clientID: String, password: String?, appVersion: String? = nil) -> [String: Any] {
        var f: [String: Any] = ["type": "hello", "clientId": clientID, "clientType": "cli",
                                "protocolVersion": 1, "sessionPermissions": sessionPermissions]
        if let password, !password.isEmpty { f["auth"] = ["kind": "password", "password": password] }
        if let appVersion { f["appVersion"] = appVersion }
        return f
    }

    public static func ping() -> [String: Any] { ["type": "ping"] }

    /// messages.ts:1519. The first page subscribes; later pages follow `nextCursor`.
    public static func fetchAgents(requestID: String, cursor: String?) -> [String: Any] {
        var m: [String: Any] = ["type": "fetch_agents_request", "requestId": requestID,
                                "filter": ["includeArchived": false],
                                "page": cursor.map { ["limit": pageLimit, "cursor": $0] } ?? ["limit": pageLimit]]
        if cursor == nil { m["subscribe"] = ["subscriptionId": subscriptionID] }
        return ["type": "session", "message": m]
    }

    // MARK: Endpoints

    /// Where to connect and what to authenticate with. `url` never carries the password.
    public struct Endpoint: Equatable, Sendable, CustomStringConvertible {
        public var url: URL
        public var password: String?
        public var host: String { url.host ?? "" }
        public var description: String { "\(PaseoWire.redact(url.absoluteString))\(password == nil ? "" : " (password set)")" }
    }

    public enum EndpointError: Error, Equatable, CustomStringConvertible {
        case badURL, unsupportedScheme(String), userName
        public var description: String {
            switch self {
            case .badURL: return "not a Paseo daemon URL"
            case .unsupportedScheme(let s): return "\(s): use ws, wss or tcp"
            case .userName: return "a user name in the URL is not used by Paseo; write ws://:<password>@host"
            }
        }
    }

    /// Parses a Paseo daemon URL the way Paseo's clients do (protocol/src/host-target.ts:135 and
    /// daemon-endpoints.ts:155), plus the user-info form:
    ///
    /// - `ws://host:6767/ws?password=<pw>` and `wss://…`: Paseo's own form. The parameter is
    ///   removed from the URL that is dialled.
    /// - `tcp://host:6767?password=<pw>&ssl=true`: Paseo's connection URI, dialled as `ws://` or
    ///   `wss://host:port/ws`.
    /// - `ws://:<pw>@host:6767/ws`: user info, which Paseo itself rejects; Visor moves it to the
    ///   hello. A user name is refused.
    ///
    /// A path of `/` or none becomes `/ws`. The password in the URL wins over `password`.
    public static func endpoint(_ raw: String, password field: String? = nil) throws -> Endpoint {
        guard var c = URLComponents(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = c.scheme?.lowercased(), let host = c.host, !host.isEmpty else { throw EndpointError.badURL }
        var items = c.queryItems ?? []
        let fromQuery = items.first { $0.name == "password" }?.value.flatMap { $0.isEmpty ? nil : $0 }
        let ssl = items.first { $0.name == "ssl" }?.value == "true"
        items.removeAll { $0.name == "password" }
        if let u = c.user, !u.isEmpty { throw EndpointError.userName }
        let fromUserInfo = c.password.flatMap { $0.isEmpty ? nil : $0 }
        c.user = nil; c.password = nil
        switch scheme {
        case "ws", "wss": break
        case "tcp":
            c.scheme = ssl ? "wss" : "ws"
            items.removeAll { $0.name == "ssl" }
        default: throw EndpointError.unsupportedScheme(String(scheme.prefix(16)))
        }
        if c.path.isEmpty || c.path == "/" { c.path = "/ws" }
        if c.port == nil, scheme == "tcp" { c.port = defaultPort }
        c.queryItems = items.isEmpty ? nil : items
        c.fragment = nil
        guard let url = c.url else { throw EndpointError.badURL }
        let pw = fromQuery ?? fromUserInfo ?? field.flatMap { $0.isEmpty ? nil : $0 }
        return Endpoint(url: url, password: pw)
    }

    /// The URL with any password removed: user info dropped, `password` (and `token`) query
    /// values replaced. Use for every URL that is logged, shown or served.
    public static func redact(_ raw: String) -> String {
        guard var c = URLComponents(string: raw), c.host != nil else {
            // Not a URL we can take apart: hide anything after a password-looking marker.
            if let r = raw.range(of: "password=", options: .caseInsensitive) { return raw[..<r.upperBound] + "redacted" }
            return raw
        }
        let hadInfo = c.user != nil || c.password != nil
        c.user = nil; c.password = nil
        if let items = c.queryItems {
            c.queryItems = items.map { q in
                ["password", "token"].contains(q.name.lowercased()) ? URLQueryItem(name: q.name, value: "redacted") : q
            }
        }
        var s = c.string ?? raw
        if hadInfo, let r = s.range(of: "://") { s.replaceSubrange(r, with: "://redacted@") }
        return s
    }

    /// `•` for each character up to 8, for a confirmation that must not show the password.
    public static func mask(_ password: String) -> String { String(repeating: "•", count: min(max(password.count, 4), 8)) }

    /// The daemon's own listen address from `$PASEO_HOME/paseo.pid` (`listen`, pid-lock.ts:14):
    /// `host:port`, or nil when the file or field is missing or names a Unix socket.
    public static func localURL(pidFile: URL) -> String? {
        guard let d = FileManager.default.contents(atPath: pidFile.path),
              let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
              let listen = (o["listen"] as? String)?.split(separator: ",").first.map(String.init)?
                .trimmingCharacters(in: .whitespaces), !listen.isEmpty,
              !listen.hasPrefix("/"), !listen.hasPrefix("unix:") else { return nil }
        var hostPort = listen
        if hostPort.hasPrefix("0.0.0.0:") { hostPort = "127.0.0.1:" + hostPort.dropFirst("0.0.0.0:".count) }
        if hostPort.hasPrefix("[::]:") { hostPort = "[::1]:" + hostPort.dropFirst("[::]:".count) }
        return "ws://\(hostPort)/ws"
    }
}

/// One daemon connection's protocol, without the socket: send `opened()`'s frame when the socket
/// opens, pass each text frame to `receive`, and send what it returns. Tests drive it with the
/// frames in `Tests/Fixtures/paseo/daemon/`.
public final class PaseoDaemonSession {
    public struct Agent {
        public var agent: [String: Any]
        public var project: [String: Any]?
    }

    public enum Phase: Equatable, Sendable {
        case connecting, listing, live
        /// `hello.rejected`: `password_required`, `incorrect_password` or `incompatible_protocol`.
        case rejected(String)
    }

    public enum Output {
        /// Frames to send, already through the allow-list.
        case send([String])
        /// The full agent list changed.
        case agents([String: Agent])
        case phase(Phase)
    }

    public private(set) var phase: Phase = .connecting
    public private(set) var agents: [String: Agent] = [:]
    private var pending: [String: Agent] = [:]
    private var requestSerial = 0
    private var requestID = ""
    private var buffered: [[String: Any]] = []
    private let clientID: String
    private let password: String?

    public init(clientID: String, password: String?) { self.clientID = clientID; self.password = password }

    /// The hello frame.
    public func opened() throws -> String { try PaseoWire.encode(PaseoWire.hello(clientID: clientID, password: password)) }

    public func receive(_ text: String) -> [Output] {
        guard let o = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any],
              let type = o["type"] as? String else { return [] }
        switch type {
        case "hello.rejected":
            phase = .rejected((o["reason"] as? String) ?? "rejected")
            return [.phase(phase)]
        case "session":
            guard let m = o["message"] as? [String: Any], let mt = m["type"] as? String else { return [] }
            let payload = m["payload"] as? [String: Any] ?? [:]
            switch mt {
            case "status" where payload["status"] as? String == "server_info":
                guard phase == .connecting else { return [] }
                phase = .listing
                pending = [:]
                return [.phase(phase)] + request(cursor: nil)
            case "fetch_agents_response":
                guard payload["requestId"] as? String == requestID else { return [] }
                for e in payload["entries"] as? [[String: Any]] ?? [] {
                    if let a = e["agent"] as? [String: Any], let id = a["id"] as? String {
                        pending[id] = Agent(agent: a, project: e["project"] as? [String: Any])
                    }
                }
                let page = payload["pageInfo"] as? [String: Any]
                if (page?["hasMore"] as? Bool) == true, let next = page?["nextCursor"] as? String, !next.isEmpty {
                    return request(cursor: next)
                }
                agents = pending
                pending = [:]
                phase = .live
                // Updates that arrived while listing apply on top of the list.
                let early = buffered; buffered = []
                early.forEach { apply($0) }
                return [.phase(phase), .agents(agents)]
            case "agent_update":
                if phase == .listing { buffered.append(payload); return [] }
                guard phase == .live, apply(payload) else { return [] }
                return [.agents(agents)]
            default:
                return []
            }
        default:
            return []   // pong, and anything Visor doesn't read
        }
    }

    private func request(cursor: String?) -> [Output] {
        requestSerial += 1
        requestID = "visor-\(requestSerial)"
        guard let f = try? PaseoWire.encode(PaseoWire.fetchAgents(requestID: requestID, cursor: cursor)) else { return [] }
        return [.send([f])]
    }

    /// messages.ts:4931: `upsert` with the snapshot and placement, or `remove`.
    @discardableResult
    private func apply(_ p: [String: Any]) -> Bool {
        if let sub = p["subscriptionId"] as? String, sub != PaseoWire.subscriptionID { return false }
        switch p["kind"] as? String {
        case "upsert":
            guard let a = p["agent"] as? [String: Any], let id = a["id"] as? String else { return false }
            let project = (p["project"] as? [String: Any]) ?? agents[id]?.project
            agents[id] = Agent(agent: a, project: project)
            return true
        case "remove":
            guard let id = p["agentId"] as? String else { return false }
            return agents.removeValue(forKey: id) != nil
        default:
            return false
        }
    }
}
