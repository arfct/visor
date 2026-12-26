import XCTest
@testable import VisorCore

/// Shared protocol fixtures in Tests/Fixtures/activity, read in place.
enum SharedFixture {
    static let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Fixtures/activity")
    static func data(_ name: String) throws -> Data { try Data(contentsOf: dir.appendingPathComponent(name)) }
}

final class ItemModelTests: XCTestCase {
    func testStatesAndAliases() {
        typealias S = ActivityItem.State
        XCTAssertEqual(S(parsing: "needs_input"), .needsInput)
        XCTAssertEqual(S(parsing: "Needs-Input"), .needsInput)
        XCTAssertEqual(S(parsing: "asking"), .needsInput)
        XCTAssertEqual(S(parsing: "BLOCKED"), .blocked)
        XCTAssertEqual(S(parsing: "working"), .running)
        XCTAssertEqual(S(parsing: "busy"), .running)
        XCTAssertEqual(S(parsing: "ended"), .done)
        XCTAssertEqual(S(parsing: "finished"), .done)
        XCTAssertEqual(S(parsing: "error"), .failed)
        XCTAssertEqual(S(parsing: "crashed"), .failed)
        XCTAssertEqual(S(parsing: "thinking"), .idle)
        XCTAssertEqual(S.allCases.map(\.rawValue), ["user_action", "needs_input", "blocked", "running", "queued", "waiting", "failed", "cancelled", "done", "idle"])
        XCTAssertEqual(S.needsInput.legacy, .waiting)
        XCTAssertEqual(S.blocked.legacy, .waiting)
        XCTAssertEqual(S.running.legacy, .running)
    }

    func testDecodesEveryFieldOfTheSnapshotFixture() throws {
        let obj = try JSONSerialization.jsonObject(with: SharedFixture.data("snapshot.json")) as! [String: Any]
        let items = try VisorJSON.decodeItems(JSONSerialization.data(withJSONObject: ["items": obj["items"]!]))
        XCTAssertEqual(items.count, 5)
        let conv = items[0]
        XCTAssertEqual(conv.key, "magritte/hermes/20261204_052030_77d4fbe1")
        XCTAssertEqual(conv.kind, "conversation")
        XCTAssertEqual(conv.platform, "discord")
        XCTAssertEqual(conv.summary, ["Flatten the notch LEDs", "Tests pass; writing the PR"])
        XCTAssertEqual(conv.people, ["nicholas"])
        XCTAssertEqual(conv.stateSince!.timeIntervalSince1970, 1796488421.99, accuracy: 0.001)
        let session = items[2]
        XCTAssertEqual(session.state, .needsInput)
        XCTAssertEqual(session.ask, "Allow Bash")
        XCTAssertEqual(session.parentSource, "hermes")
        XCTAssertEqual(session.meta?["seat"], .string("danvers"))
        let pr = items[3]
        XCTAssertEqual(pr.state, .blocked)
        XCTAssertEqual(pr.links?.first?.label, "Checks")
        XCTAssertEqual(pr.updatedAt, VisorJSON.date(from: "2026-12-05T16:38:54Z"))
        XCTAssertEqual(items[4].endedAt!.timeIntervalSince1970, 1796488300.5, accuracy: 0.001)
        XCTAssertEqual(ActivityItem(id: "x", source: "s", title: "t", state: .running).displayKind, "task")
    }

