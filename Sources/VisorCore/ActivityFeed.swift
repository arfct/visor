import Foundation

/// Serves what this Mac observes itself (its providers and push API) as an activity server
/// (protocol section 5): descriptor, snapshot with ETag, and an SSE stream with resume.
///
/// The feed compares each new state with the last one and turns the difference into `upsert`,
/// `remove` and `directory` events, at most four times a second. Visor is not a relay: items it
/// reads from other servers are not served again.
public final class ActivityFeed: @unchecked Sendable {
    public struct Subscriber {
        /// Writes bytes to the connection; false when it has gone.
        public var write: (Data) -> Bool
        public var close: () -> Void
        public var scope: String
    }

    struct Event { let seq: Int; let at: Date; let name: String; let data: Data }

    public var heartbeat: Double = 15
    public var maxStreams = 32
    public var capabilities = ["snapshot", "events", "directory", "push", "hooks"]
    public var originName: String?
    public var software = "visor"
    public var auth = "none"

    private let store: ActivityStore
    let queue = DispatchQueue(label: "visor.feed")
    private let start = Int(Date().timeIntervalSince1970)
    private var seq = 0
    private var ring: [Event] = []
    private var last: [String: Data] = [:]
    private var lastItems: [String: ActivityItem] = [:]
    private var lastDirectory = ActivityDirectory()
    private var subscribers: [UUID: Subscriber] = [:]
    private var lastWrite: [UUID: Date] = [:]
    private var pending = false
    private var lastRefresh = Date.distantPast
    private var timer: DispatchSourceTimer?
    private var observer: UUID?

    public init(store: ActivityStore) {
        self.store = store
        queue.sync { _ = diff() }   // the starting state is the snapshot, not a burst of upserts
    }

    deinit { observer.map(store.removeObserver); timer?.cancel() }

    public func startWatching() {
        observer = store.observe(on: queue) { [weak self] in self?.schedule() }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 1, repeating: 1)
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    public var cursor: String { queue.sync { cursorString(seq) } }
    public var streamCount: Int { queue.sync { subscribers.count } }

    private func cursorString(_ n: Int) -> String { "\(start)-\(n)" }

    // MARK: Documents

    public func descriptor() -> [String: Any] {
        var origin: [String: Any] = ["id": store.origin]
        if let originName { origin["name"] = originName }
        return ["protocol": "activity", "versions": [1], "origin": origin, "software": software,
                "capabilities": capabilities, "auth": auth, "heartbeat": heartbeat,
                "limits": ["max_streams": maxStreams]]
    }

    /// The snapshot as JSON, and its ETag. Call on any thread.
    public func snapshot(scope: String = "all") -> (body: Data, etag: String) {
        queue.sync {
            _ = flush()
            return (snapshotData(), "\"\(cursorString(seq))\"")
        }
    }

