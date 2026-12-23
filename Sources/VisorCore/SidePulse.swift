import Foundation

/// The notch's LEDs on a SidePulse (sidepulse.io): Pro, eight RGB LEDs in a MacBook Pro's SD
/// slot, or Dot, two on USB-C. Each lit item gets two LEDs where three would sit under the notch,
/// or one when the strip is too full for two, in the strip's order, with an unlit LED between
/// neighboring groups where it fits. Every LED runs the notch's beat (`LEDWave`) in its item's
/// color.
///
/// The device takes a program in its `LEDS.LED` language: at most 512 bytes and 20 lines. One
/// period of the beat goes in as keyframes, a line each, faded linearly from one to the next and
/// repeated. The more LEDs are lit, the fewer keyframes fit, so they go where straight fades
/// between them miss the beat by the most.
public enum SidePulse {
    public static let maxBytes = 512
    public static let maxLines = 20
    /// Keyframes sit on a grid of this many milliseconds.
    static let grid = 10
    /// How much more a keyframe miss counts on an attention light than on any other.
    static let attentionWeight = 3.0

    /// The program that turns every LED off.
    public static let off = "off\n"

    /// A lit item as the device shows it: its LED color as 0...1 components and its LED.
    public struct Light: Equatable, Sendable {
        public var red: Double, green: Double, blue: Double
        public var led: StateLook.LED

        public init(red: Double, green: Double, blue: Double, led: StateLook.LED) {
            self.red = red; self.green = green; self.blue = blue; self.led = led
        }

        /// The item's `color` when it has one, else its state's LED color, at full saturation
        /// and brightness (`saturated`): the palette's LED steps carry white that a bare RGB LED
        /// shows as near white. Display P3 values become the LED's own red, green and blue.
        public init(_ item: ActivityItem) {
            let look = StateLook(item)
            let c: (Double, Double, Double)
            if let hex = item.color.flatMap(HexColor.init) {
                c = (hex.red, hex.green, hex.blue)
            } else {
                let p = look.ledTone.led
                c = (p.red, p.green, p.blue)
            }
            let s = Self.saturated(c.0, c.1, c.2)
            self.init(red: s.0, green: s.1, blue: s.2, led: look.led)
        }

        /// `r`, `g`, `b` with the same hue at full saturation and brightness (HSV's S and V at 1):
        /// the largest component goes to 1 and the smallest to 0. A gray, with no hue, goes to
        /// full white, as running's white tone lights.
        public static func saturated(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double) {
            let hi = max(r, g, b), lo = min(r, g, b)
            guard hi - lo > 0.02 else { return (1, 1, 1) }
            let f = { (v: Double) in (v - lo) / (hi - lo) }
            return (f(r), f(g), f(b))
        }
    }

    /// Which item each of `leds` LEDs shows, left to right, for `count` lit items: an index into
    /// the items, or nil for an unlit LED. Two LEDs an item with a gap between groups when that
    /// fits, else one with gaps, else one without; the groups are centered, and items past the
    /// last LED are left off, as the notch leaves off the ones it has no room for.
    public static func layout(count: Int, leds: Int) -> [Int?] {
        guard count > 0, leds > 0 else { return Array(repeating: nil, count: max(0, leds)) }
        let (per, gap) = [(2, 1), (1, 1)].first { count * $0.0 + (count - 1) * $0.1 <= leds } ?? (1, 0)
        let n = min(count, leds)
        let used = n * per + (n - 1) * gap
        var out = [Int?](repeating: nil, count: leds)
        var at = (leds - used) / 2
        for i in 0..<n {
            for _ in 0..<per { out[at] = i; at += 1 }
            at += gap
        }
        return out
    }

    /// Each LED's level `t` seconds into the beat's clock, counted from the middle of the device,
    /// as the notch counts from its own middle.
    static func levels(_ lights: [Light], layout: [Int?], t: Double, motion: LEDWave.Motion = .full) -> [Double] {
        let middle = Double(layout.count - 1) / 2
        return layout.enumerated().map { slot, index in
            index.map { max(0, min(1, LEDWave.level(lights[$0].led, slot: Double(slot) - middle, t: t, motion: motion))) } ?? 0
        }
    }

    /// Each LED's color as `#rrggbb` at `levels`.
    static func colors(_ lights: [Light], layout: [Int?], levels: [Double]) -> [String] {
        zip(layout, levels).map { index, level in
            guard let index else { return "#000000" }
            let l = lights[index]
            func byte(_ v: Double) -> String {
                String(format: "%02x", Int((max(0, min(1, v)) * level * 255).rounded()))
            }
            return "#" + byte(l.red) + byte(l.green) + byte(l.blue)
        }
    }

