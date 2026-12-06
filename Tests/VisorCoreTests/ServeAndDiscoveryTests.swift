import XCTest
@testable import VisorCore

final class ServeAndDiscoveryTests: XCTestCase {
    /// Starts a serving IngestServer on a free loopback port.
    func serving(_ store: ActivityStore, token: String? = nil) throws -> (IngestServer, String) {
        var listen = VisorConfig.Listen()
        listen.port = 0
        listen.token = token
        let server = IngestServer(store: store, listen: listen)
        let ready = expectation(description: "ready")
        try server.start { _ in ready.fulfill() }
        wait(for: [ready], timeout: 5)
        return (server, "http://127.0.0.1:\(server.port!)")
    }

    func get(_ url: String, headers: [String: String] = [:]) throws -> (Int, Data, HTTPURLResponse?) {
        var r = URLRequest(url: URL(string: url)!, cachePolicy: .reloadIgnoringLocalCacheData)
        headers.forEach { r.setValue($1, forHTTPHeaderField: $0) }
        let done = DispatchSemaphore(value: 0)
        var out: (Int, Data, HTTPURLResponse?) = (0, Data(), nil)
        URLSession.shared.dataTask(with: r) { d, resp, _ in
            let h = resp as? HTTPURLResponse
            out = (h?.statusCode ?? 0, d ?? Data(), h); done.signal()
        }.resume()
        _ = done.wait(timeout: .now() + 5)
        return out
    }

    func testDescriptorSnapshotAndETag() throws {
        let store = ActivityStore(origin: "magritte")
        store.upsert([ActivityItem(id: "1", source: "ci", title: "Build", state: .needsInput)], defaultSource: "ci")
        let (server, base) = try serving(store)
        defer { server.stop() }
        let (code, data, _) = try get(base + "/.well-known/activity")
        XCTAssertEqual(code, 200)
        let d = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(d["protocol"] as? String, "activity")
        XCTAssertEqual((d["origin"] as? [String: Any])?["id"] as? String, "magritte")
        XCTAssertTrue((d["capabilities"] as? [String] ?? []).contains("events"))

        let (sc, sdata, resp) = try get(base + "/activity/v1/snapshot")
        XCTAssertEqual(sc, 200)
        let snap = try XCTUnwrap(JSONSerialization.jsonObject(with: sdata) as? [String: Any])
        let items = try XCTUnwrap(snap["items"] as? [[String: Any]])
        XCTAssertEqual(items.first?["state"] as? String, "needs_input")
        XCTAssertEqual(items.first?["origin"] as? String, "magritte")
        let etag = try XCTUnwrap(resp?.value(forHTTPHeaderField: "ETag"))
        XCTAssertEqual(try get(base + "/activity/v1/snapshot", headers: ["If-None-Match": etag]).0, 304)
    }

    func testNotServedWhenOff() throws {
        var listen = VisorConfig.Listen()
        listen.serve = false
        let server = IngestServer(store: ActivityStore(), listen: listen)
        XCTAssertNil(server.feed)
        XCTAssertEqual(server.handle(HTTPRequest(method: "GET", path: "/.well-known/activity")).status, 404)
    }

    func testTokenGuardsAllButTheDescriptor() throws {
        var listen = VisorConfig.Listen()
        listen.token = "s3cret"
        let server = IngestServer(store: ActivityStore(), listen: listen)
        XCTAssertEqual(server.handle(HTTPRequest(method: "GET", path: "/.well-known/activity")).status, 200)
        XCTAssertEqual(server.handle(HTTPRequest(method: "GET", path: "/activity/v1/snapshot")).status, 401)
        XCTAssertEqual(server.handle(HTTPRequest(method: "GET", path: "/activity/v1/snapshot",
                                                 headers: ["authorization": "Bearer s3cret"])).status, 200)
    }