    private func snapshotData() -> Data {
        var origin: [String: Any] = ["id": store.origin]
        if let originName { origin["name"] = originName }
        var status = origin
        status["ok"] = true
        status["via"] = [String]()
        status["sources"] = store.allStatuses.filter { $0.kind != "activity" && $0.kind != "poll" }.map { s -> [String: Any] in
            var o: [String: Any] = ["id": s.id, "ok": s.health == .ok || s.health == .unknown]
            if let m = s.message, s.health != .ok { o["error"] = m }
            return o
        }
        let items = lastItems.values.sorted { $0.key < $1.key }
        let head: [String: Any] = ["protocol": "activity", "version": 1, "origin": origin,
                                   "taken_at": Date().timeIntervalSince1970, "cursor": cursorString(seq),
                                   "origins": [status]]
        // Items and directory go through the v1 encoder so their shape matches the model exactly.
        var obj = head
        obj["items"] = Self.json(items)
        obj["directory"] = Self.json(lastDirectory)
        return (try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])) ?? Data("{}".utf8)
    }

    static func json<T: Encodable>(_ v: T) -> Any {
        guard let d = try? VisorJSON.v1Encoder.encode(v) else { return NSNull() }
        return (try? JSONSerialization.jsonObject(with: d)) ?? NSNull()
    }

    // MARK: Changes

    private func schedule() {
        guard !pending else { return }
        pending = true
        let wait = max(0, 0.25 - Date().timeIntervalSince(lastRefresh))
        queue.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self else { return }
            self.pending = false
            self.lastRefresh = Date()
            for e in self.flush() { self.broadcast(e) }
        }
    }

    /// Diffs now (on `queue`) and records the events. Returns them.
    @discardableResult
    private func flush() -> [Event] {
        let (upserts, removes, dir) = diff()
        var out: [Event] = []
        func add(_ name: String, _ obj: Any) {
            guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]) else { return }
            seq += 1
            let e = Event(seq: seq, at: Date(), name: name, data: data)
            ring.append(e)
            out.append(e)
        }
        if let dir { add("directory", dir) }
        for chunk in stride(from: 0, to: upserts.count, by: 200) {
            add("upsert", ["items": upserts[chunk..<min(chunk + 200, upserts.count)].map(Self.json)])
        }
        if !removes.isEmpty {
            add("remove", ["items": removes.map { ["origin": $0.origin, "source": $0.source, "id": $0.id] }])
        }
        trimRing()
        return out
    }

    /// At least 1,000 events or 5 minutes, whichever is less to hold (5.5).
    private func trimRing() {
        let cutoff = Date().addingTimeInterval(-300)
        if let i = ring.firstIndex(where: { $0.at >= cutoff }) { ring.removeFirst(i) } else { ring.removeAll() }
        if ring.count > 1000 { ring.removeFirst(ring.count - 1000) }
    }

    private func diff() -> (upserts: [ActivityItem], removes: [ActivityItem], directory: [String: Any]?) {
        let items = store.visible(paths: [ActivityStore.localPath])
        var now: [String: Data] = [:]
        var byKey: [String: ActivityItem] = [:]
        var upserts: [ActivityItem] = []
        for i in items {
            let d = (try? VisorJSON.v1Encoder.encode(i)) ?? Data()
            now[i.key] = d
            byKey[i.key] = i
            if last[i.key] != d { upserts.append(i) }
        }
        let removes = lastItems.filter { now[$0.key] == nil }.map(\.value)
        last = now
        lastItems = byKey
        let dir = store.localDirectory()
        var patch: [String: Any]?
        if dir != lastDirectory {
            var projects: [String: Any] = [:], people: [String: Any] = [:]
            for (k, v) in dir.projects where lastDirectory.projects[k] != v { projects[k] = Self.json(v) }
            for k in lastDirectory.projects.keys where dir.projects[k] == nil { projects[k] = NSNull() }
            for (k, v) in dir.people where lastDirectory.people[k] != v { people[k] = Self.json(v) }
            for k in lastDirectory.people.keys where dir.people[k] == nil { people[k] = NSNull() }
            patch = ["projects": projects, "people": people]
            lastDirectory = dir
        }
        return (upserts, removes, patch)
    }

    // MARK: Streams

    static func frame(_ name: String, _ data: Data, id: String? = nil) -> Data {
        var s = id.map { "id: \($0)\n" } ?? ""
        s += "event: \(name)\ndata: "
        return Data(s.utf8) + data + Data("\n\n".utf8)
    }

    /// Adds a stream. Returns false when there are already `maxStreams` (the caller answers 503).
    public func subscribe(lastEventID: String?, _ sub: Subscriber) -> UUID? {
        queue.sync {
            guard subscribers.count < maxStreams else { return nil }
            for e in flush() { broadcast(e) }
            let id = UUID()
            var hello: [String: Any] = ["version": 1, "origin": ["id": store.origin], "heartbeat": heartbeat]
            if let from = resumePoint(lastEventID) {
                hello["resumed"] = true
                var out = Self.frame("hello", (try? JSONSerialization.data(withJSONObject: hello)) ?? Data())
                for e in ring where e.seq > from { out += Self.frame(e.name, e.data, id: cursorString(e.seq)) }
                guard sub.write(out) else { return nil }
            } else {
                hello["resumed"] = false
                let out = Self.frame("hello", (try? JSONSerialization.data(withJSONObject: hello)) ?? Data())
                    + Self.frame("snapshot", snapshotData(), id: cursorString(seq))
                guard sub.write(out) else { return nil }
            }
            subscribers[id] = sub
            lastWrite[id] = Date()
            return id
        }
    }

    public func unsubscribe(_ id: UUID) {
        queue.async { self.subscribers.removeValue(forKey: id); self.lastWrite.removeValue(forKey: id) }
    }

    /// The sequence number to resume after, when the cursor is ours and still held.
    private func resumePoint(_ cursor: String?) -> Int? {
        guard let cursor, let dash = cursor.lastIndex(of: "-"),
              cursor[..<dash] == "\(start)", let n = Int(cursor[cursor.index(after: dash)...]),
              n <= seq else { return nil }
        if n == seq { return n }
        guard let oldest = ring.first?.seq, n >= oldest - 1 else { return nil }
        return n
    }

    private func broadcast(_ e: Event) {
        let bytes = Self.frame(e.name, e.data, id: cursorString(e.seq))
        for (id, sub) in subscribers {
            if sub.write(bytes) { lastWrite[id] = Date() } else { subscribers.removeValue(forKey: id) }
        }
    }

    private func tick() {
        trimRing()
        let now = Date()
        let ping = Self.frame("ping", Data(#"{"at":\#(now.timeIntervalSince1970)}"#.utf8))
        for (id, sub) in subscribers where now.timeIntervalSince(lastWrite[id] ?? .distantPast) >= heartbeat {
            if sub.write(ping) { lastWrite[id] = now } else { subscribers.removeValue(forKey: id) }
        }
    }

    /// Sends `bye` to every stream and closes them.
    public func closeAll(reason: String = "stopping", retry: Double = 2) {
        queue.sync {
            let bye = Self.frame("bye", Data(#"{"reason":"\#(reason)","retry":\#(retry)}"#.utf8))
            for sub in subscribers.values { _ = sub.write(bye); sub.close() }
            subscribers = [:]
        }
    }
}
