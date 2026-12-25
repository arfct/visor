#if os(macOS)
import Foundation

/// Claude Code sessions from their transcripts (protocol 4.2), enriched by the Claude desktop
/// app's session files (4.3). Source `claude-code`.
public final class ClaudeCodeProvider: ActivityProvider, @unchecked Sendable {
    public let id = "claude-code"
    public static let desktopBundleID = "com.anthropic.claudefordesktop"
    /// Posted (on the default center) when the desktop app launches or quits, so the provider
    /// re-judges `turnOpenAt` (4.3). The Visor app posts it; VisorCore has no AppKit.
    public static let desktopAppChanged = Notification.Name("VisorClaudeDesktopAppChanged")
    /// Whether the desktop app is running. VisorCore cannot ask AppKit, so the Visor app sets
    /// this at launch; by default the app is assumed to be running.
    nonisolated(unsafe) public static var desktopAppRunning: @Sendable () -> Bool = { true }

    let home: URL
    let env: [String: String]
    let idleAfter: TimeInterval
    let extraRoots: [URL]
    let now: () -> Date
    let queue = DispatchQueue(label: "visor.provider.claude-code")
    /// The desktop app's `claude-code-sessions` directory.
    let desktopDir: URL
    /// Whether the desktop app is running: while it is not, `turnOpenAt` is ignored (4.3).
    let desktopRunning: () -> Bool
    private var appObserver: NSObjectProtocol?