    /// One Visor subscribes to another: the stream stays open and carries changes as they happen.
    func testAVisorReadsAnotherOverTheStream() throws {
        let remote = ActivityStore(origin: "escher")
        remote.upsert([ActivityItem(id: "a", source: "ci", title: "A", state: .running)], defaultSource: "ci")
        let (server, base) = try serving(remote)
        defer { server.stop() }

        let mine = ActivityStore(origin: "magritte")
        let src = try XCTUnwrap(ActivitySource(.activity(id: "escher", url: base), store: mine))
        src.timeScale = 0.05
        src.start()
        defer { src.stop() }
        XCTAssertTrue(eventually { mine.visible().map(\.key) == ["escher/ci/a"] }, "\(mine.visible().map(\.key))")
        XCTAssertEqual(src.mode, .stream)
        XCTAssertEqual(server.feed?.streamCount, 1, "the listener keeps the stream open")

        remote.upsert([ActivityItem(id: "b", source: "ci", title: "B", state: .blocked)], defaultSource: "ci")
        XCTAssertTrue(eventually { Set(mine.visible().map(\.id)) == ["a", "b"] })
        _ = remote.remove(source: "ci", id: "a")
        XCTAssertTrue(eventually { mine.visible().map(\.id) == ["b"] })
        XCTAssertEqual(mine.visible().first?.state, .blocked)
        XCTAssertEqual(server.feed?.streamCount, 1, "still the same stream")
    }

    func testResumeReplaysOnlyMissedEvents() throws {
        let store = ActivityStore(origin: "m")
        let feed = ActivityFeed(store: store)
        final class Sink: @unchecked Sendable { var text = "" }
        let first = Sink()
        let id = try XCTUnwrap(feed.subscribe(lastEventID: nil, .init(write: { first.text += String(decoding: $0, as: UTF8.self); return true }, close: {}, scope: "all")))
        feed.unsubscribe(id)
        let cursor = feed.cursor
        store.upsert([ActivityItem(id: "x", source: "s", title: "X", state: .running)], defaultSource: "s")
        _ = feed.snapshot()   // flushes the change into the ring
        let second = Sink()
        _ = feed.subscribe(lastEventID: cursor, .init(write: { second.text += String(decoding: $0, as: UTF8.self); return true }, close: {}, scope: "all"))
        XCTAssertTrue(first.text.contains("event: snapshot"))
        XCTAssertTrue(second.text.contains("\"resumed\":true"))
        XCTAssertTrue(second.text.contains("event: upsert"))
        XCTAssertFalse(second.text.contains("event: snapshot"))
        let stale = Sink()
        _ = feed.subscribe(lastEventID: "1-999", .init(write: { stale.text += String(decoding: $0, as: UTF8.self); return true }, close: {}, scope: "all"))
        XCTAssertTrue(stale.text.contains("event: snapshot"), "an unknown cursor gets a fresh snapshot")
    }

    func testMagicDNSSuffix() {
        let running = Data(#"{"BackendState":"Running","MagicDNSSuffix":"blue-sun.ts.net","Self":{}}"#.utf8)
        XCTAssertEqual(Discovery.magicDNSSuffix(fromStatus: running), "blue-sun.ts.net")
        XCTAssertNil(Discovery.magicDNSSuffix(fromStatus: Data(#"{"BackendState":"Stopped","MagicDNSSuffix":"x.ts.net"}"#.utf8)))
        XCTAssertNil(Discovery.magicDNSSuffix(fromStatus: Data("not json".utf8)))
    }

    func testDiscoveryFindsLoopbackServersAndSkipsOthers() async throws {
        let store = ActivityStore(origin: "escher")
        var listen = VisorConfig.Listen()
        listen.port = 0
        let server = IngestServer(store: store, listen: listen)
        try server.start()
        defer { server.stop() }
        for _ in 0..<100 where server.port == nil { try await Task.sleep(nanoseconds: 20_000_000) }
        let port = try XCTUnwrap(server.port)
        let dead = try FixtureServer { _ in .json(404, [:]) }
        defer { dead.stop() }

        var d = VisorConfig.Discover()
        d.loopback = [port, dead.port]
        d.rendezvous = "mux"
        var asked = false
        let found = await Discovery.run(d, suffix: { asked = true; return nil })
        XCTAssertTrue(asked, "the tailnet step asks for the suffix")
        XCTAssertEqual(found, [Discovery.Found(id: "127.0.0.1:\(port)", url: "http://127.0.0.1:\(port)", origin: "escher", how: "loopback")])

        let skipped = await Discovery.run(d, skip: ["http://127.0.0.1:\(port)/"], suffix: { nil })
        XCTAssertEqual(skipped, [], "configured URLs are not discovered again")
        d.tailscale = false
        _ = await Discovery.run(d, suffix: { XCTFail("tailscale off"); return nil })
    }
}
