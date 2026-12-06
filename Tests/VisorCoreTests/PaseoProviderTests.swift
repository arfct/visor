import XCTest
@testable import VisorCore

/// V5 exit test without Paseo: the fixture agent store of protocol 4.10.
final class PaseoProviderTests: XCTestCase {
    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Fixtures/paseo")
    static let t0 = ISO8601DateFormatter().date(from: "2026-12-05T16:35:00Z")!

    func provider(_ home: URL = fixtures, alive: Bool) -> PaseoProvider {
        PaseoProvider(paseoHome: home, now: { Self.t0 }, daemonAlive: { _ in alive })
    }

    func expected() throws -> [[String: Any]] {
        let d = try Data(contentsOf: Self.fixtures.appendingPathComponent("expected.json"))
        return try XCTUnwrap((JSONSerialization.jsonObject(with: d) as? [String: Any])?["items"] as? [[String: Any]])
    }

    func testFixtureItemsMatchExpected() throws {
        let p = provider(alive: true)
        p.rescan()
        let items = p.items()
        let want = try expected()
        XCTAssertEqual(items.count, 7)
        XCTAssertEqual(want.count, 7)
        XCTAssertFalse(items.contains { $0.id == "a8" || $0.id == "a9" }, "archived and internal records are skipped")
        XCTAssertEqual(items.filter { $0.parent != nil }.map(\.id), ["a2"])
        XCTAssertEqual(items.filter { $0.sameAs != nil }.count, 2)
        for w in want {
            let id = try XCTUnwrap(w["id"] as? String)
            let item = try XCTUnwrap(items.first { $0.id == id }, id)
            let got = try XCTUnwrap(JSONSerialization.jsonObject(with: VisorJSON.v1Encoder.encode(item)) as? [String: Any])
            for (k, v) in w {
                if let dv = v as? [String: String] {
                    XCTAssertEqual(got[k] as? [String: String], dv, "\(id) \(k)")
                } else {
                    XCTAssertEqual(got[k] as? String, v as? String, "\(id) \(k)")
                }
            }
            // Every produced item passes the protocol's reason rule (3.2).
            if let r = item.reason { XCTAssertTrue(ActivityItem.Reason(rawValue: r)?.isValid(with: item.state) ?? false, "\(id) \(r)") }
            XCTAssertEqual(item.model, "example-model")
            XCTAssertEqual(item.meta?["workspace"], .string("ws-quiet-otter"))
            XCTAssertEqual(item.url, "paseo://app")
        }
        let a2 = try XCTUnwrap(items.first { $0.id == "a2" })
        XCTAssertEqual(a2.stateSince, ISO8601DateFormatter().date(from: "2026-12-05T16:31:00Z"), "attention sets state_since")
    }

    func testDeadDaemonShowsIdleForAllButClosed() {
        let p = provider(alive: false)
        p.rescan()
        let items = p.items()
        XCTAssertEqual(items.count, 7)
        for i in items {
            if i.id == "a7" { XCTAssertEqual(i.state, .done) } else {
                XCTAssertEqual(i.state, .idle, i.id); XCTAssertNil(i.reason, i.id); XCTAssertNil(i.ask, i.id)
            }
        }
    }

    func testTruncatedFileIsSkippedAndAbsentDirectoryIsAbsent() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("visor-paseo-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let dir = home.appendingPathComponent("agents/-Users-example-Code-visor")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let a1 = try Data(contentsOf: Self.fixtures.appendingPathComponent("agents/-Users-example-Code-visor/a1.json"))
        try a1.write(to: dir.appendingPathComponent("a1.json"))
        try a1.prefix(a1.count / 2).write(to: dir.appendingPathComponent("a2.json"))
        let p = provider(home, alive: true)
        p.rescan()
        XCTAssertEqual(p.items().map(\.id), ["a1"])

        // Status absent when agents/ does not exist (4.1).
        let store = ActivityStore(origin: "m")
        let missing = provider(home.appendingPathComponent("nope"), alive: true)
        let host = ProviderHost(store: store, providers: [missing])
        host.start(); defer { host.stop() }
        XCTAssertEqual(store.status(of: "paseo")?.health, .absent)
    }

