import Foundation

/// Starts the push API and every enabled poll source in a config.
public final class ActivityHub: @unchecked Sendable {
    public let store: ActivityStore
    public let config: VisorConfig
    public private(set) var server: IngestServer?
    public private(set) var polls: [PollSource] = []
    public private(set) var problems: [String] = []

    public init(config: VisorConfig, store: ActivityStore = ActivityStore()) {
        self.config = config; self.store = store
    }

    public func start() {
        let s = IngestServer(store: store, listen: config.listen)
        do { try s.start(); server = s } catch { problems.append("push API: \(error)") }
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
