import Foundation

/// The one wave every lit LED runs, under the notch and on a SidePulse: a sine 1.8 seconds long
/// that sweeps left to right, `wavestep` seconds behind the LED one spacing to its left, shaped
/// by the state's LED (`StateLook.LED`). Its clock starts at media time 0, so every light that
/// reads it stays in step however and whenever it arrived.
public enum LEDWave {
    /// The wave's period.
    public static let period: Double = 1.8
    /// How long the wave takes to move one LED spacing to the right.
    public static let wavestep: Double = 0.1

    /// An LED's brightness, relative to fully lit, `t` seconds into the shared clock, at `slot`
    /// LED spacings along the strip. A pulse dips 70% on the wave; a pulse faster than the wave
    /// (needs input) runs the wave at 22% under a pulse twice as fast that lights its group
    /// together, timed to the group's middle at `middle`, so the cascade still shows through it.
    /// A steady LED dips 15% from its brightness, and an unlit one is off.
    public static func level(_ led: StateLook.LED, slot: Double, middle: Double, t: Double) -> Double {
        func dip(_ x: Double, _ p: Double) -> Double { (1 - cos(2 * .pi * x / p)) / 2 }
        let wave = dip(t - slot * wavestep, period)
        switch led {
        case let .pulse(p, low) where p < period:
            return max(0.8 * low, 1 - 0.7 * dip(t - middle * wavestep, period / 2) - 0.22 * wave)
        case let .pulse(_, low): return 1 - min(0.7, 1 - low) * wave
        case let .steady(b): return b * (1 - 0.15 * wave)
        case .none: return 0
        }
    }
}