    func testWatcherSeesNewAndArchivedRecords() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("visor-paseo-w-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let dir = home.appendingPathComponent("agents/-tmp-x")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = ActivityStore(origin: "m")
        let host = ProviderHost(store: store, providers: [PaseoProvider(paseoHome: home, daemonAlive: { _ in true })])
        host.start(); defer { host.stop() }
        func wait(_ ok: () -> Bool) { let end = Date() + 5; while !ok() && Date() < end { RunLoop.current.run(until: Date() + 0.1) } }
        let f = dir.appendingPathComponent("w1.json")
        try Data(#"{"id":"w1","provider":"codex","cwd":"/tmp/x","lastStatus":"idle","requiresAttention":true,"attentionReason":"permission"}"#.utf8).write(to: f, options: .atomic)
        wait { store.visible().first?.state == .needsInput }
        XCTAssertEqual(store.visible().first?.reason, "permission")
        try Data(#"{"id":"w1","provider":"codex","cwd":"/tmp/x","lastStatus":"idle","archivedAt":"2026-12-05T16:40:00Z"}"#.utf8).write(to: f, options: .atomic)
        wait { store.visible().isEmpty }
        XCTAssertTrue(store.visible().isEmpty, "archiving removes the row")
    }

    func testWorktreeProjectAndBranch() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("visor-paseo-git-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        let gitDir = root.appendingPathComponent("visor/.git/worktrees/quiet-otter")
        try fm.createDirectory(at: gitDir, withIntermediateDirectories: true)
        try "ref: refs/heads/state-reasons\n".write(to: gitDir.appendingPathComponent("HEAD"), atomically: true, encoding: .utf8)
        let wt = root.appendingPathComponent("home/.paseo/worktrees/visor/quiet-otter")
        try fm.createDirectory(at: wt, withIntermediateDirectories: true)
        try "gitdir: \(gitDir.path)\n".write(to: wt.appendingPathComponent(".git"), atomically: true, encoding: .utf8)
        let p = provider(root.appendingPathComponent("home/.paseo"), alive: true)
        let item = try XCTUnwrap(p.item(["id": "x", "cwd": wt.path, "lastStatus": "running"], now: Self.t0))
        XCTAssertEqual(item.project, "visor")
        XCTAssertEqual(item.branch, "state-reasons")
        XCTAssertEqual(item.title, "quiet-otter")
        XCTAssertEqual(item.meta?["worktree"], .bool(true))
    }

    func testSameAsMergesWithTheNativeSession() throws {
        // The store judges lifetime (2.4) by its clock; the fixture's records are from t0, so a
        // wall clock more than six hours past t0 would drop the Paseo row.
        let store = ActivityStore(origin: "m", now: { Self.t0 })
        var claude = ActivityItem(id: "2be20feb-545f-4cca-a6f5-4431e78368bb", source: "claude-code", title: "Flatten",
                                  state: .needsInput, updatedAt: Self.t0)
        claude.reason = "question"; claude.ask = "Which LED?"
        store.upsert([claude], defaultSource: "claude-code")
        let p = provider(alive: true)
        p.rescan()
        store.replace(source: "paseo", with: p.items())
        let shown = store.visible()
        XCTAssertNil(shown.first { $0.source == "claude-code" }, "one row, not two")
        let a1 = try XCTUnwrap(shown.first { $0.id == "a1" })
        XCTAssertEqual(a1.state, .needsInput)
        XCTAssertEqual(a1.ask, "Which LED?")
    }

    func testConfigEnablesIt() throws {
        XCTAssertFalse(PaseoProvider.enabled(VisorConfig(sources: [])))
        let c = try VisorJSON.decoder.decode(VisorConfig.self, from: Data(#"{"providers":{"paseo":{"enabled":true,"home":"/tmp/p"}}}"#.utf8))
        XCTAssertTrue(PaseoProvider.enabled(c))
        XCTAssertEqual(PaseoProvider(config: c, env: [:]).agentsDir.path, "/tmp/p/agents")
        XCTAssertEqual(PaseoProvider(config: c, env: ["PASEO_HOME": "/tmp/q"]).agentsDir.path, "/tmp/q/agents")
    }
}
