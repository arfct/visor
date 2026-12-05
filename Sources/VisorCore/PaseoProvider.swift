import Darwin
import Foundation

/// Paseo agents from the daemon's agent store (protocol 4.10). Source `paseo`.
///
/// Reads `$PASEO_HOME/agents/<cwd-with-dashes>/<agent-id>.json` (default `~/.paseo`), watched with
/// FSEvents, and `$PASEO_HOME/paseo.pid` to tell whether the daemon is alive. It opens no socket
/// and never reads `local-credential`. Everything about Paseo here was read from source, not from a
/// running daemon; see the "confirm" points of 4.10.
public final class PaseoProvider: ActivityProvider, @unchecked Sendable {
    public let id = "paseo"

    /// Off until the 4.10 "confirm" points are checked on a machine with Paseo; turn it on with
    /// `providers.paseo.enabled: true`. One constant, so shipping it on is a one-line change.
    public static let enabledByDefault = false

    let paseoHome: URL
    let now: () -> Date
    /// Whether the daemon is running. Injected by tests; by default reads `paseo.pid`.
    let daemonAlive: (URL) -> Bool
    let queue = DispatchQueue(label: "visor.provider.paseo")

    private var report: (@Sendable ([ActivityItem]) -> Void)?
    private var watcher: FileWatcher?
    private var homeWatcher: DirectoryWatcher?
    private var records: [String: [String: Any]] = [:]    // by file path
    private var repos: [String: (project: String, gitDir: URL)] = [:]   // by cwd
    private var alive = false

    public var agentsDir: URL { paseoHome.appendingPathComponent("agents") }
    public var pidFile: URL { paseoHome.appendingPathComponent("paseo.pid") }

    public init(paseoHome: URL, now: @escaping () -> Date = Date.init,
                daemonAlive: ((URL) -> Bool)? = nil) {
        self.paseoHome = paseoHome.standardizedFileURL
        self.now = now
        self.daemonAlive = daemonAlive ?? Self.pidFileNamesLiveProcess
    }

    /// `$PASEO_HOME`, else `~/.paseo`, else `providers.paseo.home`.
    public convenience init(config: VisorConfig, home: URL = FileManager.default.homeDirectoryForCurrentUser,
                            env: [String: String] = ProcessInfo.processInfo.environment) {
        var dir = home.appendingPathComponent(".paseo")
        if case .string(let h)? = config.providers.options["paseo"]?["home"] {
            dir = URL(fileURLWithPath: (h as NSString).expandingTildeInPath)
        }
        if let h = env["PASEO_HOME"], !h.isEmpty { dir = URL(fileURLWithPath: (h as NSString).expandingTildeInPath) }
        self.init(paseoHome: dir)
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
            scanAll()
            watcher = FileWatcher(paths: [agentsDir.path], queue: queue) { [weak self] paths in self?.changed(paths) }
            // `paseo.pid` sits beside `agents/`; its creation and removal change the daemon's liveness.
            homeWatcher = DirectoryWatcher(paseoHome, queue: queue) { [weak self] in self?.pidChanged() }
            publish()
        }
    }

    public func stop() {
        queue.sync { watcher?.stop(); watcher = nil; homeWatcher = nil; report = nil }
    }

    /// Reads everything again; tests call this instead of waiting for FSEvents.
    public func rescan() { queue.sync { scanAll(); publish() } }

    /// The items as they stand.
    public func items() -> [ActivityItem] { queue.sync { buildItems() } }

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
        publish()
    }

    private func pidChanged() {
        let a = daemonAlive(pidFile)
        guard a != alive else { return }
        alive = a
        publish()
    }

    private func publish() { report?(buildItems()) }

    // MARK: Items

    func buildItems() -> [ActivityItem] {
        let t = now()
        return records.values.compactMap { item($0, now: t) }.sorted { $0.id < $1.id }
    }

    func item(_ r: [String: Any], now t: Date) -> ActivityItem? {
        func s(_ k: String) -> String? { (r[k] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        guard let id = s("id") else { return nil }
        if s("archivedAt") != nil || (r["internal"] as? Bool) == true || (r["background"] as? Bool) == true { return nil }
        guard var m = PaseoTables.state(r) else { return nil }
        let updated = [s("updatedAt"), s("lastActivityAt")].compactMap { $0.flatMap(Self.date) }.max() ?? t
        // A finished record leaves by the six-hour rule (4.1).
        if m.state == .done, t.timeIntervalSince(updated) >= 6 * 3600 { return nil }
        // The daemon is gone: the record is the last thing it wrote.
        if !alive, s("lastStatus") != "closed" { m = .init(.idle) }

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
        if let cwd, let g = repo(cwd) {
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
    public static let appURL = "paseo://app"

    /// The state of a stored record, or nil when its status is unknown.
    public static func state(_ r: [String: Any]) -> Mapped? {
        if (r["requiresAttention"] as? Bool) == true, let a = r["attentionReason"] as? String, let m = attention[a] { return m }
        return (r["lastStatus"] as? String).flatMap { status[$0] }
    }
}
