import Foundation

/// Whether a source answered the last time Visor asked or heard from it.
public struct SourceStatus: Equatable, Sendable {
    /// `ok`, `unavailable` and `unknown` describe sources; `absent` and `disabled` describe
    /// local providers whose tool is missing or that the config turns off (protocol 4.1).
    public enum Health: String, Sendable { case ok, unavailable, unknown, absent, disabled }
    public var id: String
    public var health: Health
    public var message: String?
    public var lastOK: Date?
    /// What the status is about: `push`, `poll`, `activity`, `provider`.
    public var kind: String?
    public init(id: String, health: Health = .unknown, message: String? = nil, lastOK: Date? = nil, kind: String? = nil) {
        self.id = id; self.health = health; self.message = message; self.lastOK = lastOK; self.kind = kind
    }
}

/// Holds every path's observations of items and picks one per key. Thread-safe; observers are
/// called on the main queue unless they ask for another.
///
/// A *path* is one way items reach Visor: `local` (the push API and local providers),
/// `poll:<id>` (a legacy poll source) or `remote:<id>` (an activity server). The same key seen
/// on several paths is shown once, chosen by protocol section 7: local first, then the
/// shortest `via`, then the newest `updated_at`.
public final class ActivityStore: @unchecked Sendable {
    public static let localPath = "local"

    private let lock = NSLock()
    private var paths: [String: [String: ActivityItem]] = [:]
    private var directories: [String: ActivityDirectory] = [:]
    private var statuses: [String: SourceStatus] = [:]
    /// When the push API last received each local item, by key. Such items age from receipt,
    /// not from `updated_at`.
    private var received: [String: Date] = [:]
    private var observers: [UUID: (DispatchQueue, @Sendable () -> Void)] = [:]
    private let now: () -> Date
    private var _origin: String
    /// The `updatedAt` of each unread item when it was read here, by key. An unread item shows
    /// without its dot while it has no newer update.
    private var readAt: [String: Date] = [:]

    /// The error each cleared item had when it was cleared here, by key (`errorMark`).
    private var cleared: [String: String] = [:]
    /// Given `cleared` after each change, on the caller's thread, to keep it across launches.
    public var onCleared: (([String: String]) -> Void)?
    /// Whose items each source shows, by source id: a person's directory id, or "" for everyone's.
    /// A source that isn't here hasn't been asked about.
    private var sourcePeople: [String: String] = [:]
    /// Given `sourcePeople` after each change, on the caller's thread, to keep it across launches.
    public var onSourcePeople: (([String: String]) -> Void)?
    /// How many cleared errors are kept.
    static let clearedLimit = 500

    /// Finished items (done, failed) drop off after this long without an update.
    public var finishedTTL: TimeInterval = 30 * 60
    /// Any other item drops off after this long without an update.
    public var staleTTL: TimeInterval = 6 * 60 * 60

    public init(origin: String = OriginID.system, now: @escaping () -> Date = Date.init) {
        self.now = now; self._origin = origin
    }

    /// This Mac's origin id, given to items that arrive without one.
    public var origin: String {
        get { lock.withLock { _origin } }
        set { lock.withLock { _origin = newValue } }
    }

    /// Marks an unread item read: it shows without `unread` until its source updates it again.
    public func markRead(_ item: ActivityItem) {
        guard item.unread else { return }
        mutate { readAt[item.key] = item.updatedAt }
    }

    /// Whether a person can clear the item from the panel: a `blocked` or `failed` one. What
    /// waits for an answer (`needs_input`, `user_action`) stays, and so does a pinned item.
    public static func clearable(_ item: ActivityItem) -> Bool {
        (item.state == .blocked || item.state == .failed) && !item.pinned
    }

    /// Hides a blocked or failed item from the panel until it changes state or fails again.
    /// Its source isn't told, and the copies this Mac serves (5) keep it.
    public func clearError(_ item: ActivityItem) {
        guard Self.clearable(item) else { return }
        let saved = lock.withLock { () -> [String: String] in
            if cleared.count >= Self.clearedLimit {
                // Those no longer held go first.
                let held = Set(paths.values.flatMap(\.keys))
                cleared = cleared.filter { held.contains($0.key) }
            }
            cleared[item.key] = Self.errorMark(item)
            return cleared
        }
        onCleared?(saved)
        mutate {}
    }

    /// Puts back the errors cleared in an earlier launch.
    public func restoreCleared(_ saved: [String: String]) { mutate { cleared = saved } }