    private var report: (@Sendable ([ActivityItem]) -> Void)?
    private var watcher: FileWatcher?
    private lazy var timers = TransitionTimers(queue: queue, now: now)
    private var sessions: [String: Transcript] = [:]           // by file path
    private var desktop: [String: DesktopSession] = [:]        // by file path
    private var hooks: [String: HookState] = [:]               // by session id
    private var gitRoots: [String: String] = [:]

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                env: [String: String] = ProcessInfo.processInfo.environment,
                idleAfter: TimeInterval = 900, patterns: [String] = ["~/.claude", "~/.claude-*"], roots: [URL] = [],
                now: @escaping () -> Date = Date.init, desktopRunning: (() -> Bool)? = nil) {
        self.patterns = patterns
        self.desktopRunning = desktopRunning ?? { ClaudeCodeProvider.desktopAppRunning() }
        self.home = home; self.env = env; self.idleAfter = idleAfter; self.extraRoots = roots; self.now = now
        desktopDir = home.appendingPathComponent("Library/Application Support/Claude/claude-code-sessions")
    }

    // MARK: Discovery

    /// Root patterns from `providers.claude-code.roots`; a trailing `*` matches names in the parent.
    let patterns: [String]

    /// The roots matching `patterns` that hold `projects/`, plus `$CLAUDE_CONFIG_DIR` and `roots`.
    public func roots() -> [URL] {
        let fm = FileManager.default
        var out: [URL] = []
        for pat in patterns {
            let expanded = pat.hasPrefix("~/") ? home.path + pat.dropFirst(1) : pat
            if expanded.hasSuffix("*") {
                let url = URL(fileURLWithPath: String(expanded.dropLast()))
                let parent = url.deletingLastPathComponent(), prefix = url.lastPathComponent
                let names = (try? fm.contentsOfDirectory(atPath: parent.path)) ?? []
                out += names.sorted().filter { $0.hasPrefix(prefix) }.map { parent.appendingPathComponent($0) }
            } else {
                out.append(URL(fileURLWithPath: expanded))
            }
        }
        if let d = env["CLAUDE_CONFIG_DIR"], !d.isEmpty { out.append(URL(fileURLWithPath: (d as NSString).expandingTildeInPath)) }
        out += extraRoots
        var seen = Set<String>()
        return out.map(\.standardizedFileURL).filter { r in
            var dir: ObjCBool = false
            return fm.fileExists(atPath: r.appendingPathComponent("projects").path, isDirectory: &dir) && dir.boolValue && seen.insert(r.path).inserted
        }
    }

    public var probePaths: [URL] { roots().map { $0.appendingPathComponent("projects") } + [desktopDir] }
    public var probeParents: [URL] {
        let parents = patterns.map { p -> URL in
            let e = p.hasPrefix("~/") ? home.path + p.dropFirst(1) : p
            return URL(fileURLWithPath: e).deletingLastPathComponent()
        }
        return parents + [desktopDir.deletingLastPathComponent()]
    }

    /// From `providers.claude-code` options.
    public convenience init(config: VisorConfig) {
        let o = config.providers.options["claude-code"] ?? [:]
        var pats: [String] = ["~/.claude", "~/.claude-*"]
        if case .array(let a)? = o["roots"] { pats = a.compactMap { if case .string(let s) = $0 { return s } else { return nil } } }
        self.init(idleAfter: config.idleAfter, patterns: pats)
    }

    /// `danvers` for `~/.claude-danvers`; nil for `~/.claude` and roots named otherwise.
    static func seat(_ root: URL) -> String? {
        let n = root.lastPathComponent
        return n.hasPrefix(".claude-") ? String(n.dropFirst(".claude-".count)) : nil
    }

    // MARK: Lifecycle

    public func start(report: @escaping @Sendable ([ActivityItem]) -> Void) {
        queue.sync {
            self.report = report
            scanAll()
            let dirs = roots().map { $0.appendingPathComponent("projects").path }
                + (FileManager.default.fileExists(atPath: desktopDir.path) ? [desktopDir.path] : [])
            watcher = FileWatcher(paths: dirs, queue: queue) { [weak self] paths in self?.changed(paths) }
            appObserver = NotificationCenter.default.addObserver(forName: Self.desktopAppChanged, object: nil, queue: nil) { [weak self] _ in
                self?.queue.async { self?.publish() }
            }
            publish()
        }
    }

    public func stop() {
        queue.sync {
            watcher?.stop(); watcher = nil; timers.cancelAll(); report = nil
            if let o = appObserver { NotificationCenter.default.removeObserver(o); appObserver = nil }
        }
    }

    /// Reads everything again; tests call this instead of waiting for FSEvents.
    public func rescan() { queue.sync { scanAll(); publish() } }

    /// The items as they stand.
    public func items() -> [ActivityItem] { queue.sync { buildItems() } }

    private func scanAll() {
        let fm = FileManager.default
        let cutoff = now().addingTimeInterval(-6 * 3600)
        if let e = fm.enumerator(at: desktopDir, includingPropertiesForKeys: nil) {
            for case let u as URL in e where u.lastPathComponent.hasPrefix("local_") && u.pathExtension == "json" {
                readDesktop(u.path)
            }
        }
        // A desktop session active in the last week is read however old its transcript, in case
        // it needs input (buildItems keeps it only then, 4.3).
        let week = now().addingTimeInterval(-DesktopSession.needsInputKeptFor)
        let asking = Set(desktop.values.filter { !$0.isArchived && ($0.lastActivityAt ?? .distantPast) >= week }
            .compactMap(\.cliSessionId))
        for root in roots() {
            let projects = root.appendingPathComponent("projects")
            guard let e = fm.enumerator(at: projects, includingPropertiesForKeys: [.contentModificationDateKey],
                                        options: [.skipsHiddenFiles]) else { continue }
            for case let u as URL in e where u.pathExtension == "jsonl" {
                if e.level > 4 { e.skipDescendants(); continue }
                let m = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                if m >= cutoff || asking.contains(u.deletingPathExtension().lastPathComponent) { readTranscript(u.path, root: root) }
            }
        }
    }

    private func changed(_ paths: [String]) {
        // FSEvents reports real paths (/private/var/...), so match against resolved roots.
        let rootList = roots()
        let real = Dictionary(rootList.map { (Self.realPath($0.path), $0) }, uniquingKeysWith: { a, _ in a })
        let deskReal = Self.realPath(desktopDir.path)
        for raw in Set(paths) {
            var p = raw
            for (r, root) in real where raw.hasPrefix(r + "/") { p = root.path + raw.dropFirst(r.count) }
            if raw.hasPrefix(deskReal + "/") { p = desktopDir.path + raw.dropFirst(deskReal.count) }
            if p.hasSuffix(".jsonl"), let root = rootList.first(where: { p.hasPrefix($0.path + "/") }) {
                if FileManager.default.fileExists(atPath: p) { readTranscript(p, root: root) } else { sessions.removeValue(forKey: p) }
            } else if p.hasPrefix(desktopDir.path + "/"), (p as NSString).lastPathComponent.hasPrefix("local_") {
                if FileManager.default.fileExists(atPath: p) { readDesktop(p) } else { desktop.removeValue(forKey: p) }
            }
        }
        publish()
    }

    /// realpath(3); Foundation's symlink resolution turns /private/var back into /var.
    static func realPath(_ p: String) -> String {
        guard let r = realpath(p, nil) else { return p }
        defer { free(r) }
        return String(cString: r)
    }

    private func publish() {
        report?(buildItems())
    }

    // MARK: Transcripts

    /// What the provider keeps per transcript between reads.
    struct Transcript {
        var path: String
        var root: URL
        var summary: TranscriptSummary
        var modified: Date
        var size: UInt64
    }

    private func readTranscript(_ path: String, root: URL) {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let size = (attrs[.size] as? NSNumber)?.uint64Value else { return }
        let modified = attrs[.modificationDate] as? Date ?? now()
        if let old = sessions[path], old.size == size, old.modified == modified { return }
        guard let h = FileHandle(forReadingAtPath: path) else { return }
        defer { try? h.close() }
        var summary = sessions[path]?.summary ?? TranscriptSummary()
        let tailSize: UInt64 = 64 * 1024
        if sessions[path] == nil && size > tailSize {
            // First read of a long transcript: titles can be anywhere, so pick them out cheaply,
            // then read the tail properly.
            if let all = try? h.readToEnd() { summary.scanTitles(all) }
        }
        let offset = size > tailSize ? size - tailSize : 0
        try? h.seek(toOffset: offset)
        let tail = (try? h.readToEnd()) ?? Data()
        summary.read(tail, dropFirstLine: offset > 0)
        sessions[path] = Transcript(path: path, root: root, summary: summary, modified: modified, size: size)
    }

    // MARK: Desktop app

    private func readDesktop(_ path: String) {
        guard let data = FileManager.default.contents(atPath: path), let s = DesktopSession(data) else { return }
        desktop[path] = s
    }

    // MARK: Hooks (4.2, 4.9)

    struct HookState {
        var state: ActivityItem.State
        var reason: String?
        var endReason: String?
        var detail: String?
        var ask: String?
        var at: Date
        var cwd: String?
        var transcriptPath: String?
    }

    /// Applies a hook's state to a session. It holds until a later hook or a newer user record.
    /// `event`, when given, supplies the reason and the `SessionEnd` rule (4.2).
    public func applyHook(sessionID: String, state: ActivityItem.State?, detail: String?, ask: String?,
                          cwd: String?, transcriptPath: String?, event: HookEvent? = nil) {
        queue.sync {
            let previous = currentState(sessionID)
            var h = hooks[sessionID] ?? HookState(state: .idle, at: now())
            let e = event ?? HookEvent(source: id, sessionID: sessionID, state: state)
            if let (s, reason) = e.resolved(previous: previous) {
                h.state = s
                h.reason = reason
                h.detail = detail
                h.ask = s == .needsInput ? ask : nil
                h.endReason = e.endReason ?? h.endReason
            }
            h.at = now()
            h.cwd = cwd ?? h.cwd
            h.transcriptPath = transcriptPath ?? h.transcriptPath
            hooks[sessionID] = h
            if let t = transcriptPath, let root = roots().first(where: { t.hasPrefix($0.path + "/") }),
               FileManager.default.fileExists(atPath: t) {
                readTranscript(t, root: root)
            }
            publish()
        }
    }

    /// The state a session shows now: its hook's while that holds, else the transcript's.
    func currentState(_ sid: String) -> ActivityItem.State? {
        let s = sessions.values.first { (($0.path as NSString).lastPathComponent as NSString).deletingPathExtension == sid }
        if let h = hooks[sid], h.at >= (s?.summary.lastUserAt ?? .distantPast) { return h.state }
        return s.flatMap { Self.infer($0.summary, modified: $0.modified, now: now(), idleAfter: idleAfter).state }
    }

    // MARK: Items

    func buildItems() -> [ActivityItem] {
        let t = now()
        let appRunning = desktop.isEmpty ? true : desktopRunning()
        var out: [String: ActivityItem] = [:]
        var nextTimes: [String: Date] = [:]
        var desk: [String: DesktopSession] = [:]
        for d in desktop.values { if let sid = d.cliSessionId { desk[sid] = d } }
        var base: [String: (inf: Inference, pending: String?, modified: Date, turnAt: Date?, path: String?)] = [:]
        for s in sessions.values {
            let sid = ((s.path as NSString).lastPathComponent as NSString).deletingPathExtension
            var inf = Self.infer(s.summary, modified: s.modified, now: t, idleAfter: idleAfter)
            if inf.state == nil { continue }
            // A desktop session's lifetime is decided once its state is (4.3), below.
            if t.timeIntervalSince(s.modified) >= 6 * 3600 && inf.state != .needsInput && desk[sid].map({ !$0.isArchived }) != true { continue }
            if let h = hooks[sid], h.at >= (s.summary.lastUserAt ?? .distantPast) {
                inf.state = h.state; inf.reason = h.reason; inf.detail = h.detail ?? inf.detail; inf.ask = h.ask; inf.next = nil
            }
            var item = ActivityItem(id: sid, source: id, title: s.summary.title(cwd: s.summary.cwd) ?? sid,
                                    state: inf.state ?? .idle, updatedAt: s.modified)
            item.kind = s.summary.isSidechain ? "subagent" : "session"
            item.tool = "claude-code"
            item.platform = "cli"
            item.reason = inf.reason
            item.detail = inf.detail
            item.ask = inf.ask
            item.stateSince = inf.since
            item.cwd = s.summary.cwd
            item.branch = s.summary.branch
            item.model = s.summary.model
            item.startedAt = s.summary.firstAt
            if inf.state == .done { item.endedAt = s.modified }
            if let cwd = s.summary.cwd { item.project = project(cwd) }
            if let seat = Self.seat(s.root) { item.meta = ["seat": .string(seat)] }
            if let r = hooks[sid]?.endReason { item.meta = (item.meta ?? [:]).merging(["end_reason": .string(r)]) { $1 } }
            // Subagent transcripts live at <session>/subagents/<agent>.jsonl.
            let comps = s.path.split(separator: "/")
            if comps.count >= 3, comps[comps.count - 2] == "subagents" {
                item.parent = String(comps[comps.count - 3])
                item.kind = "subagent"
            }
            out[sid] = item
            if let n = inf.next { nextTimes[s.path] = n }
            base[sid] = (inf, s.summary.lastTurn?.role == "assistant" ? s.summary.lastTurn?.pendingTools.first?.name : nil, s.modified,
                         [s.summary.lastTurn?.at, hooks[sid]?.at].compactMap { $0 }.max(), s.path)
        }
        // Sessions known only from hooks (no transcript yet).
        for (sid, h) in hooks where out[sid] == nil && t.timeIntervalSince(h.at) < 6 * 3600 {
            var item = ActivityItem(id: sid, source: id, title: h.cwd.map { ($0 as NSString).lastPathComponent } ?? sid,
                                    state: h.state, updatedAt: h.at)
            item.kind = "session"; item.tool = "claude-code"; item.platform = "cli"
            item.reason = h.reason; item.detail = h.detail; item.ask = h.ask; item.cwd = h.cwd
            if let r = h.endReason { item.meta = ["end_reason": .string(r)] }
            if let cwd = h.cwd { item.project = project(cwd) }
            out[sid] = item
            base[sid] = (Inference(state: h.state, rule: 0, reason: h.reason, detail: h.detail, ask: h.ask, since: h.at), nil, h.at, h.at, nil)
        }
        for d in desktop.values {
            guard let sid = d.cliSessionId, var item = out[sid] else { continue }
            if d.isArchived { out.removeValue(forKey: sid); continue }
            item.title = d.title ?? item.title
            item.tool = "claude-desktop"
            item.platform = "desktop"
            item.url = d.appURL
            item.cwd = d.cwd ?? item.cwd
            item.model = d.model ?? item.model
            item.startedAt = d.createdAt ?? item.startedAt
            if let a = d.lastActivityAt, a > item.updatedAt { item.updatedAt = a }
            if let b = base[sid], let r = d.resolve(base: b.inf, pending: b.pending, modified: b.modified, now: t,
                                                    idleAfter: idleAfter, appRunning: appRunning) {
                item.state = r.state
                item.reason = r.reason
                item.detail = r.detail ?? item.detail
                item.ask = r.state == .needsInput ? r.ask : nil
                item.stateSince = r.since ?? item.stateSince
                item.endedAt = nil
                if r.state == .waiting, r.reason != "review", let since = r.since, let p = b.path {
                    let n = since.addingTimeInterval(idleAfter)
                    nextTimes[p] = min(nextTimes[p] ?? n, n)
                }
            }
            item.unread = d.unread
            // The app rewrites both files when a session is only opened, which moves lastActivityAt
            // and the transcript's modification time. A turn that is over ages from its end.
            if item.state != .running, let edge = d.lastTurnEdgeAt {
                item.updatedAt = max(edge, base[sid]?.turnAt ?? edge)
            }
            // Lifetime (4.3): six hours after the last turn; a session needing input stays
            // up to a week after lastActivityAt, with a ttl so the store (2.4) keeps it as long.
            item.ttl = nil
            if item.state == .needsInput {
                let ttl = d.needsInputTTL(modified: base[sid]?.modified ?? item.updatedAt, updatedAt: item.updatedAt)
                if t.timeIntervalSince(item.updatedAt) >= ttl { out.removeValue(forKey: sid); continue }
                item.ttl = ttl
            } else if t.timeIntervalSince(item.updatedAt) >= DesktopSession.keptFor {
                out.removeValue(forKey: sid); continue
            }
            if let s = d.wrapUp { item.summary = [s] }
            out[sid] = item
        }
        for path in sessions.keys {
            timers.set(path, at: nextTimes[path]) { [weak self] in self?.publish() }
        }
        return out.values.sorted { $0.id < $1.id }
    }

    /// The last path component of the git root above `cwd`, else of `cwd`.
    func project(_ cwd: String) -> String {
        if let p = gitRoots[cwd] { return p }
        var dir = URL(fileURLWithPath: cwd)
        var found: String?
        for _ in 0..<12 {
            if FileManager.default.fileExists(atPath: dir.appendingPathComponent(".git").path) { found = dir.lastPathComponent; break }
            let up = dir.deletingLastPathComponent()
            if up.path == dir.path { break }
            dir = up
        }
        let p = found ?? URL(fileURLWithPath: cwd).lastPathComponent
        gitRoots[cwd] = p
        return p
    }

    // MARK: Inference (4.2 state rules)

    public struct Inference: Equatable {
        public var state: ActivityItem.State?
        public var rule: Int
        /// The reason of 3.2 the rule gives, if any.
        public var reason: String? = nil
        public var detail: String?
        public var ask: String?
        public var since: Date?
        /// When the state changes with the clock alone.
        public var next: Date?
    }

    /// Rule 2: the tools that ask a person, and the reason each gives (3.3).
    static let askTools: [String: ActivityItem.Reason] = ["AskUserQuestion": .question, "ExitPlanMode": .plan]

    public static func infer(_ s: TranscriptSummary, modified: Date, now: Date, idleAfter: TimeInterval = 900) -> Inference {
        let quiet = now.timeIntervalSince(modified)
        if s.lastType == "cost-state" { return Inference(state: .done, rule: 1, since: modified) }
        if let last = s.lastTurn, last.role == "assistant" {
            let pending = last.pendingTools
            if let ask = pending.first(where: { askTools[$0.name] != nil }) {
                return Inference(state: .needsInput, rule: 2, reason: askTools[ask.name]?.rawValue, detail: ask.name,
                                 ask: ask.question ?? "Approve the plan?", since: last.at)
            }
            if let tool = pending.first {
                if quiet < 600 { return Inference(state: .running, rule: 3, detail: tool.name, since: last.at, next: modified.addingTimeInterval(600)) }
                return Inference(state: .waiting, rule: 4, detail: "quiet; may be waiting for permission", since: modified.addingTimeInterval(600))
            }
            if last.stopReason == "end_turn" || last.stopReason == nil {
                let at = last.at ?? modified
                if now.timeIntervalSince(at) < idleAfter { return Inference(state: .waiting, rule: 5, since: at, next: at.addingTimeInterval(idleAfter)) }
                return Inference(state: .idle, rule: 6, since: at.addingTimeInterval(idleAfter))
            }
        }
        if let last = s.lastTurn, last.role == "user", quiet < 120 {
            return Inference(state: .running, rule: 7, since: last.at, next: modified.addingTimeInterval(120))
        }
        return Inference(state: .idle, rule: 8, since: modified)
    }
}

