import Foundation

/// The motion every lit LED runs, under the notch and on a SidePulse, on one clock that starts at
/// media time 0, so every light that reads it stays in step however and whenever it arrived.
///
/// An active item (`StateLook.LED.active`) runs a marquee: a bright head moves left to right
/// across its group's LEDs, one LED every `marqueeStep` seconds, and wraps back to the first, so
/// each LED in the group lights in turn. A flashing item runs the marquee at half brightness and
/// adds the other half to its whole group together once every `period`. A steady LED dips 15% on
/// a slow wave that sweeps left to right along the strip, `wavestep` seconds a slot.
public enum LEDWave {
    /// How many LEDs the marquee's head passes in one lap: a group under the notch.
    public static let marqueeLEDs: Double = 3
    /// One lap of the marquee.
    public static let marqueeLap: Double = 0.9
    /// How long the head takes from one LED to the next.
    public static var marqueeStep: Double { marqueeLap / marqueeLEDs }
    /// An LED the head isn't on stays this lit, relative to the marquee's peak.
    public static let marqueeFloor: Double = 0.12
    /// The clock's period, and how often a flashing item flashes: eight laps of the marquee.
    /// Every motion repeats within it, so one period of keyframes loops.
    public static let period: Double = 8 * marqueeLap
    /// A SidePulse loops this much of the clock, two laps, without the flash: its program holds
    /// 512 bytes, too few to keep the marquee's steps across a whole period.
    public static let devicePeriod: Double = 2 * marqueeLap
    /// The steady wave's period; it moves one LED spacing to the right every `wavestep` seconds.
    public static let steadyPeriod: Double = 2 * marqueeLap
    public static let wavestep: Double = 0.1
    /// How much of a flashing item's light the marquee gives; the flash adds the rest.
    public static let flashShare: Double = 0.5

    /// The marquee alone for the LED at `slot`, in a group whose middle is at `middle`, both in
    /// LED spacings: 1 where the head is, falling to `marqueeFloor` before the next LED lights.
    public static func marquee(slot: Double, middle: Double, t: Double) -> Double {
        let lap = t / marqueeLap - (slot - middle) / marqueeLEDs
        let x = lap - lap.rounded(.down)
        // A raised cosine squared: at the next LED's peak, a third of a lap away, this one is at 6%.
        let c = (1 + cos(2 * .pi * x)) / 2
        return marqueeFloor + (1 - marqueeFloor) * c * c
    }

    /// The flash alone: full at the start of each period, rising and falling over one marquee lap
    /// around it, and off the rest of the period.
    public static func flash(t: Double) -> Double {
        let p = t / period
        let x = (p - p.rounded()) * period / marqueeLap
        guard abs(x) < 0.5 else { return 0 }
        let c = (1 + cos(2 * .pi * x)) / 2
        return c * c
    }

    /// An LED's brightness, relative to fully lit, `t` seconds into the shared clock, at `slot`
    /// LED spacings along the strip, in a group whose middle is at `middle`. Without `flashes`,
    /// a flashing item runs its half-bright marquee alone.
    public static func level(_ led: StateLook.LED, slot: Double, middle: Double, t: Double, flashes: Bool = true) -> Double {
        switch led {
        case let .active(flashing):
            let m = marquee(slot: slot, middle: middle, t: t)
            guard flashing else { return m }
            return flashShare * m + (1 - flashShare) * (flashes ? flash(t: t) : 0)
        case let .steady(b):
            let wave = (1 - cos(2 * .pi * (t - slot * wavestep) / steadyPeriod)) / 2
            return b * (1 - 0.15 * wave)
        case .none: return 0
        }
    }
}