    func testLimitsTruncateAndRejectOversize() throws {
        let long = String(repeating: "a", count: 900)
        let item = try VisorJSON.decodeItems(Data(#"{"id":"a","title":"\#(long)","detail":"\#(long)","summary":["1","2","3"],"progress":4}"#.utf8))[0]
        XCTAssertEqual(item.title.count, 200)
        XCTAssertEqual(item.detail?.count, 500)
        XCTAssertEqual(item.summary, ["1", "2"])
        XCTAssertEqual(item.progress, 1)
        XCTAssertEqual(item.state, .running)
        let huge = String(repeating: "x", count: 17_000)
        XCTAssertThrowsError(try VisorJSON.decodeItems(Data(#"{"id":"a","title":"t","meta":{"k":"\#(huge)"}}"#.utf8))) {
            XCTAssertTrue(($0 as? VisorJSON.DecodeError)?.tooLarge == true)
        }
    }

    func testLegacyEncodingWritesFiveStatesAndISOTimes() throws {
        var item = ActivityItem(id: "a", source: "s", title: "t", state: .needsInput, updatedAt: Date(timeIntervalSince1970: 0), origin: "m")
        item.icon = ActivityIcon(url: "symbol/x", template: true, color: "#fff")
        let legacy = try JSONSerialization.jsonObject(with: VisorJSON.encoder.encode(item)) as! [String: Any]
        XCTAssertEqual(legacy["state"] as? String, "waiting")
        XCTAssertEqual(legacy["updated_at"] as? String, "1970-01-01T00:00:00Z")
        XCTAssertEqual(legacy["icon"] as? String, "symbol/x")
        let v1 = try JSONSerialization.jsonObject(with: VisorJSON.v1Encoder.encode(item)) as! [String: Any]
        XCTAssertEqual(v1["state"] as? String, "needs_input")
        XCTAssertEqual(v1["updated_at"] as? Double, 0)
        XCTAssertEqual((v1["icon"] as? [String: Any])?["template"] as? Bool, true)
        let back = try VisorJSON.decoder.decode(ActivityItem.self, from: VisorJSON.v1Encoder.encode(item))
        XCTAssertEqual(back, item)
    }

    func testOriginIDSanitizes() {
        XCTAssertEqual(OriginID.sanitize("Magritte.local"), "magritte")
        XCTAssertEqual(OriginID.sanitize("Nick's MacBook Pro"), "nick-s-macbook-pro")
        XCTAssertEqual(OriginID.sanitize("--"), "localhost")
    }
}

final class IconTests: XCTestCase {
    func decodeIcon(_ json: String) throws -> ActivityItem {
        try VisorJSON.decodeItems(Data(##"{"id":"a","title":"t","icon":\##(json),"color":"#00c8ff","state":"running"}"##.utf8))[0]
    }

    func testLegacyStringSVGIsTemplate() throws {
        let icon = try XCTUnwrap(try decodeIcon(#""https://h/icon/visor.svg""#).icon)
        XCTAssertNil(icon.template)
        XCTAssertEqual(icon.templateFromURL, true)
        XCTAssertTrue(ActivityIcon(url: "data:image/svg+xml;base64,AAAA").isTemplate(sniffedSVG: false))
        // No telling extension: the bytes decide, as before v1.
        XCTAssertNil(ActivityIcon(url: "icon/visor").templateFromURL)
        XCTAssertTrue(ActivityIcon(url: "icon/visor").isTemplate(sniffedSVG: true))
    }

    func testLegacyStringPNGIsReal() throws {
        let icon = try XCTUnwrap(try decodeIcon(#""https://h/app.png?size=80""#).icon)
        XCTAssertEqual(icon.templateFromURL, false)
        XCTAssertFalse(icon.isTemplate(sniffedSVG: false))
        XCTAssertFalse(ActivityIcon(url: "icon/visor").isTemplate(sniffedSVG: false))
        // A legacy string writes back as a string.
        let v1 = try JSONSerialization.jsonObject(with: VisorJSON.v1Encoder.encode(try decodeIcon(#""a.png""#))) as! [String: Any]
        XCTAssertEqual(v1["icon"] as? String, "a.png")
    }

    func testObjectTemplateWithColor() throws {
        let item = try decodeIcon(##"{"url":"glyph.png","template":true,"color":"#e8457a"}"##)
        let icon = try XCTUnwrap(item.icon)
        XCTAssertTrue(icon.isTemplate(sniffedSVG: false), "a PNG can be a template")
        XCTAssertEqual(icon.tint(for: item), .hex("#e8457a"))
        let real = ActivityIcon(url: "a.svg", template: false)
        XCTAssertFalse(real.isTemplate(sniffedSVG: true))
    }

    func testObjectTemplateWithoutColorFallsBackToItemColorThenStateThenText() throws {
        var item = try decodeIcon(#"{"url":"symbol/visor","template":true}"#)
        let icon = try XCTUnwrap(item.icon)
        XCTAssertEqual(icon.tint(for: item), .hex("#00c8ff"))
        item.color = nil
        XCTAssertEqual(icon.tint(for: item), .state(.running))
        item.state = .needsInput
        XCTAssertEqual(icon.tint(for: item), .state(.needsInput))
        item.state = .done
        XCTAssertEqual(icon.tint(for: item), .text)
        item.color = "nonsense"
        XCTAssertEqual(icon.tint(for: item), .text)
    }

    func testDirectoryIconsAndRelativeResolution() throws {
        let obj = try JSONSerialization.jsonObject(with: SharedFixture.data("snapshot.json")) as! [String: Any]
        let dir = try VisorJSON.decoder.decode(ActivityDirectory.self, from: JSONSerialization.data(withJSONObject: obj["directory"]!))
        let visor = try XCTUnwrap(dir.projects["visor"])
        XCTAssertEqual(visor.icon?.template, false)
        XCTAssertEqual(visor.symbol?.template, true)
        XCTAssertEqual(dir.people["nicholas"]?.avatar?.url, "https://github.com/example.png?size=80")
        let base = URL(string: "https://mux.example.ts.net/")
        XCTAssertEqual(visor.icon?.resolved(against: base).url, "https://mux.example.ts.net/icon/visor")
        XCTAssertEqual(ActivityIcon(url: "https://a/b").resolved(against: base).url, "https://a/b")
    }
}

final class StoreV1Tests: XCTestCase {
    func item(_ id: String, _ state: ActivityItem.State = .running, origin: String = "", via: [String]? = nil,
              updated: TimeInterval = 0, source: String = "claude-code") -> ActivityItem {
        var i = ActivityItem(id: id, source: source, title: id, state: state, updatedAt: Date(timeIntervalSinceNow: updated), origin: origin)
        i.via = via
        return i
    }

    func testOriginDefaultsAndKeyIdentity() {
        let store = ActivityStore(origin: "magritte")
        store.upsert([item("a")], defaultSource: "x")
        store.upsert([item("a", origin: "escher")], defaultSource: "x")
        XCTAssertEqual(Set(store.visible().map(\.key)), ["magritte/claude-code/a", "escher/claude-code/a"])
    }

    func testPathPreferenceLocalThenViaThenNewest() {
        let store = ActivityStore(origin: "magritte")
        store.replacePath("remote:relay", with: [item("s", .waiting, origin: "magritte", via: ["relay"], updated: 0)])
        store.replacePath("remote:board", with: [item("s", .blocked, origin: "magritte", via: [], updated: -50)])
        XCTAssertEqual(store.visible().first?.state, .blocked, "shorter via wins over newer")
        store.upsert([item("s", .needsInput, updated: -100)], defaultSource: "claude-code")
        XCTAssertEqual(store.visible().count, 1)
        XCTAssertEqual(store.visible().first?.state, .needsInput, "local wins")
        store.remove(source: "claude-code")
        XCTAssertEqual(store.visible().first?.state, .blocked, "falls back when the local path goes")
        store.removePath("remote:board")
        XCTAssertEqual(store.visible().first?.state, .waiting)
        store.replacePath("remote:other", with: [item("s", .running, origin: "magritte", via: ["relay"], updated: 10)])
        XCTAssertEqual(store.visible().first?.state, .running, "equal via: newest wins")
    }

    func testPolledCopyOfAServedItemIsHidden() {
        let store = ActivityStore(origin: "hg")
        store.replace(source: "Multiplexer", with: [item("s", .running, origin: "magritte"), item("only", .running, origin: "magritte"),
                                                    item("s", .running, origin: "escher"), item("s", .running, origin: "hg")])
        var served = item("s", .running, origin: "magritte")
        served.source = "hermes"
        store.replacePath("remote:magritte", with: [served])
        XCTAssertEqual(Set(store.visible().map(\.key)),
                       ["magritte/hermes/s", "magritte/Multiplexer/only", "escher/Multiplexer/s", "hg/Multiplexer/s"])
        store.removePath("remote:magritte")
        XCTAssertTrue(store.visible().contains { $0.key == "magritte/Multiplexer/s" }, "the poll covers for a server that went away")
    }

    func testDisplayOrderAndRemoteItemsIgnoreLocalTTL() {
        let store = ActivityStore(origin: "m")
        store.upsert([item("r", .running), item("w", .waiting), item("n", .needsInput), item("b", .blocked),
                      item("f", .failed), item("d", .done), item("i", .idle)], defaultSource: "x")
        XCTAssertEqual(store.visible().map(\.id), ["n", "b", "r", "w", "f", "d", "i"])
        let old = store
        old.replacePath("remote:x", with: [item("old", .done, origin: "e", updated: -7200)])
        XCTAssertTrue(old.visible().contains { $0.id == "old" }, "the server governs remote items")
        old.upsert([item("oldlocal", .done, updated: -7200)], defaultSource: "x")
        XCTAssertFalse(old.visible().contains { $0.id == "oldlocal" })
        var withTTL = item("ttl", .running, updated: -20)
        withTTL.ttl = 10
        old.upsert([withTTL], defaultSource: "x")
        XCTAssertFalse(old.visible().contains { $0.id == "ttl" })
    }

    func testDirectoryMergeLocalWins() {
        let store = ActivityStore(origin: "m")
        store.setDirectory(ActivityDirectory(projects: ["visor": .init(title: "Remote")]), path: "remote:a")
        store.mergeDirectory(.init(projects: ["visor": .init(title: "Local")], people: nil), path: ActivityStore.localPath)
        XCTAssertEqual(store.directory().projects["visor"]?.title, "Local")
        store.mergeDirectory(.init(projects: ["visor": nil]), path: ActivityStore.localPath)
        XCTAssertEqual(store.directory().projects["visor"]?.title, "Remote")
    }
}

final class PushV1Tests: XCTestCase {
    func server(_ store: ActivityStore) -> IngestServer { IngestServer(store: store, listen: VisorConfig.Listen()) }

    func testGetItemsWritesLegacyStatesAndPushSetsOrigin() throws {
        let store = ActivityStore(origin: "magritte")
        let s = server(store)
        let post = s.handle(HTTPRequest(method: "POST", path: "/v1/sources/ci/items",
                                        body: Data(#"{"id":"1","title":"t","state":"needs-input","source":"ignored"}"#.utf8)))
        XCTAssertEqual(post.status, 200)
        let item = try XCTUnwrap(store.visible().first)
        XCTAssertEqual(item.key, "magritte/ci/1")
        XCTAssertEqual(item.state, .needsInput)
        let get = s.handle(HTTPRequest(method: "GET", path: "/v1/items"))
        let obj = try JSONSerialization.jsonObject(with: get.body) as! [String: [[String: Any]]]
        XCTAssertEqual(obj["items"]?.first?["state"] as? String, "waiting")
    }

    func testDirectoryBesideItemsAnd413() throws {
        let store = ActivityStore(origin: "m")
        let s = server(store)
        let r = s.handle(HTTPRequest(method: "POST", path: "/v1/items",
                                     body: Data(#"{"items":[{"id":"1","title":"t"}],"directory":{"projects":{"visor":{"title":"Visor","icon":{"url":"a.png","template":false}}}}}"#.utf8)))
        XCTAssertEqual(r.status, 200)
        XCTAssertEqual(store.directory().projects["visor"]?.icon?.template, false)
        XCTAssertEqual(store.visible().first?.source, "webhook")
        let huge = String(repeating: "x", count: 17_000)
        XCTAssertEqual(s.handle(HTTPRequest(method: "POST", path: "/v1/items", body: Data(#"{"id":"1","title":"\#(huge)"}"#.utf8))).status, 413)
    }

    func testOriginAndHostChecks() {
        let s = server(ActivityStore(origin: "m"))
        func status(_ h: [String: String], _ method: String = "GET") -> Int {
            s.handle(HTTPRequest(method: method, path: "/v1/health", headers: h)).status
        }
        XCTAssertEqual(status(["host": "127.0.0.1:7531"]), 200)
        XCTAssertEqual(status(["host": "localhost:7531", "origin": "http://localhost:7531"]), 200)
        XCTAssertEqual(status(["host": "[::1]:7531"]), 200)
        XCTAssertEqual(status(["host": "rebind.example.com:7531"]), 403)
        XCTAssertEqual(status(["host": "127.0.0.1:7531", "origin": "https://evil.example"], "POST"), 403)
        XCTAssertEqual(status(["host": "127.0.0.1:7531", "origin": "null"], "POST"), 403)
        s.allowedHosts = ["magritte.blue-sun.ts.net"]
        XCTAssertEqual(status(["host": "magritte.blue-sun.ts.net:7531", "origin": "http://magritte.blue-sun.ts.net:7531"]), 200)
    }

    /// This Mac's name on a network without Tailscale, and any address, pass; a name someone else
    /// could own doesn't.
    func testLocalNetworkHosts() {
        let s = server(ActivityStore(origin: "m"))
        s.machineName = "MacHost.local"
        func status(_ host: String) -> Int {
            s.handle(HTTPRequest(method: "GET", path: "/v1/health", headers: ["host": host])).status
        }
        for h in ["machost:7531", "machost.local:7531", "machost.localdomain:7531", "MACHOST.lan", "192.168.1.20:7531",
                  "[fe80::1]:7531"] { XCTAssertEqual(status(h), 200, h) }
        for h in ["machost.example.com:7531", "other.localdomain:7531", "machost.local.example.com", "127.evil.example"] {
            XCTAssertEqual(status(h), 403, h)
        }
    }

    func testConfigV2LoadsAndV1Unchanged() throws {
        let v2 = try JSONDecoder().decode(VisorConfig.self, from: Data(#"""
        {"version":2,"origin":{"id":"Magritte"},"listen":{"serve":false},"idle_after":60,
         "providers":{"auto":true,"disabled":["codex"],"claude-code":{"roots":["~/.claude"],"hooks":false}},
         "discover":{"loopback":[8920,9000],"tailscale":false},
         "sources":[{"id":"team","kind":"activity","url":"https://mux.example","scope":"local","token":"t"}]}
        """#.utf8))
        XCTAssertEqual(v2.originID, "magritte")
        XCTAssertFalse(v2.listen.serve)
        XCTAssertEqual(v2.idleAfter, 60)
        XCTAssertFalse(v2.providers.enabled("codex"))
        XCTAssertTrue(v2.providers.enabled("claude-code"))
        XCTAssertEqual(v2.providers.strings("claude-code", "roots"), ["~/.claude"])
        XCTAssertEqual(v2.discover.loopback, [8920, 9000])
        XCTAssertEqual(v2.sources.first?.kind, "activity")
        XCTAssertEqual(v2.sources.first?.scope, "local")
        let v1 = try JSONDecoder().decode(VisorConfig.self, from: Data(#"{"sources":[{"id":"x","url":"http://a"}]}"#.utf8))
        XCTAssertEqual(v1.version, 1)
        XCTAssertTrue(v1.listen.serve)
        XCTAssertEqual(v1.sources.first?.kind, "poll")
    }
}