/// What the state rules need from a transcript, built from its records in order.
public struct TranscriptSummary: Equatable {
    public struct Tool: Equatable { var name: String; var id: String; var question: String? }
    public struct Turn: Equatable {
        public var role: String
        public var at: Date?
        public var stopReason: String?
        /// Tool calls of the trailing assistant records not yet answered by a `tool_result`.
        public var pendingTools: [Tool] = []
    }

    public var lastType: String?
    public var lastTurn: Turn?
    public var lastUserAt: Date?
    public var firstAt: Date?
    public var customTitle, agentName, lastPrompt: String?
    public var cwd, branch, model: String?
    public var isSidechain = false

    public init() {}

    nonisolated(unsafe) static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    nonisolated(unsafe) static let isoPlain = ISO8601DateFormatter()

    static func date(_ v: Any?) -> Date? {
        guard let s = v as? String else { return nil }
        return iso.date(from: s) ?? isoPlain.date(from: s)
    }

    public func title(cwd: String?) -> String? {
        if let t = customTitle?.nonEmpty { return t }
        if let t = agentName?.nonEmpty { return t }
        if let t = lastPrompt?.nonEmpty { return t.count > 80 ? String(t.prefix(79)) + "…" : t }
        return cwd.map { ($0 as NSString).lastPathComponent }
    }

