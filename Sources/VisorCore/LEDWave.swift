import Foundation

/// The motion every lit LED runs, under the notch and on a SidePulse, on one clock that starts at
/// media time 0, so every light that reads it stays in step however and whenever it arrived.
///
/// It is a heartbeat. A light rests at one level, drops just before the beat, flares, and settles
/// back to rest, and the beat travels left to right along the strip, `step` seconds an LED
/// spacing. Every light takes the beat that starts each `period`; one that wants the person takes
/// another halfway between.
public enum LEDWave {
    /// One kind of light's beat. Levels are relative to fully lit; times are in seconds.
    public struct Beat: Equatable, Sendable {
        /// The time from one beat to the next.
        public var every: Double
        /// The level the light settles toward between beats.
        public var rest: Double
        /// How long the drop before a beat takes, and the level it reaches.
        public var drop: Double, low: Double
        /// How long the flare takes, and the level it reaches.
        public var rise: Double, high: Double
        /// After the flare, the light closes on `rest` by a factor of e every `settle` seconds.
        public var settle: Double

        /// The level `t` seconds after a beat starts. It repeats every `every` seconds, with no
        /// step where it loops.
        public func level(_ t: Double) -> Double {
            let x = t - (t / every).rounded(.down) * every
            if x < rise {
                let u = x / rise
                return low + (high - low) * u * (2 - u)
            }
            let v = rest + (high - rest) * exp(-(x - rise) / settle)
            let fall = min(drop, every - rise)
            let u = (x - (every - fall)) / fall
            return u <= 0 ? v : v + (low - v) * u * u * (3 - 2 * u)
        }
    }

    /// The clock's period: every motion repeats within it, so one period of keyframes loops.
    public static let period: Double = 2
    /// How much later a beat reaches each LED spacing to the right.
    public static let step: Double = 0.05

    /// Something that wants the person: it beats twice a period and goes nearly dark between.
    public static let attention = Beat(every: period / 2, rest: 0, drop: 0.25, low: 0.15, rise: 0.11, high: 1, settle: 0.6)
    /// Work going on: a long dim, then a flare, once a period.
    public static let working = Beat(every: period, rest: 0.6, drop: 1, low: 0.1, rise: 0.28, high: 1, settle: 0.22)
    /// Everything else lit: a shallow beat once a period.
    public static let quiet = Beat(every: period, rest: 0.8, drop: 0.45, low: 0.65, rise: 0.18, high: 1, settle: 0.6)

    /// An LED's brightness, relative to fully lit, `t` seconds into the shared clock, `slot` LED
    /// spacings right of the strip's center.
    public static func level(_ led: StateLook.LED, slot: Double, t: Double) -> Double {
        let s = t - slot * step
        switch led {
        case let .active(flashing): return (flashing ? attention : working).level(s)
        case let .steady(brightness): return brightness * quiet.level(s)
        case .none: return 0
        }
    }
}
