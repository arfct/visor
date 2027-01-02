import XCTest
@testable import VisorCore

/// Protocol 3 as revised: nine states, reasons, `same_as` (plan 2026-12-05-state-reasons, V1).
final class StateModelTests: XCTestCase {
    typealias S = ActivityItem.State

    func testStateOrderAndClasses() {
        XCTAssertEqual(S.allCases, [.userAction, .needsInput, .blocked, .running, .queued, .waiting, .failed, .cancelled, .done, .idle])
        XCTAssertEqual(S.allCases.filter(\.isTerminal), [.failed, .cancelled, .done])
        XCTAssertEqual(S.allCases.filter(\.isActive), [.userAction, .needsInput, .blocked, .running, .queued, .waiting])
        XCTAssertEqual(S.allCases.filter(\.needsAttention), [.userAction, .needsInput, .blocked])
        XCTAssertEqual(S.queued.legacy, .running)
        XCTAssertEqual(S.cancelled.legacy, .done)
        XCTAssertEqual(S.base.count, 7)
    }

    func testEveryAlias() {
        let table: [String: S] = [
            "needs-input": .needsInput, "asking": .needsInput, "input_required": .needsInput, "input-required": .needsInput,
            "working": .running, "busy": .running, "in_progress": .running, "IN-PROGRESS": .running,
            "pending": .queued, "starting": .queued, "submitted": .queued,
            "ended": .done, "finished": .done, "completed": .done, "success": .done,
            "error": .failed, "crashed": .failed, "failure": .failed,
            "canceled": .cancelled, "aborted": .cancelled, "Cancelled": .cancelled,
            "queued": .queued, "needs_input": .needsInput, "something-new": .idle,
        ]
        for (raw, want) in table { XCTAssertEqual(S(parsing: raw), want, raw) }
    }

    func testUserAction() {
        XCTAssertEqual(S(parsing: "user-action"), .userAction)
        XCTAssertEqual(S(parsing: "user_action"), .userAction)
        XCTAssertEqual(S.userAction.downgraded(accepting: []), .needsInput)
        XCTAssertEqual(S.userAction.downgraded(accepting: [.userAction]), .userAction)
        XCTAssertEqual(S.userAction.legacy, .waiting)
        XCTAssertFalse(S.base.contains(.userAction))
        XCTAssertTrue(ActivityFeed.acceptedStates("queued,user_action").contains(.userAction))
        let look = StateLook(state: .userAction, reason: nil)
        XCTAssertEqual(look.ledTone, .purple)
        XCTAssertEqual(look.rowTone, .purple)
        XCTAssertEqual(look.led, .steady(brightness: 1))
        XCTAssertEqual(look.symbol, "flag")
        XCTAssertEqual(StateLook.ledRank(.userAction), 0)
        XCTAssertLessThan(StateLook.ledRank(.userAction), StateLook.ledRank(.needsInput))
    }

    func testDowngrade() {
        XCTAssertEqual(S.queued.downgraded(accepting: []), .running)
        XCTAssertEqual(S.cancelled.downgraded(accepting: []), .done)
        XCTAssertEqual(S.queued.downgraded(accepting: [.queued]), .queued)
        XCTAssertEqual(S.cancelled.downgraded(accepting: [.queued]), .done)
        for s in S.base { XCTAssertEqual(s.downgraded(accepting: []), s) }
    }

    func testKnownReasonRespectsTheTable() {
        var i = ActivityItem(id: "a", source: "s", title: "t", state: .blocked)
        i.reason = "rate_limit"
        XCTAssertEqual(i.knownReason, .rateLimit)
        i.state = .needsInput
        XCTAssertNil(i.knownReason, "rate_limit is not valid with needs_input")
        i.reason = "x-devin-out_of_credits"
        XCTAssertNil(i.knownReason)
        XCTAssertTrue(ActivityItem.Reason.isExtension("x-devin-out_of_credits"))
        XCTAssertFalse(ActivityItem.Reason.isExtension("x-devin"))
        // A reason of an extended state is accepted with that state's fallback (3.2).
        i.state = .running; i.reason = "starting"
        XCTAssertEqual(i.knownReason, .starting)
        i.state = .done; i.reason = "superseded"
        XCTAssertEqual(i.knownReason, .superseded)
        i.state = .failed; i.reason = "superseded"
        XCTAssertNil(i.knownReason)
        for r in ActivityItem.Reason.allCases { XCTAssertFalse(r.validStates.isEmpty, r.rawValue) }
    }