    /// Picks title records out of a whole file without parsing every line.
    mutating func scanTitles(_ data: Data) {
        for line in data.split(separator: 0x0A) {
            guard line.count < 64 * 1024 else { continue }
            let s = String(decoding: line.prefix(200), as: UTF8.self)
            guard s.contains("custom-title") || s.contains("agent-name") || s.contains("last-prompt") else { continue }
            if let o = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] { applyTitle(o) }
        }
    }

    private mutating func applyTitle(_ o: [String: Any]) {
        switch o["type"] as? String {
        case "custom-title": customTitle = (o["customTitle"] as? String) ?? customTitle
        case "agent-name": agentName = (o["agentName"] as? String) ?? agentName
        case "last-prompt": lastPrompt = (o["lastPrompt"] as? String) ?? lastPrompt
        default: break
        }
    }

    /// Reads records in order. `dropFirstLine` skips a line cut by reading from the middle.
    public mutating func read(_ data: Data, dropFirstLine: Bool = false) {
        var lines = data.split(separator: 0x0A, omittingEmptySubsequences: true)
        if dropFirstLine, !lines.isEmpty { lines.removeFirst() }
        for line in lines {
            guard let o = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  let type = o["type"] as? String else { continue }
            apply(type, o)
        }
    }

    mutating func apply(_ type: String, _ o: [String: Any]) {
        let at = Self.date(o["timestamp"])
        if firstAt == nil, let at { firstAt = at }
        if let c = o["cwd"] as? String { cwd = c }
        if let b = o["gitBranch"] as? String, !b.isEmpty { branch = b }
        if o["isSidechain"] as? Bool == true { isSidechain = true }
        switch type {
        case "user":
            lastType = type
            lastUserAt = at ?? lastUserAt
            let content = (o["message"] as? [String: Any])?["content"]
            let answered = Set((content as? [[String: Any]] ?? []).filter { $0["type"] as? String == "tool_result" }
                .compactMap { $0["tool_use_id"] as? String })
            if var turn = lastTurn, turn.role == "assistant", !answered.isEmpty {
                // A tool result answers calls; the turn goes on, so the assistant stays last
                // unless every call is answered.
                turn.pendingTools.removeAll { answered.contains($0.id) }
                if turn.pendingTools.isEmpty { lastTurn = Turn(role: "user", at: at) } else { lastTurn = turn }
            } else {
                lastTurn = Turn(role: "user", at: at)
            }
        case "assistant":
            lastType = type
            let msg = o["message"] as? [String: Any] ?? [:]
            if let m = (o["requestedModel"] as? String) ?? (msg["model"] as? String), !m.hasPrefix("<") { model = m }
            let tools = (msg["content"] as? [[String: Any]] ?? []).filter { $0["type"] as? String == "tool_use" }.map { b -> Tool in
                let input = b["input"] as? [String: Any]
                let q = ((input?["questions"] as? [[String: Any]])?.first?["question"] as? String) ?? (input?["question"] as? String)
                return Tool(name: b["name"] as? String ?? "tool", id: b["id"] as? String ?? "", question: q)
            }
            var turn = (lastTurn?.role == "assistant") ? lastTurn! : Turn(role: "assistant")
            turn.at = at ?? turn.at
            turn.stopReason = msg["stop_reason"] as? String
            turn.pendingTools += tools
            lastTurn = turn
        case "custom-title", "agent-name", "last-prompt":
            applyTitle(o)
        default:
            lastType = type
        }
    }
}

