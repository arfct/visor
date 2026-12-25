import Foundation

/// One Server-Sent Events message (protocol 5.4).
public struct SSEEvent: Equatable, Sendable {
    public var id: String?
    public var event: String
    public var data: String
    /// The `retry:` field, in milliseconds.
    public var retry: Int?
}

/// Line-at-a-time SSE parser (WHATWG "Server-sent events"): `data:` lines join with `\n`, a blank
/// line ends an event, lines starting with `:` are comments.
public struct SSEParser: Sendable {
    private var id: String?
    private var event = ""
    private var data: [String] = []
    private var retry: Int?
    private var sawField = false

    public init() {}

    /// Feeds one line, without its line ending. Returns an event when the line ends one.
    public mutating func feed(_ line: String) -> SSEEvent? {
        if line.isEmpty {
            defer { id = nil; event = ""; data = []; retry = nil; sawField = false }
            guard sawField else { return nil }
            if data.isEmpty && retry != nil && id == nil { return SSEEvent(id: nil, event: "", data: "", retry: retry) }
            guard !data.isEmpty else { return nil }
            return SSEEvent(id: id, event: event.isEmpty ? "message" : event, data: data.joined(separator: "\n"), retry: retry)
        }
        if line.hasPrefix(":") { return nil }
        let field: Substring, value: Substring
        if let colon = line.firstIndex(of: ":") {
            field = line[..<colon]
            var v = line[line.index(after: colon)...]
            if v.hasPrefix(" ") { v = v.dropFirst() }
            value = v
        } else {
            field = Substring(line); value = ""
        }
        sawField = true
        switch field {
        case "id": id = String(value)
        case "event": event = String(value)
        case "data": data.append(String(value))
        case "retry": retry = Int(value)
        default: break
        }
        return nil
    }
}

/// Subscribes to one activity server (protocol section 5): reads the descriptor, holds the event
/// stream with resume, and falls back to snapshot polling, or to a pre-v1 board's `/api/fleet`.
/// Items land in the store on path `remote:<id>`.
public final class ActivitySource: @unchecked Sendable {
    public let config: VisorConfig.Source
    public let base: URL
    public var path: String { "remote:\(config.id)" }

    /// Seconds disconnected before the server's items are dropped (5.6).
    public var staleAfter: TimeInterval = 120
    /// Multiplies every wait, so tests run quickly.
    public var timeScale: Double = 1
    /// What the client is doing, for tests and logs.
    public enum Mode: String, Sendable { case starting, stream, snapshot, legacy, stopped }

    private let store: ActivityStore
    private let session: URLSession
    private let now: () -> Date
    private let lock = NSLock()
    private var task: Task<Void, Never>?
    private var _mode: Mode = .starting
    private var _cursor: String?
    private var _origin: String?
    private var disconnectedAt: Date?
    private var heartbeat: Double = 15
    private var etag: String?

    public init?(_ config: VisorConfig.Source, store: ActivityStore, session: URLSession = .shared, now: @escaping () -> Date = Date.init) {
        var s = config.url
        while s.hasSuffix("/") { s.removeLast() }
        guard let u = URL(string: s), u.scheme != nil else { return nil }
        self.config = config; self.base = u; self.store = store; self.session = session; self.now = now
    }

    public var mode: Mode { lock.withLock { _mode } }
    /// The id of the last event applied.
    public var cursor: String? { lock.withLock { _cursor } }
    /// The server's origin id, from its descriptor.
    public var originID: String? { lock.withLock { _origin } }

    public func start() {
        lock.withLock {
            guard task == nil else { return }
            task = Task { [weak self] in await self?.run() }
        }
    }

    public func stop() {
        lock.withLock { task?.cancel(); task = nil; _mode = .stopped }
    }

