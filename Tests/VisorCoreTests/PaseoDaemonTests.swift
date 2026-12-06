import XCTest
@testable import VisorCore

/// A WebSocket the test drives: it records what Visor sends and delivers frames from fixtures.
final class FakePaseoTransport: PaseoTransport, @unchecked Sendable {
    let url: URL
    private(set) var sent: [String] = []
    private(set) var closed = false
    private var onOpen: ((String?) -> Void)?
    private var onText: ((String) -> Void)?
    private var onClose: ((String) -> Void)?
    init(url: URL) { self.url = url }
    func open(onOpen: @escaping (String?) -> Void, onText: @escaping (String) -> Void, onClose: @escaping (String) -> Void) {
        self.onOpen = onOpen; self.onText = onText; self.onClose = onClose
    }
    func send(_ text: String) { sent.append(text) }
    func close() { closed = true }
    func answer(host: String? = nil) { onOpen?(host ?? url.host) }
    func deliver(_ text: String) { onText?(text) }
    func drop(_ why: String = "closed") { onClose?(why) }
}

final class PaseoDaemonTests: XCTestCase {
    static let frames = PaseoProviderTests.fixtures.appendingPathComponent("daemon")
    /// Made up; must never appear in anything Visor serves, shows or logs.
    static let password = "made-up-pw-7Q4zX"

    func frame(_ name: String) throws -> String {
        let n = try XCTUnwrap(FileManager.default.contentsOfDirectory(atPath: Self.frames.path).first { $0.hasPrefix(name) })
        return try String(contentsOf: Self.frames.appendingPathComponent(n), encoding: .utf8)
    }