    func testSetClearsReasonUnlessGiven() {
        let t0 = Date(timeIntervalSince1970: 0), t1 = Date(timeIntervalSince1970: 10)
        var i = ActivityItem(id: "a", source: "s", title: "t", state: .running)
        i.set(.needsInput, reason: "permission", at: t0)
        XCTAssertEqual(i.reason, "permission")
        XCTAssertEqual(i.stateSince, t0)
        i.set(.running, at: t1)
        XCTAssertNil(i.reason)
        XCTAssertEqual(i.stateSince, t1)
        i.set(.running, reason: "background", at: Date(timeIntervalSince1970: 20))
        XCTAssertEqual(i.stateSince, t1, "same state: state_since stays")
    }

    func testDecodesTheStatesFixture() throws {
        let obj = try JSONSerialization.jsonObject(with: SharedFixture.data("snapshot-states.json")) as! [String: Any]
        let items = try VisorJSON.decodeItems(JSONSerialization.data(withJSONObject: ["items": obj["items"]!]))
        XCTAssertEqual(items.count, 10)
        let byID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        XCTAssertEqual(byID["arfct/visor/run/1001"]?.state, .queued)
        let cancelled = try XCTUnwrap(byID["arfct/visor/run/1000"])
        XCTAssertEqual(cancelled.state, .cancelled)
        XCTAssertEqual(cancelled.reason, "superseded")
        XCTAssertEqual(cancelled.knownReason, .superseded)
        let ext = try XCTUnwrap(byID["0198c2aa-1d7e-7b11-8f00-3c5d9e7a4b21"])
        XCTAssertEqual(ext.reason, "x-codex-sandbox_denied")
        XCTAssertNil(ext.knownReason)
        let paseo = try XCTUnwrap(byID["7f3a1c9e-2b64-4d0a-9c1e-5a8e3b6d1f02"])
        XCTAssertEqual(paseo.sameAs, .init(source: "claude-code", id: "2be20feb-545f-4cca-a6f5-4431e78368bb"))
        XCTAssertEqual(paseo.knownReason, .starting)
        XCTAssertEqual(byID["job-nightly-digest"]?.knownReason, .scheduled)
        XCTAssertEqual(byID["arfct/visor#7"]?.knownReason, .checks)
    }

    func testRoundTripKeepsUnknownReasonAndSameAs() throws {
        let raw = #"{"id":"a","source":"s","title":"t","state":"blocked","reason":"made_up_reason","same_as":{"source":"codex","id":"u"},"updated_at":1}"#
        let item = try VisorJSON.decodeItems(Data(raw.utf8))[0]
        XCTAssertNil(item.knownReason)
        let v1 = try JSONSerialization.jsonObject(with: VisorJSON.v1Encoder.encode(item)) as! [String: Any]
        XCTAssertEqual(v1["reason"] as? String, "made_up_reason")
        XCTAssertEqual((v1["same_as"] as? [String: String])?["source"], "codex")
        XCTAssertEqual(try VisorJSON.decoder.decode(ActivityItem.self, from: VisorJSON.v1Encoder.encode(item)), item)
        let legacy = try JSONSerialization.jsonObject(with: VisorJSON.encoder.encode(item)) as! [String: Any]
        XCTAssertNil(legacy["reason"], "GET /v1/items omits reason")
        XCTAssertNil(legacy["same_as"])
    }

    func testEncoderFallsBackPerReader() throws {
        var i = ActivityItem(id: "q", source: "ci", title: "t", state: .queued, updatedAt: Date(timeIntervalSince1970: 0))
        i.reason = "starting"
        func state(_ e: JSONEncoder) throws -> (String?, String?) {
            let o = try JSONSerialization.jsonObject(with: e.encode(i)) as! [String: Any]
            return (o["state"] as? String, o["reason"] as? String)
        }
        XCTAssertEqual(try state(VisorJSON.v1Encoder(accepting: [])).0, "running")
        XCTAssertEqual(try state(VisorJSON.v1Encoder(accepting: [])).1, "starting", "the reason is sent unchanged")
        XCTAssertEqual(try state(VisorJSON.v1Encoder(accepting: [.queued])).0, "queued")
        XCTAssertEqual(try state(VisorJSON.encoder).0, "running")
    }

