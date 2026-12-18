import Foundation

/// The motion every lit LED runs, under the notch and on a SidePulse, on one clock that starts at
/// media time 0, so every light that reads it stays in step however and whenever it arrived.
///
/// An active item (`StateLook.LED.active`) runs the chase: a sine wave `chaseLength` LED spacings
/// long, the gaps between groups counted as the spacings they span, that moves left to right
/// along the strip one spacing every `chaseStep` seconds, between `chaseFloor` and full. A
/// flashing item also takes an attention pulse once a `period`: a hard linear rise to full,
/// then an exponential decay, reaching each spacing to the right `pulseStep` seconds later. A steady LED dips 15% on a slow wave that sweeps left to
/// right, `wavestep` seconds a spacing.
public enum LEDWave {
    /// The chase's wavelength, in LED spacings.
    public static let chaseLength: Double = 7
    /// How long the chase takes to move one LED spacing to the right.
    public static let chaseStep: Double = 1.0 / 3
    /// How long the chase takes to pass one wavelength.
    public static var chaseLap: Double { chaseLength * chaseStep }
    /// The chase's trough; its crest is full.
    public static let chaseFloor: Double = 0.75
    /// The clock's period, and how often a flashing item pulses: three chase laps, 7 seconds.
    /// Every motion repeats within it, so one period of keyframes loops.
    public static var period: Double { 3 * chaseLap }
    /// A SidePulse loops this much of the clock, one chase lap, without the pulse: its program
    /// holds 512 bytes, too few to keep the motion's steps across a whole period.
    public static var devicePeriod: Double { chaseLap }
    /// The steady wave's period, a quarter of the clock; it moves one LED spacing to the right
    /// every `wavestep` seconds.
    public static var steadyPeriod: Double { period / 4 }
    public static let wavestep: Double = 0.1
    /// The pulse's rise, linear from the chase to full.
    public static let pulseRise: Double = 0.075
    /// The pulse's decay constant: after the rise it falls by a factor of e every `pulseDecay`
    /// seconds, so it has 5% of its height left about 1.4 seconds after the peak.
    public static let pulseDecay: Double = 0.45
    /// How much later the pulse reaches each LED spacing to the right.
    public static let pulseStep: Double = 0.03

    /// The chase alone at `slot` LED spacings along the strip: a raised cosine between
    /// `chaseFloor` and full.
    public static func chase(slot: Double, t: Double) -> Double {
        let c = (1 + cos(2 * .pi * (t / chaseLap - slot / chaseLength))) / 2
        return chaseFloor + (1 - chaseFloor) * c
    }

    /// The pulse alone at `slot`, 0 to 1: a linear rise over `pulseRise` from the start of each
    /// period, `pulseStep` later a spacing, then an exponential decay. The decay is under 10⁻⁵
    /// when the next pulse starts, so the loop has no step.
    public static func pulse(slot: Double, t: Double) -> Double {
        let s = t - slot * pulseStep
        let x = s - (s / period).rounded(.down) * period
        if x < pulseRise { return x / pulseRise }
        return exp(-(x - pulseRise) / pulseDecay)
    }

    /// An LED's brightness, relative to fully lit, `t` seconds into the shared clock, at `slot`
    /// LED spacings along the strip. `middle`, its group's middle, no longer shapes the motion.
    /// A pulse lifts the LED the rest of the way to full; without `flashes`, the chase runs alone.
    public static func level(_ led: StateLook.LED, slot: Double, middle: Double, t: Double, flashes: Bool = true) -> Double {
        switch led {
        case let .active(flashing):
            let m = chase(slot: slot, t: t)
            guard flashing, flashes else { return m }
            return m + (1 - m) * pulse(slot: slot, t: t)
        case let .steady(b):
            let wave = (1 - cos(2 * .pi * (t - slot * wavestep) / steadyPeriod)) / 2
            return b * (1 - 0.15 * wave)
        case .none: return 0
        }
    }
}
