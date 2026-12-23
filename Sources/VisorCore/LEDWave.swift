import Foundation

/// The motion every lit LED runs, under the notch and on a SidePulse, on one clock that starts at
/// media time 0, so every light that reads it stays in step however and whenever it arrived.
///
/// It is a heartbeat. A light rests at one level, drops just before the beat, flares, and settles
/// back to rest, and the beat travels left to right along the strip, `step` seconds an LED
/// spacing. Every light takes the beat that starts each `period`; one that wants the person takes
/// another halfway between, and work going on takes a faint one there. `Motion` scales it all.
public enum LEDWave {
    /// How much of the beat the lights show. The brightest level stays where it is, and the dips
    /// below it shrink, so less motion is brighter, never dimmer.
    public enum Motion: String, CaseIterable, Sendable {
        case full, subtle, still

        /// The part of each dip below the brightest level that is left.
        public var depth: Double {
            switch self {
            case .full: return 1
            case .subtle: return 1.0 / 3
            case .still: return 0
            }
        }
    }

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
        /// The strength of a second beat halfway through `every`, against the first: its drop and
        /// its flare reach this much of the way from `rest`. 0 for none.
        public var echo: Double = 0

        /// The level `t` seconds after a beat starts. It repeats every `every` seconds, with no
        /// step where it loops.
        public func level(_ t: Double) -> Double {
            var x = t - (t / every).rounded(.down) * every
            // The strength of the beat under way and of the one it drops into, and the time
            // between them.
            var now = 1.0, next = 1.0, gap = every
            if echo > 0 {
                gap = every / 2
                if x < gap { next = echo } else { now = echo; x -= gap }
            }
            func reach(_ level: Double, _ strength: Double) -> Double { rest + (level - rest) * strength }
            if x < rise {
                let u = x / rise
                return reach(low, now) + (reach(high, now) - reach(low, now)) * u * (2 - u)
            }
            let v = reach(high, now) + (rest - reach(high, now)) * (1 - exp(-(x - rise) / settle))
            // A fainter beat's drop is shorter by as much.
            let fall = min(drop * next, gap - rise)
            let u = (x - (gap - fall)) / fall
            return u <= 0 ? v : v + (reach(low, next) - v) * u * u * (3 - 2 * u)
        }
    }

    /// The clock's period: every motion repeats within it, so one period of keyframes loops.
    public static let period: Double = 2
    /// How much later a beat reaches each LED spacing to the right.
    public static let step: Double = 0.05

    /// Something that wants the person: it beats twice a period and goes nearly dark between.
    public static let attention = Beat(every: period / 2, rest: 0, drop: 0.25, low: 0.15, rise: 0.11, high: 1, settle: 0.6)
    /// Work going on: a long dim, then a flare, once a period, and a third of that beat halfway
    /// between, so a little motion always passes through.
    public static let working = Beat(every: period, rest: 0.6, drop: 1, low: 0.1, rise: 0.28, high: 1, settle: 0.22, echo: 1.0 / 3)
    /// Everything else lit: a shallow beat once a period.
    public static let quiet = Beat(every: period, rest: 0.8, drop: 0.45, low: 0.65, rise: 0.18, high: 1, settle: 0.6)

    /// The beat `led` runs, or nil for one that isn't lit.
    static func beat(_ led: StateLook.LED) -> Beat? {
        switch led {
        case let .active(flashing): return flashing ? attention : working
        case .steady: return quiet
        case .none: return nil
        }
    }

    /// The average of `led`'s level over a period of the full beat. With no motion, the light it
    /// casts holds here while the LED itself stays at its peak: held at the peak, the cast light
    /// washes out toward white and no longer shows the LED's color.
    public static func average(_ led: StateLook.LED) -> Double {
        let n = 200
        return (0..<n).map { level(led, slot: 0, t: period * Double($0) / Double(n)) }.reduce(0, +) / Double(n)
    }

    /// An LED's brightness, relative to fully lit, `t` seconds into the shared clock, `slot` LED
    /// spacings right of the strip's center. `motion` shrinks its dips below the light's peak.
    public static func level(_ led: StateLook.LED, slot: Double, t: Double, motion: Motion = .full) -> Double {
        guard let beat = beat(led) else { return 0 }
        return led.peak * (1 - motion.depth * (1 - beat.level(t - slot * step)))
    }
}
