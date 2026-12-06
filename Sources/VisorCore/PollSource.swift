import Foundation

/// Fetches a URL on an interval and replaces the source's items with what it returns.
/// An unreachable source is marked unavailable; its items are cleared after three misses in a row.
public final class PollSource: @unchecked Sendable {
    public let config: VisorConfig.Source
    private let store: ActivityStore
    private let session: URLSession
    private var timer: DispatchSourceTimer?
    private let queue = DispatchQueue(label: "visor.poll")
    private var misses = 0

    public init?(_ config: VisorConfig.Source, store: ActivityStore, session: URLSession? = nil) {
        guard URL(string: config.url) != nil else { return nil }
        self.config = config; self.store = store
        if let session { self.session = session } else {
            let c = URLSessionConfiguration.ephemeral
            c.timeoutIntervalForRequest = max(2, min(10, config.interval))
            c.requestCachePolicy = .reloadIgnoringLocalCacheData
            self.session = URLSession(configuration: c)
        }
    }

    public func start() {
        store.setStatus(SourceStatus(id: config.id))
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: config.interval)
        t.setEventHandler { [weak self] in self?.poll() }
        t.resume()
        timer = t
    }

    public func stop() { timer?.cancel(); timer = nil }

    public func poll(completion: (@Sendable () -> Void)? = nil) {
        var req = URLRequest(url: URL(string: config.url)!)
        for (k, v) in config.headers ?? [:] { req.setValue(v, forHTTPHeaderField: k) }
        session.dataTask(with: req) { [self] data, response, error in
            queue.async { [self] in
                defer { completion?() }
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard error == nil, let data, (200..<300).contains(code) else {
                    fail(error.map { $0.localizedDescription } ?? "HTTP \(code)")
                    return
                }
                do {
                    let read = try ActivityAdapters.items(from: data, preferred: config.format)
                    store.replace(source: config.id, with: read.items.map(resolveIcon).map(resolveOrigin))
                    misses = 0
                    store.setStatus(SourceStatus(id: config.id, health: .ok, message: read.format, lastOK: Date()))
                } catch {
                    fail("unreadable response: \(error)")
                }
            }
        }.resume()
    }

    private func fail(_ message: String) {
        misses += 1
        let lastOK = store.status(of: config.id)?.lastOK
        store.setStatus(SourceStatus(id: config.id, health: .unavailable, message: message, lastOK: lastOK))
        if misses >= 3 { store.replace(source: config.id, with: []) }
    }

    /// An item that names no origin runs where the source is: on the source's host, unless that
    /// is this Mac (which the store fills in).
    private func resolveOrigin(_ item: ActivityItem) -> ActivityItem {
        guard item.origin.isEmpty, let h = URL(string: config.url)?.host, !Self.loopback.contains(h) else { return item }
        var item = item
        // An IP address keeps every part: its first label alone names nothing.
        let isIP = h.allSatisfy { $0.isNumber || $0 == "." || $0 == ":" || $0 == "[" || $0 == "]" }
        item.origin = OriginID.sanitize(isIP ? h.replacingOccurrences(of: ".", with: "-") : h)
        return item
    }

    static let loopback: Set<String> = ["localhost", "127.0.0.1", "::1", "[::1]"]

    /// An icon given as a path resolves against the source's URL.
    private func resolveIcon(_ item: ActivityItem) -> ActivityItem {
        var out = item
        out.icon = item.icon?.resolved(against: URL(string: config.url))
        return out
    }
}
