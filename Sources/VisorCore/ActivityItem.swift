import Foundation

/// One unit of work Visor shows: an agent turn, a build, a job. The item model of
/// docs/protocol.md section 2. Its identity is (`origin`, `source`, `id`).
public struct ActivityItem: Codable, Equatable, Sendable {
    /// The ten states of protocol section 3, in display order.
    public enum State: String, Codable, Sendable, CaseIterable {
        case userAction = "user_action", needsInput = "needs_input", blocked, running, queued, waiting, failed, cancelled, done, idle

        /// The seven states of the first v1 release, which every v1 client knows (3.4).
        public static let base: Set<State> = [.needsInput, .blocked, .running, .waiting, .idle, .done, .failed]
        /// Extended states and what a server sends in their place to a client that did not ask (3.4).
        public static let fallback: [State: State] = [.queued: .running, .cancelled: .done, .userAction: .needsInput]

        /// Aliases of 3.1, keyed with `-` written as `_`.
        static let aliases: [String: State] = [
            "asking": .needsInput, "input_required": .needsInput,
            "working": .running, "busy": .running, "in_progress": .running,
            "pending": .queued, "starting": .queued, "submitted": .queued,
            "ended": .done, "finished": .done, "completed": .done, "success": .done,
            "error": .failed, "crashed": .failed, "failure": .failed,
            "canceled": .cancelled, "aborted": .cancelled,
        ]

        /// Reads a state with the aliases of 3.1, case-insensitively, `-` and `_` alike. Unknown values are `idle`.
        public init(parsing raw: String) {
            let s = raw.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: "-", with: "_")
            self = State(rawValue: s) ?? Self.aliases[s] ?? .idle
        }

        public init(from decoder: Decoder) throws {
            self.init(parsing: try decoder.singleValueContainer().decode(String.self))
        }

        /// The state as written for a client that accepts `accepting` beyond the base seven (3.4).
        public func downgraded(accepting: Set<State>) -> State {
            guard let f = Self.fallback[self], !accepting.contains(self) else { return self }
            return f
        }

        /// The five states Visor had before v1, for `GET /v1/items` (protocol section 6).
        public var legacy: State {
            switch self {
            case .userAction, .needsInput, .blocked: return .waiting
            case .queued: return .running
            case .cancelled: return .done
            default: return self
            }
        }

        /// `user_action`, `needs_input` and `blocked`: a person must act.
        public var needsAttention: Bool { self == .userAction || self == .needsInput || self == .blocked }

        /// `done`, `failed`, `cancelled`: the item's work is over.
        public var isTerminal: Bool { self == .done || self == .failed || self == .cancelled }

        /// Counted as active: anything not idle and not finished.
        public var isActive: Bool { self != .idle && !isTerminal }