    /// Names one failure of an item: its state and reason, and when it entered them. A source
    /// that doesn't send `state_since` gives its last update instead.
    static func errorMark(_ item: ActivityItem) -> String {
        let at = Int((item.stateSince ?? item.updatedAt).timeIntervalSince1970)
        return "\(item.state.rawValue)/\(item.reason ?? "")/\(at)"
    }

    private var _originNames: [String: String] = [:]

    /// Records the display name a server gave an origin (`origin.name`, `origins[].name`).
    public func setOriginName(_ name: String, for id: String) {
        guard !id.isEmpty, !name.isEmpty else { return }
        lock.withLock { _originNames[id] = name }
    }

    /// An origin's display name: the one its server gave, else its id capitalized.
    public func originName(_ id: String) -> String {
        lock.withLock { _originNames[id] } ?? id.prefix(1).uppercased() + id.dropFirst()
    }

    /// The machine an item comes from, by name, when that isn't this Mac; nil for a local item.
    public func elsewhere(_ item: ActivityItem) -> String? {
        isLocal(item) ? nil : originName(item.origin)
    }

    // MARK: Whose items

    /// Puts back the choices made in an earlier launch.
    public func restoreSourcePeople(_ saved: [String: String]) { mutate { sourcePeople = saved } }

    /// Whose items `source` shows: a person's id, "" for everyone's, nil when nobody has chosen.
    public func person(ofSource source: String) -> String? { lock.withLock { sourcePeople[source] } }

    /// Shows only `person`'s items from `source`, or everyone's for "". Nil forgets the choice.
    public func setPerson(_ person: String?, ofSource source: String) {
        mutate { sourcePeople[source] = person }
        onSourcePeople?(lock.withLock { sourcePeople })
    }

    /// The users in each source's items (`ActivityFilter.users`), by source id, whatever is chosen.
    public func sourceUsers() -> [String: [ActivityFilter.Person]] {
        let dir = directory(), t = now()
        let items: [String: [ActivityItem]] = lock.withLock {
            var out: [String: [ActivityItem]] = [:]
            for (path, held) in paths {
                for (key, item) in held where item.people?.isEmpty == false {
                    if !path.hasPrefix("remote:"), expired(item, at: t, since: path == Self.localPath ? received[key] : nil) { continue }
                    out[Self.source(of: item, path: path), default: []].append(item)
                }
            }
            return out
        }
        return items.mapValues { ActivityFilter.users(in: $0, directory: dir) }
    }

    /// The source an item came from, as Settings lists it: an activity server's id, else the
    /// item's own source, which is the id of a polled one.
    private static func source(of item: ActivityItem, path: String) -> String {
        path.hasPrefix("remote:") ? String(path.dropFirst("remote:".count)) : item.source
    }

    /// Whether the choice for the item's source lets it show. Pinned items always do, as in
    /// `ActivityFilter`. Call under the lock.
    private func chosen(_ item: ActivityItem, path: String) -> Bool {
        guard !item.pinned, let p = sourcePeople[Self.source(of: item, path: path)], !p.isEmpty else { return true }
        return item.people?.contains(p) ?? false
    }

    /// Whether `item` was observed on this Mac: its origin is this Mac's, or it has none.
    public func isLocal(_ item: ActivityItem) -> Bool {
        item.origin.isEmpty || item.origin == origin
    }

    @discardableResult
    public func observe(on queue: DispatchQueue = .main, _ fn: @escaping @Sendable () -> Void) -> UUID {
        let id = UUID()
        lock.withLock { observers[id] = (queue, fn) }
        return id
    }

    public func removeObserver(_ id: UUID) { lock.withLock { _ = observers.removeValue(forKey: id) } }

    // MARK: Writing

    /// Replaces everything one source holds on a path. Items are forced to that source.
    /// `pushed`: the items came through the push API, and age from now rather than `updated_at`.
    public func replace(source: String, with newItems: [ActivityItem], path: String = ActivityStore.localPath, pushed: Bool = false) {
        mutateIf {
            let old = paths[path] ?? [:]
            var p = old.filter { $0.value.source != source }
            for var item in newItems {
                item.source = source
                if item.origin.isEmpty { item.origin = _origin }
                p[item.key] = item
            }
            paths[path] = p
            if pushed { for item in p.values where item.source == source { received[item.key] = now() } }
            pruneReceived()
            return p != old
        }
    }

