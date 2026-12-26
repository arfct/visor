#if os(macOS)
import Foundation

/// Starts the push API (and the remote protocol on it), every enabled source in a config, and
/// discovery of servers nobody configured (protocol 5.9).
public final class ActivityHub: @unchecked Sendable {
    public let store: ActivityStore
    public private(set) var config: VisorConfig
    public private(set) var server: IngestServer?
    public private(set) var polls: [PollSource] = []
    public private(set) var remotes: [ActivitySource] = []
    /// Configured Paseo daemons (`kind: paseo`, protocol 4.10).
    public private(set) var paseos: [PaseoProvider] = []
    /// Replaces the WebSocket for configured Paseo daemons in tests.
    public var paseoTransport: ((URL) -> PaseoTransport)?
    public private(set) var problems: [String] = []
    /// What discovery found, once it has run.
    public private(set) var discovered: [Discovery.Found] = []
    /// Replaces `tailscale status --json` in tests.
    public var tailnetSuffix: (() -> String?)?
    private let lock = NSLock()
    /// Counts restarts, so a discovery begun before one adds nothing after it.
    private var generation = 0
    /// The local providers (protocol 4), when `providers.auto` is on.
    public private(set) var providers: ProviderHost?

    public init(config: VisorConfig, store: ActivityStore = ActivityStore()) {
        self.config = config; self.store = store
        store.origin = config.originID
    }

    public func start() {
        let s = IngestServer(store: store, listen: config.listen)
        s.allowedHosts = Set(config.listen.hosts)
        s.feed?.originName = config.originName
        var claude: ClaudeCodeProvider?
        if config.providers.auto, !config.providers.disabled.contains("claude-code") { claude = ClaudeCodeProvider(config: config) }
        s.hookSinks = [
            "claude-code": claude ?? HookSessions(source: "claude-code", store: store),
            "codex": HookSessions(source: "codex", store: store),
            "gemini-cli": HookSessions(source: "gemini-cli", store: store),
        ]
        do { try s.start(); server = s } catch {
            problems.append("push API: \(error)")
            store.setStatus(SourceStatus(id: "push", health: .unavailable, message: "\(error)"))
        }
        startPolls()
        if config.providers.auto {
            // Paseo (4.10) is registered but off until enabled in config; see PaseoProvider.enabledByDefault.
            var disabled = Set(config.providers.disabled)
            if !PaseoProvider.enabled(config) { disabled.insert("paseo") }
            let host = ProviderHost(store: store, providers: [claude ?? ClaudeCodeProvider(config: config),
                                                              PaseoProvider(config: config)],
                                    disabled: disabled)
            host.start(); providers = host
        }
        Task { await discover() }
    }

    /// Moves to `new`, a config file edited while Visor runs. A change to the sources alone swaps
    /// them; any other change restarts everything the hub runs. Pushed items stay unless this Mac's
    /// origin id changed, because their keys carry it.
    public func apply(_ new: VisorConfig) {
        guard new != config else { return }
        var sourcesOnly = config
        sourcesOnly.sources = new.sources
        if sourcesOnly == new { return setSources(new.sources) }

        lock.withLock { generation += 1 }
        stop()
        setSources([])
        for p in providers?.all ?? [] { store.replace(source: p.id, with: []); store.removeStatus(of: p.id) }
        providers = nil
        let old = lock.withLock { () -> [ActivitySource] in
            defer { remotes = []; discovered = [] }
            return remotes
        }
        for r in old { store.removePath(r.path); store.removeStatus(of: r.config.id) }
        server = nil
        store.removeStatus(of: "push")
        if new.originID != store.origin {
            store.removePath(ActivityStore.localPath)
            store.origin = new.originID
        }
        config = new
        start()
    }

    /// Swaps the configured sources for `sources`: stops every configured poll and activity
    /// source, drops their items and statuses, and starts the enabled ones in the new list. The
    /// push API, providers and discovered servers keep running.
    public func setSources(_ sources: [VisorConfig.Source]) {
        for p in polls {
            p.stop()
            _ = store.remove(source: p.config.id)
            store.removeStatus(of: p.config.id)
        }
        polls = []
        for p in paseos {
            p.stop()
            _ = store.remove(source: p.id)
            store.removeStatus(of: p.id)
        }
        paseos = []
        let configured = lock.withLock { () -> [ActivitySource] in
            let c = remotes.filter { r in !discovered.contains { $0.url == r.config.url } }
            remotes.removeAll { r in c.contains { $0 === r } }
            return c
        }
        for r in configured { r.stop(); store.removePath(r.path); store.removeStatus(of: r.config.id) }
        problems = []
        config.sources = sources
        startPolls()
    }

    private func startPolls() {
        for src in config.sources where src.enabled {
            if src.kind == "activity" {
                guard let a = ActivitySource(src, store: store) else { problems.append("\(src.id): bad url"); continue }
                a.start(); lock.withLock { remotes.append(a) }; continue
            }
            if src.kind == "paseo" {
                startPaseo(src); continue
            }
            guard src.kind == "poll" else { problems.append("\(src.id): unknown kind \(src.kind)"); continue }
            guard let p = PollSource(src, store: store) else {
                problems.append("\(src.id): bad url \(src.redactedURL)"); continue
            }
            p.start(); polls.append(p)
        }
    }

    private func startPaseo(_ src: VisorConfig.Source) {
        let p: PaseoProvider
        do { p = try PaseoProvider(source: src, makeTransport: paseoTransport) } catch {
            problems.append("\(src.id): \(error)"); return
        }
        let store = self.store, id = src.id
        store.setStatus(SourceStatus(id: id))
        p.onDaemonStatus = { st in
            switch st {
            case .live: store.setStatus(SourceStatus(id: id, health: .ok, message: "paseo daemon", lastOK: Date()))
            case .connecting: break
            case .down(let why, _):
                store.setStatus(SourceStatus(id: id, health: .unavailable, message: why, lastOK: store.status(of: id)?.lastOK))
            case .rejected(let why):
                store.setStatus(SourceStatus(id: id, health: .unavailable, message: "daemon refused: \(why)",
                                             lastOK: store.status(of: id)?.lastOK))
            }
        }
        p.start { items in store.replace(source: id, with: items) }
        paseos.append(p)
    }

    /// Steps 2 and 3 of 5.9, skipping configured URLs and origins already read, and this Visor.
    public func discover() async {
        let begun = lock.withLock { generation }
        let configured = Set(config.sources.filter { $0.kind == "activity" }.map(\.url))
        let found = await Discovery.run(config.discover, skip: configured, suffix: tailnetSuffix)
        for f in found {
            if f.origin == store.origin, f.how == "loopback" { continue }
            let known = lock.withLock { remotes.compactMap(\.originID) }
            if let o = f.origin, known.contains(o) { continue }
            var id = f.origin ?? f.id
            if config.sources.contains(where: { $0.id == id }) { id = f.id }
            guard let a = ActivitySource(.activity(id: id, url: f.url), store: store) else { continue }
            let current = lock.withLock { () -> Bool in
                guard generation == begun else { return false }
                remotes.append(a); discovered.append(f)
                a.start()
                return true
            }
            guard current else { return }
        }
    }

    public func stop() {
        providers?.stop(); server?.stop(); polls.forEach { $0.stop() }; remotes.forEach { $0.stop() }; paseos.forEach { $0.stop() }
    }
}
#endif
