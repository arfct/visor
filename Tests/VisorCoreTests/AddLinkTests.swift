import XCTest
@testable import VisorCore

final class AddLinkTests: XCTestCase {
    func proposal(_ link: String, _ existing: [VisorConfig.Source] = []) throws -> AddLink.Proposal {
        guard case .add(let p) = try AddLink.parse(link, existing: existing) else { throw AddLink.Failure.badURL }
        return p
    }

    func failure(_ link: String) -> AddLink.Failure? {
        do { _ = try AddLink.parse(link, existing: []); return nil } catch { return error as? AddLink.Failure }
    }

    func testActivityLink() throws {
        let p = try proposal("visor://add?url=https://mux.blue-sun.ts.net/&name=Multiplexer")
        XCTAssertEqual(p.source.kind, "activity")
        XCTAssertEqual(p.source.url, "https://mux.blue-sun.ts.net")
        XCTAssertEqual(p.source.id, "multiplexer")
        XCTAssertEqual(p.name, "Multiplexer")
        XCTAssertNil(p.existing)
        XCTAssertTrue(p.source.enabled)
    }

    func testPollLinkKeepsQuery() throws {
        let p = try proposal("visor://add?kind=poll&url=" + "https://h.example/api/items?team=a".addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)
        XCTAssertEqual(p.source.kind, "poll")
        XCTAssertEqual(p.source.url, "https://h.example/api/items?team=a")
        XCTAssertEqual(p.source.id, "h.example")
        XCTAssertEqual(p.name, "h.example")
    }

    func testOpenAndPathForm() throws {
        XCTAssertEqual(try AddLink.parse("visor://open", existing: []), .open)
        XCTAssertEqual(try proposal("visor:add?url=http://127.0.0.1:8920").source.url, "http://127.0.0.1:8920")
    }

    func testRejects() {
        XCTAssertEqual(failure("visor://add?url=file:///etc/passwd"), .unsupportedScheme("file"))
        XCTAssertEqual(failure("visor://add?url=javascript:alert(1)"), .unsupportedScheme("javascript"))
        XCTAssertEqual(failure("visor://add?url=ftp://h/x"), .unsupportedScheme("ftp"))
        XCTAssertEqual(failure("visor://add?name=X"), .missingURL)
        XCTAssertEqual(failure("visor://add?url="), .missingURL)
        XCTAssertEqual(failure("visor://add?url=https://"), .badURL)
        XCTAssertEqual(failure("visor://add?url=https://me:pw@h.example"), .credentialsInURL)
        XCTAssertEqual(failure("visor://add?url=https://h.example&kind=exec"), .unknownKind("exec"))
        XCTAssertEqual(failure("visor://remove?url=https://h.example"), .unknownAction("remove"))
        XCTAssertEqual(failure("https://h.example"), .notVisorLink)
        XCTAssertEqual(failure("visor://add?url=https://h.example/" + String(repeating: "a", count: 2100)), .tooLong)
        XCTAssertEqual(failure("visor://add?url=https://h.example&name=" + String(repeating: "a", count: 5000)), .tooLong)
    }

    func testNeverTakesCredentialsAndIgnoresUnknownParams() throws {
        let p = try proposal("visor://add?url=https://h.example&token=abc&headers=Authorization:x&scope=local&interval=1&utm=y")
        XCTAssertNil(p.source.token)
        XCTAssertNil(p.source.headers)
        XCTAssertEqual(p.source.scope, "all")
        XCTAssertEqual(p.source.interval, 5)
    }

    func testIDsAndNames() throws {
        XCTAssertEqual(try proposal("visor://add?url=https://h.example&name=" + "Team Board / Prod!".addingPercentEncoding(withAllowedCharacters: .alphanumerics)!).source.id, "team-board-prod")
        XCTAssertEqual(try proposal("visor://add?url=https://H.Example&name=%E2%9C%A8").source.id, "h.example")
        let long = try proposal("visor://add?url=https://h.example&name=" + String(repeating: "abc ", count: 40))
        XCTAssertLessThanOrEqual(long.source.id.count, AddLink.maxIDLength)
        XCTAssertLessThanOrEqual(long.name.count, AddLink.maxNameLength)
        XCTAssertEqual(try proposal("visor://add?url=https://h.example&name=A%0A%09B").name, "A B")
        let existing = [VisorConfig.Source(id: "Multiplexer", url: "https://other"), VisorConfig.Source(id: "multiplexer-2", url: "https://other2")]
        XCTAssertEqual(try proposal("visor://add?url=https://mux.example&name=Multiplexer", existing).source.id, "multiplexer-3")
    }

    func testExistingSourceIsFound() throws {
        var s = VisorConfig.Source.activity(id: "team", url: "https://mux.blue-sun.ts.net")
        s.enabled = false
        let p = try proposal("visor://add?url=HTTPS://MUX.blue-sun.ts.net/&name=Multiplexer", [VisorConfig.Source(id: "x", url: "https://a"), s])
        XCTAssertEqual(p.existing, 1)
        XCTAssertEqual(p.source.id, "team")
        // A poll source at the same URL is a different source.
        XCTAssertNil(try proposal("visor://add?url=https://mux.blue-sun.ts.net&kind=poll", [s]).existing)
    }

    func testDescribe() async throws {
        let server = try FixtureServer { req in
            req.path == "/.well-known/activity"
                ? .json(200, ["protocol": "activity", "versions": [1], "origin": ["id": "magritte", "name": "Magritte"], "capabilities": ["snapshot"]])
                : .json(404, [:])
        }
        defer { server.stop() }
        let d = await AddLink.describe(server.base)
        XCTAssertEqual(d, AddLink.Descriptor(originID: "magritte", name: "Magritte"))
        let none = await AddLink.describe("http://127.0.0.1:1", timeout: 1)
        XCTAssertNil(none)
    }
}
