import XCTest
@testable import VisorCore

final class PhoneLinkTests: XCTestCase {
    private func tried(_ url: String?, _ web: String?) -> [String] {
        PhoneLink.candidates(url: url, web: web).map { ($0.appOnly ? "app " : "") + $0.url.absoluteString }
    }

    func testDiscordOpensInItsAppByUniversalLink() {
        let want = ["app https://discord.com/channels/1/2", "discord://-/channels/1/2", "https://discord.com/channels/1/2"]
        XCTAssertEqual(tried("discord://-/channels/1/2", "https://discord.com/channels/1/2"), want)
        XCTAssertEqual(tried("discord://-/channels/1/2", nil), want)
    }

    func testOtherLinks() {
        XCTAssertEqual(tried("https://github.com/a/b/1", nil), ["https://github.com/a/b/1"])  // a plain open follows universal links too
        XCTAssertEqual(tried("things:///show?id=1", nil), ["things:///show?id=1"])
        for bad in ["file:///etc/hosts", "javascript:alert(1)", "visor://item?key=a"] { XCTAssertEqual(tried(bad, nil), []) }
        XCTAssertEqual(tried(nil, nil), [])
    }

    func testItemLinkRoundTrips() throws {
        let key = "mag/hermes/a b&c=d/é"
        XCTAssertEqual(PhoneLink.itemKey(try XCTUnwrap(PhoneLink.item(key))), key)
        XCTAssertNil(PhoneLink.itemKey(try XCTUnwrap(URL(string: "visor://open"))))
    }
}