    func testCancelledLeavesLikeDone() {
        var now = Date()
        let store = ActivityStore(origin: "m", now: { now })
        store.upsert([ActivityItem(id: "c", source: "x", title: "t", state: .cancelled, updatedAt: now)], defaultSource: "x")
        XCTAssertEqual(store.visible().count, 1)
        now = now.addingTimeInterval(31 * 60)
        XCTAssertEqual(store.visible().count, 0)
    }

    func testStoreUpdateWithoutReasonClearsIt() {
        let store = ActivityStore(origin: "m")
        var a = ActivityItem(id: "a", source: "x", title: "t", state: .needsInput)
        a.reason = "permission"
        store.upsert([a], defaultSource: "x")
        store.upsert([ActivityItem(id: "a", source: "x", title: "t", state: .running)], defaultSource: "x")
        XCTAssertNil(store.visible().first?.reason)
    }
}

/// Negotiation of extended states (3.4; plan V2).
final class StateNegotiationTests: XCTestCase {
    func server(_ store: ActivityStore) -> IngestServer { IngestServer(store: store, listen: VisorConfig.Listen()) }

    func states(_ r: IngestServer.Response) throws -> [String: String] {
        let o = try XCTUnwrap(JSONSerialization.jsonObject(with: r.body) as? [String: Any])
        let items = try XCTUnwrap(o["items"] as? [[String: Any]])
        return Dictionary(uniqueKeysWithValues: items.map { ($0["id"] as! String, $0["state"] as! String) })
    }

