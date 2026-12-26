#if os(macOS)
import Foundation
import Network

/// The push API: anything that can send HTTP can report activity to Visor.
///
///     GET    /v1/health
///     GET    /v1/items                         every visible item
///     POST   /v1/items                         add or update items; each names its `source` (default "webhook")
///     POST   /v1/sources/<source>/items        add or update items for one source
///     PUT    /v1/sources/<source>/items        replace everything that source holds
///     DELETE /v1/sources/<source>/items/<id>   remove one item
///     DELETE /v1/sources/<source>/items        remove all of a source's items, and clear its reported status
///     PUT    /v1/sources/<source>/status       {"ok": bool, "error": string?}: the source's own health
///     POST   /v1/hooks/<provider>              a tool's native hook payload (protocol 4.9)
///
/// Bodies are one item, an array of items, or `{"items": [...]}` (see README).
public final class IngestServer: @unchecked Sendable {
    public struct Response: Equatable {
        public var status: Int
        public var body: Data
        public var headers: [String: String] = [:]
        static func json(_ status: Int, _ object: Any, headers: [String: String] = [:]) -> Response {
            Response(status: status, body: (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data(), headers: headers)
        }
    }

    private let store: ActivityStore
    /// Where hook events go, by source (`claude-code`, `codex`, `gemini-cli`). Set before `start`.
    public var hookSinks: [String: HookSink] = [:]
    private let hookQueue = DispatchQueue(label: "visor.hooks")
    private let listen: VisorConfig.Listen
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "visor.ingest")
    public private(set) var port: UInt16?
    /// Host names accepted in `Host` besides loopback names and `listen.host`: this Mac's tailnet
    /// name, configured names (protocol 5.7).
    public var allowedHosts: Set<String> = []

    /// The remote protocol (section 5), when `listen.serve` is on.
    public let feed: ActivityFeed?

    /// Waits until hook events posted so far are applied (tests).
    public func drainHooks() { hookQueue.sync {} }

    public init(store: ActivityStore, listen: VisorConfig.Listen) {
        self.store = store; self.listen = listen
        if listen.serve {
            let f = ActivityFeed(store: store)
            f.auth = listen.token == nil ? "none" : "bearer"
            feed = f
        } else {
            feed = nil
        }
    }

    static let loopbackNames: Set<String> = ["127.0.0.1", "localhost", "::1"]

    /// This Mac's host name, replaced in tests.
    var machineName = OriginID.hostName
    /// Suffixes public DNS never resolves, so a web site can't own a name under them.
    static let localSuffixes = ["local", "localdomain", "lan", "home", "internal", "home.arpa"]

    /// Whether `host` is an IP address or this Mac's own name on a local network (protocol 5.7).
    /// DNS rebinding needs a name the attacker controls, which neither is. The Mac's short name
    /// under any other suffix is refused, because `<short name>.example.com` can be anyone's.
    func isLocalName(_ host: String) -> Bool {
        if IPv4Address(host) != nil || IPv6Address(host) != nil { return true }
        let full = Self.hostName(machineName)
        guard let short = full.split(separator: ".").first.map(String.init) else { return false }
        return host == full || host == short || Self.localSuffixes.contains { host == "\(short).\($0)" }
    }

    /// The host part of a `Host` header or URL authority, lowercased, without port or brackets.
    static func hostName(_ authority: String) -> String {
        var h = authority.lowercased()
        if h.hasPrefix("[") { return String(h.dropFirst().prefix { $0 != "]" }) }
        if let colon = h.lastIndex(of: ":"), h.filter({ $0 == ":" }).count == 1 { h = String(h[..<colon]) }
        return h.hasSuffix(".") ? String(h.dropLast()) : h
    }

    /// Browser safety (protocol 5.7): a `Host` that isn't ours (DNS rebinding) or an `Origin` from
    /// another site is refused. A request without these headers isn't from a browser and passes.
    func browserCheck(_ req: HTTPRequest) -> Response? {
        var hosts = Self.loopbackNames.union(allowedHosts.map { Self.hostName($0) })
        hosts.insert(Self.hostName(listen.host))
        var own: String?
        if let host = req.headers["host"] {
            let h = Self.hostName(host)
            if !hosts.contains(h) && !isLocalName(h) {
                return .json(403, ["error": "Host \(host) is not this server. Add its name to listen.hosts in Visor's config.json to allow it."])
            }
            own = h
        }
        if let origin = req.headers["origin"] {
            let h = URL(string: origin)?.host.map { Self.hostName($0) } ?? ""
            if !(Self.loopbackNames.contains(h) || h == own) {
                return .json(403, ["error": "Cross-site requests are refused."])
            }
        }
        return nil
    }