    func object(_ text: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:]
    }

    // MARK: Endpoints and passwords

    func testEndpointAcceptsPaseoFormsAndUserInfo() throws {
        // Paseo's own URL form (host-target.ts:135): ?password=, removed from the URL dialled.
        var e = try PaseoWire.endpoint("ws://mini.example:6767/ws?password=\(Self.password)")
        XCTAssertEqual(e.url.absoluteString, "ws://mini.example:6767/ws")
        XCTAssertEqual(e.password, Self.password)
        // Path `/` becomes `/ws`, like websocketTarget.
        XCTAssertEqual(try PaseoWire.endpoint("wss://mini.example:6767/").url.absoluteString, "wss://mini.example:6767/ws")
        // Connection URI (daemon-endpoints.ts:155).
        e = try PaseoWire.endpoint("tcp://mini.example:7000?ssl=true&password=\(Self.password)")
        XCTAssertEqual(e.url.absoluteString, "wss://mini.example:7000/ws")
        XCTAssertEqual(e.password, Self.password)
        // User info, which Paseo itself rejects: moved to the hello.
        e = try PaseoWire.endpoint("ws://:\(Self.password)@mini.example:6767/ws")
        XCTAssertEqual(e.url.absoluteString, "ws://mini.example:6767/ws")
        XCTAssertEqual(e.password, Self.password)
        XCTAssertThrowsError(try PaseoWire.endpoint("ws://bob:x@mini.example:6767/ws"))
        XCTAssertThrowsError(try PaseoWire.endpoint("http://mini.example:6767/ws"))
        // The config field, and the URL winning over it.
        XCTAssertEqual(try PaseoWire.endpoint("ws://h:6767/ws", password: "field-pw").password, "field-pw")
        XCTAssertEqual(try PaseoWire.endpoint("ws://h:6767/ws?password=url-pw", password: "field-pw").password, "url-pw")
        XCTAssertNil(try PaseoWire.endpoint("ws://h:6767/ws", password: "").password)
        XCTAssertFalse(e.description.contains(Self.password))
    }

    func testRedactAndMask() {
        for raw in ["ws://h:6767/ws?password=\(Self.password)", "ws://:\(Self.password)@h:6767/ws",
                    "tcp://h:6767?ssl=true&password=\(Self.password)", "not a url password=\(Self.password)"] {
            XCTAssertFalse(PaseoWire.redact(raw).contains(Self.password), raw)
        }
        XCTAssertEqual(PaseoWire.redact("ws://h:6767/ws?password=x"), "ws://h:6767/ws?password=redacted")
        XCTAssertEqual(PaseoWire.redact("https://board.example/activity"), "https://board.example/activity")
        XCTAssertFalse(PaseoWire.mask(Self.password).contains(where: { Self.password.contains($0) }))
    }

    func testConfigPasswordFieldRoundTrips() throws {
        let json = #"{"sources": [{"id": "mini", "kind": "paseo", "url": "ws://mini.example:6767/ws", "password": "field-pw"}]}"#
        let c = try JSONDecoder().decode(VisorConfig.self, from: Data(json.utf8))
        XCTAssertEqual(c.sources.first?.password, "field-pw")
        XCTAssertEqual(c.sources.first?.kind, "paseo")
    }

    func testLocalDefaultIsTheDaemonUnlessDaemonIsFalse() throws {
        func provider(_ json: String) throws -> PaseoProvider {
            let c = try JSONDecoder().decode(VisorConfig.self, from: Data(json.utf8))
            return PaseoProvider(config: c, home: URL(fileURLWithPath: "/nonexistent-home"), env: [:])
        }
        XCTAssertEqual(try provider(#"{"providers": {"paseo": {"enabled": true}}}"#).endpoint?.url.absoluteString,
                       PaseoWire.defaultLocalURL)
        XCTAssertEqual(try provider(#"{"providers": {"paseo": {"daemon": true}}}"#).endpoint?.url.absoluteString,
                       PaseoWire.defaultLocalURL)
        let p = try provider(#"{"providers": {"paseo": {"password": "made-up-local"}}}"#)
        XCTAssertEqual(p.endpoint?.password, "made-up-local")
        XCTAssertTrue(p.useFiles)
        XCTAssertNil(try provider(#"{"providers": {"paseo": {"password": "x", "daemon": false}}}"#).endpoint)
    }

    // MARK: Read-only

    func testOnlyListSubscribeAndPingCanBeSent() throws {
        let forbidden: [[String: Any]] = [
            ["type": "session", "message": ["type": "send_agent_message_request", "agentId": "d1", "text": "hi"]],  // prompt
            ["type": "session", "message": ["type": "send_agent_message", "agentId": "d1", "text": "hi"]],
            ["type": "session", "message": ["type": "agent_permission_response", "agentId": "d1", "requestId": "perm-1",
                                            "response": ["behavior": "allow"]]],                                       // approve
            ["type": "session", "message": ["type": "cancel_agent_request", "agentId": "d1"]],                       // stop
            ["type": "session", "message": ["type": "archive_agent_request", "agentId": "d1"]],                      // archive
            ["type": "session", "message": ["type": "delete_agent_request", "agentId": "d1"]],                       // delete
            ["type": "pong"], ["message": ["type": "fetch_agents_request"]],
        ]
        for f in forbidden {
            XCTAssertThrowsError(try PaseoWire.encode(f), "\(f)")
            let text = String(decoding: try JSONSerialization.data(withJSONObject: f), as: UTF8.self)
            XCTAssertThrowsError(try PaseoWire.check(text), "\(f)")
        }
        XCTAssertNoThrow(try PaseoWire.encode(PaseoWire.hello(clientID: "c", password: nil)))
        XCTAssertNoThrow(try PaseoWire.encode(PaseoWire.ping()))
        XCTAssertNoThrow(try PaseoWire.encode(PaseoWire.fetchAgents(requestID: "r", cursor: nil)))

        // And through a live client: a refused frame never reaches the socket.
        var transport: FakePaseoTransport?
        let q = DispatchQueue(label: "t")
        let client = PaseoDaemonClient(endpoint: try PaseoWire.endpoint("ws://127.0.0.1:6767/ws"), queue: q,
                                       makeTransport: { let t = FakePaseoTransport(url: $0); transport = t; return t },
                                       onAgents: { _ in }, onStatus: { _ in })
        q.sync { client.start() }
        transport?.answer()
        q.sync {}
        let before = transport?.sent.count ?? 0
        q.sync { for f in forbidden { XCTAssertFalse(client.send(f)) } }
        XCTAssertEqual(transport?.sent.count, before)
        XCTAssertEqual(client.refused.count, forbidden.count)
        q.sync { client.stop() }
    }

    // MARK: Protocol

    func testSessionListsPagesAndAppliesUpdates() throws {
        let s = PaseoDaemonSession(clientID: "visor-test", password: Self.password)
        let hello = object(try s.opened())
        XCTAssertEqual(hello["type"] as? String, "hello")
        XCTAssertEqual(hello["sessionPermissions"] as? [String], ["workspace.read"])
        XCTAssertEqual((hello["auth"] as? [String: String]), ["kind": "password", "password": Self.password])
        XCTAssertNil(object(try PaseoDaemonSession(clientID: "c", password: nil).opened())["auth"])

        var out = s.receive(try frame("01"))
        guard case .send(let f1)? = out.last else { return XCTFail("no request") }
        let req1 = object(f1[0])["message"] as? [String: Any]
        XCTAssertEqual(req1?["type"] as? String, "fetch_agents_request")
        XCTAssertEqual((req1?["subscribe"] as? [String: String])?["subscriptionId"], "visor")
        XCTAssertEqual((req1?["filter"] as? [String: Bool])?["includeArchived"], false)

        out = s.receive(try frame("02"))
        guard case .send(let f2)? = out.last else { return XCTFail("no second page request") }
        let req2 = object(f2[0])["message"] as? [String: Any]
        XCTAssertEqual((req2?["page"] as? [String: Any])?["cursor"] as? String, "cursor-2")
        XCTAssertNil(req2?["subscribe"])
        XCTAssertEqual(s.phase, .listing)

        // An update while listing applies after the list.
        _ = s.receive(try frame("05"))
        out = s.receive(try frame("03"))
        XCTAssertEqual(s.phase, .live)
        XCTAssertEqual(Set(s.agents.keys), ["d1", "d2"], "d3 removed by the update buffered during listing")
        _ = s.receive(try frame("04"))
        XCTAssertEqual(s.agents["d1"]?.agent["attentionReason"] as? String, "permission")
        XCTAssertTrue(s.receive(try frame("07")).isEmpty)
    }

    func testRejectedHelloStops() throws {
        let s = PaseoDaemonSession(clientID: "c", password: "wrong-made-up")
        _ = try s.opened()
        _ = s.receive(try frame("06"))
        XCTAssertEqual(s.phase, .rejected("incorrect_password"))
    }

    // MARK: Provider

    func liveProvider(useFiles: Bool = false) throws -> (PaseoProvider, () -> FakePaseoTransport?) {
        var t: FakePaseoTransport?
        let p = PaseoProvider(id: "paseo", paseoHome: PaseoProviderTests.fixtures,
                              endpoint: try PaseoWire.endpoint("ws://127.0.0.1:6767/ws", password: Self.password),
                              useFiles: useFiles, now: { PaseoProviderTests.t0 }, daemonAlive: { _ in true },
                              makeTransport: { let x = FakePaseoTransport(url: $0); t = x; return x })
        return (p, { t })
    }

    func feed(_ p: PaseoProvider, _ t: FakePaseoTransport?, _ names: [String]) throws {
        for n in names { t?.deliver(try frame(n)); p.sync {} }
    }

    func testProviderMapsDaemonAgents() throws {
        let (p, t) = try liveProvider()
        let got = Locked<[ActivityItem]>([])
        p.start { got.set($0) }
        t()?.answer(); p.sync {}
        try feed(p, t(), ["01", "02", "03"])
        var items = Dictionary(uniqueKeysWithValues: got.get().map { ($0.id, $0) })
        XCTAssertEqual(Set(items.keys), ["d1", "d2", "d3"])
        XCTAssertEqual(items["d1"]?.state, .running)
        XCTAssertEqual(items["d1"]?.project, "visor")
        XCTAssertEqual(items["d1"]?.branch, "quiet-otter")
        XCTAssertEqual(items["d1"]?.meta?["worktree"], .bool(true))
        XCTAssertEqual(items["d1"]?.sameAs?.source, "claude-code")
        XCTAssertEqual(items["d2"]?.state, .running)
        XCTAssertEqual(items["d2"]?.reason, "background")
        XCTAssertEqual(items["d2"]?.parent, "d1")
        XCTAssertEqual(items["d2"]?.kind, "subagent")
        XCTAssertEqual(items["d2"]?.tool, "codex")
        XCTAssertEqual(items["d3"]?.state, .queued)
        XCTAssertEqual(items["d3"]?.reason, "starting")

        try feed(p, t(), ["04", "05"])
        items = Dictionary(uniqueKeysWithValues: got.get().map { ($0.id, $0) })
        XCTAssertEqual(items["d1"]?.state, .needsInput)
        XCTAssertEqual(items["d1"]?.reason, "permission")
        XCTAssertEqual(items["d1"]?.ask, "Run swift test", "the permission's text is the ask")
        XCTAssertNil(items["d3"])
        for i in items.values {
            if let r = i.reason { XCTAssertTrue(ActivityItem.Reason(rawValue: r)?.isValid(with: i.state) ?? false, "\(i.id) \(r)") }
        }
        p.stop()
    }

    func testLocalFallsBackToFilesWhileDaemonIsDown() throws {
        let (p, t) = try liveProvider(useFiles: true)
        let got = Locked<[ActivityItem]>([])
        p.start { got.set($0) }
        XCTAssertEqual(got.get().count, 7, "files until the daemon answers")
        t()?.answer(); p.sync {}
        try feed(p, t(), ["01", "02", "03"])
        XCTAssertEqual(Set(got.get().map(\.id)), ["d1", "d2", "d3"], "the daemon replaces the files")
        let first = t()
        first?.drop("daemon not reachable"); p.sync {}
        XCTAssertEqual(got.get().count, 7, "back to the files")
        guard case .down(_, let wait)? = p.daemonStatus else { return XCTFail("\(String(describing: p.daemonStatus))") }
        XCTAssertEqual(wait, 1)
        p.stop()
    }

    func testRemoteSourceRejectedPasswordStopsRetrying() throws {
        let (p, t) = try liveProvider()
        p.start { _ in }
        let first = t()
        first?.answer(); p.sync {}
        try feed(p, first, ["06"])
        XCTAssertEqual(p.daemonStatus, .rejected("incorrect_password"))
        XCTAssertTrue(first?.closed ?? false)
        Thread.sleep(forTimeInterval: 1.3)
        p.sync {}
        XCTAssertTrue(t() === first, "no reconnect after a rejected password")
        p.stop()
    }

    func testPasswordOnlyGoesToTheHostInTheURL() throws {
        let (p, t) = try liveProvider()
        p.start { _ in }
        t()?.answer(host: "elsewhere.example"); p.sync {}
        XCTAssertTrue(t()?.sent.isEmpty ?? false, "no hello to a host the URL didn't name")
        guard case .down? = p.daemonStatus else { return XCTFail("should be down") }
        p.stop()
    }

    func testURLSessionTransportRefusesRedirects() {
        let tr = URLSessionPaseoTransport(url: URL(string: "ws://127.0.0.1:1/ws")!)
        let s = URLSession(configuration: .ephemeral)
        let task = s.dataTask(with: URL(string: "http://127.0.0.1:1/")!)
        var followed: URLRequest? = URLRequest(url: URL(string: "http://x")!)
        tr.urlSession(s, task: task, willPerformHTTPRedirection: HTTPURLResponse(), newRequest: URLRequest(url: URL(string: "ws://elsewhere.example/ws")!)) {
            followed = $0
        }
        XCTAssertNil(followed)
        s.invalidateAndCancel()
    }

    // MARK: No leaks

    /// A configured Paseo source with a password, served: the password is in neither the
    /// descriptor nor the snapshot, nor the source status, nor the hub's problems.
    func testServingAPaseoSourceDoesNotLeakItsPassword() throws {
        let pw = Self.password
        var listen = VisorConfig.Listen(); listen.port = 0
        var withField = VisorConfig.Source.paseo(id: "mini", url: "ws://127.0.0.1:6767/ws", password: pw)
        withField.enabled = true
        let inURL = VisorConfig.Source.paseo(id: "studio", url: "ws://:\(pw)@127.0.0.2:6767/ws?password=\(pw)")
        let bad = VisorConfig.Source.paseo(id: "broken", url: "ftp://x?password=\(pw)")
        var config = VisorConfig(listen: listen, sources: [withField, inURL, bad])
        config.providers.auto = false
        config.discover.loopback = []; config.discover.tailscale = false; config.discover.rendezvous = ""
        let hub = ActivityHub(config: config)
        var transports: [FakePaseoTransport] = []
        hub.paseoTransport = { let t = FakePaseoTransport(url: $0); transports.append(t); return t }
        hub.start()
        defer { hub.stop() }
        for t in transports { XCTAssertFalse(t.url.absoluteString.contains(pw), "the password is not in the dialled URL") }
        transports.first?.answer(); hub.paseos.first?.sync {}
        try transports.first.map { t in for n in ["01", "02", "03"] { t.deliver(try frame(n)); hub.paseos.first?.sync {} } }
        transports.last?.drop("daemon not reachable"); hub.paseos.last?.sync {}
        let hello = transports.first?.sent.first ?? ""
        XCTAssertTrue(hello.contains(pw), "the hello is the one place it goes")

        let ready = expectation(description: "ready")
        let deadline = Date().addingTimeInterval(5)
        DispatchQueue.global().async { while hub.server?.port == nil, Date() < deadline { usleep(20_000) }; ready.fulfill() }
        wait(for: [ready], timeout: 6)
        let base = "http://127.0.0.1:\(try XCTUnwrap(hub.server?.port))"
        var served = ""
        for path in ["/.well-known/activity", "/activity/v1/snapshot", "/activity/v1/snapshot?states=all"] {
            let (_, d, _) = try ServeAndDiscoveryTests().get(base + path)
            served += String(decoding: d, as: UTF8.self)
        }
        XCTAssertTrue(served.contains("\"mini\""), "the source is served (by id)")
        XCTAssertFalse(served.contains(pw), "password served")
        XCTAssertFalse(hub.problems.joined().contains(pw), "password in problems")
        XCTAssertFalse(hub.store.allStatuses.map { "\($0)" }.joined().contains(pw))
        XCTAssertFalse(hub.config.sources.map(\.redactedURL).joined().contains(pw))
        XCTAssertFalse(hub.store.visible().map { "\($0)" }.joined().contains(pw))
    }

    // MARK: visor:// links

    func testAddLinkCarriesAPaseoPasswordMasked() throws {
        let inner = "ws://mini.example:6767/ws?password=\(Self.password)"
        var c = URLComponents(string: "visor://add")!
        c.queryItems = [.init(name: "kind", value: "paseo"), .init(name: "url", value: inner), .init(name: "name", value: "Mini")]
        let link = c.string!
        guard case .add(let p) = try AddLink.parse(link, existing: []) else { return XCTFail() }
        XCTAssertEqual(p.source.kind, "paseo")
        XCTAssertEqual(p.source.url, "ws://mini.example:6767/ws")
        XCTAssertEqual(p.source.password, Self.password)
        XCTAssertNotNil(p.maskedPassword)
        XCTAssertFalse(p.maskedPassword!.contains(Self.password))
        XCTAssertFalse(AddLink.redacted(link).contains(Self.password))
        XCTAssertFalse(p.source.redactedURL.contains(Self.password))

        // User info and a separate parameter.
        c.queryItems = [.init(name: "kind", value: "paseo"), .init(name: "url", value: "ws://:\(Self.password)@mini.example:6767/ws")]
        guard case .add(let q) = try AddLink.parse(c.string!, existing: []) else { return XCTFail() }
        XCTAssertEqual(q.source.password, Self.password)
        c.queryItems = [.init(name: "kind", value: "paseo"), .init(name: "url", value: "ws://mini.example:6767/ws"),
                        .init(name: "password", value: Self.password)]
        guard case .add(let r) = try AddLink.parse(c.string!, existing: []) else { return XCTFail() }
        XCTAssertEqual(r.source.password, Self.password)
        XCTAssertFalse(AddLink.redacted(c.string!).contains(Self.password))
        // No password: none proposed.
        c.queryItems = [.init(name: "kind", value: "paseo"), .init(name: "url", value: "ws://mini.example:6767/ws")]
        guard case .add(let n) = try AddLink.parse(c.string!, existing: []) else { return XCTFail() }
        XCTAssertNil(n.source.password); XCTAssertNil(n.maskedPassword)
    }

    func testOtherKindsStillRefuseCredentials() throws {
        var c = URLComponents(string: "visor://add")!
        c.queryItems = [.init(name: "url", value: "https://u:\(Self.password)@board.example")]
        XCTAssertThrowsError(try AddLink.parse(c.string!, existing: []))
        c.queryItems = [.init(name: "url", value: "https://board.example"), .init(name: "password", value: Self.password)]
        guard case .add(let p) = try AddLink.parse(c.string!, existing: []) else { return XCTFail() }
        XCTAssertNil(p.source.password, "a password parameter is ignored for activity")
        c.queryItems = [.init(name: "kind", value: "paseo"), .init(name: "url", value: "https://mini.example:6767/ws")]
        XCTAssertThrowsError(try AddLink.parse(c.string!, existing: []))
    }
}

final class Locked<T>: @unchecked Sendable {
    private var value: T
    private let lock = NSLock()
    init(_ v: T) { value = v }
    func get() -> T { lock.withLock { value } }
    func set(_ v: T) { lock.withLock { value = v } }
}
