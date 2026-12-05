import XCTest
@testable import VisorCore

final class SSEParserTests: XCTestCase {
    func feed(_ text: String) -> [SSEEvent] {
        var p = SSEParser()
        return text.components(separatedBy: "\n").compactMap { p.feed($0) }
    }

    func testFramingCommentsAndMultilineData() {
        let evs = feed(": comment\nid: 7\nevent: upsert\ndata: {\"a\":\ndata: 1}\n\nevent: ping\ndata:{}\n\ndata: x\n\nretry: 2500\n\n")
        XCTAssertEqual(evs.count, 4)
        XCTAssertEqual(evs[0], SSEEvent(id: "7", event: "upsert", data: "{\"a\":\n1}", retry: nil))
        XCTAssertEqual(evs[1].event, "ping")
        XCTAssertEqual(evs[1].data, "{}")
        XCTAssertNil(evs[1].id)
        XCTAssertEqual(evs[2].event, "message")
        XCTAssertEqual(evs[3].retry, 2500)
    }

    func testTheSpecExampleStream() throws {
        let text = String(decoding: try SharedFixture.data("events.txt"), as: UTF8.self)
        let names = feed(text.replacingOccurrences(of: "\r\n", with: "\n")).map(\.event)
        XCTAssertEqual(names.first, "hello")
        XCTAssertTrue(names.contains("snapshot"))
        XCTAssertTrue(names.contains("remove"))
    }
}

final class ActivitySourceTests: XCTestCase {
    final class Clock: @unchecked Sendable {
        var t = Date()
        func now() -> Date { t }
    }

    static func item(_ id: String, _ state: String = "running", origin: String = "escher") -> [String: Any] {
        ["origin": origin, "source": "hermes", "id": id, "title": "Item \(id)", "state": state, "updated_at": 1796488413.28, "icon": "icon/visor"]
    }

    static func snapshot(_ items: [[String: Any]], cursor: String) -> [String: Any] {
        ["protocol": "activity", "version": 1, "origin": ["id": "escher"], "taken_at": 1796488425.09, "cursor": cursor,
         "origins": [["id": "escher", "ok": true, "via": []]], "items": items,
         "directory": ["projects": ["visor": ["title": "Visor", "icon": ["url": "icon/visor", "template": false]]], "people": [:]]]
    }

    static func descriptor(_ caps: [String], heartbeat: Double = 15) -> FixtureServer.Reply {
        .json(200, ["protocol": "activity", "versions": [1], "origin": ["id": "escher"], "capabilities": caps, "heartbeat": heartbeat])
    }

    func source(_ server: FixtureServer, _ store: ActivityStore, clock: Clock? = nil) -> ActivitySource {
        let s = ActivitySource(.activity(id: "team", url: server.base + "/"), store: store, now: clock.map { c in { c.now() } } ?? Date.init)!
        s.timeScale = 0.05
        return s
    }