        /// Display order: section 3.
        public var rank: Int { State.allCases.firstIndex(of: self)! }
    }

    /// The reason vocabulary of 3.2: why an item is in its state.
    public enum Reason: String, CaseIterable, Sendable {
        case permission, question, plan, review, auth
        case rateLimit = "rate_limit", quota, checks, conflict, stalled, offline, error, budget
        case timeout, refused, starting, background, interrupted, scheduled, paused
        case user, superseded, expired, skipped
        case external, snoozed, delegated

        /// The states a reason is valid with (table 3.2).
        public var validStates: Set<State> {
            switch self {
            case .permission, .question, .plan: return [.needsInput]
            case .review: return [.needsInput, .waiting]
            case .auth: return [.needsInput, .blocked, .failed]
            case .rateLimit, .quota, .checks, .budget: return [.blocked, .failed]
            case .error: return [.blocked, .failed, .waiting]
            case .conflict, .stalled, .offline: return [.blocked]
            case .timeout: return [.failed, .cancelled]
            case .refused: return [.failed]
            case .starting: return [.queued, .running]
            case .background, .delegated: return [.running]
            case .interrupted: return [.waiting]
            case .scheduled: return [.idle, .queued]
            case .paused, .external, .snoozed: return [.idle]
            case .user, .superseded, .expired: return [.cancelled]
            case .skipped: return [.done]
            }
        }

        /// Valid with `state`, or with an extended state whose fallback `state` is (3.2, last rules).
        public func isValid(with state: State) -> Bool {
            validStates.contains(state) || validStates.contains { State.fallback[$0] == state }
        }

        /// `x-<tool>-<name>`: valid with any state, never known.
        public static func isExtension(_ s: String) -> Bool {
            s.range(of: #"^x-[a-z0-9]+(-[a-z0-9_]+)+$"#, options: .regularExpression) != nil
        }
    }

    /// The item another source reports for the same work (3.5).
    public struct SameAs: Codable, Equatable, Hashable, Sendable {
        public var source: String
        public var id: String
        public init(source: String, id: String) { self.source = source; self.id = id }
    }

    /// Another item this one points at, by identity (`origin` optional). Carried, never followed:
    /// no nesting, rollup or effect on state.
    public struct Ref: Codable, Equatable, Hashable, Sendable {
        public var origin: String?
        public var source: String
        public var id: String
        public init(origin: String? = nil, source: String, id: String) { self.origin = origin; self.source = source; self.id = id }
    }

    public struct Link: Codable, Equatable, Sendable {
        public var label: String
        public var url: String
        public init(label: String, url: String) { self.label = label; self.url = url }
    }

    public var id: String
    /// The producer within the origin. Set by the store or the push path when absent.
    public var source: String
    /// The host where the item is observed. Set to the receiver's origin when absent.
    public var origin: String
    /// Relays the item passed through, first relay first.
    public var via: [String]?
    public var kind: String?
    public var tool: String?
    public var platform: String?
    public var parent: String?
    public var parentSource: String?
    public var parentOrigin: String?
    public var title: String
    public var detail: String?
    public var summary: [String]?
    public var ask: String?
    public var project: String?
    public var people: [String]?
    public var state: State
    /// Why the item is in its state (3.2), as received. Unknown strings pass through unchanged.
    public var reason: String?
    /// The item this one also is, in another source of the same origin (3.5).
    public var sameAs: SameAs?
    public var stateSince: Date?
    /// 0...1 when the source knows it.
    public var progress: Double?
    /// Opened when the item is clicked: an app deep link, https URL, or file URL.
    public var url: String?
    /// Fallback when `url` can't be opened (an app link with the app missing).
    public var webURL: String?
    public var links: [Link]?
    /// The LED's color as a hex string (`#RGB`, `#RRGGBB` or `#RRGGBBAA`, `#` optional). When
    /// absent or unreadable, the LED takes the state's color.
    public var color: String?
    /// An image for the row. See `ActivityIcon`.
    public var icon: ActivityIcon?
    public var model: String?
    public var cwd: String?
    public var branch: String?
    public var startedAt: Date?
    public var updatedAt: Date
    public var endedAt: Date?
    /// Seconds after `updatedAt` at which the receiver drops the item.
    public var ttl: Double?
    /// When the item expects to pick up again: the end of a rate limit, snooze or schedule.
    public var resumeAt: Date?
    /// How many child items are in each state, by state name. Known states and non-negative
    /// integers only; anything else is dropped when read. Not drawn.
    public var children: [String: Int]?
    /// The item's content is private: the row shows a generic title and hides `detail`,
    /// `summary` and `ask` until clicked. Sent only when true.
    public var isPrivate = false
    /// The item produced output (its last turn ended) after the person last looked at it. Sent
    /// only when true; it marks the row and changes neither the sort nor the LEDs.
    public var unread = false
    /// The item sorts above every unpinned item under every sort, and no filter or trimming
    /// hides it. Sent only when true, or as `pinIndex`; it changes neither expiry nor the LEDs.
    /// A person can turn the ordering off, never the staying in view.
    public var pinned = false { didSet { if !pinned, pinIndex != nil { pinIndex = nil } } }
    /// The item's place among the pinned ones, lowest first; pinned items without one come after.
    /// On the wire it is `pinned`'s value, in place of `true`. Setting it pins the item.
    public var pinIndex: Int? { didSet { if pinIndex != nil, !pinned { pinned = true } } }
    /// Items this one refers to, at most `maxRefs`. Malformed entries are dropped when read, and
    /// the field with them when none is left. Not drawn.
    public var refs: [Ref]?
    public static let maxRefs = 100
    public var meta: [String: JSONValue]?

    public init(id: String, source: String, title: String, detail: String? = nil, project: String? = nil,
                state: State, progress: Double? = nil, url: String? = nil, webURL: String? = nil,
                color: String? = nil, icon: String? = nil, updatedAt: Date = Date(), origin: String = "") {
        self.id = id; self.source = source; self.title = title; self.detail = detail
        self.project = project; self.state = state; self.progress = progress
        self.url = url; self.webURL = webURL; self.color = color; self.icon = icon.map { ActivityIcon(url: $0) }
        self.updatedAt = updatedAt; self.origin = origin
    }

    /// The reason when it is in table 3.2 and valid with the state (or with the state it stands
    /// in for under 3.4). Nil for no reason, an unknown one, an extension, or a mismatch.
    public var knownReason: Reason? {
        guard let r = reason.flatMap(Reason.init(rawValue:)), r.isValid(with: state) else { return nil }
        return r
    }

    /// Sets the state and reason together: the reason is cleared unless given (3.2), and
    /// `stateSince` moves when the state changes.
    public mutating func set(_ s: State, reason r: String? = nil, at t: Date) {
        if s != state { stateSince = t }
        state = s
        reason = r
    }

    /// The item's identity: `origin/source/id`.
    public var key: String { Self.key(origin: origin, source: source, id: id) }
    public static func key(origin: String, source: String, id: String) -> String { "\(origin)/\(source)/\(id)" }

    /// The kind to draw: an unknown kind is `task` (2.1).
    public static let knownKinds: Set<String> = ["conversation", "session", "subagent", "delegation", "job",
                                                 "process", "pr", "issue", "run", "alert", "task"]
    public var displayKind: String { kind.flatMap { Self.knownKinds.contains($0) ? $0 : nil } ?? "task" }

    enum CodingKeys: String, CodingKey {
        case id, source, origin, via, kind, tool, platform, parent, parentSource = "parent_source",
             parentOrigin = "parent_origin", title, detail, summary, ask, project, people, state,
             reason, sameAs = "same_as", stateSince = "state_since", progress, url, webURL = "web_url", links, color, icon, model, cwd,
             branch, startedAt = "started_at", updatedAt = "updated_at", endedAt = "ended_at", ttl, unread, meta,
             resumeAt = "resume_at", children, isPrivate = "private", pinned, refs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func str(_ k: CodingKeys, _ limit: Int? = nil) -> String? {
            guard let s = try? c.decodeIfPresent(String.self, forKey: k) else { return nil }
            return limit.map { Self.clip(s, $0) } ?? s
        }
        func strings(_ k: CodingKeys) -> [String]? { try? c.decodeIfPresent([String].self, forKey: k) }
        func date(_ k: CodingKeys) -> Date? { try? c.decodeIfPresent(Date.self, forKey: k) }

        let rawID = try c.decode(String.self, forKey: .id)
        guard !rawID.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .id, in: c, debugDescription: "id must not be empty")
        }
        id = Self.clip(rawID, 200)
        title = Self.clip(try c.decode(String.self, forKey: .title), 200)
        source = str(.source) ?? ""
        origin = str(.origin) ?? ""
        via = strings(.via)
        kind = str(.kind); tool = str(.tool); platform = str(.platform)
        parent = str(.parent); parentSource = str(.parentSource); parentOrigin = str(.parentOrigin)
        detail = str(.detail, 500)
        summary = strings(.summary).map { Array($0.prefix(2)).map { Self.clip($0, 200) } }
        ask = str(.ask, 500)
        project = str(.project)
        people = strings(.people)
        state = (try? c.decodeIfPresent(State.self, forKey: .state)) ?? .running
        reason = str(.reason, 64)
        sameAs = (try? c.decodeIfPresent(SameAs.self, forKey: .sameAs)).flatMap { $0.source.isEmpty || $0.id.isEmpty ? nil : $0 }
        stateSince = date(.stateSince)
        progress = (try? c.decodeIfPresent(Double.self, forKey: .progress)).map { min(1, max(0, $0)) }
        url = str(.url); webURL = str(.webURL)
        links = (try? c.decodeIfPresent([Link].self, forKey: .links)).map { Array($0.prefix(8)) }
        color = str(.color); icon = try? c.decodeIfPresent(ActivityIcon.self, forKey: .icon); model = str(.model); cwd = str(.cwd); branch = str(.branch)
        startedAt = date(.startedAt)
        updatedAt = date(.updatedAt) ?? Date()
        endedAt = date(.endedAt)
        ttl = try? c.decodeIfPresent(Double.self, forKey: .ttl)
        unread = (try? c.decodeIfPresent(Bool.self, forKey: .unread)) == true
        resumeAt = date(.resumeAt)
        children = Self.validChildren(try? c.decodeIfPresent([String: JSONValue].self, forKey: .children))
        isPrivate = (try? c.decodeIfPresent(Bool.self, forKey: .isPrivate)) == true
        pinIndex = (try? c.decodeIfPresent(Int.self, forKey: .pinned)).flatMap { $0 >= 0 ? $0 : nil }
        pinned = pinIndex != nil || (try? c.decodeIfPresent(Bool.self, forKey: .pinned)) == true
        refs = Self.validRefs(try? c.decodeIfPresent([JSONValue].self, forKey: .refs))
        meta = (try? c.decodeIfPresent([String: JSONValue].self, forKey: .meta)).flatMap { m in
            // Over 4 KB serialized: dropped rather than cut, since a cut object means nothing.
            ((try? JSONEncoder().encode(m))?.count ?? 0) <= 4096 ? m : nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        let legacy = encoder.userInfo[VisorJSON.legacyKey] as? Bool == true
        try c.encode(id, forKey: .id)
        try c.encode(source, forKey: .source)
        if !origin.isEmpty { try c.encode(origin, forKey: .origin) }
        try c.encodeIfPresent(via, forKey: .via)
        try c.encodeIfPresent(kind, forKey: .kind)
        try c.encodeIfPresent(tool, forKey: .tool)
        try c.encodeIfPresent(platform, forKey: .platform)
        try c.encodeIfPresent(parent, forKey: .parent)
        try c.encodeIfPresent(parentSource, forKey: .parentSource)
        try c.encodeIfPresent(parentOrigin, forKey: .parentOrigin)
        try c.encode(title, forKey: .title)
        try c.encodeIfPresent(detail, forKey: .detail)
        try c.encodeIfPresent(summary, forKey: .summary)
        try c.encodeIfPresent(ask, forKey: .ask)
        try c.encodeIfPresent(project, forKey: .project)
        try c.encodeIfPresent(people, forKey: .people)
        let accepted = encoder.userInfo[VisorJSON.acceptedStatesKey] as? Set<State>
        try c.encode(legacy ? state.legacy : accepted.map { state.downgraded(accepting: $0) } ?? state, forKey: .state)
        if !legacy {
            try c.encodeIfPresent(reason, forKey: .reason)
            try c.encodeIfPresent(sameAs, forKey: .sameAs)
        }
        try c.encodeIfPresent(stateSince, forKey: .stateSince)
        try c.encodeIfPresent(progress, forKey: .progress)
        try c.encodeIfPresent(url, forKey: .url)
        try c.encodeIfPresent(webURL, forKey: .webURL)
        try c.encodeIfPresent(links, forKey: .links)
        try c.encodeIfPresent(color, forKey: .color)
        try c.encodeIfPresent(icon, forKey: .icon)
        try c.encodeIfPresent(model, forKey: .model)
        try c.encodeIfPresent(cwd, forKey: .cwd)
        try c.encodeIfPresent(branch, forKey: .branch)
        try c.encodeIfPresent(startedAt, forKey: .startedAt)
        try c.encode(updatedAt, forKey: .updatedAt)
        try c.encodeIfPresent(endedAt, forKey: .endedAt)
        try c.encodeIfPresent(ttl, forKey: .ttl)
        if unread && !legacy { try c.encode(true, forKey: .unread) }
        try c.encodeIfPresent(resumeAt, forKey: .resumeAt)
        try c.encodeIfPresent(children, forKey: .children)
        if isPrivate { try c.encode(true, forKey: .isPrivate) }
        if !legacy {
            if let pinIndex { try c.encode(pinIndex, forKey: .pinned) } else if pinned { try c.encode(true, forKey: .pinned) }
            try c.encodeIfPresent(refs, forKey: .refs)
        }
        try c.encodeIfPresent(meta, forKey: .meta)
    }

    /// `refs` as received: entries that are objects with non-empty string `source` and `id`, and
    /// `origin` when it is a non-empty string; other fields are not kept. The first `maxRefs`
    /// valid entries; nil when none is valid.
    static func validRefs(_ raw: [JSONValue]?) -> [Ref]? {
        guard let raw else { return nil }
        var out: [Ref] = []
        for v in raw {
            guard case .object(let o) = v, let src = o["source"]?.stringValue, !src.isEmpty,
                  let id = o["id"]?.stringValue, !id.isEmpty else { continue }
            out.append(Ref(origin: o["origin"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }, source: src, id: id))
            if out.count == maxRefs { break }
        }
        return out.isEmpty ? nil : out
    }

    static func clip(_ s: String, _ n: Int) -> String { s.count > n ? String(s.prefix(n)) : s }

    /// `children` as received, keeping entries whose key is a state name and whose value is a
    /// non-negative integer. Nil when nothing is left.
    static func validChildren(_ raw: [String: JSONValue]?) -> [String: Int]? {
        guard let raw else { return nil }
        var out: [String: Int] = [:]
        for (k, v) in raw {
            guard State(rawValue: k) != nil, case .number(let n) = v, n >= 0, n == n.rounded(), n <= Double(Int32.max) else { continue }
            out[k] = Int(n)
        }
        return out.isEmpty ? nil : out
    }
}

