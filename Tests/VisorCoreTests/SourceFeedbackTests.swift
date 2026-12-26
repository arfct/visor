import XCTest
@testable import VisorCore

/// Source feedback: new reasons, `resume_at`, `children`, `private`, push lifetime from receipt,
/// per-source status, and no upsert for an unchanged item.
final class SourceFeedbackTests: XCTestCase {
    typealias S = ActivityItem.State
    typealias R = ActivityItem.Reason

    final class Clock: @unchecked Sendable { var t = Date(timeIntervalSince1970: 1_800_000_000) }

    func item(_ json: String) throws -> ActivityItem {
        try VisorJSON.decoder.decode(ActivityItem.self, from: Data(json.utf8))
    }

    func reasoned(_ s: S, _ r: String) -> ActivityItem {
        var i = ActivityItem(id: "a", source: "s", title: "t", state: s)
        i.reason = r
        return i
    }

    // MARK: Reasons

    func testNewReasonStatePairs() {
        let valid: [(R, S)] = [(.external, .idle), (.snoozed, .idle), (.delegated, .running),
                               (.error, .waiting), (.error, .blocked), (.error, .failed),
                               (.starting, .running), (.starting, .queued)]
        for (r, s) in valid {
            XCTAssertEqual(reasoned(s, r.rawValue).knownReason, r, "\(r.rawValue) with \(s.rawValue)")
            XCTAssertNotNil(StateLook(state: s, reason: r).symbol, "\(r.rawValue) with \(s.rawValue)")
            XCTAssertFalse(StateLook.phrases[r, default: ""].isEmpty)
        }
        XCTAssertEqual(R.external.validStates, [.idle])
        XCTAssertEqual(R.snoozed.validStates, [.idle])
        XCTAssertEqual(R.delegated.validStates, [.running])
        XCTAssertEqual(R.error.validStates, [.blocked, .failed, .waiting])
        XCTAssertEqual(R.starting.validStates, [.queued, .running])
        let invalid: [(R, S)] = [(.external, .running), (.snoozed, .waiting), (.delegated, .idle),
                                 (.error, .needsInput), (.error, .done), (.starting, .waiting)]
        for (r, s) in invalid { XCTAssertNil(reasoned(s, r.rawValue).knownReason, "\(r.rawValue) with \(s.rawValue)") }
        // Each new pair has its own symbol, not the state's default.
        XCTAssertEqual(StateLook(state: .idle, reason: .snoozed).symbol, "moon.zzz")
        XCTAssertEqual(StateLook(state: .idle, reason: .external).symbol, "arrow.up.forward.square")
        XCTAssertEqual(StateLook(state: .running, reason: .delegated).symbol, "arrow.triangle.branch")
        XCTAssertEqual(StateLook(state: .waiting, reason: .error).symbol, "exclamationmark.circle")
        XCTAssertEqual(StateLook(state: .running, reason: .starting).symbol, "circle.dotted")
        XCTAssertEqual(StateLook.line(reasoned(.idle, "snoozed")), "Snoozed")
        // A queued item downgraded to running keeps `starting` valid either way.
        XCTAssertEqual(reasoned(.running, "starting").knownReason, .starting)
    }

    // MARK: resume_at