/// One `local_<uuid>.json` of the Claude desktop app (4.3).
///
/// The app keeps more state in memory than it writes here (a live permission prompt, background
/// tasks, scheduled wake-ups); `resolve` maps only what the file holds, plus the transcript.
struct DesktopSession: Equatable {
    var sessionId, cliSessionId, title, cwd, model: String?
    var createdAt, lastActivityAt, lastTurnEdgeAt, turnOpenAt, lastFocusedAt, errorAt: Date?
    var isArchived = false
    var hasError = false
    var interruptedAtPermissionsCard = false
    /// The post-turn summary as the app shows it, `turnWrapUp` folded in (`effectiveSummary`).
    /// `ask` is the effective `needs_action`; `wrapUp` is `turnWrapUp.description`.
    var statusCategory, statusDetail, ask, wrapUp: String?

    /// The question shown to the person: the first non-empty of the effective `needs_action`,
    /// `status_detail` and `turnWrapUp.description`, the app's order (4.3).
    var question: String? { ask ?? statusDetail ?? wrapUp }

    /// The app shows a turn error, and a `failed` summary, for a week after `lastActivityAt`.
    static let errorShownFor: TimeInterval = 7 * 86400
    /// A desktop session needing input stays up to this long after `lastActivityAt` (4.3).
    static let needsInputKeptFor: TimeInterval = 7 * 86400
    /// Any other desktop session goes this long after its last turn (4.3).
    static let keptFor: TimeInterval = 6 * 3600
    /// An open turn this quiet is a crashed one, not a running one.
    static let openTurnLimit: TimeInterval = 6 * 3600

