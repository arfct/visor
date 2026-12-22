import XCTest
@testable import VisorCore

/// `pinned` (sorts first under every sort) and `refs` (identities carried, never followed).
final class PinnedRefsTests: XCTestCase {
    func item(_ json: String) throws -> ActivityItem {
        try VisorJSON.decoder.decode(ActivityItem.self, from: Data(json.utf8))
    }

    func object(_ i: ActivityItem, _ e: JSONEncoder = VisorJSON.v1Encoder) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: e.encode(i)) as! [String: Any]
    }

    // MARK: pinned

    func testPinnedSortsFirstInEverySortMode() {
        let now = Date()
        let store = ActivityStore(origin: "here", now: { now })
        var pin = ActivityItem(id: "p", source: "zeta", title: "Coordinator", state: .idle,
                               updatedAt: now.addingTimeInterval(-3600), origin: "elsewhere")
        pin.pinned = true
        var pin2 = ActivityItem(id: "q", source: "omega", title: "Second pin", state: .done, updatedAt: now.addingTimeInterval(-60))
        pin2.pinned = true
        store.upsert([
            pin, pin2,
            ActivityItem(id: "a", source: "alpha", title: "A", state: .needsInput, updatedAt: now),
            ActivityItem(id: "b", source: "beta", title: "B", state: .running, updatedAt: now.addingTimeInterval(-10)),
        ], defaultSource: "push")
        // Among pinned the sort applies: status puts this Mac's first, then state order.
        XCTAssertEqual(store.visible(sort: .status).map(\.id), ["q", "p", "a", "b"])
        XCTAssertEqual(store.visible(sort: .recency).map(\.id), ["q", "p", "a", "b"])
        XCTAssertEqual(store.visible(sort: .source).map(\.id), ["q", "p", "a", "b"], "omega before zeta")
        // Newer unpinned items never overtake a pinned one.
        store.upsert([ActivityItem(id: "c", source: "aaa", title: "C", state: .needsInput, updatedAt: now)], defaultSource: "push")
        for s in ActivitySort.allCases {
            XCTAssertEqual(Array(store.visible(sort: s).prefix(2)).map(\.id).sorted(), ["p", "q"], s.rawValue)
        }
    }

    func testPinIndexOrdersPinnedItemsAndPinnedFirstCanBeOff() throws {
        let store = ActivityStore(origin: "here")
        store.upsert([
            try item(#"{"id":"plain","title":"t","state":"needs_input","pinned":true}"#),
            try item(#"{"id":"two","title":"t","state":"running","pinned":2}"#),
            try item(#"{"id":"zero","title":"t","state":"idle","pinned":0}"#),
            try item(#"{"id":"ask","title":"t","state":"blocked","updated_at":1}"#),
        ].map { var i = $0; i.ttl = 1e12; return i }, defaultSource: "push")
        for s in ActivitySort.allCases {
            XCTAssertEqual(store.visible(sort: s).map(\.id), ["zero", "two", "plain", "ask"], s.rawValue)
        }
        XCTAssertEqual(store.visible(sort: .status, pinnedFirst: false).map(\.id), ["plain", "ask", "two", "zero"])
    }

    func testMergedRowTakesTheLowestPinIndex() throws {
        let plain = try item(#"{"id":"1","title":"t"}"#), pin = try item(#"{"id":"1","title":"t","pinned":true}"#)
        let one = try item(#"{"id":"1","title":"t","pinned":1}"#), four = try item(#"{"id":"1","title":"t","pinned":4}"#)
        XCTAssertEqual(ActivityStore.merge(four, hiding: one).pinIndex, 1)
        XCTAssertEqual(ActivityStore.merge(pin, hiding: four).pinIndex, 4)
        XCTAssertTrue(ActivityStore.merge(plain, hiding: pin).pinned)
        XCTAssertFalse(ActivityStore.merge(plain, hiding: plain).pinned)
    }

    func testPinIndexRoundTrip() throws {
        let a = try item(#"{"id":"1","title":"t","pinned":0,"updated_at":1800000000}"#)
        XCTAssertTrue(a.pinned)
        XCTAssertEqual(a.pinIndex, 0)
        let json = String(decoding: try VisorJSON.v1Encoder.encode(a), as: UTF8.self)
        XCTAssertTrue(json.contains(#""pinned":0"#), json)
        XCTAssertEqual(try VisorJSON.decoder.decode(ActivityItem.self, from: Data(json.utf8)), a)
        XCTAssertNil(try item(#"{"id":"1","title":"t","pinned":true}"#).pinIndex)
        for bad in ["-1", "1.5", "\"2\""] {
            XCTAssertFalse(try item(#"{"id":"1","title":"t","pinned":\#(bad)}"#).pinned, bad)
        }
        var b = a; b.pinned = false
        XCTAssertNil(b.pinIndex)
        b.pinIndex = 3
        XCTAssertTrue(b.pinned)
    }

    func testPinnedDoesNotChangeExpiry() {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        let store = ActivityStore(origin: "here", now: { now })
        var pin = ActivityItem(id: "p", source: "s", title: "t", state: .done, updatedAt: now)
        pin.pinned = true
        store.upsert([pin], defaultSource: "push")
        XCTAssertEqual(store.visible(sort: .status).count, 1)
        now = now.addingTimeInterval(store.finishedTTL + 1)
        XCTAssertTrue(store.visible(sort: .status).isEmpty)
    }

    func testPinnedRoundTrip() throws {
        let a = try item(#"{"id":"1","title":"t","pinned":true,"updated_at":1800000000}"#)
        XCTAssertTrue(a.pinned)
        XCTAssertEqual(try object(a)["pinned"] as? Bool, true)
        XCTAssertEqual(try VisorJSON.decoder.decode(ActivityItem.self, from: VisorJSON.v1Encoder.encode(a)), a)
        // The legacy `GET /v1/items` shape is as before v1.
        XCTAssertNil(try object(a, VisorJSON.encoder)["pinned"])
    }

    func testPinnedFalseIsAbsent() throws {
        for json in [#"{"id":"1","title":"t","pinned":false}"#, #"{"id":"1","title":"t"}"#, #"{"id":"1","title":"t","pinned":"yes"}"#] {
            let a = try item(json)
            XCTAssertFalse(a.pinned, json)
            XCTAssertNil(try object(a)["pinned"], json)
        }
    }

    func testPinnedAndRefsSurviveStoreFeedAndRelay() throws {
        let store = ActivityStore(origin: "here")
        let a = try item(#"{"id":"1","title":"t","pinned":true,"refs":[{"source":"s","id":"2"},{"origin":"m","source":"s","id":"3"}]}"#)
        store.upsert([a], defaultSource: "push")
        let snap = ActivityFeed(store: store).snapshot().body
        let obj = try JSONSerialization.jsonObject(with: snap) as! [String: Any]
        let first = (obj["items"] as! [[String: Any]])[0]
        XCTAssertEqual(first["pinned"] as? Bool, true)
        XCTAssertEqual((first["refs"] as? [[String: String]])?.count, 2)
        // A relay reads the snapshot into another store and serves it again.
        let relayed = try VisorJSON.decodeItems(JSONSerialization.data(withJSONObject: first))
        let other = ActivityStore(origin: "relay")
        other.replacePath("remote:here", with: relayed)
        let shown = other.visible(sort: .recency)[0]
        XCTAssertTrue(shown.pinned)
        XCTAssertEqual(shown.refs, [.init(source: "s", id: "2"), .init(origin: "m", source: "s", id: "3")])
    }

    // MARK: refs

    func testRefsValidation() throws {
        let a = try item(#"""
        {"id":"1","title":"t","refs":[
          {"source":"s","id":"a","extra":1},
          {"origin":"m","source":"s","id":"b"},
          {"origin":7,"source":"s","id":"c"},
          {"source":"s"}, {"id":"x"}, {"source":1,"id":"y"}, {"source":"s","id":2},
          {"source":"","id":"z"}, "nope", 3, null
        ]}
        """#)
        XCTAssertEqual(a.refs, [.init(source: "s", id: "a"), .init(origin: "m", source: "s", id: "b"), .init(source: "s", id: "c")])
        let out = try object(a)["refs"] as! [[String: Any]]
        XCTAssertEqual(out.count, 3)
        XCTAssertEqual(Set(out[0].keys), ["source", "id"], "unknown ref fields are not kept")
        XCTAssertEqual(out[1]["origin"] as? String, "m")
    }

    func testRefsDroppedWhenNoneValid() throws {
        for json in [#"{"id":"1","title":"t","refs":[{"source":"s"}]}"#, #"{"id":"1","title":"t","refs":[]}"#,
                     #"{"id":"1","title":"t","refs":"x"}"#, #"{"id":"1","title":"t","refs":{"source":"s","id":"a"}}"#] {
            let a = try item(json)
            XCTAssertNil(a.refs, json)
            XCTAssertNil(try object(a)["refs"], json)
        }
    }

    func testRefsCapAndRoundTrip() throws {
        let many = (0..<150).map { #"{"source":"s","id":"\#($0)"}"# }.joined(separator: ",")
        let a = try item(#"{"id":"1","title":"t","updated_at":1800000000,"refs":[{"bad":1},"# + many + "]}")
        XCTAssertEqual(a.refs?.count, ActivityItem.maxRefs)
        XCTAssertEqual(a.refs?.first?.id, "0")
        XCTAssertEqual(a.refs?.last?.id, "99")
        let back = try VisorJSON.decoder.decode(ActivityItem.self, from: VisorJSON.v1Encoder.encode(a))
        XCTAssertEqual(back, a)
        XCTAssertNil(try object(a, VisorJSON.encoder)["refs"], "legacy shape is as before v1")
    }

    func testRefsHaveNoStateEffect() throws {
        let store = ActivityStore(origin: "here")
        store.upsert([
            try item(#"{"id":"1","title":"t","state":"idle","refs":[{"source":"push","id":"2"}]}"#),
            try item(#"{"id":"2","title":"u","state":"needs_input"}"#),
        ], defaultSource: "push")
        let shown = store.visible(sort: .status)
        XCTAssertEqual(shown.map(\.id), ["2", "1"])
        XCTAssertEqual(shown.first { $0.id == "1" }?.state, .idle)
    }
}
