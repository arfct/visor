import Foundation

/// The motion every lit LED runs, under the notch and on a SidePulse, on one clock that starts at
/// media time 0, so every light that reads it stays in step however and whenever it arrived.
///
/// An active item (`StateLook.LED.active`) runs a marquee: a bright head moves left to right
/// across its group's LEDs, one LED every `marqueeStep` seconds, and wraps back to the first, so
/// each LED in the group lights in turn. A flashing item lights its whole group together on top
/// of the marquee, every `flash` seconds. A steady LED dips 15% on a slow wave that sweeps left
/// to right along the strip, `wavestep` seconds a slot.
public enum LEDWave {
    /// The clock's period: every motion repeats within it, so one period of keyframes loops.
    public static let period: Double = 1.8
    /// How long the steady wave takes to move one LED spacing to the right.
    public static let wavestep: Double = 0.1
    /// How many LEDs the marquee's head passes in one lap: a group under the notch.
    public static let marqueeLEDs: Double = 3
    /// One lap of the marquee: two to a period.
    public static let marqueeLap: Double = period / 2
    /// How long the head takes from one LED to the next.
    public static var marqueeStep: Double { marqueeLap / marqueeLEDs }
    /// An LED the head isn't on stays this lit.
    public static let marqueeFloor: Double = 0.12

    /// The marquee alone for the LED at `slot`, in a group whose middle is at `middle`, both in
    /// LED spacings: 1 where the head is, falling to `marqueeFloor` before the next LED lights.
    public static func marquee(slot: Double, middle: Double, t: Double) -> Double {
        let lap = t / marqueeLap - (slot - middle) / marqueeLEDs
        let x = lap - lap.rounded(.down)
        // A raised cosine squared: at the next LED's peak, a third of a lap away, this one is at 6%.
        let c = (1 + cos(2 * .pi * x)) / 2
        return marqueeFloor + (1 - marqueeFloor) * c * c
    }

    /// The flash alone: a short burst, full at the start of every `every` seconds and gone within
    /// a quarter of it.
    public static func flash(every: Double, t: Double) -> Double {
        let p = t / every
        let x = p - p.rounded(.down)
        let c = (1 + cos(2 * .pi * x)) / 2
        return pow(c, 6)
    }

    /// An LED's brightness, relative to fully lit, `t` seconds into the shared clock, at `slot`
    /// LED spacings along the strip, in a group whose middle is at `middle`. A flash adds to the
    /// marquee: it lights what the marquee leaves dark and can't push the head past full.
    public static func level(_ led: StateLook.LED, slot: Double, middle: Double, t: Double) -> Double {
        switch led {
        case let .active(flash):
            let m = marquee(slot: slot, middle: middle, t: t)
            guard let flash else { return m }
            return m + (1 - m) * self.flash(every: flash, t: t)
        case let .steady(b):
            let wave = (1 - cos(2 * .pi * (t - slot * wavestep) / period)) / 2
            return b * (1 - 0.15 * wave)
        case .none: return 0
        }
    }
}
