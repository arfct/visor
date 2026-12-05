import Darwin
import Foundation

/// Paseo agents (protocol 4.10). Source `paseo` for the local daemon, or a configured source of
/// `kind: paseo` for a remote one.
///
/// Remote sources, and the local one when configured: the daemon's WebSocket, read-only: hello,
/// `fetch_agents_request` with a subscription, `ping`; nothing else can be sent (`PaseoWire`).
/// Local default, and the local fallback while the socket is down: the agent store
/// `$PASEO_HOME/agents/<cwd-with-dashes>/<agent-id>.json` (default `~/.paseo`), watched with
/// FSEvents, with `paseo.pid` telling whether the daemon is alive. `local-credential` is never
/// read. The protocol was read from getpaseo/paseo at `f64d11a`, not run against a daemon.
public final class PaseoProvider: ActivityProvider, @unchecked Sendable {
    public let id: String

    /// Off until the 4.10 "confirm" points are checked on a machine with Paseo; turn it on with
    /// `providers.paseo.enabled: true`. One constant, so shipping it on is a one-line change.
    public static let enabledByDefault = false
    /// Whether the local daemon is read over its socket without being asked to.
    public static let localDaemonByDefault = false

    let paseoHome: URL
    let now: () -> Date
    /// Whether the daemon is running. Injected by tests; by default reads `paseo.pid`.
    let daemonAlive: (URL) -> Bool
    let queue = DispatchQueue(label: "visor.provider.paseo")
    /// The daemon to connect to; nil reads the files only.
    public let endpoint: PaseoWire.Endpoint?
    /// Read the agent store while the daemon is down. Only for a daemon on this machine.
    public let useFiles: Bool
    let makeTransport: ((URL) -> PaseoTransport)?
    /// Daemon status changes, for the hub to show as source status.
    public var onDaemonStatus: (@Sendable (PaseoDaemonClient.Status) -> Void)?

    private var report: (@Sendable ([ActivityItem]) -> Void)?
    private var watcher: FileWatcher?
    private var homeWatcher: DirectoryWatcher?
    private var records: [String: [String: Any]] = [:]    // by file path
    private var repos: [String: (project: String, gitDir: URL)] = [:]   // by cwd
    private var alive = false
    private var client: PaseoDaemonClient?
    /// The daemon's agents while connected and listed; nil otherwise.
    private var daemonAgents: [String: PaseoDaemonSession.Agent]?
    public private(set) var daemonStatus: PaseoDaemonClient.Status?

    public var agentsDir: URL { paseoHome.appendingPathComponent("agents") }
    public var pidFile: URL { paseoHome.appendingPathComponent("paseo.pid") }

    public init(id: String = "paseo", paseoHome: URL, endpoint: PaseoWire.Endpoint? = nil, useFiles: Bool = true,
                now: @escaping () -> Date = Date.init, daemonAlive: ((URL) -> Bool)? = nil,
                makeTransport: ((URL) -> PaseoTransport)? = nil) {
        self.id = id
        self.paseoHome = paseoHome.standardizedFileURL
        self.endpoint = endpoint
        self.useFiles = useFiles
        self.now = now
        self.daemonAlive = daemonAlive ?? Self.pidFileNamesLiveProcess
        self.makeTransport = makeTransport
    }

    /// The local daemon: `$PASEO_HOME`, else `providers.paseo.home`, else `~/.paseo`. The socket is
    /// `providers.paseo.url`, else the `listen` in `paseo.pid`, else `ws://127.0.0.1:6767/ws`,
    /// with `providers.paseo.password` if the daemon has one. Files only unless `daemon: true` or
    /// a `url` or `password` is set.
    public convenience init(config: VisorConfig, home: URL = FileManager.default.homeDirectoryForCurrentUser,
                            env: [String: String] = ProcessInfo.processInfo.environment,
                            makeTransport: ((URL) -> PaseoTransport)? = nil) {
        let opts = config.providers.options["paseo"]
        var dir = home.appendingPathComponent(".paseo")
        if case .string(let h)? = opts?["home"] {
            dir = URL(fileURLWithPath: (h as NSString).expandingTildeInPath)
        }
        if let h = env["PASEO_HOME"], !h.isEmpty { dir = URL(fileURLWithPath: (h as NSString).expandingTildeInPath) }
        var endpoint: PaseoWire.Endpoint?
        // The local default is the agent files (the task's default); a `url` or `password`, or
        // `daemon: true`, switches to the socket with the files as fallback. One line to flip.
        var useDaemon = Self.localDaemonByDefault || opts?["url"] != nil || opts?["password"] != nil
        if case .bool(let b)? = opts?["daemon"] { useDaemon = b }
        if useDaemon {
            var pw: String?
            if case .string(let p)? = opts?["password"] { pw = p }
            var raw = PaseoWire.localURL(pidFile: dir.appendingPathComponent("paseo.pid")) ?? PaseoWire.defaultLocalURL
            if case .string(let u)? = opts?["url"] { raw = u }
            endpoint = try? PaseoWire.endpoint(raw, password: pw)
        }
        self.init(paseoHome: dir, endpoint: endpoint, useFiles: true, makeTransport: makeTransport)
    }

