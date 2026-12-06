import Foundation

/// Whether a source answered the last time Visor asked or heard from it.
public struct SourceStatus: Equatable, Sendable {
    public enum Health: String, Sendable { case ok, unavailable, unknown }
    public var id: String
    public var health: Health
    public var message: String?
    public var lastOK: Date?
    public init(id: String, health: Health = .unknown, message: String? = nil, lastOK: Date? = nil) {
        self.id = id; self.health = health; self.message = message; self.lastOK = lastOK
    }
}

/// Holds every source's items. Thread-safe; observers are called on the main queue.
public final class ActivityStore: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: ActivityItem] = [:]
    private var statuses: [String: SourceStatus] = [:]
    private var observers: [UUID: @Sendable () -> Void] = [:]
    private let now: () -> Date

    /// Failed items drop off after this long without an update.
    public var finishedTTL: TimeInterval = 30 * 60
    /// This Mac's names, lowercased short host names; its items list before other machines'.
    public var localNames: Set<String> = ActivityStore.thisMac()
    /// The `updatedAt` of each unread item when it was read, by key. An unread item shows as idle
    /// while it has no newer update.
    private var readAt: [String: Date] = [:]
    /// Any pushed item drops off after this long without an update.
    public var staleTTL: TimeInterval = 6 * 60 * 60

    public init(now: @escaping () -> Date = Date.init) { self.now = now }

    public static func thisMac() -> Set<String> {
        let names: Set<String> = [ActivityItem.shortName(ProcessInfo.processInfo.hostName), "localhost"]
        return names
    }

    /// Marks an unread item read: it shows as idle until its source updates it again.
    public func markRead(_ item: ActivityItem) {
        guard item.state == .unread else { return }
        mutate { readAt[item.key] = items[item.key]?.updatedAt ?? item.updatedAt }
    }

    @discardableResult
    public func observe(_ fn: @escaping @Sendable () -> Void) -> UUID {
        let id = UUID()
        lock.withLock { observers[id] = fn }
        return id
    }

    public func removeObserver(_ id: UUID) { lock.withLock { _ = observers.removeValue(forKey: id) } }

    /// Replaces everything a source holds. Used by sources that return their whole state each time.
    public func replace(source: String, with newItems: [ActivityItem]) {
        mutate {
            items = items.filter { $0.value.source != source }
            for var item in newItems { item.source = source; items[item.key] = item }
        }
    }

    /// Adds or updates items. Used by push sources; an item without a source gets `defaultSource`.
    public func upsert(_ newItems: [ActivityItem], defaultSource: String) {
        mutate {
            for var item in newItems {
                if item.source.isEmpty { item.source = defaultSource }
                items[item.key] = item
            }
        }
    }

    @discardableResult
    public func remove(source: String, id: String? = nil) -> Int {
        var n = 0
        mutate {
            let before = items.count
            items = items.filter { !($0.value.source == source && (id == nil || $0.value.id == id)) }
            n = before - items.count
        }
        return n
    }

    public func setStatus(_ status: SourceStatus) {
        mutate { statuses[status.id] = status }
    }

    public func removeStatus(of source: String) {
        mutate { _ = statuses.removeValue(forKey: source) }
    }

    public func status(of source: String) -> SourceStatus? { lock.withLock { statuses[source] } }

    public var allStatuses: [SourceStatus] {
        lock.withLock { statuses.values.sorted { $0.id < $1.id } }
    }

    /// Items worth showing, in `sort`'s order. A read unread item comes back as idle.
    public func visible(sort: ActivitySort = .status) -> [ActivityItem] {
        let t = now()
        let (shown, local): ([ActivityItem], Set<String>) = lock.withLock {
            let list = items.values.compactMap { item -> ActivityItem? in
                let age = t.timeIntervalSince(item.updatedAt)
                guard age < (item.state == .failed ? finishedTTL : staleTTL) else { return nil }
                var item = item
                if item.state == .unread, let read = readAt[item.key], read >= item.updatedAt { item.state = .idle }
                return item
            }
            return (list, localNames)
        }
        return shown.sorted { a, b in
            let ra = Self.rank(a.state), rb = Self.rank(b.state)
            switch sort {
            case .status:
                let la = a.isLocal(to: local), lb = b.isLocal(to: local)
                if la != lb { return la }
                if ra != rb { return ra < rb }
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

    /// Whether `item` runs on this Mac.
    public func isLocal(_ item: ActivityItem) -> Bool { item.isLocal(to: lock.withLock { localNames }) }

    public var activeCount: Int { visible().filter { $0.state == .running || $0.state == .waiting }.count }

    private static func rank(_ s: ActivityItem.State) -> Int {
        switch s {
        case .waiting: return 0
        case .running: return 1
        case .failed: return 2
        case .unread: return 3
        case .idle: return 4
        }
    }

    private func mutate(_ body: () -> Void) {
        let fns: [@Sendable () -> Void] = lock.withLock { body(); return Array(observers.values) }
        DispatchQueue.main.async { fns.forEach { $0() } }
    }
}

/// The orders the list can take.
public enum ActivitySort: String, CaseIterable, Sendable {
    /// This Mac's items before other machines', then the most urgent first (waiting, running,
    /// failed, unread, idle), then newest first.
    case status
    /// Newest first, wherever it runs.
    case recency
    /// By source name, then the most urgent first, then newest first.
    case source

    public var title: String {
        switch self {
        case .status: return "Status"
        case .recency: return "Recency"
        case .source: return "Source"
        }
    }
}