/// An icon: an https, file or data URL, or a relative reference (5.8).
///
/// In JSON it is a string, or `{"url": ..., "template": true|false, "color": "#hex"}`. A string, or an
/// object without `template`, is inferred: an SVG is a template, anything else a real image.
/// A template draws as a mask, tinted by `tint(for:)`; a real image draws as it is, with app-icon
/// corners when it is a raster image.
public struct ActivityIcon: Codable, Equatable, Hashable, Sendable, ExpressibleByStringLiteral {
    public var url: String
    /// nil: inferred from the URL.
    public var template: Bool?
    /// The tint of a template icon, as hex.
    public var color: String?

    public init(url: String, template: Bool? = nil, color: String? = nil) {
        self.url = url; self.template = template; self.color = color
    }

    public init(stringLiteral value: String) { self.init(url: value) }

    /// Whether the URL alone says template or real: an explicit `template`, else an SVG (`.svg` or
    /// an `image/svg+xml` data URL) is a template and a known raster or PDF type is real. nil when
    /// the URL can't tell; the renderer then sniffs the bytes, as before v1.
    public var templateFromURL: Bool? {
        if let template { return template }
        let l = url.lowercased()
        if l.hasPrefix("data:") { return l.hasPrefix("data:image/svg") ? true : (l.hasPrefix("data:image/") ? false : nil) }
        let path = l.split(separator: "?").first.map(String.init) ?? l
        let ext = (path as NSString).pathExtension
        if ext == "svg" { return true }
        if ["png", "jpg", "jpeg", "gif", "webp", "heic", "tif", "tiff", "icns", "bmp", "pdf"].contains(ext) { return false }
        return nil
    }