    /// A configured remote daemon: source `id`, socket and password from the source; no files.
    public convenience init(source: VisorConfig.Source, makeTransport: ((URL) -> PaseoTransport)? = nil) throws {
        let e = try PaseoWire.endpoint(source.url, password: source.password)
        self.init(id: source.id, paseoHome: URL(fileURLWithPath: "/nonexistent-paseo-home"), endpoint: e,
                  useFiles: false, makeTransport: makeTransport)
    }

    /// Whether config turns the provider on.
    public static func enabled(_ config: VisorConfig) -> Bool {
        if case .bool(let b)? = config.providers.options["paseo"]?["enabled"] { return b }
        return enabledByDefault
    }

    public var probePaths: [URL] { [agentsDir] }
    public var probeParents: [URL] { [paseoHome, paseoHome.deletingLastPathComponent()] }

    // MARK: Lifecycle

    public func start(report: @escaping @Sendable ([ActivityItem]) -> Void) {
        queue.sync {
            self.report = report
            if useFiles {
                scanAll()
                watcher = FileWatcher(paths: [agentsDir.path], queue: queue) { [weak self] paths in self?.changed(paths) }
                // `paseo.pid` sits beside `agents/`; its creation and removal change the daemon's liveness.
                homeWatcher = DirectoryWatcher(paseoHome, queue: queue) { [weak self] in self?.pidChanged() }
            }
            if let endpoint {
                let c = PaseoDaemonClient(endpoint: endpoint, queue: queue, makeTransport: makeTransport,
                                          onAgents: { [weak self] a in self?.daemonAgents = a; self?.publish() },
                                          onStatus: { [weak self] st in self?.daemonChanged(st) })
                client = c
                c.start()
            }
            publish()
        }
    }

    public func stop() {
        queue.sync {
            client?.stop(); client = nil
            watcher?.stop(); watcher = nil; homeWatcher = nil; report = nil
        }
    }

    private func daemonChanged(_ st: PaseoDaemonClient.Status) {
        daemonStatus = st
        onDaemonStatus?(st)
        if st != .live, daemonAgents != nil {
            daemonAgents = nil   // back to the files (local) or nothing (remote)
            if useFiles { scanAll() }
            publish()
        }
    }

    /// Reads everything again; tests call this instead of waiting for FSEvents.
    public func rescan() { queue.sync { if useFiles { scanAll() }; publish() } }

    /// The items as they stand.
    public func items() -> [ActivityItem] { queue.sync { buildItems() } }

    /// Runs `body` on the provider's queue, after anything already queued.
    public func sync<T>(_ body: () -> T) -> T { queue.sync(execute: body) }

    private func scanAll() {
        records = [:]
        alive = daemonAlive(pidFile)
        guard let e = FileManager.default.enumerator(at: agentsDir, includingPropertiesForKeys: nil,
                                                      options: [.skipsHiddenFiles]) else { return }
        for case let u as URL in e where u.pathExtension == "json" {
            if e.level > 2 { e.skipDescendants(); continue }
            read(u.path)
        }
    }

    /// A file that does not parse is dropped and read again on its next change.
    private func read(_ path: String) {
        guard let d = FileManager.default.contents(atPath: path),
              let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else {
            records.removeValue(forKey: path)
            return
        }
        records[path] = o
    }

    private func changed(_ paths: [String]) {
        for p in paths where p.hasSuffix(".json") {
            if FileManager.default.fileExists(atPath: p) { read(p) } else { records.removeValue(forKey: p) }
        }
        alive = daemonAlive(pidFile)
        if daemonAgents == nil { publish() }
    }

    private func pidChanged() {
        let a = daemonAlive(pidFile)
        guard a != alive else { return }
        alive = a
        if daemonAgents == nil { publish() }
    }

    private func publish() { report?(buildItems()) }

    // MARK: Items

    func buildItems() -> [ActivityItem] {
        let t = now()
        if let agents = daemonAgents {
            return agents.values.compactMap { daemonItem($0, now: t) }.sorted { $0.id < $1.id }
        }
        guard useFiles else { return [] }
        return records.values.compactMap { item($0, now: t) }.sorted { $0.id < $1.id }
    }