    /// Adds or updates items; an item without a source gets `defaultSource`, without an origin this Mac's.
    /// Observers are not told when every item equals the one held. `pushed`: the items came
    /// through the push API, and age from now rather than `updated_at`.
    public func upsert(_ newItems: [ActivityItem], defaultSource: String, path: String = ActivityStore.localPath, pushed: Bool = false) {
        mutateIf {
            var p = paths[path] ?? [:]
            var changed = false
            for var item in newItems {
                if item.source.isEmpty { item.source = defaultSource }
                if item.origin.isEmpty { item.origin = _origin }
                if p[item.key] != item { changed = true }
                p[item.key] = item
                if pushed {
                    // An unchanged item that had aged out comes back, so observers must hear of it.
                    if let r = received[item.key], expired(item, at: now(), since: r) { changed = true }
                    received[item.key] = now()
                }
            }
            paths[path] = p
            return changed
        }
    }

    /// When the push API last received the local item `key`, if it came that way.
    public func receivedAt(key: String) -> Date? { lock.withLock { received[key] } }

    /// Replaces everything held on a path: a remote server's snapshot.
    public func replacePath(_ path: String, with newItems: [ActivityItem], directory: ActivityDirectory? = nil) {
        mutate {
            var p: [String: ActivityItem] = [:]
            for var item in newItems {
                if item.origin.isEmpty { item.origin = _origin }
                p[item.key] = item
            }
            paths[path] = p
            if let directory { directories[path] = directory }
        }
    }

    /// Removes keys from a path. Unknown keys are ignored.
    public func remove(keys: [String], path: String) {
        mutate {
            guard var p = paths[path] else { return }
            for k in keys { p.removeValue(forKey: k) }
            paths[path] = p
            pruneReceived()
        }
    }

    /// Drops a path's items and directory.
    public func removePath(_ path: String) {
        mutate { paths.removeValue(forKey: path); directories.removeValue(forKey: path) }
    }

    /// Removes items of one origin from a path (a `status` event with `gone: true`).
    public func remove(origin: String, path: String) {
        mutate { paths[path] = paths[path]?.filter { $0.value.origin != origin } }
    }

    /// Removes a source's items, or one of them, from a path. Returns how many went.
    @discardableResult
    public func remove(source: String, id: String? = nil, path: String = ActivityStore.localPath) -> Int {
        var n = 0
        mutate {
            guard let p = paths[path] else { return }
            let kept = p.filter { !($0.value.source == source && (id == nil || $0.value.id == id)) }
            n = p.count - kept.count
            paths[path] = kept
            pruneReceived()
        }
        return n
    }

    public func setDirectory(_ d: ActivityDirectory, path: String) { mutate { directories[path] = d } }

    public func mergeDirectory(_ patch: ActivityDirectory.Patch, path: String) {
        mutate { var d = directories[path] ?? ActivityDirectory(); d.merge(patch); directories[path] = d }
    }

    public func setStatus(_ status: SourceStatus) {
        mutate { statuses[status.id] = status }
    }

    public func removeStatus(of source: String) {
        mutate { _ = statuses.removeValue(forKey: source) }
    }

    // MARK: Reading

    public func status(of source: String) -> SourceStatus? { lock.withLock { statuses[source] } }

    public var allStatuses: [SourceStatus] {
        lock.withLock { statuses.values.sorted { $0.id < $1.id } }
    }

    /// The items one path holds, unfiltered.
    public func items(inPath path: String) -> [ActivityItem] {
        lock.withLock { Array((paths[path] ?? [:]).values) }
    }

    public func item(key: String) -> ActivityItem? { visible().first { $0.key == key } }

    /// The directory pushed to this Mac.
    public func localDirectory() -> ActivityDirectory { lock.withLock { directories[Self.localPath] ?? ActivityDirectory() } }

    /// Every directory merged; the local path's entries win over remote ones.
    public func directory() -> ActivityDirectory {
        lock.withLock {
            var d = ActivityDirectory()
            for (p, dir) in directories.sorted(by: { $0.key < $1.key }) where p != Self.localPath { d.merge(dir) }
            if let local = directories[Self.localPath] { d.merge(local) }
            return d
        }
    }

    /// Items worth showing, one per key, in the order of section 3, then newest first. `paths`
    /// limits the answer to those paths: `[ActivityStore.localPath]` is what this Mac observes itself.
    public func visible(paths only: Set<String>? = nil) -> [ActivityItem] { visible(paths: only, byPerson: false) }

