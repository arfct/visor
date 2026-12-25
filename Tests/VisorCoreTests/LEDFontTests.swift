#if canImport(CoreText)
import CoreGraphics
import CoreText
import XCTest
@testable import VisorCore

/// The fonts the iPhone's widget and Live Activity beat with (scripts/gen-led-fonts.py) against
/// `LEDWave`, laid out and drawn by CoreText.
final class LEDFontTests: XCTestCase {
    private func font(_ name: String) throws -> CTFont {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("ios/VisorWidget/Fonts/\(name).ttf")
        let all = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor]
        return CTFontCreateWithFontDescriptor(try XCTUnwrap(all?.first), 40, nil)
    }

    /// The alpha at the middle of a 40 point square that `reading` draws, and the line's width.
    private func draw(_ reading: String, _ font: CTFont) -> (alpha: Double, width: Double) {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: reading, attributes: [.init(kCTFontAttributeName as String): font]))
        let ctx = CGContext(data: nil, width: 40, height: 40, bitsPerComponent: 8, bytesPerRow: 160, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        CTLineDraw(line, ctx)
        let p = ctx.data!.assumingMemoryBound(to: UInt8.self)
        return (Double(p[20 * 160 + 20 * 4 + 3]) / 255, CTLineGetTypographicBounds(line, nil, nil, nil))
    }

    func testEveryHundredthDrawsTheWavesLevel() throws {
        for (name, led) in [("VisorBeatAttention", StateLook.flashing), ("VisorBeatWorking", StateLook.marquee), ("VisorBeatQuiet", .steady(brightness: 1))] {
            let font = try font(name)
            for h in 0..<200 {
                let want = LEDWave.level(led, slot: 0, t: (Double(h) + 0.5) / 100)
                // Minutes and the seconds' tens don't matter: 0:04, 12:36 and 125:58 are all even.
                for reading in ["0:0\(4 + h / 100)", "12:3\(6 + h / 100)", "125:5\(8 + h / 100)"].map({ $0 + String(format: ".%02d", h % 100) }) {
                    let got = draw(reading, font)
                    XCTAssertEqual(got.alpha, want, accuracy: 0.02, "\(name) \(reading)")
                    XCTAssertEqual(got.width, 40, accuracy: 0.01, "\(name) \(reading)")
                }
            }
        }
    }
}
#endif
