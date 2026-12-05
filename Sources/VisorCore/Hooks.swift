import Foundation

/// One hook call, mapped to what it says about a session (protocol 4.2, 4.4, 4.6, 4.9).
public struct HookEvent: Equatable, Sendable {
    /// The provider whose items it changes: `codex-notify` maps to `codex`.
    public var source: String
    public var sessionID: String
    /// Nil when the event only carries context (cwd, transcript) and no state.
    public var state: ActivityItem.State?
    public var detail: String?
    public var ask: String?
    public var cwd: String?
    public var transcriptPath: String?
    public var model: String?

    public init(source: String, sessionID: String, state: ActivityItem.State?, detail: String? = nil, ask: String? = nil,
                cwd: String? = nil, transcriptPath: String? = nil, model: String? = nil) {
        self.source = source; self.sessionID = sessionID; self.state = state; self.detail = detail; self.ask = ask
        self.cwd = cwd; self.transcriptPath = transcriptPath; self.model = model
    }
}

/// The built-in hook mappings. Each takes the tool's native JSON.
public enum HookMapping {
    public static let providers = ["claude-code", "codex", "codex-notify", "gemini-cli"]

    /// Nil when the provider is unknown, the payload has no session, or the event is ignored.
    public static func map(provider: String, payload: [String: Any]) -> HookEvent? {
        func s(_ k: String) -> String? { (payload[k] as? String)?.nonEmpty }
        func clip(_ v: String?, _ n: Int = 500) -> String? {
            guard let v = v?.nonEmpty else { return nil }
            return v.count > n ? String(v.prefix(n - 1)) + "…" : v
        }
        let event = s("hook_event_name") ?? ""
        var state: ActivityItem.State?
        var detail: String?, ask: String?
        switch provider {
        case "claude-code":
            switch event {
            case "SessionStart": state = .idle
            case "UserPromptSubmit": state = .running
            case "Notification":
                switch s("notification_type") {
                case "permission_prompt", "elicitation_dialog", "elicitation_url_dialog", "agent_needs_input":
                    state = .needsInput; ask = s("message")
                case "idle_prompt": state = .waiting
                default: return nil
                }
            case "PermissionRequest": state = .needsInput; ask = "Allow \(s("tool_name") ?? "tool")"
            case "PostToolUse": state = .running; detail = s("tool_name")
            case "Stop": state = .waiting; detail = clip(s("last_assistant_message"))
            case "StopFailure": state = .blocked
            case "SessionEnd": state = .done
            default: return nil
            }
        case "codex":
            switch event {
            case "SessionStart": state = .idle
            case "UserPromptSubmit": state = .running
            case "PermissionRequest":
                state = .needsInput
                ask = ((payload["tool_input"] as? [String: Any])?["description"] as? String)?.nonEmpty
                    ?? "Allow \(s("tool_name") ?? "tool")"
            case "PostToolUse": state = .running; detail = s("tool_name")
            case "Stop": state = .waiting
            default: return nil
            }
        case "codex-notify":
            guard s("type") == "agent-turn-complete", let thread = s("thread-id") else { return nil }
            return HookEvent(source: "codex", sessionID: thread, state: .waiting,
                             detail: clip(s("last-assistant-message")), cwd: s("cwd"))
        case "gemini-cli":
            switch event {
            case "SessionStart": state = .idle
            case "BeforeAgent": state = .running
            case "AfterAgent": state = .waiting
            case "Notification": state = .needsInput; ask = s("message")
            case "SessionEnd": state = .done
            default: return nil
            }
        default:
            return nil
        }
        guard let sid = s("session_id") else { return nil }
        return HookEvent(source: provider, sessionID: sid, state: state, detail: detail, ask: ask,
                         cwd: s("cwd"), transcriptPath: s("transcript_path"), model: s("model"))
    }
}

/// Something that takes hook events for a source.
public protocol HookSink: AnyObject, Sendable {
    func apply(_ e: HookEvent)
}

extension ClaudeCodeProvider: HookSink {
    public func apply(_ e: HookEvent) {
        applyHook(sessionID: e.sessionID, state: e.state, detail: e.detail, ask: e.ask,
                  cwd: e.cwd, transcriptPath: e.transcriptPath)
    }
}

