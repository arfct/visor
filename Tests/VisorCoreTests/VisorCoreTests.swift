import XCTest
@testable import VisorCore

final class AdapterTests: XCTestCase {
    func fixture(_ name: String) throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    func testMultiplexerMapsAgentsAndSkipsIdleCron() throws {
        let items = try MultiplexerAdapter().items(from: fixture("fleet"))
        XCTAssertEqual(items.map(\.id), ["s1", "s2", "s4", "c2", "s3"])
        XCTAssertEqual(Set(items.map(\.origin)), ["magritte"])
        let s1 = items[0]
        XCTAssertEqual(s1.state, .running)
        XCTAssertEqual(s1.title, "Notch panel prototype")
        XCTAssertEqual(s1.project, "visor")
        XCTAssertEqual(s1.url, "discord://-/channels/1/2")
        XCTAssertEqual(s1.webURL, "https://discord.com/channels/1/2")
        XCTAssertEqual(s1.updatedAt.timeIntervalSince1970, 1796406093.4, accuracy: 0.001)
        XCTAssertEqual(items[1].state, .idle)
        XCTAssertNil(items[1].detail, "empty detail becomes nil")
        XCTAssertEqual(items[1].url, "https://example.slack.com/archives/C1/p2", "falls back to the web link")
        XCTAssertEqual(items[2].url, "discord://-/channels/1/3", "a wrapped thread opens the thread, not the wrap post")
        XCTAssertEqual(items[2].webURL, "https://discord.com/channels/1/3")
        XCTAssertEqual(items[4].state, .done)
        XCTAssertEqual(s1.icon, ActivityIcon(url: "/symbol/visor", template: true), "a project without an icon falls back to its symbol")
        XCTAssertEqual(items[1].icon, ActivityIcon(url: "/icon/alchemy", template: false))
        XCTAssertNil(items[3].icon, "an item without a project has no icon")
    }