    /// Template or real, given whether the image's bytes turned out to be SVG.
    public func isTemplate(sniffedSVG: Bool) -> Bool { templateFromURL ?? sniffedSVG }

    /// Where a template icon's tint comes from, in order: the icon's `color`, the item's `color`,
    /// the state's color when the item is active or needs a person, else the row's text color.
    public enum Tint: Equatable, Sendable { case hex(String), state(ActivityItem.State), text }

    public func tint(for item: ActivityItem?) -> Tint {
        if let c = color, HexColor(c) != nil { return .hex(c) }
        if let c = item?.color, HexColor(c) != nil { return .hex(c) }
        if let s = item?.state, s.isActive { return .state(s) }
        return .text
    }

    /// The same icon with its URL resolved against a base (5.8).
    public func resolved(against base: URL?) -> ActivityIcon {
        guard let base, !url.contains("://"), !url.hasPrefix("data:"),
              let u = URL(string: url, relativeTo: base) else { return self }
        var out = self
        out.url = u.absoluteString
        return out
    }

    enum CodingKeys: String, CodingKey { case url, template, color }

    public init(from decoder: Decoder) throws {
        if let s = try? decoder.singleValueContainer().decode(String.self) { self.init(url: s); return }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(url: try c.decode(String.self, forKey: .url),
                  template: try? c.decodeIfPresent(Bool.self, forKey: .template),
                  color: try? c.decodeIfPresent(String.self, forKey: .color))
    }