    /// Why `start` refused.
    public struct TokenRequired: Error, CustomStringConvertible {
        public let host: String
        public var description: String { "not listening on \(host): set listen.token in config.json" }
    }

    /// Starts listening, or throws `TokenRequired` for an address that needs a token. Port 0 picks a free port; `port` holds the bound one once `ready` fires.
    public func start(ready: (@Sendable (Result<UInt16, Error>) -> Void)? = nil) throws {
        if listen.lacksToken { throw TokenRequired(host: listen.host) }
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(listen.host),
                                                 port: NWEndpoint.Port(rawValue: listen.port) ?? .any)
        let l = try NWListener(using: params)
        l.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                let p = l.port?.rawValue ?? 0
                self?.port = p
                self?.store.setStatus(SourceStatus(id: "push", health: .ok, message: "\(self?.listen.host ?? ""):\(p)", lastOK: Date()))
                ready?(.success(p))
            case .failed(let e):
                self?.store.setStatus(SourceStatus(id: "push", health: .unavailable, message: "\(e)"))
                ready?(.failure(e))
            default: break
            }
        }
        l.newConnectionHandler = { [weak self] c in self?.serve(c) }
        l.start(queue: queue)
        listener = l
        feed?.startWatching()
    }

    public func stop() { feed?.closeAll(); listener?.cancel(); listener = nil }

    /// Buffers one connection's bytes until a whole request has arrived. Touched only on `queue`.
    private final class Reader: @unchecked Sendable {
        var buffer = Data()
    }

    private func serve(_ c: NWConnection) {
        c.start(queue: queue)
        read(c, Reader())
    }

    private func read(_ c: NWConnection, _ reader: Reader) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, done, error in
            guard let self else { c.cancel(); return }
            if let data { reader.buffer.append(data) }
            if reader.buffer.count > 4 * 1024 * 1024 { return self.send(c, .json(413, ["error": "body too large"])) }
            if let req = HTTPRequest.parse(reader.buffer) {
                if self.isStream(req), self.precheck(req) == nil { return self.openStream(c, req) }
                return self.send(c, self.handle(req))
            }
            if done || error != nil { return self.send(c, .json(400, ["error": "incomplete request"])) }
            self.read(c, reader)
        }
    }

    private func send(_ c: NWConnection, _ r: Response) {
        let reason = [200: "OK", 304: "Not Modified", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden",
                      404: "Not Found", 405: "Method Not Allowed", 413: "Payload Too Large",
                      503: "Service Unavailable"][r.status] ?? "OK"
        var head = "HTTP/1.1 \(r.status) \(reason)\r\nContent-Type: application/json; charset=utf-8\r\n"
        for (k, v) in r.headers.sorted(by: { $0.key < $1.key }) { head += "\(k): \(v)\r\n" }
        head += "Content-Length: \(r.body.count)\r\nConnection: close\r\n\r\n"
        c.send(content: Data(head.utf8) + r.body, completion: .contentProcessed { _ in c.cancel() })
    }

    static let eventsPath = "/activity/v1/events"

    private func isStream(_ req: HTTPRequest) -> Bool {
        feed != nil && req.method == "GET" && req.path.split(separator: "?").first.map(String.init) == Self.eventsPath
    }

    /// Browser safety and the bearer token, which every request but the descriptor passes.
    private func precheck(_ req: HTTPRequest) -> Response? {
        if let refused = browserCheck(req) { return refused }
        if req.path.split(separator: "?").first == "/.well-known/activity" { return nil }
        if let token = listen.token, !Self.constantTimeEqual(req.headers["authorization"] ?? "", "Bearer \(token)") {
            return .json(401, ["error": "Missing or wrong bearer token."])
        }
        return nil
    }

    static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        var diff = UInt8(x.count == y.count ? 0 : 1)
        for i in 0..<min(x.count, y.count) { diff |= x[i] ^ y[i] }
        return diff == 0
    }

    /// Holds the connection open as an SSE stream (5.4) until either side closes it.
    private func openStream(_ c: NWConnection, _ req: HTTPRequest) {
        guard let feed else { return }
        let head = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-store\r\nX-Accel-Buffering: no\r\nConnection: close\r\n\r\n"
        final class Alive: @unchecked Sendable { var ok = true }
        let alive = Alive()
        let write: (Data) -> Bool = { data in
            guard alive.ok else { return false }
            c.send(content: data, completion: .contentProcessed { if $0 != nil { alive.ok = false } })
            return true
        }
        c.send(content: Data(head.utf8), completion: .contentProcessed { _ in })
        let cursor = req.headers["last-event-id"] ?? Self.query(req.path)["cursor"]
        guard let id = feed.subscribe(lastEventID: cursor, .init(write: write, close: { c.cancel() }, scope: Self.query(req.path)["scope"] ?? "all",
                                                                          accepted: ActivityFeed.acceptedStates(Self.query(req.path)["states"]))) else {
            return send(c, .json(503, ["error": "Too many streams."], headers: ["Retry-After": "5"]))
        }
        c.stateUpdateHandler = { state in
            switch state {
            case .failed, .cancelled: alive.ok = false; feed.unsubscribe(id)
            default: break
            }
        }
        // A client closing its side ends the stream.
        func drain() {
            c.receive(minimumIncompleteLength: 1, maximumLength: 4096) { _, _, done, err in
                if done || err != nil { alive.ok = false; feed.unsubscribe(id); c.cancel() } else { drain() }
            }
        }
        drain()
    }

    static func query(_ path: String) -> [String: String] {
        guard let q = path.split(separator: "?", maxSplits: 1).dropFirst().first else { return [:] }
        var out: [String: String] = [:]
        for pair in q.split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1).map { String($0).removingPercentEncoding ?? String($0) }
            if let k = kv.first { out[k] = kv.count > 1 ? kv[1] : "" }
        }
        return out
    }

    /// Routes one request. Public so tests can call it without a socket.
    public func handle(_ req: HTTPRequest) -> Response {
        if let refused = precheck(req) { return refused }
        let parts = req.path.split(separator: "?").first.map { $0.split(separator: "/").map(String.init) } ?? []
        if let feed, req.method == "GET" {
            switch parts {
            case [".well-known", "activity"]: return .json(200, feed.descriptor())
            case ["activity", "v1", "snapshot"]:
                let q = Self.query(req.path)
                let (body, etag) = feed.snapshot(scope: q["scope"] ?? "all", accepting: ActivityFeed.acceptedStates(q["states"]))
                if req.headers["if-none-match"] == etag { return Response(status: 304, body: Data(), headers: ["ETag": etag]) }
                return Response(status: 200, body: body, headers: ["ETag": etag])
            case ["activity", "v1", "events"]:
                return .json(400, ["error": "The stream needs a connection; open it over HTTP."])
            default: break
            }
        }
        guard parts.first == "v1" else { return .json(404, ["error": "Not found."]) }
        let route = Array(parts.dropFirst())
        let m = req.method

        if route == ["health"], m == "GET" { return .json(200, ["ok": true]) }
        if route == ["items"], m == "GET" {
            let data = (try? VisorJSON.encoder.encode(["items": store.visible()])) ?? Data("{}".utf8)
            return Response(status: 200, body: data)
        }
        if route.count == 2, route[0] == "hooks", m == "POST" {
            let provider = route[1]
            guard HookMapping.providers.contains(provider) else { return .json(404, ["error": "unknown hook provider \(provider)"]) }
            // Always 200 at once: a hook never waits on Visor. The work happens after the reply.
            let body = req.body, sinks = hookSinks
            hookQueue.async {
                guard let o = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                      let e = HookMapping.map(provider: provider, payload: o) else { return }
                sinks[e.source]?.apply(e)
            }
            return .json(200, [String: Any]())
        }
        if route == ["items"], m == "POST" {
            return ingest(req.body) { store.upsert($0, defaultSource: "webhook", pushed: true) }
        }
        if route.count == 3, route[0] == "sources", route[2] == "status" {
            guard m == "PUT" else { return .json(405, ["error": "unsupported method or path"]) }
            let source = route[1].removingPercentEncoding ?? route[1]
            guard let report = Self.statusReport(req.body) else {
                return .json(400, ["error": "Expected {\"ok\": true|false, \"error\": \"...\"}."])
            }
            if report.ok {
                store.setStatus(SourceStatus(id: source, health: .ok, lastOK: Date()))
            } else {
                store.setStatus(SourceStatus(id: source, health: .unavailable, message: report.error,
                                             lastOK: store.status(of: source)?.lastOK, kind: Self.reportedKind))
            }
            return .json(200, ["ok": report.ok])
        }
        if route.count >= 3, route[0] == "sources", route[2] == "items" {
            let source = route[1].removingPercentEncoding ?? route[1]
            if route.count == 3, m == "POST" || m == "PUT" {
                return ingest(req.body) { items in
                    let forced = items.map { var i = $0; i.source = source; return i }
                    if m == "PUT" { store.replace(source: source, with: forced, pushed: true) } else { store.upsert(forced, defaultSource: source, pushed: true) }
                    // A failure the source reported itself stands until it clears it.
                    if store.status(of: source)?.kind != Self.reportedKind {
                        store.setStatus(SourceStatus(id: source, health: .ok, lastOK: Date()))
                    }
                }
            }
            if route.count == 3, m == "DELETE" {
                let n = store.remove(source: source)
                if store.status(of: source)?.kind == Self.reportedKind {
                    store.setStatus(SourceStatus(id: source, health: .ok, lastOK: store.status(of: source)?.lastOK))
                }
                return .json(200, ["removed": n])
            }
            if route.count == 4, m == "DELETE" {
                let n = store.remove(source: source, id: route[3].removingPercentEncoding ?? route[3])
                return n > 0 ? .json(200, ["removed": n]) : .json(404, ["error": "no such item"])
            }
        }
        return .json(405, ["error": "unsupported method or path"])
    }

    /// The `kind` of a status a source reported with `PUT /v1/sources/<source>/status`.
    static let reportedKind = "reported"

    /// A status body: `ok` a JSON boolean, `error` a string, null or absent. Nil when malformed.
    static func statusReport(_ body: Data) -> (ok: Bool, error: String?)? {
        guard let o = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let n = o["ok"] as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return nil }
        var error: String?
        switch o["error"] {
        case nil, is NSNull: break
        case let e as String: error = e.isEmpty ? nil : ActivityItem.clip(e, 500)
        default: return nil
        }
        return (n.boolValue, error)
    }

    private func ingest(_ body: Data, _ apply: ([ActivityItem]) -> Void) -> Response {
        do {
            let (items, directory) = try VisorJSON.decodeBody(body)
            apply(items)
            if let directory { store.mergeDirectory(directory, path: ActivityStore.localPath) }
            return .json(200, ["accepted": items.count])
        } catch let e as VisorJSON.DecodeError {
            return .json(e.tooLarge ? 413 : 400, ["error": e.tooLarge ? "\(e.description)." : "Expected an item, an array of items, or {\"items\": [...]}: \(e.description)."])
        } catch {
            return .json(400, ["error": "\(error)"])
        }
    }
}

public struct HTTPRequest: Equatable {
    public var method: String
    public var path: String
    public var headers: [String: String]
    public var body: Data

    public init(method: String, path: String, headers: [String: String] = [:], body: Data = Data()) {
        self.method = method; self.path = path; self.headers = headers; self.body = body
    }

    /// Returns nil until the buffer holds the full head and `Content-Length` bytes of body.
    static func parse(_ data: Data) -> HTTPRequest? {
        guard let split = data.range(of: Data("\r\n\r\n".utf8)),
              let head = String(data: data[..<split.lowerBound], encoding: .utf8) else { return nil }
        var lines = head.components(separatedBy: "\r\n")
        let first = lines.removeFirst().split(separator: " ")
        guard first.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let length = Int(headers["content-length"] ?? "0") ?? 0
        let body = data[split.upperBound...]
        guard body.count >= length else { return nil }
        return HTTPRequest(method: String(first[0]), path: String(first[1]), headers: headers, body: Data(body.prefix(length)))
    }
}
#endif