    /// Fetches the server's snapshot once into the store, without starting the loop. For a widget,
    /// which gets a few seconds to draw and can't hold a stream. Throws when there is none.
    public func fetchOnce() async throws {
        let descriptor = try await fetchDescriptor()
        let endpoints = descriptor["endpoints"] as? [String: String] ?? [:]
        let r = request(url(endpoints["snapshot"] ?? "activity/v1/snapshot", query: scopeQuery))
        let (data, response) = try await session.data(for: r)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw Failure.http(code, retryAfter: nil) }
        try applySnapshot(data)
        connected()
    }

    /// Drops the server's items once it has been unreachable for `staleAfter` (5.6).
    public func checkStale() {
        let since = lock.withLock { disconnectedAt }
        if let since, now().timeIntervalSince(since) >= staleAfter { store.removePath(path) }
    }

    // MARK: The loop

    enum Failure: Error {
        case http(Int, retryAfter: Double?)
        case notServer
        case badResponse(String)
    }

    private func run() async {
        var attempt = 0
        while !Task.isCancelled {
            var wait: Double
            let started = now()
            var sawHello = false
            do {
                let descriptor = try await fetchDescriptor()
                lock.withLock { _origin = (descriptor["origin"] as? [String: Any])?["id"] as? String }
                if let hb = descriptor["heartbeat"] as? Double, hb > 0 { lock.withLock { heartbeat = hb } }
                let caps = descriptor["capabilities"] as? [String] ?? []
                let endpoints = descriptor["endpoints"] as? [String: String] ?? [:]
                if caps.contains("events") {
                    setMode(.stream)
                    do {
                        try await stream(endpoints["events"] ?? "activity/v1/events", sawHello: &sawHello)
                        wait = 0   // a clean end of stream: reconnect after the backoff below
                    } catch Failure.http(let code, _) where code == 404 || code == 501 {
                        setMode(.snapshot)
                        try await pollSnapshot(endpoints["snapshot"] ?? "activity/v1/snapshot")
                        continue
                    }
                } else {
                    setMode(.snapshot)
                    try await pollSnapshot(endpoints["snapshot"] ?? "activity/v1/snapshot")
                    continue
                }
            } catch Failure.notServer {
                if await legacyFleet() { continue }
                disconnected("not an activity server")
                attempt = 0
                await sleep(300)
                continue
            } catch Failure.http(let code, let retryAfter) {
                switch code {
                case 400: disconnected("bad request; check the source's config"); await sleep(.infinity); return
                case 401, 403: disconnected("unauthorized"); await sleep(60); continue
                default:
                    disconnected("HTTP \(code)")
                    wait = retryAfter ?? 0
                }
            } catch is CancellationError {
                return
            } catch {
                if Task.isCancelled { return }
                disconnected(Self.describe(error))
                wait = 0
            }
            if sawHello && now().timeIntervalSince(started) >= 30 { attempt = 0 }
            let backoff = Self.backoff(attempt)
            attempt += 1
            await sleep(max(wait, backoff))
        }
    }

    /// 1, 2, 4, 8, 16, then 30 seconds, each varied by plus or minus 20 percent (5.6).
    static func backoff(_ attempt: Int) -> Double {
        let steps: [Double] = [1, 2, 4, 8, 16, 30]
        return steps[min(attempt, steps.count - 1)] * Double.random(in: 0.8...1.2)
    }

    private func setMode(_ m: Mode) { lock.withLock { _mode = m } }

    private func connected() {
        lock.withLock { disconnectedAt = nil }
        store.setStatus(SourceStatus(id: config.id, health: .ok, lastOK: now(), kind: "activity"))
    }

    private func disconnected(_ message: String) {
        let last = store.status(of: config.id)?.lastOK
        lock.withLock { if disconnectedAt == nil { disconnectedAt = now() } }
        store.setStatus(SourceStatus(id: config.id, health: .unavailable, message: message, lastOK: last, kind: "activity"))
        checkStale()
    }

    /// Sleeps in steps of at most a second, checking the stale window as it goes.
    private func sleep(_ seconds: Double) async {
        var left = seconds * timeScale
        while left > 0 && !Task.isCancelled {
            let step = min(left, 1 * max(timeScale, 0.05))
            try? await Task.sleep(nanoseconds: UInt64(step * 1e9))
            left -= step
            checkStale()
        }
    }

    // MARK: Requests

    func url(_ ref: String, query: [URLQueryItem] = []) -> URL {
        let u = URL(string: ref, relativeTo: URL(string: base.absoluteString + "/"))!.absoluteURL
        guard !query.isEmpty, var c = URLComponents(url: u, resolvingAgainstBaseURL: false) else { return u }
        c.queryItems = (c.queryItems ?? []) + query
        return c.url ?? u
    }

    private func request(_ u: URL, timeout: TimeInterval = 10) -> URLRequest {
        var r = URLRequest(url: u, timeoutInterval: timeout)
        r.cachePolicy = .reloadIgnoringLocalCacheData
        for (k, v) in config.headers ?? [:] { r.setValue(v, forHTTPHeaderField: k) }
        if let t = config.token { r.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization") }
        return r
    }

    /// `scope` when not `all`, and every extended state this client knows (3.4), always.
    var scopeQuery: [URLQueryItem] {
        (config.scope == "all" ? [] : [URLQueryItem(name: "scope", value: config.scope)])
            + [URLQueryItem(name: "states", value: Self.acceptedStates)]
    }

    static let acceptedStates = ActivityFeed.extendedStates.map(\.rawValue).joined(separator: ",")

    private func fetchDescriptor() async throws -> [String: Any] {
        let (data, response) = try await session.data(for: request(url(".well-known/activity")))
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 404 { throw Failure.notServer }
        guard code == 200 else { throw Failure.http(code, retryAfter: Self.retryAfter(response)) }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              obj["protocol"] as? String == "activity" else { throw Failure.notServer }
        guard (obj["versions"] as? [Int])?.contains(1) ?? false else { throw Failure.badResponse("no shared version") }
        return obj
    }

    static func retryAfter(_ r: URLResponse?) -> Double? {
        (r as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init)
    }

    static func describe(_ e: Error) -> String {
        if let f = e as? Failure, case .badResponse(let m) = f { return m }
        if let u = e as? URLError {
            switch u.code {
            case .timedOut: return "timed out"
            case .cannotConnectToHost: return "connection refused"
            case .cannotFindHost, .dnsLookupFailed: return "host not found"
            case .networkConnectionLost: return "connection lost"
            case .notConnectedToInternet: return "offline"
            default: return u.localizedDescription
            }
        }
        return "\(e)"
    }

    // MARK: Stream

    private func stream(_ ref: String, sawHello: inout Bool) async throws {
        let q = scopeQuery
        let cur = cursor
        let hb = lock.withLock { heartbeat }
        // The request's idle timeout is the liveness rule: no bytes for 3 heartbeats closes it.
        var r = request(url(ref, query: q), timeout: 3 * hb)
        r.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        if let cur { r.setValue(cur, forHTTPHeaderField: "Last-Event-ID") }
        let (bytes, response) = try await session.bytes(for: r)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw Failure.http(code, retryAfter: Self.retryAfter(response)) }
        var parser = SSEParser()
        var line: [UInt8] = []
        for try await b in bytes {
            if b != 0x0A { line.append(b); continue }
            if line.last == 0x0D { line.removeLast() }
            let text = String(decoding: line, as: UTF8.self)
            line.removeAll(keepingCapacity: true)
            guard let ev = parser.feed(text) else { continue }
            if try apply(ev) { sawHello = true }
        }
        throw Failure.badResponse("stream ended")
    }

    /// Applies one event. Returns true for `hello`. Throws for `bye`, so the caller reconnects.
    @discardableResult
    func apply(_ ev: SSEEvent) throws -> Bool {
        let obj = (try? JSONSerialization.jsonObject(with: Data(ev.data.utf8))) as? [String: Any] ?? [:]
        let data = Data(ev.data.utf8)
        var isHello = false
        switch ev.event {
        case "hello":
            isHello = true
            if let hb = obj["heartbeat"] as? Double, hb > 0 { lock.withLock { heartbeat = hb } }
            if let o = (obj["origin"] as? [String: Any])?["id"] as? String { lock.withLock { _origin = o } }
            recordOriginNames(obj)
            connected()
        case "snapshot":
            try applySnapshot(data)
        case "upsert":
            store.upsert(try items(from: data), defaultSource: "", path: path)
        case "remove":
            let keys = (obj["items"] as? [[String: Any]] ?? []).compactMap { k -> String? in
                guard let s = k["source"] as? String, let i = k["id"] as? String else { return nil }
                return "\(k["origin"] as? String ?? originID ?? "")/\(s)/\(i)"
            }
            store.remove(keys: keys, path: path)
        case "directory":
            if let p = try? VisorJSON.decoder.decode(ActivityDirectory.Patch.self, from: data) {
                store.mergeDirectory(resolve(p), path: path)
            }
        case "status":
            recordOriginNames(obj)
            for o in obj["origins"] as? [[String: Any]] ?? [] where o["gone"] as? Bool == true {
                if let id = o["id"] as? String { store.remove(origin: id, path: path) }
            }
        case "bye":
            throw Failure.http(503, retryAfter: obj["retry"] as? Double)
        default:
            break   // ping, and types this client does not know
        }
        if let id = ev.id, !id.isEmpty { lock.withLock { _cursor = id } }
        return isHello
    }

    private func applySnapshot(_ data: Data) throws {
        let obj = (try JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        if let c = obj["cursor"] as? String { lock.withLock { _cursor = c } }
        if let o = (obj["origin"] as? [String: Any])?["id"] as? String { lock.withLock { _origin = o } }
        recordOriginNames(obj)
        var directory: ActivityDirectory?
        if let d = obj["directory"], let dd = try? JSONSerialization.data(withJSONObject: d),
           let dir = try? VisorJSON.decoder.decode(ActivityDirectory.self, from: dd) {
            directory = resolve(dir)
        }
        store.replacePath(path, with: try items(from: data), directory: directory ?? ActivityDirectory())
    }

    /// Keeps the names a message gives its origin and the origins it relays, for row labels.
    private func recordOriginNames(_ obj: [String: Any]) {
        let all = [obj["origin"] as? [String: Any]].compactMap { $0 } + (obj["origins"] as? [[String: Any]] ?? [])
        for o in all {
            if let id = o["id"] as? String, let name = o["name"] as? String { store.setOriginName(name, for: id) }
        }
    }

    /// Items from `{"items": [...]}`, with the server's origin where one is missing, and relative
    /// references resolved against the base URL (5.8).
    func items(from data: Data) throws -> [ActivityItem] {
        let fallback = originID ?? ""
        return try VisorJSON.decodeItems(data).map { var i = $0; if i.origin.isEmpty { i.origin = fallback }; return resolve(i) }
    }

    private var refBase: URL? { URL(string: base.absoluteString + "/") }

    private func ref(_ s: String?) -> String? {
        guard let s, !s.contains("://"), !s.hasPrefix("data:"), let b = refBase,
              let u = URL(string: s, relativeTo: b) else { return s }
        return u.absoluteString
    }

    func resolve(_ item: ActivityItem) -> ActivityItem {
        var i = item
        i.icon = i.icon?.resolved(against: refBase)
        i.url = ref(i.url); i.webURL = ref(i.webURL)
        i.links = i.links?.map { ActivityItem.Link(label: $0.label, url: ref($0.url) ?? $0.url) }
        return i
    }

    private func resolve(_ p: ActivityDirectory.Project) -> ActivityDirectory.Project {
        var p = p
        p.icon = p.icon?.resolved(against: refBase); p.symbol = p.symbol?.resolved(against: refBase); p.url = ref(p.url)
        return p
    }

    private func resolve(_ p: ActivityDirectory.Person) -> ActivityDirectory.Person {
        var p = p
        p.avatar = p.avatar?.resolved(against: refBase)
        return p
    }

    private func resolve(_ d: ActivityDirectory) -> ActivityDirectory {
        ActivityDirectory(projects: d.projects.mapValues(resolve), people: d.people.mapValues(resolve))
    }

    private func resolve(_ d: ActivityDirectory.Patch) -> ActivityDirectory.Patch {
        ActivityDirectory.Patch(projects: d.projects?.mapValues { $0.map(resolve) }, people: d.people?.mapValues { $0.map(resolve) })
    }

    // MARK: Fallbacks

    /// Conditional GETs of the snapshot, at least 5 seconds apart (5.3). Returns only by throwing.
    private func pollSnapshot(_ ref: String) async throws {
        while !Task.isCancelled {
            var r = request(url(ref, query: scopeQuery))
            if let e = lock.withLock({ etag }) { r.setValue(e, forHTTPHeaderField: "If-None-Match") }
            let (data, response) = try await session.data(for: r)
            let http = response as? HTTPURLResponse
            switch http?.statusCode ?? 0 {
            case 200:
                try applySnapshot(data)
                lock.withLock { etag = http?.value(forHTTPHeaderField: "ETag") }
                connected()
            case 304: connected()
            case let code: throw Failure.http(code, retryAfter: Self.retryAfter(response))
            }
            await sleep(max(5, config.interval))
        }
        throw CancellationError()
    }

    /// A board without v1 (section 10): `<base>/api/fleet` read with the multiplexer adapter on
    /// a 5 second poll. Returns false when that isn't a board either; otherwise loops until the
    /// fleet stops answering, then returns true so the descriptor is tried again.
    private func legacyFleet() async -> Bool {
        let adapter = MultiplexerAdapter()
        var first = true
        while !Task.isCancelled {
            do {
                let (data, response) = try await session.data(for: request(url("api/fleet")))
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure.notServer }
                let items = try adapter.items(from: data).map(resolveLegacy)
                setMode(.legacy)
                store.replacePath(path, with: items.map { var i = $0; i.source = config.id; return i })
                connected()
                first = false
            } catch {
                if first { return false }
                disconnected(Self.describe(error))
                return true
            }
            await sleep(max(5, config.interval))
        }
        return true
    }

    /// The adapter gives root-relative icon paths; resolve them against the base URL.
    private func resolveLegacy(_ i: ActivityItem) -> ActivityItem {
        var i = i
        if let icon = i.icon, icon.url.hasPrefix("/") { i.icon = ActivityIcon(url: String(icon.url.dropFirst()), template: icon.template, color: icon.color) }
        return resolve(i)
    }
}