    /// The string form when nothing beyond the URL is set, or in legacy output (`GET /v1/items`).
    public func encode(to encoder: Encoder) throws {
        if (template == nil && color == nil) || encoder.userInfo[VisorJSON.legacyKey] as? Bool == true {
            var c = encoder.singleValueContainer()
            try c.encode(url)
            return
        }
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(url, forKey: .url)
        try c.encodeIfPresent(template, forKey: .template)
        try c.encodeIfPresent(color, forKey: .color)
    }
}

/// Any JSON value, for `meta` and other producer-specific data.
public enum JSONValue: Codable, Equatable, Hashable, Sendable {
    case null, bool(Bool), number(Double), string(String), array([JSONValue]), object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .number(let n): try c.encode(n)
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }

    public var stringValue: String? { if case .string(let s) = self { return s }; return nil }
}

/// Project and person details, sent once rather than on every item (2.3).
public struct ActivityDirectory: Codable, Equatable, Sendable {
    public struct Project: Codable, Equatable, Sendable {
        public var title, color, url: String?
        /// The app icon. Inferred like an item's icon when given as a string.
        public var icon: ActivityIcon?
        /// A line symbol, used when `icon` is absent. Always drawn as a template.
        public var symbol: ActivityIcon?
        public init(title: String? = nil, icon: ActivityIcon? = nil, symbol: ActivityIcon? = nil, color: String? = nil, url: String? = nil) {
            self.title = title; self.icon = icon; self.symbol = symbol; self.color = color; self.url = url
        }
    }
    public struct Person: Codable, Equatable, Sendable {
        public var name: String?
        public var avatar: ActivityIcon?
        public var agent: Bool?
        public init(name: String? = nil, avatar: ActivityIcon? = nil, agent: Bool? = nil) {
            self.name = name; self.avatar = avatar; self.agent = agent
        }
    }
    public var projects: [String: Project] = [:]
    public var people: [String: Person] = [:]

