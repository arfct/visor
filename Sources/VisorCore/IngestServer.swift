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
///     DELETE /v1/sources/<source>/items        remove all of a source's items
///
/// Bodies are one item, an array of items, or `{"items": [...]}` (see README).
public final class IngestServer: @unchecked Sendable {
    public struct Response: Equatable {
        public var status: Int
        public var body: Data
        static func json(_ status: Int, _ object: Any) -> Response {
            Response(status: status, body: (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data())
        }
    }

    private let store: ActivityStore
    private let listen: VisorConfig.Listen
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "visor.ingest")
    public private(set) var port: UInt16?

    public init(store: ActivityStore, listen: VisorConfig.Listen) {
        self.store = store; self.listen = listen
    }

    /// Starts listening. Port 0 picks a free port; `port` holds the bound one once `ready` fires.
    public func start(ready: (@Sendable (Result<UInt16, Error>) -> Void)? = nil) throws {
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
    }

    public func stop() { listener?.cancel(); listener = nil }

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
            if let req = HTTPRequest.parse(reader.buffer) { return self.send(c, self.handle(req)) }
            if done || error != nil { return self.send(c, .json(400, ["error": "incomplete request"])) }
            self.read(c, reader)
        }
    }

    private func send(_ c: NWConnection, _ r: Response) {
        let reason = [200: "OK", 400: "Bad Request", 401: "Unauthorized", 404: "Not Found",
                      405: "Method Not Allowed", 413: "Payload Too Large"][r.status] ?? "OK"
        var head = "HTTP/1.1 \(r.status) \(reason)\r\nContent-Type: application/json\r\n"
        head += "Content-Length: \(r.body.count)\r\nConnection: close\r\n\r\n"
        c.send(content: Data(head.utf8) + r.body, completion: .contentProcessed { _ in c.cancel() })
    }

    /// Routes one request. Public so tests can call it without a socket.
    public func handle(_ req: HTTPRequest) -> Response {
        if let token = listen.token, req.headers["authorization"] != "Bearer \(token)" {
            return .json(401, ["error": "missing or wrong bearer token"])
        }
        let parts = req.path.split(separator: "?").first.map { $0.split(separator: "/").map(String.init) } ?? []
        guard parts.first == "v1" else { return .json(404, ["error": "not found"]) }
        let route = Array(parts.dropFirst())
        let m = req.method

        if route == ["health"], m == "GET" { return .json(200, ["ok": true]) }
        if route == ["items"], m == "GET" {
            let data = (try? VisorJSON.encoder.encode(["items": store.visible()])) ?? Data("{}".utf8)
            return Response(status: 200, body: data)
        }
        if route == ["items"], m == "POST" {
            return ingest(req.body) { store.upsert($0, defaultSource: "webhook") }
        }
        if route.count >= 3, route[0] == "sources", route[2] == "items" {
            let source = route[1].removingPercentEncoding ?? route[1]
            if route.count == 3, m == "POST" || m == "PUT" {
                return ingest(req.body) { items in
                    let forced = items.map { var i = $0; i.source = source; return i }
                    if m == "PUT" { store.replace(source: source, with: forced) } else { store.upsert(forced, defaultSource: source) }
                    store.setStatus(SourceStatus(id: source, health: .ok, lastOK: Date()))
                }
            }
            if route.count == 3, m == "DELETE" {
                return .json(200, ["removed": store.remove(source: source)])
            }
            if route.count == 4, m == "DELETE" {
                let n = store.remove(source: source, id: route[3].removingPercentEncoding ?? route[3])
                return n > 0 ? .json(200, ["removed": n]) : .json(404, ["error": "no such item"])
            }
        }
        return .json(405, ["error": "unsupported method or path"])
    }

    private func ingest(_ body: Data, _ apply: ([ActivityItem]) -> Void) -> Response {
        do {
            let items = try VisorJSON.decodeItems(body)
            apply(items)
            return .json(200, ["accepted": items.count])
        } catch {
            return .json(400, ["error": "expected an item, an array of items, or {\"items\": [...]}: \(error)"])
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
