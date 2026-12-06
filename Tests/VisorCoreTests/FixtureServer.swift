import Foundation
import Network

/// A small HTTP/1.1 server for tests: each request goes to `handler`, which answers in full or
/// takes the connection as an SSE stream it writes to and closes when it likes.
final class FixtureServer: @unchecked Sendable {
    struct Request {
        var method: String; var path: String; var headers: [String: String]
        /// The query string, without `?`; `path` has none.
        var query: String = ""
    }
    enum Reply {
        case full(Int, [String: String], Data)
        case stream((Stream) -> Void)
        static func json(_ status: Int, _ obj: Any, headers: [String: String] = [:]) -> Reply {
            .full(status, ["Content-Type": "application/json"].merging(headers) { $1 }, try! JSONSerialization.data(withJSONObject: obj))
        }
    }

    final class Stream: @unchecked Sendable {
        let conn: NWConnection
        init(_ c: NWConnection) { conn = c }
        func send(_ text: String) { conn.send(content: Data(text.utf8), completion: .contentProcessed { _ in }) }
        func event(_ name: String, _ obj: Any, id: String? = nil) {
            let data = String(decoding: try! JSONSerialization.data(withJSONObject: obj), as: UTF8.self)
            send((id.map { "id: \($0)\n" } ?? "") + "event: \(name)\ndata: \(data)\n\n")
        }
        func close() { conn.send(content: nil, isComplete: true, completion: .contentProcessed { [conn] _ in conn.cancel() }) }
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "fixture.server")
    private let lock = NSLock()
    private var _requests: [Request] = []
    private var conns: [NWConnection] = []
    var handler: (Request) -> Reply

    var requests: [Request] { lock.withLock { _requests } }
    var port: UInt16 { listener.port!.rawValue }
    var base: String { "http://127.0.0.1:\(port)" }

    init(handler: @escaping (Request) -> Reply) throws {
        self.handler = handler
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: params)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.newConnectionHandler = { [weak self] c in self?.accept(c) }
        listener.start(queue: queue)
        _ = ready.wait(timeout: .now() + 5)
    }

    func stop() {
        listener.cancel()
        lock.withLock { conns.forEach { $0.cancel() }; conns = [] }
    }

    /// Drops every open connection, as a server restart would.
    func dropAll() { lock.withLock { conns.forEach { $0.cancel() }; conns = [] } }

    private func accept(_ c: NWConnection) {
        lock.withLock { conns.append(c) }
        c.start(queue: queue)
        read(c, Data())
    }

    private func read(_ c: NWConnection, _ buf: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, err in
            guard let self else { return }
            var buf = buf
            if let data { buf.append(data) }
            if let end = buf.range(of: Data("\r\n\r\n".utf8)) {
                self.respond(c, String(decoding: buf[..<end.lowerBound], as: UTF8.self))
            } else if !done && err == nil {
                self.read(c, buf)
            }
        }
    }

    private func respond(_ c: NWConnection, _ head: String) {
        let lines = head.components(separatedBy: "\r\n")
        let parts = lines.first?.split(separator: " ") ?? []
        var headers: [String: String] = [:]
        for l in lines.dropFirst() {
            guard let i = l.firstIndex(of: ":") else { continue }
            headers[l[..<i].lowercased()] = l[l.index(after: i)...].trimmingCharacters(in: .whitespaces)
        }
        let target = parts.count > 1 ? String(parts[1]) : ""
        let pq = target.split(separator: "?", maxSplits: 1).map(String.init)
        let req = Request(method: parts.count > 0 ? String(parts[0]) : "", path: pq.first ?? "", headers: headers,
                          query: pq.count > 1 ? pq[1] : "")
        lock.withLock { _requests.append(req) }
        switch handler(req) {
        case .full(let status, let hs, let body):
            var out = "HTTP/1.1 \(status) X\r\nContent-Length: \(body.count)\r\nConnection: close\r\n"
            for (k, v) in hs { out += "\(k): \(v)\r\n" }
            c.send(content: Data((out + "\r\n").utf8) + body, isComplete: true, completion: .contentProcessed { _ in c.cancel() })
        case .stream(let fn):
            let out = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
            c.send(content: Data(out.utf8), completion: .contentProcessed { _ in })
            fn(Stream(c))
        }
    }
}

/// Polls `cond` until it holds or `timeout` passes.
func eventually(_ timeout: TimeInterval = 5, _ cond: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while Date() < end {
        if cond() { return true }
        Thread.sleep(forTimeInterval: 0.02)
    }
    return cond()
}