    /// One keyframe's colors as the shorter of the device's two forms: the list, where LEDs past
    /// its end turn off, or `index:color` for the lit LEDs alone, where the rest hold. The first
    /// line is always the list, so LEDs the last program lit turn off.
    static func line(_ colors: [String], lit: [Int], first: Bool) -> String {
        var list = colors
        while list.last == "#000000" { list.removeLast() }
        let positional = list.isEmpty ? "off" : list.joined(separator: " ")
        if first { return positional }
        let indexed = lit.map { "\($0):\(colors[$0])" }.joined(separator: " ")
        return !lit.isEmpty && indexed.utf8.count < positional.utf8.count ? indexed : positional
    }

    /// The program for `lights`, the lit items in the strip's order, on a device with `leds`
    /// LEDs, starting `phase` seconds into the beat's clock so it runs in step with the notch.
    /// With nothing lit, `off`; with no motion, the colors alone, which the device holds.
    public static func program(_ lights: [Light], leds: Int, phase: Double = 0, motion: LEDWave.Motion = .full) -> String {
        guard !lights.isEmpty, leds > 0 else { return off }
        let layout = layout(count: lights.count, leds: leds)
        let lit = layout.indices.filter { layout[$0] != nil }
        if motion == .still {
            let held = levels(lights, layout: layout, t: 0, motion: motion)
            return line(colors(lights, layout: layout, levels: held), lit: lit, first: true) + "\n"
        }
        // The beat at every grid step; the last step is the first one again, a period later.
        let n = Int((LEDWave.period * 1000).rounded()) / grid
        let beat = (0...n).map { levels(lights, layout: layout, t: phase + Double($0 * grid) / 1000, motion: motion) }
        func text(_ keys: [Int]) -> String {
            var lines: [String] = []
            for (k, at) in keys.enumerated() {
                let ms = (at - (k == 0 ? 0 : keys[k - 1])) * grid
                lines.append(line(colors(lights, layout: layout, levels: beat[at]), lit: lit, first: k == 0) + " \(ms)ms linear")
            }
            return (lines + ["repeat"]).joined(separator: "\n") + "\n"
        }
        // Starting from the loop point alone, add the step the fades miss by the most, while the
        // program still fits. A miss on a light that wants the person counts for more, so when
        // few keyframes fit it keeps both its beats.
        let weight = layout.map { $0.map { lights[$0].led == StateLook.flashing ? attentionWeight : 1 } ?? 0 }
        var keys = [n]
        var best = text(keys)
        while keys.count + 2 <= maxLines {
            var worst = (error: 0.01, at: 0)
            for (a, b) in zip([0] + keys, keys) where b - a > 1 {
                for at in (a + 1)..<b {
                    let f = Double(at - a) / Double(b - a)
                    for i in lit {
                        let error = weight[i] * abs(beat[a][i] + (beat[b][i] - beat[a][i]) * f - beat[at][i])
                        if error > worst.error { worst = (error, at) }
                    }
                }
            }
            guard worst.at > 0 else { break }
            let next = (keys + [worst.at]).sorted()
            let longer = text(next)
            guard longer.utf8.count <= maxBytes else { break }
            keys = next
            best = longer
        }
        // Then slide each keyframe between its neighbors to where the fades fit best: picked one
        // at a time, they can straddle a flare's peak.
        func miss(_ a: Int, _ b: Int) -> Double {
            var sum = 0.0
            for at in a..<b {
                let f = Double(at - a) / Double(b - a)
                for i in lit {
                    let d = weight[i] * (beat[a][i] + (beat[b][i] - beat[a][i]) * f - beat[at][i])
                    sum += d * d
                }
            }
            return sum
        }
        for _ in 0..<4 {
            let before = keys
            for k in keys.indices.dropLast() {
                let a = k == 0 ? 0 : keys[k - 1], b = keys[k + 1]
                var least = (miss: miss(a, keys[k]) + miss(keys[k], b), at: keys[k])
                for at in (a + 1)..<b {
                    let m = miss(a, at) + miss(at, b)
                    if m < least.miss { least = (m, at) }
                }
                keys[k] = least.at
            }
            if keys == before { break }
        }
        let slid = text(keys)
        return slid.utf8.count <= maxBytes ? slid : best
    }

    /// The program for the items the notch lights, in its order.
    public static func program(items: [ActivityItem], leds: Int, phase: Double = 0, motion: LEDWave.Motion = .full) -> String {
        program(items.filter { StateLook($0).led.isLit }.map(Light.init), leds: leds, phase: phase, motion: motion)
    }

    /// The device's LED count from its volume name: Dot has two, Pro eight.
    public static func ledCount(volumeName: String) -> Int {
        volumeName.lowercased().contains("dot") ? 2 : 8
    }

    /// Whether a volume name is a SidePulse's, as the SidePulse software recognizes them.
    public static func isDevice(volumeName: String) -> Bool {
        let n = volumeName.lowercased().filter { $0.isLetter }
        return n.hasPrefix("sidepulse") || n.hasPrefix("pulsedot")
    }
}