    /// Opens this session in the app: `claude://code/continue?session=<sessionId>`, the link the
    /// app's own Dock menu and Spotlight entries use. The app takes only a `local_` id; any other
    /// session opens the app.
    var appURL: String {
        guard let id = sessionId, id.range(of: "^local_[A-Za-z0-9-]{1,64}$", options: .regularExpression) != nil
        else { return "claude://" }
        return "claude://code/continue?session=\(id)&source=visor"
    }

    init?(_ data: Data) {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        func ms(_ k: String) -> Date? {
            guard let n = o[k] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
            return Date(timeIntervalSince1970: n.doubleValue / 1000)
        }
        sessionId = o["sessionId"] as? String
        cliSessionId = o["cliSessionId"] as? String
        title = (o["title"] as? String)?.nonEmpty
        cwd = o["cwd"] as? String
        model = o["model"] as? String
        createdAt = ms("createdAt"); lastActivityAt = ms("lastActivityAt"); lastTurnEdgeAt = ms("lastTurnEdgeAt")
        turnOpenAt = ms("turnOpenAt"); lastFocusedAt = ms("lastFocusedAt"); errorAt = ms("errorAt")
        isArchived = o["isArchived"] as? Bool ?? false
        hasError = o["error"].map { !($0 is NSNull) && ($0 as? String)?.isEmpty != true } ?? false
        interruptedAtPermissionsCard = o["interruptedAtPermissionsCard"] as? Bool ?? false
        let e = Self.effectiveSummary(o["postTurnSummary"] as? [String: Any], wrapUp: o["turnWrapUp"] as? [String: Any])
        statusCategory = e.category
        statusDetail = e.detail
        ask = e.needsAction
        wrapUp = e.description
    }