    func testStreamAppliesSnapshotUpsertRemoveThenResumes() throws {
        var connections = 0
        let gate = NSLock()
        let server = try FixtureServer { req in
            switch req.path {
            case "/.well-known/activity": return Self.descriptor(["snapshot", "events"])
            case let p where p.hasPrefix("/activity/v1/events"):
                return .stream { s in
                    let n = gate.withLock { connections += 1; return connections }
                    if n == 1 {
                        s.event("hello", ["version": 1, "origin": ["id": "escher"], "heartbeat": 15, "resumed": false])
                        s.event("snapshot", Self.snapshot([Self.item("a"), Self.item("b", "waiting")], cursor: "c1"), id: "c1")
                        s.event("upsert", ["items": [Self.item("c", "needs_input")]], id: "c2")
                        s.send(": keepalive\n\n")
                        s.event("remove", ["items": [["origin": "escher", "source": "hermes", "id": "a"]]], id: "c3")
                        s.event("directory", ["projects": ["alchemy": ["title": "Alchemy"]]], id: "c4")
                        s.event("mystery", ["x": 1], id: "c5")
                        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { s.close() }
                    } else {
                        s.event("hello", ["version": 1, "origin": ["id": "escher"], "heartbeat": 15, "resumed": true])
                        s.event("upsert", ["items": [Self.item("d", "blocked")]], id: "c6")
                    }
                }
            default: return .json(404, ["error": "Not found."])
            }
        }
        defer { server.stop() }
        let store = ActivityStore(origin: "magritte")
        let src = source(server, store)
        src.start()
        defer { src.stop() }

        XCTAssertTrue(eventually { Set(store.visible().map(\.id)) == ["b", "c"] && src.cursor == "c5" }, "\(store.visible().map(\.id))")
        XCTAssertEqual(src.mode, .stream)
        XCTAssertEqual(store.visible().first?.state, .needsInput)
        XCTAssertEqual(store.visible().first?.key, "escher/hermes/c")
        XCTAssertEqual(store.visible().first?.icon?.url, server.base + "/icon/visor", "relative references resolve against the base")
        XCTAssertEqual(store.directory().projects["visor"]?.icon?.url, server.base + "/icon/visor")
        XCTAssertEqual(store.directory().projects["alchemy"]?.title, "Alchemy")
        XCTAssertEqual(store.status(of: "team")?.health, .ok)

        // The server drops the stream; the client reconnects with the last id and keeps its items.
        XCTAssertTrue(eventually { Set(store.visible().map(\.id)) == ["b", "c", "d"] }, "\(store.visible().map(\.id))")
        let resumed = server.requests.filter { $0.path.hasPrefix("/activity/v1/events") }
        XCTAssertEqual(resumed.count, 2)
        XCTAssertNil(resumed[0].headers["last-event-id"])
        XCTAssertEqual(resumed[1].headers["last-event-id"], "c5")
        XCTAssertEqual(resumed[1].headers["accept"], "text/event-stream")
    }

    func testStaleItemsGoAfterTheWindow() throws {
        let server = try FixtureServer { req in
            if req.path == "/.well-known/activity" { return Self.descriptor(["snapshot", "events"]) }
            return .stream { s in
                s.event("hello", ["version": 1, "origin": ["id": "escher"], "heartbeat": 15, "resumed": false])
                s.event("snapshot", Self.snapshot([Self.item("a")], cursor: "c1"), id: "c1")
            }
        }
        let clock = Clock()
        let store = ActivityStore(origin: "magritte")
        let src = source(server, store, clock: clock)
        src.start()
        defer { src.stop() }
        XCTAssertTrue(eventually { store.visible().count == 1 })
        server.stop()
        XCTAssertTrue(eventually { store.status(of: "team")?.health == .unavailable })
        src.checkStale()
        XCTAssertEqual(store.visible().count, 1, "kept while disconnected inside the window")
        clock.t = clock.t.addingTimeInterval(121)
        src.checkStale()
        XCTAssertEqual(store.visible().count, 0, "removed after 120 seconds")
    }

    func testLivenessReconnectsASilentStream() throws {
        let server = try FixtureServer { req in
            if req.path == "/.well-known/activity" { return Self.descriptor(["snapshot", "events"], heartbeat: 0.3) }
            return .stream { s in s.event("hello", ["version": 1, "origin": ["id": "escher"], "heartbeat": 0.3, "resumed": false]) }
        }
        defer { server.stop() }
        let src = source(server, ActivityStore())
        src.start()
        defer { src.stop() }
        XCTAssertTrue(eventually(6) { server.requests.filter { $0.path.hasPrefix("/activity/v1/events") }.count >= 2 },
                      "no bytes for 3 heartbeats closes and reconnects")
    }

    func testSnapshotPollingWithETagWhenThereIsNoStream() throws {
        let server = try FixtureServer { req in
            switch req.path {
            case "/.well-known/activity": return Self.descriptor(["snapshot"])
            case "/activity/v1/snapshot":
                if req.headers["if-none-match"] == "\"v1\"" { return .full(304, [:], Data()) }
                return .json(200, Self.snapshot([Self.item("a")], cursor: "c1"), headers: ["ETag": "\"v1\""])
            default: return .json(404, [:])
            }
        }
        defer { server.stop() }
        let store = ActivityStore()
        let src = source(server, store)
        src.start()
        defer { src.stop() }
        XCTAssertTrue(eventually { store.visible().count == 1 })
        XCTAssertEqual(src.mode, .snapshot)
        XCTAssertTrue(eventually { server.requests.contains { $0.headers["if-none-match"] == "\"v1\"" } })
        XCTAssertEqual(store.visible().count, 1, "304 keeps state")
        XCTAssertTrue(server.requests.filter { $0.path == "/activity/v1/snapshot" }.allSatisfy { $0.query.contains("states=queued,cancelled") },
                      "the client names the extended states it knows (3.4)")
    }