    /// With `byPerson`, without the items each source's choice of person leaves out.
    private func visible(paths only: Set<String>?, byPerson: Bool) -> [ActivityItem] {
        let t = now()
        let chosen: [ActivityItem] = lock.withLock {
            var best: [String: (item: ActivityItem, local: Bool, path: String)] = [:]
            for (path, items) in paths where only?.contains(path) ?? true {
                let local = path == Self.localPath
                let governed = path.hasPrefix("remote:")
                for (key, item) in items {
                    if !governed && expired(item, at: t, since: local ? received[key] : nil) { continue }
                    if let cur = best[key], !Self.prefer(item, local: local, over: cur.item, local: cur.local) { continue }
                    best[key] = (item, local, path)
                }
            }
            return Self.dropPolledCopies(best.values.filter { !byPerson || self.chosen($0.item, path: $0.path) }.map { ($0.item, $0.local) }, here: _origin)
        }
        let read = lock.withLock { readAt }
        return Self.mergeSameAs(chosen).map { item in
            guard item.unread, let r = read[item.key], r >= item.updatedAt else { return item }
            var item = item
            item.unread = false
            return item
        }.sorted { a, b in
            let ra = a.state.rank, rb = b.state.rank
            if ra != rb { return ra < rb }
            if a.updatedAt != b.updatedAt { return a.updatedAt > b.updatedAt }
            return a.key < b.key
        }
    }

    /// Items worth showing, in `sort`'s order. With `pinnedFirst`, pinned items lead: those with a
    /// `pinIndex` by it, then the rest, `sort`'s order deciding ties. Without it a pin moves nothing.
    /// Errors cleared here are left out, and so are the items a source's choice of person hides.
    public func visible(sort: ActivitySort, pinnedFirst: Bool = true) -> [ActivityItem] {
        let gone = lock.withLock { cleared }
        let shown = visible(paths: nil, byPerson: true).filter { !(Self.clearable($0) && gone[$0.key] == Self.errorMark($0)) }
        let here = origin
        func local(_ i: ActivityItem) -> Bool { i.origin.isEmpty || i.origin == here }
        return shown.sorted { a, b in
            if pinnedFirst {
                if a.pinned != b.pinned { return a.pinned }
                let pa = a.pinIndex ?? .max, pb = b.pinIndex ?? .max
                if pa != pb { return pa < pb }
            }
            let ra = a.state.rank, rb = b.state.rank
            switch sort {
            case .status:
                let ga = ActivitySort.statusGroup(a), gb = ActivitySort.statusGroup(b)
                if ga != gb { return ga < gb }
                let la = local(a), lb = local(b)
                if la != lb { return la }
            case .recency:
                break
            case .source:
                let sa = a.source.lowercased(), sb = b.source.lowercased()
                if sa != sb { return sa < sb }
                if ra != rb { return ra < rb }
            }
            return a.updatedAt != b.updatedAt ? a.updatedAt > b.updatedAt : a.key < b.key
        }
    }

    /// A poll of a machine's board names every item after the poll source, so an item its activity
    /// server also sends has two keys. The server's copy is shown; the polled one returns if the
    /// server goes away.
    static func dropPolledCopies(_ items: [(item: ActivityItem, local: Bool)], here: String) -> [ActivityItem] {
        func id(_ i: ActivityItem) -> [String] { [i.origin, i.id] }
        let served = Set(items.filter { !$0.local }.map { id($0.item) })
        return items.filter { !$0.local || $0.item.origin == here || !served.contains(id($0.item)) }.map(\.item)
    }

