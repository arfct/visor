import Foundation

/// Fetches a URL on an interval and replaces the source's items with what it returns.
/// An unreachable source is marked unavailable; its items are cleared after three misses in a row.
public final class PollSource: @unchecked Sendable {
    public let config: VisorConfig.Source
    private let store: ActivityStore
    private let adapter: any ActivityAdapter
    private let session: URLSession
    private var timer: DispatchSourceTimer?
    private let queue = DispatchQueue(label: "visor.poll")
    private var misses = 0

    public init?(_ config: VisorConfig.Source, store: ActivityStore, session: URLSession? = nil) {
        guard let adapter = ActivityAdapters.named(config.format), URL(string: config.url) != nil else { return nil }
        self.config = config; self.store = store; self.adapter = adapter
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
                    store.replace(source: config.id, with: try adapter.items(from: data).map(resolveIcon))
                    misses = 0
                    store.setStatus(SourceStatus(id: config.id, health: .ok, lastOK: Date()))
                } catch {
                    fail("unreadable \(config.format) response: \(error)")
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

    /// An icon given as a path resolves against the source's URL.
    private func resolveIcon(_ item: ActivityItem) -> ActivityItem {
        guard let icon = item.icon, !icon.contains("://"), let base = URL(string: config.url),
              let url = URL(string: icon, relativeTo: base) else { return item }
        var out = item
        out.icon = url.absoluteString
        return out
    }
}