    /// The app's own fold of `turnWrapUp` into `postTurnSummary`: a wrap-up naming something
    /// the person must do makes it `blocked` with that as the ask; one that doesn't turns a
    /// `blocked` or `need_input` summary into `review_ready`; `failed` stays.
    static func effectiveSummary(_ pts: [String: Any]?, wrapUp: [String: Any]?)
        -> (category: String?, detail: String?, needsAction: String?, description: String?) {
        let cat = pts?["status_category"] as? String
        let detail = (pts?["status_detail"] as? String)?.nonEmpty
        let needs = (pts?["needs_action"] as? String)?.nonEmpty
        guard let w = wrapUp else { return (cat, detail, needs, nil) }
        // As the app tests it: any `needsUser`, even an empty one, makes the summary `blocked`.
        let hasUser = w["needsUser"] != nil
        let user = (w["needsUser"] as? String)?.nonEmpty
        let failed = cat == "failed"
        let category: String? = failed ? "failed"
            : hasUser ? "blocked"
            : (cat == "blocked" || cat == "need_input") ? "review_ready" : cat
        return (category, detail, hasUser ? user : failed ? needs : nil, (w["description"] as? String)?.nonEmpty)
    }

    /// The `ttl` of a session in `needs_input`, counted from `updatedAt`: it ends a week after
    /// `lastActivityAt` (the transcript's `modified` when absent), never sooner than the six
    /// hours every desktop session gets, and is at most a week (604800 s).
    func needsInputTTL(modified: Date, updatedAt: Date) -> TimeInterval {
        let end = (lastActivityAt ?? modified).addingTimeInterval(Self.needsInputKeptFor)
        return min(Self.needsInputKeptFor, max(Self.keptFor, end.timeIntervalSince(updatedAt)))
    }