    /// Section 3.5: an item naming another with `same_as` is shown in its place. Fields it lacks
    /// come from the hidden item, and the state that comes first in display order wins, with its
    /// item's `reason`, `ask` and `detail`. `same_as` does not nest: a hidden item's own
    /// `same_as` is not followed.
    static func mergeSameAs(_ items: [ActivityItem]) -> [ActivityItem] {
        guard items.contains(where: { $0.sameAs != nil }) else { return items }
        let byKey = Dictionary(items.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        var hidden: Set<String> = []
        var merged: [String: ActivityItem] = [:]
        for item in items {
            guard let s = item.sameAs else { continue }
            let target = ActivityItem.key(origin: item.origin, source: s.source, id: s.id)
            guard target != item.key, let other = byKey[target], !hidden.contains(item.key) else { continue }
            hidden.insert(target)
            merged[item.key] = merge(item, hiding: other)
        }
        return items.compactMap { hidden.contains($0.key) ? nil : merged[$0.key] ?? $0 }
    }

    static func merge(_ shown: ActivityItem, hiding other: ActivityItem) -> ActivityItem {
        var out = shown
        if let a = try? JSONSerialization.jsonObject(with: VisorJSON.v1Encoder.encode(shown)) as? [String: Any],
           let b = try? JSONSerialization.jsonObject(with: VisorJSON.v1Encoder.encode(other)) as? [String: Any] {
            let filled = a.merging(b.filter { $0.key != "same_as" }) { mine, _ in mine }
            if let d = try? JSONSerialization.data(withJSONObject: filled),
               var m = try? VisorJSON.decoder.decode(ActivityItem.self, from: d) {
                m.origin = shown.origin
                out = m
            }
        }
        // State, reason, ask and detail travel together from whichever item is more urgent.
        let lead = other.state.rank < shown.state.rank ? other : shown
        out.state = lead.state
        out.reason = lead.reason
        out.ask = lead.ask
        out.detail = lead.detail
        out.stateSince = lead.stateSince ?? out.stateSince
        // Pinned when either is, at the lower index either gives.
        out.pinned = shown.pinned || other.pinned
        out.pinIndex = [shown.pinIndex, other.pinIndex].compactMap { $0 }.min()
        return out
    }

    /// Items that are running, waiting or need a person.
    public var activeCount: Int { visible().filter { $0.state.isActive }.count }

    /// Section 2.4: `ttl` when given, else 30 minutes for finished items and 6 hours for the rest.
    /// A pushed item ages from when it was last received (`since`), not from `updated_at`.
    private func expired(_ item: ActivityItem, at t: Date, since: Date? = nil) -> Bool {
        let age = t.timeIntervalSince(since ?? item.updatedAt)
        if let ttl = item.ttl { return age >= ttl }
        switch item.state {
        case .done, .failed, .cancelled: return age >= finishedTTL
        default: return age >= staleTTL
        }
    }

    /// Section 7: a local observation, then the shortest `via`, then the newest `updated_at`.
    static func prefer(_ a: ActivityItem, local la: Bool, over b: ActivityItem, local lb: Bool) -> Bool {
        if la != lb { return la }
        let va = a.via?.count ?? 0, vb = b.via?.count ?? 0
        if va != vb { return va < vb }
        return a.updatedAt > b.updatedAt
    }

    /// Drops receipt times of keys the local path no longer holds. Call under the lock.
    private func pruneReceived() {
        guard !received.isEmpty else { return }
        let held = paths[Self.localPath] ?? [:]
        received = received.filter { held[$0.key] != nil }
    }

    private func mutate(_ body: () -> Void) { mutateIf { body(); return true } }

    /// Runs `body` under the lock and tells observers when it returns true.
    private func mutateIf(_ body: () -> Bool) {
        let fns = lock.withLock { body() ? Array(observers.values) : [] }
        for (q, fn) in fns { q.async { fn() } }
    }
}

/// The orders the list can take.
public enum ActivitySort: String, CaseIterable, Sendable {
    /// In `statusGroup` order, this Mac's items before other machines' within a group, then
    /// newest first.
    case status
    /// Newest first, wherever it runs.
    case recency
    /// By source name, then in state order, then newest first.
    case source

    /// The Status sort's groups, first to last: 0 ready (finished or stopped, and unread),
    /// 1 blocked (a user action, needs input, blocked, failed), 2 next (`waiting`: the next move
    /// is a person's), 3 working (running, queued), 4 idle (idle, done, cancelled).
    public static func statusGroup(_ item: ActivityItem) -> Int {
        switch item.state {
        case .userAction, .needsInput, .blocked, .failed: return 1
        case .running, .queued: return 3
        case .waiting: return item.unread ? 0 : 2
        case .idle, .done, .cancelled: return item.unread ? 0 : 4
        }
    }

    public var title: String {
        switch self {
        case .status: return "Status"
        case .recency: return "Recency"
        case .source: return "Source"
        }
    }
}

extension SourceStatus {
    /// Whether Settings lists this source under the ones found on this Mac. A provider for a
    /// tool that isn't installed (`absent`) or is turned off (`disabled`) is left out.
    public var listed: Bool { !(kind == "provider" && (health == .absent || health == .disabled)) }
}

/// The list in two parts: the rows on show, and those idle for more than an hour, which wait under
/// the list's More line. Each part keeps the order it was given.
public struct ActivitySplit: Equatable, Sendable {
    /// How long an item goes without an update before it moves under More.
    public static let idleLimit: TimeInterval = 60 * 60