    func testEventsEndpoint404FallsBackToSnapshot() throws {
        let server = try FixtureServer { req in
            switch req.path {
            case "/.well-known/activity": return Self.descriptor(["snapshot", "events"])
            case "/activity/v1/snapshot": return .json(200, Self.snapshot([Self.item("z")], cursor: "c1"))
            default: return .json(404, ["error": "No stream."])
            }
        }
        defer { server.stop() }
        let store = ActivityStore()
        let src = source(server, store)
        src.start()
        defer { src.stop() }
        XCTAssertTrue(eventually { store.visible().map(\.id) == ["z"] })
        XCTAssertEqual(src.mode, .snapshot)
    }

    func testLegacyFleetFallback() throws {
        let fleet = try Data(contentsOf: XCTUnwrap(Bundle.module.url(forResource: "fleet", withExtension: "json", subdirectory: "Fixtures")))
        let server = try FixtureServer { req in
            req.path == "/api/fleet" ? .full(200, ["Content-Type": "application/json"], fleet) : .json(404, ["error": "Not found."])
        }
        defer { server.stop() }
        let store = ActivityStore(origin: "here")
        let src = source(server, store)
        src.start()
        defer { src.stop() }
        XCTAssertTrue(eventually { store.visible().count == 5 })
        XCTAssertEqual(src.mode, .legacy)
        let s1 = try XCTUnwrap(store.visible().first { $0.id == "s1" })
        XCTAssertEqual(s1.key, "magritte/team/s1")
        XCTAssertEqual(s1.icon, ActivityIcon(url: server.base + "/symbol/visor", template: true))
    }

    func testNotAServerAndUnauthorized() throws {
        let server = try FixtureServer { req in
            req.path == "/.well-known/activity" ? .json(401, ["error": "Token required."]) : .json(404, [:])
        }
        defer { server.stop() }
        let store = ActivityStore()
        let src = source(server, store)
        src.start()
        defer { src.stop() }
        XCTAssertTrue(eventually { store.status(of: "team")?.message == "unauthorized" })
        let other = try FixtureServer { _ in .json(404, [:]) }
        defer { other.stop() }
        let src2 = ActivitySource(.activity(id: "nobody", url: other.base), store: store)!
        src2.start()
        defer { src2.stop() }
        XCTAssertTrue(eventually { store.status(of: "nobody")?.message == "not an activity server" })
    }

    /// Read-only check against a real board: `VISOR_LIVE_BOARD=http://127.0.0.1:8920 swift test --filter testLiveBoard`.
    func testLiveBoard() throws {
        guard let url = ProcessInfo.processInfo.environment["VISOR_LIVE_BOARD"] else { throw XCTSkip("set VISOR_LIVE_BOARD") }
        let store = ActivityStore()
        let src = ActivitySource(.activity(id: "live", url: url), store: store)!
        src.start()
        defer { src.stop() }
        XCTAssertTrue(eventually(10) { store.status(of: "live")?.health == .ok }, "\(String(describing: store.status(of: "live")))")
        var d = VisorConfig.Discover()
        d.loopback = [UInt16(URL(string: url)?.port ?? 8920)]
        d.tailscale = false
        let sem = DispatchSemaphore(value: 0)
        final class Box: @unchecked Sendable { var found: [Discovery.Found] = [] }
        let box = Box()
        Task { box.found = await Discovery.run(d); sem.signal() }
        sem.wait()
        XCTAssertEqual(box.found.count, 1, "discovery finds the board on loopback")
        print("live board: discovered \(box.found)")
        print("live board: mode \(src.mode.rawValue), \(store.items(inPath: src.path).count) items, origins \(Set(store.items(inPath: src.path).map(\.origin)).sorted())")
    }

    func testBackoffSteps() {
        for (n, mid) in [(0, 1.0), (1, 2), (2, 4), (3, 8), (4, 16), (5, 30), (9, 30)] {
            let b = ActivitySource.backoff(n)
            XCTAssertTrue(b >= mid * 0.8 && b <= mid * 1.2, "\(n): \(b)")
        }
    }
}