    /// The last turn ended after the person last focused the session.
    var unread: Bool {
        guard let edge = lastTurnEdgeAt else { return false }
        return lastFocusedAt.map { edge > $0 } ?? true
    }

    struct Resolved: Equatable {
        var state: ActivityItem.State
        var reason: String?
        var detail: String?
        var ask: String?
        var since: Date?
    }

    /// The session's state by the 4.3 desktop table; first match wins. `pending` is the
    /// transcript's unanswered tool call, `base` what the transcript and hooks say, and
    /// `modified` the transcript's last write. nil drops the session (archived).
    /// `appRunning` false: `turnOpenAt` may be stale (the app clears it at its next start), so
    /// it is ignored and the transcript alone says whether a turn is open.
    func resolve(base: ClaudeCodeProvider.Inference, pending: String?, modified: Date, now: Date,
                 idleAfter: TimeInterval, appRunning: Bool = true) -> Resolved? {
        if isArchived { return nil }
        let turnOpenAt = appRunning ? self.turnOpenAt : nil
        // 1. A permission or question card is up.
        if base.state == .needsInput {
            return Resolved(state: .needsInput, reason: base.reason, detail: base.detail, ask: base.ask, since: base.since)
        }
        if statusCategory == "blocked", pending != nil, let d = statusDetail {
            if d.hasPrefix("Waiting on permission") {
                return Resolved(state: .needsInput, reason: "permission", detail: d, ask: question, since: lastTurnEdgeAt)
            }
            if d.hasPrefix("Waiting on a user dialog") {
                return Resolved(state: .needsInput, reason: "question", detail: d, ask: question, since: lastTurnEdgeAt)
            }
        }
        if interruptedAtPermissionsCard, turnOpenAt != nil {
            return Resolved(state: .needsInput, reason: "permission", detail: statusDetail ?? "waiting on permission", ask: question, since: turnOpenAt)
        }
        // 2. An open turn, or a transcript being written.
        if let open = turnOpenAt, open >= (lastTurnEdgeAt ?? .distantPast), now.timeIntervalSince(modified) < Self.openTurnLimit {
            return Resolved(state: .running, reason: nil, detail: pending ?? base.detail, ask: nil, since: open)
        }
        if base.state == .running, modified > (lastTurnEdgeAt ?? .distantPast).addingTimeInterval(30) {
            return Resolved(state: .running, reason: base.reason, detail: base.detail, ask: nil, since: base.since)
        }
        let since = lastTurnEdgeAt ?? modified
        // 3. A failed turn, or an error the app still shows; both for a week.
        let failedShown = statusCategory == "failed" && lastActivityAt.map { now.timeIntervalSince($0) < Self.errorShownFor } != false
        if failedShown || (hasError && errorAt.map { now.timeIntervalSince($0) < Self.errorShownFor } == true) {
            return Resolved(state: .blocked, reason: "error", detail: statusDetail ?? "turn failed", ask: nil, since: since)
        }
        // 4. The summary asks the person, who has not read it: once read, the app's sidebar
        // shows the session as idle.
        if unread, let c = statusCategory, ["blocked", "need_input"].contains(c) {
            return Resolved(state: .needsInput, reason: "question", detail: statusDetail ?? question, ask: question, since: since)
        }
        // 5. Ready for review and not read: waiting for the person, with no decay.
        if unread, statusCategory == "review_ready" {
            return Resolved(state: .waiting, reason: "review", detail: statusDetail, ask: nil, since: since)
        }
        // 6. Any other turn end: waiting, then idle.
        if now.timeIntervalSince(since) >= idleAfter {
            return Resolved(state: .idle, reason: nil, detail: statusDetail, ask: nil, since: since.addingTimeInterval(idleAfter))
        }
        return Resolved(state: .waiting, reason: nil, detail: statusDetail, ask: nil, since: since)
    }
}

extension String {
    var nonEmpty: String? {
        let t = trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }
}
#endif