    func testResumeAtRoundTrips() throws {
        let a = try item(#"{"id":"1","title":"t","state":"idle","reason":"snoozed","updated_at":1800000000,"resume_at":1800003600}"#)
        XCTAssertEqual(a.resumeAt, Date(timeIntervalSince1970: 1_800_003_600))
        let b = try item(#"{"id":"1","title":"t","resume_at":"2027-01-15T14:30:00Z"}"#)
        XCTAssertEqual(b.resumeAt, VisorJSON.date(from: "2027-01-15T14:30:00Z"))
        let out = try JSONSerialization.jsonObject(with: VisorJSON.v1Encoder.encode(a)) as! [String: Any]
        XCTAssertEqual(out["resume_at"] as? Double, 1_800_003_600)
        XCTAssertEqual(try VisorJSON.decoder.decode(ActivityItem.self, from: VisorJSON.v1Encoder.encode(a)), a)
        XCTAssertNil(try item(#"{"id":"1","title":"t","resume_at":"soon"}"#).resumeAt, "an unreadable time is dropped")
        XCTAssertNil((try JSONSerialization.jsonObject(with: VisorJSON.v1Encoder.encode(try item(#"{"id":"1","title":"t"}"#))) as! [String: Any])["resume_at"])
    }

    func testResumeAtInTheRow() {
        let utc = TimeZone(identifier: "UTC")!, gb = Locale(identifier: "en_GB")
        let now = VisorJSON.date(from: "2027-01-15T12:00:00Z")!
        var i = reasoned(.blocked, "rate_limit")
        i.project = "visor"
        i.resumeAt = VisorJSON.date(from: "2027-01-15T14:30:00Z")
        XCTAssertEqual(RowText(i, now: now, locale: gb, timeZone: utc).parts, ["visor", "Rate limited", "until 14:30"])
        for r in ["scheduled", "snoozed", "paused", "external"] {
            var j = reasoned(.idle, r); j.resumeAt = i.resumeAt
            XCTAssertEqual(RowText.until(j, now: now, locale: gb, timeZone: utc), "until 14:30", r)
        }
        var other = reasoned(.failed, "timeout"); other.resumeAt = i.resumeAt
        XCTAssertNil(RowText.until(other, now: now, locale: gb, timeZone: utc), "not a resuming reason")
        var past = i; past.resumeAt = now.addingTimeInterval(-60)
        XCTAssertNil(RowText.until(past, now: now, locale: gb, timeZone: utc), "already past")
        var tomorrow = i; tomorrow.resumeAt = now.addingTimeInterval(86400)
        XCTAssertEqual(RowText.until(tomorrow, now: now, locale: gb, timeZone: utc), "until Sat 12:00")
    }

    // MARK: children

    func testChildrenAreValidated() throws {
        let a = try item(#"{"id":"1","title":"t","updated_at":1800000000,"children":{"running":2,"done":0,"needs_input":1,"bogus":3,"failed":-1,"idle":1.5,"queued":"2","blocked":true}}"#)
        XCTAssertEqual(a.children, ["running": 2, "done": 0, "needs_input": 1])
        XCTAssertNil(try item(#"{"id":"1","title":"t","children":{"nope":1}}"#).children)
        XCTAssertNil(try item(#"{"id":"1","title":"t","children":[1,2]}"#).children)
        let out = try JSONSerialization.jsonObject(with: VisorJSON.v1Encoder.encode(a)) as! [String: Any]
        XCTAssertEqual(out["children"] as? [String: Int], ["running": 2, "done": 0, "needs_input": 1])
        XCTAssertEqual(try VisorJSON.decoder.decode(ActivityItem.self, from: VisorJSON.v1Encoder.encode(a)), a)
    }

    // MARK: private

    func testPrivateIsRedactedInTheRow() throws {
        let a = try item(#"{"id":"1","title":"Offer letter","detail":"editing offer.md","ask":"Salary band?","summary":["x"],"project":"hiring","state":"needs_input","reason":"question","private":true,"url":"https://x"}"#)
        XCTAssertTrue(a.isPrivate)
        let hidden = RowText(a)
        XCTAssertTrue(hidden.redacted)
        XCTAssertEqual(hidden.title, RowText.privateTitle)
        XCTAssertEqual(hidden.parts, ["hiring", "Has a question"])
        let words = ([hidden.title] + hidden.parts + hidden.tooltip).joined(separator: " ")
        for secret in ["Offer", "offer.md", "Salary", "https://x"] { XCTAssertFalse(words.contains(secret), secret) }
        let shown = RowText(a, revealed: true)
        XCTAssertFalse(shown.redacted)
        XCTAssertEqual(shown.title, "Offer letter")
        XCTAssertEqual(shown.parts, ["hiring", "Salary band?"])
        // Passed through when true, absent otherwise; `"private": false` is not private.
        let out = try JSONSerialization.jsonObject(with: VisorJSON.v1Encoder.encode(a)) as! [String: Any]
        XCTAssertEqual(out["private"] as? Bool, true)
        let b = try item(#"{"id":"1","title":"t","private":false}"#)
        XCTAssertFalse(b.isPrivate)
        XCTAssertFalse(RowText(b).redacted)
        XCTAssertNil((try JSONSerialization.jsonObject(with: VisorJSON.v1Encoder.encode(b)) as! [String: Any])["private"])
    }

    // MARK: Push lifetime

    func testPushedItemsAgeFromReceipt() throws {
        let clock = Clock()
        let store = ActivityStore(origin: "m", now: { clock.t })
        let s = IngestServer(store: store, listen: VisorConfig.Listen())
        let old = clock.t.timeIntervalSince1970 - 7 * 3600   // older than the 6-hour stale limit
        let body = Data(#"{"id":"1","title":"t","state":"running","updated_at":\#(old)}"#.utf8)
        XCTAssertEqual(s.handle(HTTPRequest(method: "POST", path: "/v1/sources/ci/items", body: body)).status, 200)
        XCTAssertEqual(store.visible().map(\.id), ["1"], "a push is alive from receipt despite an old updated_at")
        XCTAssertEqual(store.visible().first?.updatedAt, Date(timeIntervalSince1970: old), "updated_at keeps its value")
        clock.t += 5 * 3600
        XCTAssertEqual(s.handle(HTTPRequest(method: "POST", path: "/v1/sources/ci/items", body: body)).status, 200)
        clock.t += 5 * 3600
        XCTAssertEqual(store.visible().map(\.id), ["1"], "the unchanged re-push restarted its life")
        clock.t += 2 * 3600
        XCTAssertTrue(store.visible().isEmpty, "6 hours after the last receipt it is gone")
        XCTAssertEqual(s.handle(HTTPRequest(method: "POST", path: "/v1/sources/ci/items", body: body)).status, 200)
        XCTAssertEqual(store.visible().map(\.id), ["1"], "and an unchanged push brings it back")

        // A ttl counts from receipt too; local providers and remote items still use updated_at.
        let ttl = Data(#"{"id":"2","title":"t","state":"running","updated_at":\#(old),"ttl":60}"#.utf8)
        _ = s.handle(HTTPRequest(method: "PUT", path: "/v1/sources/ttl/items", body: ttl))
        XCTAssertTrue(store.visible().contains { $0.id == "2" })
        clock.t += 61
        XCTAssertFalse(store.visible().contains { $0.id == "2" })
        var provider = ActivityItem(id: "p", source: "prov", title: "t", state: .running)
        provider.updatedAt = clock.t.addingTimeInterval(-7 * 3600)
        store.upsert([provider], defaultSource: "prov")
        XCTAssertFalse(store.visible().contains { $0.id == "p" }, "a provider's item ages from updated_at")
        XCTAssertNil(store.receivedAt(key: "m/prov/p"))
        _ = s.handle(HTTPRequest(method: "DELETE", path: "/v1/sources/ci/items"))
        XCTAssertNil(store.receivedAt(key: "m/ci/1"), "receipt times go with their items")
    }

    // MARK: Source status

    func testSourceStatusInSnapshot() throws {
        let store = ActivityStore(origin: "m")
        let s = IngestServer(store: store, listen: VisorConfig.Listen())
        let feed = try XCTUnwrap(s.feed)
        func put(_ body: String, headers: [String: String] = [:]) -> Int {
            s.handle(HTTPRequest(method: "PUT", path: "/v1/sources/gh/status", headers: headers, body: Data(body.utf8))).status
        }
        func sources() throws -> [[String: Any]] {
            let snap = try XCTUnwrap(JSONSerialization.jsonObject(with: feed.snapshot().body) as? [String: Any])
            let origins = try XCTUnwrap(snap["origins"] as? [[String: Any]])
            return origins[0]["sources"] as? [[String: Any]] ?? []
        }
        func gh() throws -> [String: Any]? { try sources().first { $0["id"] as? String == "gh" } }

        XCTAssertEqual(s.handle(HTTPRequest(method: "POST", path: "/v1/sources/gh/items", body: Data(#"{"id":"1","title":"t"}"#.utf8))).status, 200)
        let etag = feed.snapshot().etag
        XCTAssertEqual(put(#"{"ok":false,"error":"token expired"}"#), 200)
        XCTAssertNotEqual(feed.snapshot().etag, etag, "a status change moves the ETag")
        XCTAssertEqual(try gh()?["ok"] as? Bool, false)
        XCTAssertEqual(try gh()?["error"] as? String, "token expired")
        XCTAssertEqual(store.visible().map(\.id), ["1"], "items are kept")

        XCTAssertEqual(s.handle(HTTPRequest(method: "POST", path: "/v1/sources/gh/items", body: Data(#"{"id":"2","title":"t"}"#.utf8))).status, 200)
        XCTAssertEqual(try gh()?["ok"] as? Bool, false, "a push does not clear a reported failure")

        XCTAssertEqual(put(#"{"ok":true}"#), 200)
        XCTAssertEqual(try gh()?["ok"] as? Bool, true)
        XCTAssertNil(try gh()?["error"])

        XCTAssertEqual(put(#"{"ok":false}"#), 200)
        XCTAssertEqual(try gh()?["ok"] as? Bool, false)
        XCTAssertNil(try gh()?["error"])
        XCTAssertEqual(s.handle(HTTPRequest(method: "DELETE", path: "/v1/sources/gh/items")).status, 200)
        XCTAssertEqual(try gh()?["ok"] as? Bool, true, "DELETE of the source's items clears it")

        for bad in ["", "nope", "[]", "{}", #"{"ok":1}"#, #"{"ok":"false"}"#, #"{"ok":false,"error":5}"#] {
            XCTAssertEqual(put(bad), 400, bad)
        }
        XCTAssertEqual(s.handle(HTTPRequest(method: "POST", path: "/v1/sources/gh/status", body: Data(#"{"ok":true}"#.utf8))).status, 405)
        XCTAssertEqual(put(#"{"ok":false}"#, headers: ["host": "127.0.0.1:7531", "origin": "https://evil.example"]), 403)
        XCTAssertEqual(put(#"{"ok":false}"#, headers: ["host": "rebind.example.com"]), 403)
        XCTAssertEqual(try gh()?["ok"] as? Bool, true, "refused requests change nothing")
    }

    // MARK: Identical upserts

    func testUnchangedPushIsNotUpsertedAgain() throws {
        let clock = Clock()
        let store = ActivityStore(origin: "m", now: { clock.t })
        let s = IngestServer(store: store, listen: VisorConfig.Listen())
        let feed = try XCTUnwrap(s.feed)
        final class Sink: @unchecked Sendable { var text = "" }
        let start = feed.cursor
        final class Count: @unchecked Sendable { var n = 0 }
        let told = Count()
        let q = DispatchQueue(label: "test.observer")
        store.observe(on: q) { told.n += 1 }

        let body = Data(#"{"id":"1","title":"t","state":"running","updated_at":1800000000}"#.utf8)
        func push() { XCTAssertEqual(s.handle(HTTPRequest(method: "POST", path: "/v1/sources/ci/items", body: body)).status, 200) }
        /// The upserts a stream resuming from the start is sent.
        func upserts() -> Int {
            let sink = Sink()
            _ = feed.subscribe(lastEventID: start, .init(write: { sink.text += String(decoding: $0, as: UTF8.self); return true }, close: {}, scope: "all"))
            return sink.text.components(separatedBy: "event: upsert").count - 1
        }
        push()
        _ = feed.snapshot()
        XCTAssertEqual(upserts(), 1)
        let first = try XCTUnwrap(store.receivedAt(key: "m/ci/1"))
        let cursor = feed.cursor
        clock.t += 120
        push()
        _ = feed.snapshot()
        XCTAssertEqual(feed.cursor, cursor, "no event for an unchanged item")
        XCTAssertEqual(upserts(), 1, "an unchanged item is not sent again")
        XCTAssertEqual(store.receivedAt(key: "m/ci/1"), first.addingTimeInterval(120), "but its receipt is refreshed")
        // A streamed upsert of an unchanged item is quiet too.
        store.upsert([ActivityItem(id: "r", source: "ci", title: "R", state: .running, updatedAt: clock.t, origin: "e")], defaultSource: "", path: "remote:e")
        q.sync {}
        let n = told.n
        store.upsert([ActivityItem(id: "r", source: "ci", title: "R", state: .running, updatedAt: clock.t, origin: "e")], defaultSource: "", path: "remote:e")
        q.sync {}
        XCTAssertEqual(told.n, n)
        // A change is sent.
        push()
        let changed = Data(#"{"id":"1","title":"t2","state":"running","updated_at":1800000000}"#.utf8)
        XCTAssertEqual(s.handle(HTTPRequest(method: "POST", path: "/v1/sources/ci/items", body: changed)).status, 200)
        _ = feed.snapshot()
        XCTAssertEqual(upserts(), 2)
    }

    func testAbsentAndDisabledProvidersAreNotListed() {
        func st(_ h: SourceStatus.Health, _ kind: String?) -> SourceStatus { SourceStatus(id: "paseo", health: h, kind: kind) }
        XCTAssertFalse(st(.disabled, "provider").listed, "paseo off by default")
        XCTAssertFalse(st(.absent, "provider").listed, "tool not installed")
        XCTAssertTrue(st(.ok, "provider").listed)
        XCTAssertTrue(st(.unavailable, "provider").listed, "a provider in error stays visible")
        XCTAssertTrue(st(.disabled, "activity").listed)
    }

    func testFilterHidesCompletedByDefault() {
        func item(_ id: String, _ state: ActivityItem.State, pinned: Bool = false) -> ActivityItem {
            var i = ActivityItem(id: id, source: "t", title: id, state: state)
            i.pinned = pinned
            return i
        }
        let items = [item("a", .running), item("b", .done), item("c", .cancelled), item("d", .failed),
                     item("e", .idle), item("f", .done, pinned: true)]
        XCTAssertEqual(ActivityFilter().apply(items).map(\.id), ["a", "d", "e", "f"])
        XCTAssertEqual(ActivityFilter(hideCompleted: false).apply(items).map(\.id), ["a", "b", "c", "d", "e", "f"])
    }

    func testRowLeadNamesTheAppAndAnotherMachine() {
        var desk = ActivityItem(id: "1", source: "claude-code", title: "Test session questions", project: "alchemy", state: .waiting)
        desk.tool = "claude-desktop"
        XCTAssertEqual(RowText(desk, elsewhere: "Magritte").parts.first, "Claude desktop on Magritte")
        XCTAssertEqual(RowText(desk).parts.prefix(2), ["Claude desktop", "alchemy"])
        var cli = desk; cli.tool = "claude-code"
        XCTAssertEqual(RowText(cli).parts.first, "Claude Code")
        var chat = ActivityItem(id: "2", source: "hermes", title: "t", state: .waiting); chat.tool = "hermes"
        XCTAssertEqual(RowText(chat, elsewhere: "Magritte").parts.first, "on Magritte")
        XCTAssertNil(RowText.lead(chat, elsewhere: nil))
        var issue = ActivityItem(id: "3", source: "github", title: "t", state: .waiting); issue.tool = "github"
        XCTAssertNil(RowText.lead(issue, elsewhere: "Magritte"), "GitHub belongs to no machine")
    }

    func testStoreNamesOtherOriginsOnly() {
        let store = ActivityStore(origin: "hg")
        store.setOriginName("Magritte", for: "magritte")
        XCTAssertEqual(store.elsewhere(ActivityItem(id: "1", source: "s", title: "t", state: .idle, origin: "magritte")), "Magritte")
        XCTAssertEqual(store.elsewhere(ActivityItem(id: "1", source: "s", title: "t", state: .idle, origin: "delvaux")), "Delvaux")
        XCTAssertNil(store.elsewhere(ActivityItem(id: "1", source: "s", title: "t", state: .idle, origin: "hg")))
    }

    func testFilterToAPersonKeepsTheirItemsAndPinnedOnes() {
        func item(_ id: String, _ people: [String]?, pinned: Bool = false) -> ActivityItem {
            var i = ActivityItem(id: id, source: "t", title: id, state: .running)
            i.people = people; i.pinned = pinned
            return i
        }
        let items = [item("a", ["ana", "ben"]), item("b", ["ben"]), item("c", nil), item("d", ["cy"], pinned: true)]
        XCTAssertEqual(ActivityFilter(person: "ana").apply(items).map(\.id), ["a", "d"])
        XCTAssertEqual(ActivityFilter(person: "ben").apply(items).map(\.id), ["a", "b", "d"])
        XCTAssertEqual(ActivityFilter().apply(items).map(\.id), ["a", "b", "c", "d"])
        let dir = ActivityDirectory(people: ["ana": .init(name: "Ana"), "bot": .init(name: "Aardvark", agent: true),
                                             "ben": .init(name: "")])
        let people = ActivityFilter.people(in: items + [item("e", ["bot", "ana"])], directory: dir)
        XCTAssertEqual(people.map(\.id), ["ana", "ben", "cy", "bot"], "people before agents, then by name, once each")
        XCTAssertEqual(people.map(\.name), ["Ana", "ben", "cy", "Aardvark"], "an empty or missing name shows the id")
    }

    func testUsersAreThePeopleTheDirectoryNames() {
        var i = ActivityItem(id: "a", source: "t", title: "a", state: .running)
        i.people = ["ana", "bot", "CVE-1", "ben"]
        let dir = ActivityDirectory(people: ["ana": .init(name: "Ana"), "ben": .init(name: "Ben"), "bot": .init(name: "Bot", agent: true)])
        XCTAssertEqual(ActivityFilter.users(in: [i], directory: dir).map(\.id), ["ana", "ben"])
    }

    func testASourceShowsTheChosenPersonsItems() {
        func item(_ id: String, _ people: [String]?, source: String = "s", pinned: Bool = false) -> ActivityItem {
            var i = ActivityItem(id: id, source: source, title: id, state: .running, origin: "studio")
            i.people = people; i.pinned = pinned
            return i
        }
        let store = ActivityStore(origin: "hg")
        let dir = ActivityDirectory(people: ["ana": .init(name: "Ana"), "ben": .init(name: "Ben")])
        store.replacePath("remote:mux", with: [item("a", ["ana"]), item("b", ["ben"]), item("none", nil), item("pin", ["ben"], pinned: true)], directory: dir)
        store.replace(source: "fleet", with: [item("p", ["ana"]), item("q", ["ben"])])
        func ids() -> Set<String> { Set(store.visible(sort: .status).map(\.id)) }
        var saved: [String: String] = [:]
        store.onSourcePeople = { saved = $0 }

        XCTAssertNil(store.person(ofSource: "mux"))
        XCTAssertEqual(ids(), ["a", "b", "none", "pin", "p", "q"], "everyone's until someone chooses")
        XCTAssertEqual(store.sourceUsers().mapValues { $0.map(\.id) }, ["mux": ["ana", "ben"], "fleet": ["ana", "ben"]])

        store.setPerson("ana", ofSource: "mux")
        XCTAssertEqual(ids(), ["a", "pin", "p", "q"], "the other source keeps everyone's")
        XCTAssertEqual(store.sourceUsers()["mux"]?.count, 2, "the others can still be chosen")
        XCTAssertEqual(store.visible().count, 6, "what this Mac serves is unchanged")
        store.setPerson("ben", ofSource: "fleet")
        XCTAssertEqual(ids(), ["a", "pin", "q"], "a polled source, by its id")

        let relaunched = ActivityStore(origin: "hg")
        relaunched.restoreSourcePeople(saved)
        XCTAssertEqual(relaunched.person(ofSource: "mux"), "ana")
        store.setPerson("", ofSource: "mux")
        XCTAssertEqual(store.person(ofSource: "mux"), "", "everyone is a choice too")
        XCTAssertEqual(ids(), ["a", "b", "none", "pin", "q"])
        store.setPerson(nil, ofSource: "mux")
        XCTAssertEqual(saved, ["fleet": "ben"])
    }

    func testFilterHidesBackgroundTasksUnlessTheyNeedSomeone() {
        func item(_ id: String, _ kind: String?, _ state: ActivityItem.State, pinned: Bool = false) -> ActivityItem {
            var i = ActivityItem(id: id, source: "t", title: id, state: state)
            i.kind = kind; i.pinned = pinned
            return i
        }
        let items = [item("job", "job", .idle), item("sub", "subagent", .running), item("del", "delegation", .running),
                     item("proc", "process", .running), item("asks", "subagent", .needsInput), item("broke", "job", .failed),
                     item("pin", "job", .idle, pinned: true), item("chat", "conversation", .running),
                     item("session", "session", .idle), item("none", nil, .running)]
        let shown = ["asks", "broke", "pin", "chat", "session", "none"]
        XCTAssertEqual(ActivityFilter().apply(items).map(\.id), shown)
        XCTAssertEqual(items.filter(ActivityFilter().lights).map(\.id), shown, "nor do they light the strip")
        XCTAssertEqual(ActivityFilter(showBackground: true).apply(items).count, items.count)
        let ci = item("run", "run", .running)
        XCTAssertTrue(ActivityFilter().lights(ci), "a CI run stays on the strip")
    }

    func testFilterHidesCIByDefault() {
        var run = ActivityItem(id: "run", source: "github", title: "CI", state: .running); run.kind = "run"
        let ci = ActivityItem(id: "ci", source: "ci", title: "Run the test suite", state: .queued)
        var pinned = run; pinned.id = "pinned"; pinned.pinned = true
        var pr = ActivityItem(id: "pr", source: "github", title: "t", state: .blocked); pr.kind = "pr"
        let items = [run, ci, pinned, pr]
        XCTAssertEqual(ActivityFilter().apply(items).map(\.id), ["pinned", "pr"])
        XCTAssertEqual(ActivityFilter(showCI: true).apply(items).map(\.id), ["run", "ci", "pinned", "pr"])
    }
}