    func testVisorFormatAcceptsOneManyOrWrapped() throws {
        let one = #"{"id":"a","title":"Build","state":"running","progress":0.5,"updated_at":"2026-12-04T10:00:00Z"}"#
        let many = "[\(one),{\"id\":\"b\",\"title\":\"Deploy\"}]"
        let wrapped = "{\"items\":\(many)}"
        XCTAssertEqual(try VisorJSON.decodeItems(Data(one.utf8)).count, 1)
        XCTAssertEqual(try VisorJSON.decodeItems(Data(many.utf8)).count, 2)
        let w = try VisorJSON.decodeItems(Data(wrapped.utf8))
        XCTAssertEqual(w.map(\.id), ["a", "b"])
        XCTAssertEqual(w[0].progress, 0.5)
        XCTAssertEqual(w[1].state, .running, "state defaults to running")
        XCTAssertThrowsError(try VisorJSON.decodeItems(Data(#"{"nope":1}"#.utf8)))
    }

    func testFormatIsInferred() throws {
        let fleet = Data(#"{"schema":1,"hosts":[{"name":"m","ok":true,"snapshot":{"agents":[{"id":"a1","state":"working","title":"Build"}]}}]}"#.utf8)
        let own = Data(#"{"items":[{"id":"x","title":"X","state":"running"}]}"#.utf8)
        XCTAssertEqual(try ActivityAdapters.items(from: fleet).format, "multiplexer")
        XCTAssertEqual(try ActivityAdapters.items(from: own).format, "visor")
        // A wrong saved format falls through to the one that reads the response.
        let read = try ActivityAdapters.items(from: fleet, preferred: "visor")
        XCTAssertEqual(read.format, "multiplexer")
        // v1 keys items by origin, source and id, so the host is the origin, not an id prefix.
        XCTAssertEqual(read.items.map(\.id), ["a1"])
        XCTAssertEqual(read.items.map(\.origin), ["m"])
        XCTAssertThrowsError(try ActivityAdapters.items(from: Data(#"{"nope":1}"#.utf8)))
    }

    func testHexColor() throws {
        XCTAssertEqual(HexColor("#ff8000"), HexColor(red: 1, green: 128.0 / 255, blue: 0))
        XCTAssertEqual(HexColor("0f0"), HexColor(red: 0, green: 1, blue: 0))
        XCTAssertEqual(HexColor("#00000080")?.alpha, 128.0 / 255)
        XCTAssertNil(HexColor("#12345"))
        XCTAssertNil(HexColor("green"))
        let item = try VisorJSON.decodeItems(Data(##"{"id":"a","title":"A","color":"#7c3aed"}"##.utf8))[0]
        XCTAssertEqual(item.color, "#7c3aed")
    }

    func testConfigDefaultsAndPartialFile() throws {
        let c = try JSONDecoder().decode(VisorConfig.self, from: Data(#"{"sources":[{"id":"ci","url":"http://127.0.0.1:9/s"}]}"#.utf8))
        XCTAssertEqual(c.listen.port, 7531)
        XCTAssertEqual(c.listen.host, "127.0.0.1")
        XCTAssertNil(c.sources[0].format)
        XCTAssertEqual(c.sources[0].interval, 5)
        let missing = try VisorConfig.load(from: URL(fileURLWithPath: "/nonexistent/visor.json"))
        XCTAssertEqual(missing, .defaults)
        XCTAssertTrue(missing.sources.isEmpty)
    }

    func testConfigSaveRoundTrips() throws {
        var c = VisorConfig(sources: [VisorConfig.Source(id: "board", url: "https://example.test/api/fleet", format: "multiplexer", interval: 7)])
        c.sources[0].enabled = false
        c.sources[0].headers = ["X-Key": "k"]
        c.listen.port = 7600
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("visor-\(UUID().uuidString)/config.json")
        try c.save(to: url)
        XCTAssertEqual(try VisorConfig.load(from: url), c)
    }

    func testHubSetSourcesDropsOldItems() {
        let store = ActivityStore()
        let hub = ActivityHub(config: VisorConfig(listen: { var l = VisorConfig.Listen(); l.port = 0; return l }(),
                                                  sources: [VisorConfig.Source(id: "a", url: "http://127.0.0.1:9/a")]), store: store)
        hub.setSources(hub.config.sources)
        store.replace(source: "a", with: [ActivityItem(id: "x", source: "a", title: "X", state: .running)])
        hub.setSources([VisorConfig.Source(id: "b", url: "http://127.0.0.1:9/b")])
        XCTAssertTrue(store.visible().isEmpty)
        XCTAssertNil(store.status(of: "a"))
        XCTAssertNotNil(store.status(of: "b"))
        XCTAssertEqual(hub.config.sources.map(\.id), ["b"])
        hub.stop()
    }
}

final class StoreTests: XCTestCase {
    func testReplaceUpsertRemoveAndOrdering() {
        var clock = Date(timeIntervalSince1970: 1_000_000)
        let store = ActivityStore(origin: "m", now: { clock })
        store.replace(source: "mux", with: [
            ActivityItem(id: "1", source: "", title: "idle", state: .idle, updatedAt: clock),
            ActivityItem(id: "2", source: "", title: "run", state: .running, updatedAt: clock.addingTimeInterval(-5)),
        ])
        store.upsert([ActivityItem(id: "x", source: "", title: "ask", state: .waiting, updatedAt: clock)], defaultSource: "webhook")
        XCTAssertEqual(store.visible().map(\.title), ["run", "ask", "idle"], "section 3 order: running before waiting")
        XCTAssertEqual(store.activeCount, 2)

        store.replace(source: "mux", with: [])
        XCTAssertEqual(store.visible().map(\.key), ["m/webhook/x"])

        store.upsert([ActivityItem(id: "d", source: "ci", title: "failed", state: .failed, updatedAt: clock)], defaultSource: "webhook")
        clock = clock.addingTimeInterval(31 * 60)
        XCTAssertFalse(store.visible().contains { $0.id == "d" }, "failed items expire after 30 minutes")
        XCTAssertEqual(store.remove(source: "webhook", id: "x"), 1)
    }
}

final class StatusTests: XCTestCase {
    func testStatusGroupsBeforeLocal() {
        let now = Date()
        let store = ActivityStore(origin: "hg", now: { now })
        var remote = ActivityItem(id: "r", source: "", title: "remote ask", state: .needsInput, updatedAt: now)
        remote.origin = "falken"
        var here = ActivityItem(id: "h", source: "", title: "local run", state: .running, updatedAt: now)
        here.origin = "hg"
        store.upsert([remote, ActivityItem(id: "l", source: "", title: "local idle", state: .idle, updatedAt: now), here],
                     defaultSource: "w")
        XCTAssertEqual(store.visible(sort: .status).map(\.title), ["remote ask", "local run", "local idle"])
        XCTAssertEqual(store.visible().map(\.title), ["remote ask", "local run", "local idle"], "protocol order is unchanged")
        XCTAssertFalse(store.isLocal(remote))
        XCTAssertTrue(store.isLocal(here))
    }

    func testReadingUnreadClearsItUntilUpdated() {
        var clock = Date()
        let store = ActivityStore(now: { clock })
        var item = ActivityItem(id: "u", source: "w", title: "U", state: .waiting, updatedAt: clock)
        item.unread = true
        store.upsert([item], defaultSource: "w")
        store.markRead(store.visible().first!)
        XCTAssertEqual(store.visible().first?.unread, false)
        XCTAssertEqual(store.visible().first?.state, .waiting, "reading does not change the state")
        clock = clock.addingTimeInterval(5)
        item.updatedAt = clock
        store.upsert([item], defaultSource: "w")
        XCTAssertEqual(store.visible().first?.unread, true, "a newer update is unread again")
    }

    func testClearingAnErrorHidesItUntilItFailsAgain() {
        let t = Date(timeIntervalSince1970: 1_000_000)
        let store = ActivityStore(now: { t })
        var saved: [String: String] = [:]
        store.onCleared = { saved = $0 }
        var item = ActivityItem(id: "d", source: "w", title: "D", state: .blocked, updatedAt: t)
        item.reason = "error"; item.stateSince = t
        store.upsert([item], defaultSource: "w")
        store.clearError(store.visible().first!)
        XCTAssertTrue(store.visible(sort: .status).isEmpty)
        XCTAssertEqual(store.visible().count, 1, "what this Mac serves keeps it")

        item.updatedAt = t.addingTimeInterval(5)
        store.upsert([item], defaultSource: "w")
        XCTAssertTrue(store.visible(sort: .status).isEmpty, "an update to the same failure stays cleared")

        let relaunched = ActivityStore(now: { t })
        relaunched.restoreCleared(saved)
        relaunched.upsert([item], defaultSource: "w")
        relaunched.origin = store.origin
        XCTAssertTrue(relaunched.visible(sort: .status).isEmpty, "a relaunch keeps it cleared")

        item.state = .running; item.reason = nil; item.stateSince = t.addingTimeInterval(10)
        store.upsert([item], defaultSource: "w")
        XCTAssertEqual(store.visible(sort: .status).count, 1, "running again, it shows")
        item.state = .blocked; item.reason = "error"; item.stateSince = t.addingTimeInterval(20)
        store.upsert([item], defaultSource: "w")
        XCTAssertEqual(store.visible(sort: .status).count, 1, "a new failure shows")
    }

    func testOnlyErrorsCanBeCleared() {
        let store = ActivityStore()
        for s in ActivityItem.State.allCases {
            XCTAssertEqual(ActivityStore.clearable(ActivityItem(id: "x", source: "w", title: "X", state: s)),
                           s == .blocked || s == .failed, s.rawValue)
        }
        var pinned = ActivityItem(id: "p", source: "w", title: "P", state: .failed)
        pinned.pinned = true
        store.upsert([pinned], defaultSource: "w")
        store.clearError(pinned)
        XCTAssertEqual(store.visible(sort: .status).count, 1)
    }
}

final class IngestTests: XCTestCase {
    func testRoutes() throws {
        let store = ActivityStore(origin: "m")
        let server = IngestServer(store: store, listen: VisorConfig.Listen())
        func call(_ m: String, _ p: String, _ body: String = "") -> IngestServer.Response {
            server.handle(HTTPRequest(method: m, path: p, body: Data(body.utf8)))
        }
        XCTAssertEqual(call("GET", "/v1/health").status, 200)
        XCTAssertEqual(call("POST", "/v1/sources/ci/items", #"{"id":"b1","title":"Build visor"}"#).status, 200)
        XCTAssertEqual(call("POST", "/v1/items", #"[{"id":"w","title":"Hook"},{"id":"g","source":"gh","title":"PR"}]"#).status, 200)
        XCTAssertEqual(Set(store.visible().map(\.key)), ["m/ci/b1", "m/webhook/w", "m/gh/g"])
        XCTAssertEqual(call("PUT", "/v1/sources/ci/items", "[]").status, 200)
        XCTAssertEqual(Set(store.visible().map(\.key)), ["m/webhook/w", "m/gh/g"])
        XCTAssertEqual(call("DELETE", "/v1/sources/gh/items/g").status, 200)
        XCTAssertEqual(call("DELETE", "/v1/sources/gh/items/g").status, 404)
        XCTAssertEqual(call("POST", "/v1/items", "not json").status, 400)
        XCTAssertEqual(call("GET", "/nope").status, 404)
        let list = try JSONSerialization.jsonObject(with: call("GET", "/v1/items").body) as? [String: Any]
        XCTAssertEqual((list?["items"] as? [Any])?.count, 1)
    }

    func testTokenRequired() {
        var listen = VisorConfig.Listen(); listen.token = "t0"
        let server = IngestServer(store: ActivityStore(), listen: listen)
        XCTAssertEqual(server.handle(HTTPRequest(method: "GET", path: "/v1/health")).status, 401)
        XCTAssertEqual(server.handle(HTTPRequest(method: "GET", path: "/v1/health", headers: ["authorization": "Bearer t0"])).status, 200)
    }

    func testWhichAddressesNeedAToken() {
        func lacks(_ host: String, _ token: String? = nil) -> Bool {
            var l = VisorConfig.Listen(); l.host = host; l.token = token
            return l.lacksToken
        }
        for h in ["127.0.0.1", "127.0.0.2", "localhost", "::1", "100.64.0.1", "100.127.255.254", "fd7a:115c:a1e0::1"] {
            XCTAssertFalse(lacks(h), h)
        }
        for h in ["0.0.0.0", "::", "192.168.1.20", "10.0.0.5", "100.63.0.1", "100.128.0.1", "fd7a:115c:a1e1::1", "mac.local", ""] {
            XCTAssertTrue(lacks(h), h)
            XCTAssertTrue(lacks(h, " "), "\(h) with a blank token")
            XCTAssertFalse(lacks(h, "t0"), "\(h) with a token")
        }
    }

    func testListensOnEveryAddressOnlyWithAToken() throws {
        var c = VisorConfig.offline(listen: VisorConfig.Listen())
        c.listen.host = "0.0.0.0"
        c.listen.port = UInt16.random(in: 20_000...40_000)
        let store = ActivityStore(origin: "m")
        let hub = ActivityHub(config: c, store: store)
        hub.start()
        defer { hub.stop() }
        XCTAssertNil(hub.server)
        XCTAssertEqual(store.status(of: "push")?.health, .unavailable)
        XCTAssertEqual(store.status(of: "push")?.message, "not listening on 0.0.0.0: set listen.token in config.json")

        c.listen.token = "t0"
        hub.apply(c)
        let end = Date().addingTimeInterval(5)
        while store.status(of: "push")?.health != .ok, Date() < end { usleep(20_000) }
        XCTAssertEqual(store.status(of: "push")?.health, .ok, "adding the token to the config starts it")
    }

    func testOverTheSocketAndPollSource() throws {
        var listen = VisorConfig.Listen(); listen.port = 0
        let store = ActivityStore(origin: "m")
        let server = IngestServer(store: store, listen: listen)
        let ready = expectation(description: "listening")
        try server.start { _ in ready.fulfill() }
        wait(for: [ready], timeout: 5)
        let port = try XCTUnwrap(server.port)

        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/v1/sources/local/items")!)
        req.httpMethod = "POST"
        req.httpBody = Data(#"{"id":"1","title":"Over the wire","state":"waiting"}"#.utf8)
        let posted = expectation(description: "posted")
        URLSession.shared.dataTask(with: req) { _, r, _ in
            XCTAssertEqual((r as? HTTPURLResponse)?.statusCode, 200); posted.fulfill()
        }.resume()
        wait(for: [posted], timeout: 5)
        XCTAssertEqual(store.visible().first?.title, "Over the wire")

        // A second Visor polling this one's /v1/items reads the same item back.
        let mirror = ActivityStore()
        let poll = try XCTUnwrap(PollSource(VisorConfig.Source(id: "peer", url: "http://127.0.0.1:\(port)/v1/items"), store: mirror))
        let polled = expectation(description: "polled")
        poll.poll { polled.fulfill() }
        wait(for: [polled], timeout: 5)
        XCTAssertEqual(mirror.visible().map(\.key), ["m/peer/1"], "the origin travels with the item")
        XCTAssertEqual(mirror.status(of: "peer")?.health, .ok)

        let dead = try XCTUnwrap(PollSource(VisorConfig.Source(id: "dead", url: "http://127.0.0.1:1/x"), store: mirror))
        let failed = expectation(description: "failed")
        dead.poll { failed.fulfill() }
        wait(for: [failed], timeout: 5)
        XCTAssertEqual(mirror.status(of: "dead")?.health, .unavailable)
        server.stop()
    }

    func testAgentMarkMatchesSourceNames() {
        XCTAssertEqual(AgentMark.match("claude-code"), .claude)
        XCTAssertEqual(AgentMark.match("Claude Code"), .claude)
        XCTAssertEqual(AgentMark.match("codex"), .chatgpt)
        XCTAssertEqual(AgentMark.match("gemini-cli"), .gemini)
        XCTAssertEqual(AgentMark.match("VS Code"), .vscode)
        XCTAssertEqual(AgentMark.match("lm_studio"), .lmstudio)
        XCTAssertEqual(AgentMark.match("multiplexer"), .multiplexer)
        XCTAssertEqual(AgentMark.match("mux"), .multiplexer)
        XCTAssertNil(AgentMark.match("ci"))
        XCTAssertNil(AgentMark.match(""))
    }

    func testSortOrders() {
        let now = Date()
        let store = ActivityStore(now: { now })
        store.upsert([
            ActivityItem(id: "a", source: "zeta", title: "A", state: .idle, updatedAt: now),
            ActivityItem(id: "b", source: "alpha", title: "B", state: .running, updatedAt: now.addingTimeInterval(-60)),
            ActivityItem(id: "c", source: "alpha", title: "C", state: .waiting, updatedAt: now.addingTimeInterval(-120)),
        ], defaultSource: "push")
        XCTAssertEqual(store.visible(sort: .status).map(\.id), ["c", "b", "a"], "next before working before idle")
        XCTAssertEqual(store.visible(sort: .recency).map(\.id), ["a", "b", "c"])
        XCTAssertEqual(store.visible(sort: .source).map(\.id), ["b", "c", "a"])
        store.upsert([ActivityItem(id: "d", source: "beta", title: "D", state: .idle, updatedAt: now)], defaultSource: "push")
        XCTAssertEqual(store.visible(sort: .source).map(\.id), ["b", "c", "d", "a"])
    }

    func testStatusSortGroups() {
        let now = Date()
        let store = ActivityStore(origin: "hg", now: { now })
        func item(_ id: String, _ state: ActivityItem.State, unread: Bool = false, age: TimeInterval = 0) -> ActivityItem {
            var i = ActivityItem(id: id, source: "s", title: id, state: state, updatedAt: now.addingTimeInterval(-age))
            i.unread = unread
            return i
        }
        store.upsert([
            item("idle", .idle), item("done", .done, age: 5), item("run", .running), item("queued", .queued, age: 5),
            item("next", .waiting), item("unread", .waiting, unread: true, age: 30),
            item("unreadRun", .running, unread: true, age: 40), item("ask", .needsInput, age: 60),
            item("blocked", .blocked, age: 50), item("failed", .failed, age: 70),
        ], defaultSource: "push")
        XCTAssertEqual(store.visible(sort: .status).map(\.id),
                       ["unread", "blocked", "ask", "failed", "next", "run", "queued", "unreadRun", "idle", "done"])
    }
}
