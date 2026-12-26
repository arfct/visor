import XCTest
@testable import VisorCore

final class ConfigReloadTests: XCTestCase {
    private var dir: URL!
    private var file: URL { dir.appendingPathComponent("visor/config.json") }

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("visor-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    func testCreateIfMissingWritesDefaultsAndKeepsAFileThatIsThere() throws {
        try VisorConfig.createIfMissing(at: file)
        var expected = VisorConfig.defaults
        expected.version = 2
        XCTAssertEqual(try VisorConfig.load(from: file), expected)
        try Data("not json".utf8).write(to: file)
        try VisorConfig.createIfMissing(at: file)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "not json")
    }

    func testUpdateSavesAChangeAndLeavesAnUnreadableFileAlone() throws {
        let add: (inout VisorConfig) -> Void = { $0.sources.append(VisorConfig.Source(id: "b", url: "http://127.0.0.1:9/b")) }
        XCTAssertEqual(try VisorConfig.update(at: file, add).sources.last?.id, "b")
        XCTAssertEqual(try VisorConfig.load(from: file).sources.last?.id, "b")
        try Data(#"{"idle_after": 60,"#.utf8).write(to: file)
        XCTAssertThrowsError(try VisorConfig.update(at: file, add))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), #"{"idle_after": 60,"#)
    }

    /// Waits for `watcher` to report a load that `matches` after `edit`.
    private func expect(_ what: String, _ url: URL, edit: () throws -> Void,
                        matches: @escaping @Sendable (Result<VisorConfig, Error>) -> Bool) throws {
        let seen = expectation(description: what)
        seen.assertForOverFulfill = false
        let w = ConfigWatcher(url: url) { if matches($0) { seen.fulfill() } }
        defer { w.stop() }
        try edit()
        wait(for: [seen], timeout: 10)
    }

    func testWatcherSeesCreationEditsAndBadJSON() throws {
        let url = file
        try expect("created with its folder", url, edit: { try VisorConfig.createIfMissing(at: url) },
                   matches: { (try? $0.get())?.version == 2 })
        try expect("written in place", url, edit: {
            let h = try FileHandle(forWritingTo: url)
            try h.truncate(atOffset: 0)
            try h.write(contentsOf: Data(#"{"idle_after": 60}"#.utf8))
            try h.close()
        }, matches: { (try? $0.get())?.idleAfter == 60 })
        try expect("replaced", url, edit: { try Data(#"{"idle_after": 70}"#.utf8).write(to: url, options: .atomic) },
                   matches: { (try? $0.get())?.idleAfter == 70 })
        try expect("unreadable", url, edit: { try Data("{".utf8).write(to: url) },
                   matches: { if case .failure = $0 { return true }; return false })
    }

    func testWatcherFollowsALink() throws {
        let real = dir.appendingPathComponent("dotfiles/visor.json")
        try VisorConfig.defaults.save(to: real)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: real)
        try expect("the linked file", file, edit: { try Data(#"{"idle_after": 80}"#.utf8).write(to: real) },
                   matches: { (try? $0.get())?.idleAfter == 80 })
    }

    private func waitUntil(_ what: String, _ done: () -> Bool) {
        let end = Date().addingTimeInterval(5)
        while !done(), Date() < end { usleep(20_000) }
        XCTAssertTrue(done(), what)
    }

    func testApplyRestartsTheListenerOnTheSamePortAndKeepsPushedItems() throws {
        let store = ActivityStore(origin: "m")
        var c = VisorConfig.offline(listen: VisorConfig.Listen())
        c.origin.id = "m"
        c.listen.port = UInt16.random(in: 20_000...40_000)
        let hub = ActivityHub(config: c, store: store)
        hub.start()
        defer { hub.stop() }
        waitUntil("listening") { hub.server?.port == c.listen.port }
        store.upsert([ActivityItem(id: "1", source: "ci", title: "Build", state: .running)], defaultSource: "ci")

        c.listen.token = "t"
        c.sources = [VisorConfig.Source(id: "b", url: "http://127.0.0.1:9/b")]
        hub.apply(c)
        waitUntil("listening again") { hub.server?.port == c.listen.port && store.status(of: "push")?.health == .ok }
        XCTAssertEqual(hub.config, c)
        XCTAssertEqual(store.visible().map(\.id), ["1"])
        XCTAssertNotNil(store.status(of: "b"))

        func status(_ headers: [String: String]) -> Int {
            var r = URLRequest(url: URL(string: "http://127.0.0.1:\(c.listen.port)/v1/health")!)
            headers.forEach { r.setValue($1, forHTTPHeaderField: $0) }
            let done = DispatchSemaphore(value: 0)
            var code = 0
            URLSession.shared.dataTask(with: r) { _, resp, _ in code = (resp as? HTTPURLResponse)?.statusCode ?? 0; done.signal() }.resume()
            _ = done.wait(timeout: .now() + 5)
            return code
        }
        XCTAssertEqual(status([:]), 401, "the new token applies")
        XCTAssertEqual(status(["Authorization": "Bearer t"]), 200)

        let server = hub.server
        c.sources = []
        hub.apply(c)
        XCTAssertTrue(hub.server === server, "a change to the sources alone keeps the listener")
        XCTAssertNil(store.status(of: "b"))

        c.origin.id = "n"
        hub.apply(c)
        XCTAssertEqual(store.origin, "n")
        XCTAssertTrue(store.visible().isEmpty)
    }
}
