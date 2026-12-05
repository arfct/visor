import Foundation

/// Starts the push API and every enabled poll source in a config.
public final class ActivityHub: @unchecked Sendable {
    public let store: ActivityStore
    public private(set) var config: VisorConfig
    public private(set) var server: IngestServer?
    public private(set) var polls: [PollSource] = []
    public private(set) var problems: [String] = []

    public init(config: VisorConfig, store: ActivityStore = ActivityStore()) {
        self.config = config; self.store = store
    }

    public func start() {
        let s = IngestServer(store: store, listen: config.listen)
        do { try s.start(); server = s } catch { problems.append("push API: \(error)") }
        startPolls()
    }

    /// Swaps the poll sources for `sources`: stops every poll, drops their items and statuses,
    /// and starts the enabled ones in the new list. The push API keeps running.
    public func setSources(_ sources: [VisorConfig.Source]) {
        for p in polls {
            p.stop()
            store.remove(source: p.config.id)
            store.removeStatus(of: p.config.id)
        }
        polls = []
        problems = []
        config.sources = sources
        startPolls()
    }

    private func startPolls() {
        for src in config.sources where src.enabled {
            guard src.kind == "poll" else { problems.append("\(src.id): unknown kind \(src.kind)"); continue }
            guard let p = PollSource(src, store: store) else {
                problems.append("\(src.id): bad url or unknown format \(src.format)"); continue
            }
            p.start(); polls.append(p)
        }
    }

    public func stop() { server?.stop(); polls.forEach { $0.stop() } }
}