    public init(projects: [String: Project] = [:], people: [String: Person] = [:]) {
        self.projects = projects; self.people = people
    }

    public var isEmpty: Bool { projects.isEmpty && people.isEmpty }

    /// A directory event or pushed directory: entries replace, `null` deletes (5.4).
    public struct Patch: Decodable, Sendable {
        public var projects: [String: Project?]?
        public var people: [String: Person?]?
        public init(projects: [String: Project?]? = nil, people: [String: Person?]? = nil) {
            self.projects = projects; self.people = people
        }
    }

    public mutating func merge(_ p: Patch) {
        for (k, v) in p.projects ?? [:] { projects[k] = v }
        for (k, v) in p.people ?? [:] { people[k] = v }
    }

    /// Entries of `d` win.
    public mutating func merge(_ d: ActivityDirectory) {
        projects.merge(d.projects) { _, new in new }
        people.merge(d.people) { _, new in new }
    }

    enum CodingKeys: String, CodingKey { case projects, people }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        projects = ((try? c.decodeIfPresent([String: Project?].self, forKey: .projects)) ?? [:]).compactMapValues { $0 }
        people = ((try? c.decodeIfPresent([String: Person?].self, forKey: .people)) ?? [:]).compactMapValues { $0 }
    }
}

public enum VisorJSON {
    /// Set to `true` in an encoder's `userInfo` to write only the five pre-v1 states.
    public static let legacyKey = CodingUserInfoKey(rawValue: "visor.legacyStates")!
    /// A `Set<ActivityItem.State>` in an encoder's `userInfo`: the extended states the reader
    /// accepts. Others are written as their fallback (3.4). Absent: every state as it is.
    public static let acceptedStatesKey = CodingUserInfoKey(rawValue: "visor.acceptedStates")!

    /// ISO 8601 with a zone, fractional seconds allowed.
    public static func date(from s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }

    /// Times are epoch seconds (fractions allowed) or ISO 8601 with a zone.
    public static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { dec in
            let c = try dec.singleValueContainer()
            if let n = try? c.decode(Double.self) { return Date(timeIntervalSince1970: n) }
            let s = try c.decode(String.self)
            if let d = date(from: s) { return d }
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "date must be epoch seconds or ISO 8601")
        }
        return d
    }()

    /// `GET /v1/items`: ISO 8601 times and the five legacy states, as before v1; no `reason` or `same_as`.
    public static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        e.userInfo[legacyKey] = true
        return e
    }()

    /// The remote protocol: epoch seconds, all nine states.
    public static let v1Encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }()

    /// The v1 encoder for a reader that accepts `accepting` beyond the base seven states (3.4).
    public static func v1Encoder(accepting: Set<ActivityItem.State>) -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        e.userInfo[acceptedStatesKey] = accepting
        return e
    }

    public struct DecodeError: Error, CustomStringConvertible {
        public var description: String
        /// True when an item is over the 16 KB limit (push answers 413).
        public var tooLarge = false
    }

    /// Accepts one item, an array of items, or `{"items": [...]}`.
    public static func decodeItems(_ data: Data) throws -> [ActivityItem] { try decodeBody(data).items }

    /// Like `decodeItems`, and also returns a `directory` given beside `items` in the object form.
    public static func decodeBody(_ data: Data) throws -> (items: [ActivityItem], directory: ActivityDirectory.Patch?) {
        guard let any = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            throw DecodeError(description: "not JSON")
        }
        let shape = "expected an item, an array of items, or {\"items\": [...]}"
        var raw: [Any]
        var directory: ActivityDirectory.Patch?
        if let arr = any as? [Any] {
            raw = arr
        } else if let obj = any as? [String: Any] {
            if let items = obj["items"] as? [Any] {
                raw = items
                if let d = obj["directory"], JSONSerialization.isValidJSONObject(d),
                   let dd = try? JSONSerialization.data(withJSONObject: d) {
                    directory = try? decoder.decode(ActivityDirectory.Patch.self, from: dd)
                }
            } else if obj["id"] != nil {
                raw = [obj]
            } else {
                throw DecodeError(description: shape)
            }
        } else {
            throw DecodeError(description: shape)
        }
        var out: [ActivityItem] = []
        for (i, r) in raw.enumerated() {
            guard JSONSerialization.isValidJSONObject(r), r is [String: Any],
                  let d = try? JSONSerialization.data(withJSONObject: r) else {
                throw DecodeError(description: "item \(i) is not an object")
            }
            if d.count > 16 * 1024 { throw DecodeError(description: "item \(i) is over 16 KB", tooLarge: true) }
            do { out.append(try decoder.decode(ActivityItem.self, from: d)) } catch {
                throw DecodeError(description: "item \(i): \(error)")
            }
        }
        return (out, directory)
    }
}

/// The origin id of protocol 5.2: the first label of the host name, lowercased, with
/// characters outside `[a-z0-9._-]` replaced by `-`.
public enum OriginID {
    public static func sanitize(_ name: String) -> String {
        let first = name.split(separator: ".").first.map(String.init) ?? name
        var s = String(first.lowercased().map { c -> Character in
            c.isASCII && (c.isLetter || c.isNumber || c == "_" || c == "-") ? c : "-"
        })
        while let f = s.first, !(f.isLetter || f.isNumber) { s.removeFirst() }
        if s.isEmpty { s = "localhost" }
        return String(s.prefix(63))
    }

    /// The machine's host name, as `gethostname` gives it.
    public static var hostName: String {
        var buf = [CChar](repeating: 0, count: 256)
        gethostname(&buf, buf.count)
        return buf.withUnsafeBufferPointer { p in
            String(decoding: p.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        }
    }

    /// The default origin id for this machine.
    public static var system: String { sanitize(hostName) }
}

/// A color written as hex: `#RGB`, `#RRGGBB` or `#RRGGBBAA`, with or without the `#`.
/// Components are 0...1.
public struct HexColor: Equatable, Sendable {
    public var red: Double, green: Double, blue: Double, alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red; self.green = green; self.blue = blue; self.alpha = alpha
    }

    public init?(_ text: String) {
        var hex = text.trimmingCharacters(in: .whitespaces)
        if hex.hasPrefix("#") { hex.removeFirst() }
        guard hex.allSatisfy(\.isHexDigit) else { return nil }
        if hex.count == 3 { hex = hex.map { "\($0)\($0)" }.joined() }
        guard hex.count == 6 || hex.count == 8, let v = UInt64(hex, radix: 16) else { return nil }
        let n = hex.count == 8 ? v : v << 8 | 0xff
        func byte(_ shift: UInt64) -> Double { Double((n >> shift) & 0xff) / 255 }
        self.init(red: byte(24), green: byte(16), blue: byte(8), alpha: byte(0))
    }
}
