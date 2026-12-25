#if os(macOS)
import CoreServices
import Foundation

/// One tool on this Mac, observed through its files (protocol section 4). Providers produce items
/// for their source under the local origin and use Foundation only.
public protocol ActivityProvider: AnyObject, Sendable {
    /// The source id, e.g. `claude-code`.
    var id: String { get }
    /// Paths whose existence means the tool is installed. Checked at launch and on re-probe.
    var probePaths: [URL] { get }
    /// Directories whose creation of a probe path's name triggers a re-probe (4.1 step 2).
    var probeParents: [URL] { get }
    /// Begins watching. Called once the probe finds the tool; `report` publishes the full item list.
    func start(report: @escaping @Sendable ([ActivityItem]) -> Void)
    func stop()
}

/// Provider status (4.1): `absent`, `watching`, `error`, `disabled`, with a message.
public enum ProviderState: String, Sendable { case absent, watching, error, disabled }

/// Runs the enabled providers: probes them, re-probes absent ones when their parent directories
/// change, and reports status alongside the sources.
public final class ProviderHost: @unchecked Sendable {
    private let store: ActivityStore
    private let lock = NSLock()
    private var providers: [ActivityProvider] = []
    private var running: Set<String> = []
    private var parentWatchers: [DirectoryWatcher] = []
    private let disabled: Set<String>

    public init(store: ActivityStore, providers: [ActivityProvider], disabled: Set<String> = []) {
        self.store = store; self.providers = providers; self.disabled = disabled
    }

    public var all: [ActivityProvider] { lock.withLock { providers } }

    public func start() {
        for p in all {
            if disabled.contains(p.id) { setState(p.id, .disabled); continue }
            if !probe(p) {
                // Watch the parents (not recursively) so a later install is found without a timer.
                for dir in Set(p.probeParents.map(\.standardizedFileURL)) {
                    if let w = DirectoryWatcher(dir, { [weak self, weak p] in
                        guard let self, let p else { return }
                        _ = self.probe(p)
                    }) { lock.withLock { parentWatchers.append(w) } }
                }
            }
        }
    }

    public func stop() {
        lock.withLock { parentWatchers = [] }
        for p in all { p.stop() }
        lock.withLock { running = [] }
    }

    /// Starts the provider when its tool is present. Returns whether it is running.
    @discardableResult
    func probe(_ p: ActivityProvider) -> Bool {
        if lock.withLock({ running.contains(p.id) }) { return true }
        let fm = FileManager.default
        guard p.probePaths.contains(where: { fm.fileExists(atPath: $0.path) }) else {
            setState(p.id, .absent)
            return false
        }
        lock.withLock { _ = running.insert(p.id) }
        setState(p.id, .watching)
        let store = self.store, id = p.id
        p.start { items in store.replace(source: id, with: items) }
        return true
    }

    public func setState(_ id: String, _ s: ProviderState, message: String? = nil) {
        let health: SourceStatus.Health
        switch s {
        case .absent: health = .absent
        case .watching: health = .ok
        case .error: health = .unavailable
        case .disabled: health = .disabled
        }
        store.setStatus(SourceStatus(id: id, health: health, message: message ?? s.rawValue,
                                     lastOK: s == .watching ? Date() : nil, kind: "provider"))
    }
}

/// Calls back when a directory's entries change (not recursive). Used for re-probing.
final class DirectoryWatcher: @unchecked Sendable {
    private let source: DispatchSourceFileSystemObject

    init?(_ url: URL, queue: DispatchQueue = .global(qos: .utility), _ fn: @escaping @Sendable () -> Void) {
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else { return nil }
        source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .link, .rename], queue: queue)
        source.setEventHandler(handler: fn)
        source.setCancelHandler { close(fd) }
        source.resume()
    }

    deinit { source.cancel() }
}

/// An FSEvents stream over some directories, reporting changed file paths in batches with a
/// latency of 0.5 seconds (4.1 step 3).
public final class FileWatcher: @unchecked Sendable {
    private var stream: FSEventStreamRef?
    private let handler: @Sendable ([String]) -> Void
    private let queue: DispatchQueue

    public init?(paths: [String], latency: TimeInterval = 0.5, queue: DispatchQueue, _ handler: @escaping @Sendable ([String]) -> Void) {
        self.handler = handler
        self.queue = queue
        var ctx = FSEventStreamContext(version: 0, info: nil, retain: nil, release: nil, copyDescription: nil)
        ctx.info = Unmanaged.passUnretained(self).toOpaque()
        let cb: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info else { return }
            let me = Unmanaged<FileWatcher>.fromOpaque(info).takeUnretainedValue()
            let arr = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            me.handler(Array(arr.prefix(count)))
        }
        let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer)
        guard let s = FSEventStreamCreate(nil, cb, &ctx, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, flags) else { return nil }
        stream = s
        FSEventStreamSetDispatchQueue(s, queue)
        guard FSEventStreamStart(s) else { FSEventStreamInvalidate(s); FSEventStreamRelease(s); stream = nil; return nil }
    }

    public func stop() {
        guard let s = stream else { return }
        FSEventStreamStop(s); FSEventStreamInvalidate(s); FSEventStreamRelease(s)
        stream = nil
    }

    deinit { stop() }
}

/// One one-shot timer per key, set to that item's next clock-driven transition (4.1 step 4).
public final class TransitionTimers: @unchecked Sendable {
    private let queue: DispatchQueue
    private var timers: [String: DispatchSourceTimer] = [:]
    private let now: () -> Date

    public init(queue: DispatchQueue, now: @escaping () -> Date = Date.init) { self.queue = queue; self.now = now }

    /// Replaces the key's timer. Call on `queue`. `nil` cancels it.
    public func set(_ key: String, at date: Date?, _ fn: @escaping () -> Void) {
        timers.removeValue(forKey: key)?.cancel()
        guard let date else { return }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + max(0.05, date.timeIntervalSince(now())) + 0.05)
        t.setEventHandler { [weak self] in self?.timers.removeValue(forKey: key); fn() }
        t.resume()
        timers[key] = t
    }

    public var count: Int { timers.count }

    public func cancelAll() { timers.values.forEach { $0.cancel() }; timers = [:] }
}
#endif
