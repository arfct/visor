import XCTest
@testable import VisorCore

final class NoticeSoundTests: XCTestCase {
    /// A named sound that is missing plays as the system's, with no error, so the files are checked here.
    func testEveryThemeHasItsFiles() throws {
        let sounds = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../App/Sounds").standardizedFileURL
        let named = NoticeSound.allCases.flatMap { s in [ChatNotice.Change.done, .input].compactMap(s.file) }
        let there = try FileManager.default.contentsOfDirectory(atPath: sounds.path).filter { $0.hasSuffix(".wav") }
        XCTAssertEqual(named.sorted(), there.sorted())
        XCTAssertNil(NoticeSound.system.file(.done))
        XCTAssertEqual(NoticeSound.paper.file(.input), "paper-input.wav")
    }
}