    func testPostQueuedThenSnapshotWithAndWithoutStates() throws {
        let store = ActivityStore(origin: "magritte")
        let s = server(store)
        let post = s.handle(HTTPRequest(method: "POST", path: "/v1/sources/ci/items", body: Data(#"""
            [{"id":"q","title":"Build","state":"queued","reason":"starting"},
             {"id":"c","title":"Old","state":"canceled","reason":"superseded","same_as":{"source":"gh","id":"1"}}]
            """#.utf8)))
        XCTAssertEqual(post.status, 200)
        XCTAssertEqual(store.visible().map(\.state), [.queued, .cancelled])

        let desc = try XCTUnwrap(JSONSerialization.jsonObject(with: s.handle(HTTPRequest(method: "GET", path: "/.well-known/activity")).body) as? [String: Any])
        XCTAssertEqual(desc["states"] as? [String], ["queued", "cancelled", "user_action"])

        let base = s.handle(HTTPRequest(method: "GET", path: "/activity/v1/snapshot"))
        XCTAssertEqual(try states(base), ["q": "running", "c": "done"])
        let q = s.handle(HTTPRequest(method: "GET", path: "/activity/v1/snapshot?states=queued"))
        XCTAssertEqual(try states(q), ["q": "queued", "c": "done"])
        let all = s.handle(HTTPRequest(method: "GET", path: "/activity/v1/snapshot?scope=local&states=queued,cancelled,running,bogus"))
        XCTAssertEqual(try states(all), ["q": "queued", "c": "cancelled"])
        XCTAssertNotEqual(base.headers["ETag"], all.headers["ETag"], "each rendering has its own ETag")
        XCTAssertEqual(s.handle(HTTPRequest(method: "GET", path: "/activity/v1/snapshot", headers: ["if-none-match": base.headers["ETag"]!])).status, 304)

        // Reasons and same_as go to every client; GET /v1/items writes legacy states without them.
        let full = try XCTUnwrap(JSONSerialization.jsonObject(with: base.body) as? [String: Any])
        let c = try XCTUnwrap((full["items"] as? [[String: Any]])?.first { $0["id"] as? String == "c" })
        XCTAssertEqual(c["reason"] as? String, "superseded")
        XCTAssertNotNil(c["same_as"])
        let legacy = s.handle(HTTPRequest(method: "GET", path: "/v1/items"))
        XCTAssertEqual(try states(legacy), ["q": "running", "c": "done"])
        XCTAssertFalse(String(decoding: legacy.body, as: UTF8.self).contains("reason"))
    }

    func testStreamDowngradesPerSubscriber() throws {
        let store = ActivityStore(origin: "m")
        let feed = ActivityFeed(store: store)
        final class Sink: @unchecked Sendable { var data = Data(); let lock = NSLock() }
        let base = Sink(), full = Sink()
        func sub(_ sink: Sink, _ acc: Set<ActivityItem.State>) -> ActivityFeed.Subscriber {
            .init(write: { d in sink.lock.withLock { sink.data += d }; return true }, close: {}, scope: "all", accepted: acc)
        }
        feed.startWatching()
        XCTAssertNotNil(feed.subscribe(lastEventID: nil, sub(base, [])))
        XCTAssertNotNil(feed.subscribe(lastEventID: nil, sub(full, [.queued, .cancelled])))
        store.upsert([ActivityItem(id: "q", source: "ci", title: "t", state: .queued)], defaultSource: "ci")
        let deadline = Date().addingTimeInterval(3)
        func text(_ s: Sink) -> String { s.lock.withLock { String(decoding: s.data, as: UTF8.self) } }
        while Date() < deadline && !text(full).contains("event: upsert") { usleep(50_000) }
        let b = text(base), f = text(full)
        XCTAssertTrue(f.contains(#""state":"queued""#), f)
        XCTAssertTrue(b.contains("event: upsert"))
        XCTAssertFalse(b.contains(#""state":"queued""#), b)
        XCTAssertTrue(b.contains(#""state":"running""#), b)
    }

    func testClientAsksForEveryStateItKnows() {
        let store = ActivityStore()
        var cfg = VisorConfig.Source.activity(id: "b", url: "http://127.0.0.1:1")
        let src = ActivitySource(cfg, store: store)!
        XCTAssertEqual(src.url("activity/v1/snapshot", query: src.scopeQuery).query, "states=queued,cancelled,user_action")
        cfg.scope = "local"
        let local = ActivitySource(cfg, store: store)!
        XCTAssertEqual(local.url("activity/v1/events", query: local.scopeQuery).query, "scope=local&states=queued,cancelled,user_action")
    }
}

/// The display tables of V3 and `same_as` in the store (3.5).
final class StateLookTests: XCTestCase {
    typealias S = ActivityItem.State
    typealias R = ActivityItem.Reason

    func testUnreadFlashesGreenWhereWaitingOrUnlit() {
        for s in S.allCases {
            var i = ActivityItem(id: "u", source: "s", title: "t", state: s)
            let read = StateLook(i)
            i.unread = true
            let unread = StateLook(i)
            if read.led.isLit && s != .waiting {
                XCTAssertEqual(unread.led, read.led, "\(s.rawValue): a lit state keeps its own light")
                XCTAssertEqual(unread.ledTone, read.ledTone, s.rawValue)
            } else {
                XCTAssertEqual(unread.led, StateLook.flashing, s.rawValue)
                XCTAssertEqual(unread.ledTone, .green, s.rawValue)
            }
            XCTAssertEqual(unread.rowTone, read.rowTone, "\(s.rawValue): unread changes no row colour (2.6)")
            XCTAssertEqual(unread.symbol, read.symbol, s.rawValue)
        }
        var q = ActivityItem(id: "q", source: "s", title: "t", state: .needsInput)
        q.reason = "question"
        q.unread = true
        XCTAssertEqual(StateLook(q).ledTone, .amber, "a question pulses amber, read or not")
    }

    func testTonesComeFromEuclidAndOffIsHalfBlack() {
        XCTAssertEqual(StateLook.Tone.blue.led, Euclid.color(.blue, Euclid.natural[.blue]!))
        XCTAssertEqual(StateLook.Tone.amber.led, Euclid.color(.amber, Euclid.natural[.amber]!))
        XCTAssertEqual(StateLook.Tone.green.led, Euclid.color(.green, Euclid.natural[.green]!))
        XCTAssertEqual(StateLook.Tone.red.led, Euclid.color(.red, Euclid.natural[.red]!))
        for t in StateLook.Tone.allCases { XCTAssertNotNil(Euclid.table[t.swatch.hue]?[t.swatch.led], t.rawValue) }
        XCTAssertEqual(StateLook.shade(1), 1)
        XCTAssertEqual(StateLook.shade(0), 0.5)
        XCTAssertEqual(StateLook.shade(0.5), 0.75)
        XCTAssertEqual(Euclid.Hue.allCases.count, 25)
        XCTAssertEqual(Euclid.steps.count, 19)
    }

    func testEveryStateHasALook() {
        let want: [S: (StateLook.LED, StateLook.Tone, StateLook.Tone, String?)] = [
            .needsInput: (.active(flashing: true), .amber, .amber, "ellipsis.bubble"),
            .blocked: (.active(flashing: true), .red, .red, "exclamationmark.triangle"),
            .running: (.active(flashing: false), .white, .green, nil),
            .queued: (.steady(brightness: 0.4), .green, .greenDim, "clock"),
            .waiting: (.steady(brightness: 0.4), .white, .secondary, nil),
            .failed: (.steady(brightness: 1), .red, .red, "xmark"),
            .userAction: (.steady(brightness: 1), .purple, .purple, "flag"),
            .cancelled: (.none, .tertiary, .tertiary, "circle.slash"),
            .done: (.none, .tertiary, .tertiary, "checkmark"),
            .idle: (.none, .tertiary, .tertiary, nil),
        ]
        XCTAssertEqual(Set(want.keys), Set(S.allCases))
        for (s, w) in want {
            let l = StateLook(state: s, reason: nil)
            XCTAssertEqual(l.led, w.0, s.rawValue)
            XCTAssertEqual(l.ledTone, w.1, s.rawValue)
            XCTAssertEqual(l.rowTone, w.2, s.rawValue)
            XCTAssertEqual(l.symbol, w.3, s.rawValue)
        }
        // The notch's shadow takes the brightest light's peak.
        XCTAssertEqual(StateLook(state: .running, reason: nil).led.peak, 1)
        XCTAssertEqual(StateLook(state: .needsInput, reason: nil).led.peak, 1)
        XCTAssertEqual(StateLook(state: .queued, reason: nil).led.peak, 0.4)
        XCTAssertEqual(StateLook(state: .idle, reason: nil).led.peak, 0)
        XCTAssertEqual(S.allCases.filter { StateLook(state: $0, reason: nil).led.isLit }, [.userAction, .needsInput, .blocked, .running, .queued, .waiting, .failed])
        XCTAssertEqual([S.queued, .running, .failed, .blocked, .needsInput].sorted { StateLook.ledRank($0) < StateLook.ledRank($1) },
                       [.needsInput, .blocked, .failed, .running, .queued])
    }

    func testReasonSymbolsAndTone() {
        let want: [(S, R, String)] = [
            (.needsInput, .permission, "lock"), (.needsInput, .question, "questionmark"), (.needsInput, .plan, "checklist"),
            (.needsInput, .review, "eye"), (.needsInput, .auth, "key"),
            (.blocked, .checks, "xmark.circle"), (.blocked, .rateLimit, "hourglass"), (.blocked, .quota, "hourglass"),
            (.blocked, .auth, "key"), (.blocked, .offline, "wifi.slash"), (.blocked, .conflict, "arrow.triangle.merge"),
            (.blocked, .stalled, "pause"), (.blocked, .budget, "gauge.with.dots.needle.67percent"),
            (.blocked, .error, "exclamationmark.triangle"),
            (.running, .background, "square.stack"), (.queued, .starting, "circle.dotted"), (.queued, .scheduled, "clock"),
            (.waiting, .interrupted, "stop"), (.waiting, .review, "eye"),
            (.failed, .timeout, "clock.badge.exclamationmark"), (.failed, .error, "xmark"),
            (.cancelled, .superseded, "circle.slash"), (.done, .skipped, "forward"),
            (.idle, .scheduled, "calendar"), (.idle, .paused, "pause"),
        ]
        for (s, r, sym) in want {
            XCTAssertTrue(r.isValid(with: s), "\(s) \(r)")
            XCTAssertEqual(StateLook(state: s, reason: r).symbol, sym, "\(s) \(r)")
        }
        // Every reason is drawn with every state it is valid with.
        for r in R.allCases { for s in r.validStates { XCTAssertNotNil(StateLook(state: s, reason: r).ledTone) } }
        XCTAssertEqual(StateLook(state: .blocked, reason: .rateLimit).ledTone, .amber)
        XCTAssertEqual(StateLook(state: .blocked, reason: .rateLimit).rowTone, .amber)
        XCTAssertEqual(StateLook(state: .blocked, reason: .quota).ledTone, .red)
        XCTAssertEqual(StateLook(state: .failed, reason: .rateLimit).ledTone, .red)
    }

    func testPhrasesCoverEveryReasonAndYieldToAskAndDetail() {
        for r in R.allCases { XCTAssertFalse(StateLook.phrases[r, default: ""].isEmpty, r.rawValue) }
        var i = ActivityItem(id: "a", source: "s", title: "t", state: .blocked)
        i.reason = "rate_limit"
        XCTAssertEqual(StateLook.line(i), "Rate limited")
        i.detail = "429 from api"
        XCTAssertEqual(StateLook.line(i), "429 from api")
        i.ask = "Retry?"
        XCTAssertEqual(StateLook.line(i), "Retry?")
        i = ActivityItem(id: "a", source: "s", title: "t", state: .queued)
        i.reason = "starting"
        XCTAssertEqual(StateLook.line(i), "Waiting for a runner")
        i.reason = "x-ci-whatever"
        XCTAssertNil(StateLook.line(i))
        XCTAssertEqual(StateLook(i).symbol, "clock", "unknown reasons draw the state's symbol")
    }

    func testSameAsShowsOneRow() {
        let store = ActivityStore(origin: "m")
        var claude = ActivityItem(id: "sess", source: "claude-code", title: "Fix the build", state: .needsInput)
        claude.reason = "question"
        claude.ask = "Which branch?"
        claude.branch = "main"
        claude.model = "opus"
        store.upsert([claude], defaultSource: "claude-code")
        var paseo = ActivityItem(id: "agent", source: "paseo", title: "Fix the build (Paseo)", state: .idle)
        paseo.sameAs = .init(source: "claude-code", id: "sess")
        paseo.branch = "feature"
        store.upsert([paseo], defaultSource: "paseo")

        var rows = store.visible()
        XCTAssertEqual(rows.map(\.key), ["m/paseo/agent"])
        let row = rows[0]
        XCTAssertEqual(row.state, .needsInput, "the more urgent state wins")
        XCTAssertEqual(row.reason, "question")
        XCTAssertEqual(row.ask, "Which branch?")
        XCTAssertEqual(row.title, "Fix the build (Paseo)")
        XCTAssertEqual(row.branch, "feature", "the shown item's fields stay")
        XCTAssertEqual(row.model, "opus", "absent fields come from the hidden item")

        // The Paseo item more urgent: its state, with no reason borrowed from the hidden item.
        paseo.state = .running
        claude.state = .waiting
        store.upsert([claude], defaultSource: "claude-code")
        store.upsert([paseo], defaultSource: "paseo")
        rows = store.visible()
        XCTAssertEqual(rows.map(\.state), [.running])
        XCTAssertNil(rows[0].reason)
        XCTAssertNil(rows[0].ask)

        XCTAssertEqual(store.remove(source: "paseo", id: "agent"), 1)
        XCTAssertEqual(store.visible().map(\.key), ["m/claude-code/sess"], "removing the Paseo item restores the other")
    }

    func testSameAsNamingNothingOrAnotherOriginShowsBoth() {
        let store = ActivityStore(origin: "m")
        var p = ActivityItem(id: "agent", source: "paseo", title: "t", state: .running)
        p.sameAs = .init(source: "codex", id: "missing")
        store.upsert([p, ActivityItem(id: "x", source: "codex", title: "u", state: .running)], defaultSource: "paseo")
        XCTAssertEqual(store.visible().count, 2)
    }
}

/// A title's leading emoji, drawn as the icon of a row with none.
final class PrefixEmojiTests: XCTestCase {
    func testLeadingEmoji() {
        XCTAssertEqual(RowText.prefixEmoji("🚀 Ship 1.2")?.emoji, "🚀")
        XCTAssertEqual(RowText.prefixEmoji("🚀 Ship 1.2")?.rest, "Ship 1.2")
        XCTAssertEqual(RowText.prefixEmoji("👩‍💻  Pair on it")?.emoji, "👩‍💻", "a ZWJ sequence is one emoji")
        XCTAssertEqual(RowText.prefixEmoji("👩‍💻  Pair on it")?.rest, "Pair on it")
        XCTAssertEqual(RowText.prefixEmoji("❤️ Thanks")?.emoji, "❤️", "a text-default emoji with VS16")
        XCTAssertEqual(RowText.prefixEmoji("1️⃣ First")?.emoji, "1️⃣")
        XCTAssertNil(RowText.prefixEmoji("1 First"), "a digit is not an emoji")
        XCTAssertNil(RowText.prefixEmoji("# Heading"))
        XCTAssertNil(RowText.prefixEmoji("🚀Ship"), "needs a space after")
        XCTAssertNil(RowText.prefixEmoji("🚀"), "needs a title after")
        XCTAssertNil(RowText.prefixEmoji("Ship 🚀"), "only a prefix")
        XCTAssertNil(RowText.prefixEmoji(""))
    }
}
