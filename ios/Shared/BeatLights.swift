import SwiftUI
import VisorCore

/// One LED that beats in a widget or Live Activity, on the clock and curve the app's strip and the Mac's notch use
/// (`LEDWave`).
///
/// Neither can run an animation for long, but the system redraws a timer's text without waking the extension. The
/// text here is set in a font whose ligatures turn the reading into a square at the LED's level at that moment
/// (scripts/gen-led-fonts.py), and it masks the lit LED and its glow over the unlit one. The fonts must be in the
/// extension's bundle and its `UIAppFonts`: the process that draws the text can't see fonts registered at run time.
struct BeatLight: View {
    var color: Color
    /// `.none` draws the LED unlit.
    var led: StateLook.LED
    /// Its place in the beat, in LED spacings to the right.
    var slot = 0
    var width: CGFloat
    var height: CGFloat
    var glow: CGFloat = 4

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isLuminanceReduced) private var dimmed

    var body: some View {
        // `StateLook.shade`: an LED that is off is its own color mixed `offMix` toward black.
        bar.colorMultiply(Color(white: StateLook.shade(0)))
            .overlay {
                if led.isLit {
                    // Padded, so the mask reaches past the glow.
                    bar.shadow(color: color.opacity(0.7), radius: glow).padding(glow * 3)
                        .mask { level }
                        .opacity(led.peak)
                        .padding(glow * -3)
                }
            }
            .accessibilityHidden(true)
    }

    private var bar: some View { Capsule().fill(color).frame(width: width, height: height) }

    @ViewBuilder private var level: some View {
        if let font = Self.font(led), !reduceMotion, !dimmed {
            let side = max(width, height) + glow * 6
            Text(.currentDate, format: SystemFormatStyle.Timer(countingUpIn: beat, showsHours: false, maxPrecision: .milliseconds(10))
                .locale(Locale(identifier: "en_US_POSIX")))
                .font(.custom(font, fixedSize: side))
                .lineLimit(1)
                .environment(\.layoutDirection, .leftToRight)
                .frame(width: side, height: side)
        } else {
            Rectangle()
        }
    }

    /// A range that began on a beat, so the reading's place in the two seconds is the shared clock's.
    private var beat: Range<Date> {
        let now = Date().timeIntervalSinceReferenceDate
        let start = ((now / LEDWave.period).rounded(.down) - 30) * LEDWave.period + Double(slot) * LEDWave.step
        return Date(timeIntervalSinceReferenceDate: start)..<Date(timeIntervalSinceReferenceDate: start + 7 * 86400)
    }

    static func font(_ led: StateLook.LED) -> String? {
        switch led {
        case .none: return nil
        case let .active(flashing): return flashing ? "VisorBeatAttention-Regular" : "VisorBeatWorking-Regular"
        case .steady: return "VisorBeatQuiet-Regular"
        }
    }
}

/// The board's lights in a row, the beat passing left to right.
struct BeatLights: View {
    var summary: BoardSummary
    var width: CGFloat = 12
    var height: CGFloat = 4
    var limit = BoardSummary.maxLights

    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(summary.leds.prefix(limit).enumerated()), id: \.offset) { n, light in
                BeatLight(color: Color(light.tone.led), led: light.led, slot: n, width: width, height: height)
            }
        }
    }
}