/// Sessions known only from hooks, for tools without a file provider yet (Codex, Gemini CLI) and
/// for Claude Code when its provider is off. Sessions not heard from for 6 hours leave.
public final class HookSessions: HookSink, @unchecked Sendable {
    public let source: String
    private let store: ActivityStore
    private let lock = NSLock()
    private var items: [String: ActivityItem] = [:]
    private let now: () -> Date

    public init(source: String, store: ActivityStore, now: @escaping () -> Date = Date.init) {
        self.source = source; self.store = store; self.now = now
    }

    public func apply(_ e: HookEvent) {
        let t = now()
        let all: [ActivityItem] = lock.withLock {
            var item = items[e.sessionID] ?? ActivityItem(
                id: e.sessionID, source: source,
                title: e.cwd.map { ($0 as NSString).lastPathComponent } ?? e.sessionID, state: .idle, updatedAt: t)
            item.kind = "session"
            item.tool = source
            item.platform = "cli"
            if let s = e.state {
                if s != item.state { item.stateSince = t }
                item.state = s
                item.detail = e.detail
                item.ask = s == .needsInput ? e.ask : nil
                if s == .done { item.endedAt = t }
            }
            if let c = e.cwd { item.cwd = c; item.project = (c as NSString).lastPathComponent }
            if let m = e.model { item.model = m }
            item.updatedAt = t
            items[e.sessionID] = item
            items = items.filter { t.timeIntervalSince($0.value.updatedAt) < 6 * 3600 }
            return Array(items.values)
        }
        store.replace(source: source, with: all)
    }
}