    /// An agent from the daemon: the snapshot (messages.ts:1033) maps by the same table as a stored
    /// record, with `status` for `lastStatus`, the first pending permission as `ask`, and project,
    /// branch and worktree from the placement (messages.ts:4741) instead of the git files.
    func daemonItem(_ a: PaseoDaemonSession.Agent, now t: Date) -> ActivityItem? {
        var r = a.agent
        if r["lastStatus"] == nil { r["lastStatus"] = r["status"] }
        guard var item = item(r, now: t, live: true, readGit: a.project == nil) else { return nil }
        if item.state == .needsInput, let p = (r["pendingPermissions"] as? [[String: Any]])?.first {
            item.ask = PaseoTables.ask(p)
        }
        if let p = a.project {
            if let name = p["projectName"] as? String, !name.isEmpty { item.project = name }
            let co = p["checkout"] as? [String: Any]
            if let b = co?["currentBranch"] as? String, !b.isEmpty { item.branch = b }
            if (co?["isPaseoOwnedWorktree"] as? Bool) == true {
                var meta = item.meta ?? [:]
                meta["worktree"] = .bool(true)
                item.meta = meta
            }
        }
        return item
    }

    func item(_ r: [String: Any], now t: Date, live: Bool = false, readGit: Bool = true) -> ActivityItem? {
        func s(_ k: String) -> String? { (r[k] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        guard let id = s("id") else { return nil }
        if s("archivedAt") != nil || (r["internal"] as? Bool) == true || (r["background"] as? Bool) == true { return nil }
        guard var m = PaseoTables.state(r) else { return nil }
        let updated = [s("updatedAt"), s("lastActivityAt")].compactMap { $0.flatMap(Self.date) }.max() ?? t
        // A finished record leaves by the six-hour rule (4.1).
        if m.state == .done, t.timeIntervalSince(updated) >= 6 * 3600 { return nil }
        // The daemon is gone: the record is the last thing it wrote.
        if !live, !alive, s("lastStatus") != "closed" { m = .init(.idle) }

        let cwd = s("cwd")
        var item = ActivityItem(id: id, source: self.id,
                                title: s("title") ?? cwd.map { ($0 as NSString).lastPathComponent } ?? id,
                                state: m.state, updatedAt: updated)
        item.reason = m.reason?.rawValue
        let labels = r["labels"] as? [String: Any]
        item.parent = (labels?[PaseoTables.parentLabel] as? String).flatMap { $0.isEmpty ? nil : $0 }
        item.kind = item.parent == nil ? "session" : "subagent"
        let provider = s("provider")
        item.tool = provider.map { PaseoTables.tools[$0] ?? $0 }
        item.platform = "paseo"
        item.url = PaseoTables.appURL
        item.cwd = cwd
        let runtime = r["runtimeInfo"] as? [String: Any], config = r["config"] as? [String: Any]
        item.model = (runtime?["model"] as? String) ?? (config?["model"] as? String)
        item.startedAt = s("createdAt").flatMap(Self.date)
        if m.fromAttention, let a = s("attentionTimestamp").flatMap(Self.date) { item.stateSince = a }
        if m.state == .needsInput { item.ask = PaseoTables.permissionAsk }
        if m.state == .blocked, let e = s("lastError") { item.detail = e.count > 500 ? String(e.prefix(499)) + "…" : e }
        if m.state.isTerminal { item.endedAt = updated }
        var meta: [String: JSONValue] = [:]
        if let w = s("workspaceId") { meta["workspace"] = .string(w) }
        if let cwd, cwd.hasPrefix(paseoHome.appendingPathComponent("worktrees").path + "/") { meta["worktree"] = .bool(true) }
        item.meta = meta.isEmpty ? nil : meta
        if let p = r["persistence"] as? [String: Any], let prov = p["provider"] as? String,
           let sid = p["sessionId"] as? String, !sid.isEmpty, let src = PaseoTables.sameAsSource[prov] {
            item.sameAs = .init(source: src, id: sid)
        }
        if readGit, let cwd, let g = repo(cwd) {
            item.project = g.project
            item.branch = Self.branch(g.gitDir)
        }
        return item
    }

    // MARK: Git

    /// The main repository's name and the worktree's git directory, found by following `.git`.
    func repo(_ cwd: String) -> (project: String, gitDir: URL)? {
        if let r = repos[cwd] { return r }
        let fm = FileManager.default
        var dir = URL(fileURLWithPath: cwd)
        for _ in 0..<12 {
            let dotGit = dir.appendingPathComponent(".git")
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: dotGit.path, isDirectory: &isDir) {
                var found: (String, URL)
                if isDir.boolValue {
                    found = (dir.lastPathComponent, dotGit)
                } else if let text = try? String(contentsOf: dotGit, encoding: .utf8),
                          let line = text.split(separator: "\n").first(where: { $0.hasPrefix("gitdir:") }) {
                    let raw = line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
                    let gitDir = URL(fileURLWithPath: raw, relativeTo: dir).standardizedFileURL
                    // <main>/.git/worktrees/<name>: the main repository is two levels above `worktrees`.
                    let comps = gitDir.pathComponents
                    if let i = comps.lastIndex(of: "worktrees"), i >= 2, comps[i - 1] == ".git" {
                        found = (comps[i - 2], gitDir)
                    } else {
                        found = (dir.lastPathComponent, gitDir)
                    }
                } else { return nil }
                repos[cwd] = found
                return found
            }
            let up = dir.deletingLastPathComponent()
            if up.path == dir.path { break }
            dir = up
        }
        return nil
    }

    /// The branch `HEAD` names, read each time the item is built; nil when detached.
    static func branch(_ gitDir: URL) -> String? {
        guard let head = try? String(contentsOf: gitDir.appendingPathComponent("HEAD"), encoding: .utf8) else { return nil }
        let h = head.trimmingCharacters(in: .whitespacesAndNewlines)
        return h.hasPrefix("ref: refs/heads/") ? String(h.dropFirst("ref: refs/heads/".count)) : nil
    }

    // MARK: Daemon

    /// `paseo.pid` exists and its `pid` (JSON, or a bare number) names a live process.
    static func pidFileNamesLiveProcess(_ url: URL) -> Bool {
        guard let d = FileManager.default.contents(atPath: url.path) else { return false }
        var pid: Int32?
        if let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] {
            pid = (o["pid"] as? NSNumber)?.int32Value
        } else {
            pid = Int32(String(decoding: d, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        guard let pid, pid > 0 else { return false }
        return kill(pid, 0) == 0 || errno == EPERM
    }

    static func date(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }
}

/// Protocol table 3.3 (Paseo) and the field mappings of 4.10 as data, so a correction is one line.
public enum PaseoTables {
    public struct Mapped: Equatable, Sendable {
        public var state: ActivityItem.State
        public var reason: ActivityItem.Reason?
        /// The state came from `attentionReason`, so `attentionTimestamp` is its `state_since`.
        public var fromAttention = false
        public init(_ state: ActivityItem.State, _ reason: ActivityItem.Reason? = nil, fromAttention: Bool = false) {
            self.state = state; self.reason = reason; self.fromAttention = fromAttention
        }
    }

    /// `attentionReason` while `requiresAttention` is true. Checked before `lastStatus`.
    public static let attention: [String: Mapped] = [
        "permission": .init(.needsInput, .permission, fromAttention: true),
        "error": .init(.blocked, .error, fromAttention: true),
        "finished": .init(.waiting, fromAttention: true),
    ]

    /// `lastStatus` when no attention applies.
    public static let status: [String: Mapped] = [
        "initializing": .init(.queued, .starting),
        "running": .init(.running),
        "idle": .init(.idle),
        "error": .init(.idle),
        "closed": .init(.done),
    ]

    /// `provider` to `tool`; values not listed pass through.
    public static let tools = ["claude": "claude-code", "claude-acp": "claude-code"]

    /// `persistence.provider` to the source `same_as` names; others set no `same_as`.
    public static let sameAsSource = ["claude": "claude-code", "claude-acp": "claude-code", "codex": "codex"]

    public static let parentLabel = "paseo.parent-agent-id"
    public static let permissionAsk = "Allow a tool"

    /// `ask` from a pending permission (messages.ts:661): its title, else description, else the
    /// tool name; at most 200 characters.
    public static func ask(_ p: [String: Any]) -> String {
        let text = ["title", "description", "name"].lazy.compactMap { (p[$0] as? String).flatMap { $0.isEmpty ? nil : $0 } }.first
            ?? permissionAsk
        return text.count > 200 ? String(text.prefix(199)) + "…" : text
    }

    /// `status: idle` with background work still running (messages.ts:1025) is `running`/`background`.
    public static let backgroundWhileIdle = Mapped(.running, .background)
    public static let appURL = "paseo://app"

    /// The state of a stored record, or nil when its status is unknown.
    public static func state(_ r: [String: Any]) -> Mapped? {
        if (r["requiresAttention"] as? Bool) == true, let a = r["attentionReason"] as? String, let m = attention[a] { return m }
        let st = r["lastStatus"] as? String
        if st == "idle", let bw = r["backgroundWork"] as? [String: Any],
           ((bw["runningCount"] as? Int) ?? (bw["count"] as? Int) ?? 0) > 0 { return backgroundWhileIdle }
        return st.flatMap { status[$0] }
    }
}