    public var current: [ActivityItem] = []
    public var older: [ActivityItem] = []

    public init(_ items: [ActivityItem] = [], now: Date = Date()) {
        for i in items { if Self.isOlder(i, now: now) { older.append(i) } else { current.append(i) } }
    }

    /// Whether `item` is in the Status sort's idle group (idle, done or cancelled, and read), not
    /// pinned, and last updated more than `idleLimit` ago: the age its row shows.
    public static func isOlder(_ item: ActivityItem, now: Date) -> Bool {
        !item.pinned && ActivitySort.statusGroup(item) == 4 && now.timeIntervalSince(item.updatedAt) > idleLimit
    }
}

/// Which items the list leaves out. A pinned item is always shown.
public struct ActivityFilter: Equatable, Sendable {
    /// The states a finished task ends in: done, and cancelled (which falls back to done, 3.4).
    public static let completed: Set<ActivityItem.State> = [.done, .cancelled]
    /// Leave out completed items. On unless turned off.
    public var hideCompleted: Bool
    /// List CI runs (`kind: run`, or source `ci`). Off unless turned on.
    public var showCI: Bool
    /// Show background tasks (`isBackground`), in the list and on the strip. Off unless turned on.
    public var showBackground: Bool
    /// List only items whose `people` holds this person id. Nil lists everyone's.
    public var person: String?

    public init(hideCompleted: Bool = true, showCI: Bool = false, showBackground: Bool = false, person: String? = nil) {
        self.hideCompleted = hideCompleted; self.showCI = showCI; self.showBackground = showBackground; self.person = person
    }

    /// A person the list can be filtered to: an id from some item's `people`, and the name to show.
    public struct Person: Equatable, Sendable {
        public var id: String
        public var name: String
        public var agent: Bool
        public init(id: String, name: String, agent: Bool = false) {
            self.id = id; self.name = name; self.agent = agent
        }
    }

    /// Everyone in the items' `people`, once each, named from the directory (else by id), people
    /// before agents, then by name.
    public static func people(in items: [ActivityItem], directory: ActivityDirectory) -> [Person] {
        var seen = Set<String>()
        var out: [Person] = []
        for id in items.flatMap({ $0.people ?? [] }) where !id.isEmpty && seen.insert(id).inserted {
            let entry = directory.people[id]
            let name = entry?.name.flatMap { $0.isEmpty ? nil : $0 } ?? id
            out.append(Person(id: id, name: name, agent: entry?.agent ?? false))
        }
        return out.sorted {
            $0.agent != $1.agent ? !$0.agent
                : $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    /// The people a source's items can be shown for: those the directory names who aren't agents.
    /// `people` can hold other ids too, such as an issue's.
    public static func users(in items: [ActivityItem], directory: ActivityDirectory) -> [Person] {
        people(in: items, directory: directory).filter { !$0.agent && directory.people[$0.id] != nil }
    }

    /// Whether `item` is a CI run.
    public static func isCI(_ item: ActivityItem) -> Bool { item.kind == "run" || item.source == "ci" }

    /// The kinds that run on their own, with no conversation to open: scheduled jobs, and the
    /// subagents, delegations and processes another item started.
    public static let backgroundKinds: Set<String> = ["job", "subagent", "delegation", "process"]
    /// The states a background task is shown in all the same: it needs someone, or it failed.
    public static let surfacing: Set<ActivityItem.State> = [.userAction, .needsInput, .blocked, .failed]

    /// Whether `item` is a background task that needs no one.
    public static func isBackground(_ item: ActivityItem) -> Bool {
        backgroundKinds.contains(item.kind ?? "") && !surfacing.contains(item.state)
    }

    /// Whether `item` may light the strip. Only background tasks are kept off it; the other
    /// filters are the list's alone.
    public func lights(_ item: ActivityItem) -> Bool {
        item.pinned || showBackground || !Self.isBackground(item)
    }

    public func keeps(_ item: ActivityItem) -> Bool {
        if item.pinned { return true }
        if !lights(item) { return false }
        if hideCompleted && Self.completed.contains(item.state) { return false }
        if let person, !(item.people ?? []).contains(person) { return false }
        return showCI || !Self.isCI(item)
    }

    public func apply(_ items: [ActivityItem]) -> [ActivityItem] { items.filter(keeps) }
}