/// `visor hooks install|remove <tool>`: edits a tool's settings so its hooks post to Visor.
/// Idempotent (entries are found by the Visor URL or the `visor-hook` command); a copy of the file
/// as it was is kept beside it as `<name>.visor-backup` before each change.
public struct HookInstaller {
    public let home: URL
    public let port: UInt16
    public let env: [String: String]

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser, port: UInt16 = 7531,
                env: [String: String] = ProcessInfo.processInfo.environment) {
        self.home = home; self.port = port; self.env = env
    }

    public static let tools = ["claude-code", "codex", "gemini-cli"]
    static let claudeEvents = ["SessionStart", "UserPromptSubmit", "Notification", "PermissionRequest",
                               "PostToolUse", "Stop", "StopFailure", "SessionEnd"]
    static let codexEvents = ["SessionStart", "UserPromptSubmit", "PermissionRequest", "PostToolUse", "Stop"]
    static let geminiEvents = ["SessionStart", "BeforeAgent", "AfterAgent", "Notification", "SessionEnd"]

    public struct InstallError: Error, CustomStringConvertible {
        public var description: String
    }

    /// The settings files changed (or that would be), one per line of output.
    @discardableResult
    public func run(_ action: String, tool: String) throws -> [String] {
        guard action == "install" || action == "remove" else { throw InstallError(description: "usage: visor hooks install|remove <tool>") }
        let install = action == "install"
        switch tool {
        case "claude-code":
            let roots = ClaudeCodeProvider(home: home, env: env).roots()
            guard !roots.isEmpty else { throw InstallError(description: "no Claude Code directory (~/.claude*/projects) found") }
            return try roots.map { root in
                let f = root.appendingPathComponent("settings.json")
                let entry: [String: Any] = ["type": "http", "url": "http://127.0.0.1:\(port)/v1/hooks/claude-code", "timeout": 2]
                try editJSON(f) { o in setHooks(&o, events: Self.claudeEvents, entry: install ? entry : nil) }
                return f.path
            }
        case "codex":
            let dir = home.appendingPathComponent(".codex")
            guard FileManager.default.fileExists(atPath: dir.path) else { throw InstallError(description: "Codex not found (~/.codex)") }
            let f = dir.appendingPathComponent("hooks.json")
            let entry: [String: Any] = ["type": "command", "command": "visor-hook codex", "async": true]
            try editJSON(f) { o in setHooks(&o, events: Self.codexEvents, entry: install ? entry : nil) }
            let toml = dir.appendingPathComponent("config.toml")
            try editText(toml) { Self.setCodexNotify($0, install: install) }
            return [f.path, toml.path]
        case "gemini-cli":
            guard FileManager.default.fileExists(atPath: home.appendingPathComponent(".gemini").path) else {
                throw InstallError(description: "Gemini CLI not found (~/.gemini)")
            }
            let f = home.appendingPathComponent(".gemini/settings.json")
            let entry: [String: Any] = ["type": "command", "command": "visor-hook gemini-cli"]
            try editJSON(f) { o in
                setHooks(&o, events: Self.geminiEvents, entry: install ? entry : nil)
                if install {
                    var hc = o["hooksConfig"] as? [String: Any] ?? [:]
                    hc["enabled"] = true
                    o["hooksConfig"] = hc
                }
            }
            return [f.path]
        default:
            throw InstallError(description: "unknown tool \(tool); one of \(Self.tools.joined(separator: ", "))")
        }
    }

    static func isOurs(_ h: Any) -> Bool {
        guard let h = h as? [String: Any] else { return false }
        if let u = h["url"] as? String, u.contains("/v1/hooks/") { return true }
        if let c = h["command"] as? String, c.hasPrefix("visor-hook") { return true }
        return false
    }

    /// Removes Visor's entries from every event, then adds `entry` (when given) to each of `events`.
    func setHooks(_ o: inout [String: Any], events: [String], entry: [String: Any]?) {
        var hooks = o["hooks"] as? [String: Any] ?? [:]
        for (event, value) in hooks {
            guard let groups = value as? [[String: Any]] else { continue }
            let kept: [[String: Any]] = groups.compactMap { g in
                guard let hs = g["hooks"] as? [Any] else { return g }
                let rest = hs.filter { !Self.isOurs($0) }
                if rest.isEmpty { return nil }
                var g = g; g["hooks"] = rest; return g
            }
            hooks[event] = kept.isEmpty ? nil : kept
        }
        if let entry {
            for e in events {
                var groups = hooks[e] as? [[String: Any]] ?? []
                groups.append(["hooks": [entry]])
                hooks[e] = groups
            }
        }
        o["hooks"] = hooks.isEmpty ? nil : hooks
    }

    static func setCodexNotify(_ text: String, install: Bool) -> String {
        var lines = text.components(separatedBy: "\n")
        let ours = #"notify = ["visor-hook", "codex-notify"]"#
        if install {
            // Only when unset, and before the first table so the key is top-level.
            let firstTable = lines.firstIndex { $0.trimmingCharacters(in: .whitespaces).hasPrefix("[") } ?? lines.count
            if lines[..<firstTable].contains(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("notify") }) { return text }
            lines.insert(ours, at: firstTable)
        } else {
            lines.removeAll { $0.trimmingCharacters(in: .whitespaces) == ours }
        }
        return lines.joined(separator: "\n")
    }

    private func backup(_ f: URL) throws {
        guard FileManager.default.fileExists(atPath: f.path) else { return }
        let b = f.deletingLastPathComponent().appendingPathComponent(f.lastPathComponent + ".visor-backup")
        try? FileManager.default.removeItem(at: b)
        try FileManager.default.copyItem(at: f, to: b)
    }

    private func editJSON(_ f: URL, _ change: (inout [String: Any]) -> Void) throws {
        let old = FileManager.default.contents(atPath: f.path)
        var o: [String: Any] = [:]
        if let old, !old.isEmpty {
            guard let parsed = try? JSONSerialization.jsonObject(with: old) as? [String: Any] else {
                throw InstallError(description: "\(f.path) is not a JSON object; left alone")
            }
            o = parsed
        }
        let before = try JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])
        change(&o)
        let after = try JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])
        guard before != after else { return }
        try backup(f)
        try FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]).write(to: f, options: .atomic)
    }

    private func editText(_ f: URL, _ change: (String) -> String) throws {
        let old = (try? String(contentsOf: f, encoding: .utf8)) ?? ""
        let new = change(old)
        guard new != old else { return }
        try backup(f)
        try FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
        try new.write(to: f, atomically: true, encoding: .utf8)
    }
}
