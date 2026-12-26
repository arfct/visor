import AppKit
import VisorCore

/// Settings' LED motion: how much of the beat the lights show, under the notch, in the list and
/// on a SidePulse. Kept in the `LEDMotion` default, so `-LEDMotion subtle` at launch overrides it.
extension LEDWave.Motion {
    static let key = "LEDMotion"
    static var current: Self {
        get { Self(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .full }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
    }
    var title: String {
        switch self {
        case .full: return "Full"
        case .subtle: return "Subtle"
        case .still: return "None"
        }
    }
}

/// Activity as LEDs under the notch. The black extends one point (two Retina pixels) below the
/// notch. Each lit item gets one to three LEDs in that strip; each LED is a near-white rounded
/// rectangle right under the notch's edge, its color bleeding sideways along the strip and
/// down the screen in a diffuse glow. A heartbeat runs through them left to right (`LEDWave`).
/// When the panel opens, the LEDs fly down to the item's status lights in the list.
enum NotchLEDs {
    /// How far the black extends below the notch: the strip the LEDs are drawn in.
    /// Two Retina pixels.
    static let rim: CGFloat = 1
    /// How far the cores reach past the black, over whatever is below it: one Retina pixel.
    static let overhang: CGFloat = 0.5
    /// The activity list keeps three lights per row regardless of the notch layout.
    static let statusCount = 3
    static let spacing = NotchLEDLayout.spacing
    /// How far each LED's color washes along the strip: far enough to tint its neighbors' cores,
    /// so color bleeds from one LED into the next.
    static let lampWidth: CGFloat = 2 * spacing + coreWidth
    /// The list's dim light's tint from a lit neighbor, as an inner shadow: strongest on the pixel nearest
    /// that neighbor, then faint across the rest.
    static let dimTintFade: [(CGFloat, CGFloat)] = [(0, 0.4), (0.14, 0.12), (0.4, 0.04), (1, 0)]
    /// The dim light takes on a neighbor's color only while that neighbor is above this brightness,
    /// relative to fully lit, growing to the full tint as it reaches it.
    static let tintThreshold: Double = 0.85
    /// The core: a rounded rectangle 14 Retina pixels wide whose top runs up into the notch, so
    /// only its flat bottom three pixels show: two on the black strip and one past it, with the
    /// bottom corners rounded at `coreCorner`. Its brightness is relative to SDR white.
    static let coreWidth: CGFloat = 7
    static let coreCorner: CGFloat = 1
    /// `-LEDBrightness <n>` at launch overrides it, for tuning on an EDR display.
    static var coreBrightness: CGFloat {
        let v = UserDefaults.standard.double(forKey: "LEDBrightness")
        return v > 0 ? CGFloat(v) : 2.5
    }
    /// The diffuse light's brightness relative to SDR white: the core's own, so a
    /// display whose headroom clamps one clamps the other, and `glowStrength` sets their ratio.
    /// `-GlowBrightness <n>` at launch overrides it.
    static var glowBrightness: CGFloat {
        let v = UserDefaults.standard.double(forKey: "GlowBrightness")
        return v > 0 ? CGFloat(v) : coreBrightness
    }
    /// The glow's falloff, from the LED out to the edge of its half ellipse.
    static let glowFade: [(CGFloat, CGFloat)] = [(0, 0.7), (0.25, 0.38), (0.55, 0.14), (1, 0)]
    /// How much of the diffuse light is added to what's behind it. At 0.9 the glare under a
    /// group's middle LED, its neighbors' light included, peaks at 80% of the core's brightness,
    /// so the LED stays slightly lighter than the light it casts. On the masks' alpha rather than
    /// in `glowBrightness`, because a color past the display's headroom is clamped, and lowering
    /// it there takes no light away.
    static let glowStrength: CGFloat = 0.9
    /// The glow's reach below the strip, and its width.
    static let glowDepth: CGFloat = 32
    static let glowWidth: CGFloat = 28
    /// A status light in the list: an upright rounded bar. The column repeats every
    /// `statusPitch`, four to a 44 point row: the item's three, and a dim one on the line between
    /// it and the next row.
    static let statusPitch: CGFloat = 11
    static let statusGap: CGFloat = 2
    static let statusLength: CGFloat = statusPitch - statusGap
    static let statusThickness: CGFloat = 4
    /// The column of an item's three status lights, top to bottom.
    static var statusColumn: CGFloat { CGFloat(statusCount) * statusLength + CGFloat(statusCount - 1) * statusGap }

    /// The simulated sessions Settings' Notch page lights: one running, one that needs input, one queued.
    static let samples: [ActivityItem] = [
        ActivityItem(id: "running", source: "sample", title: "Running", state: .running),
        ActivityItem(id: "input", source: "sample", title: "Needs input", state: .needsInput),
        ActivityItem(id: "queued", source: "sample", title: "Queued", state: .queued),
    ]

    static func shown(_ items: [ActivityItem]) -> [ActivityItem] {
        items.filter { StateLook($0).led.isLit }
    }

    /// How strong the notch's shadow is under `items`' LEDs, 0 to 1: the brightest light's peak.
    /// It holds still while the beat runs, so the desktop around the notch doesn't flicker.
    static func shadowLevel(_ items: [ActivityItem]) -> Double {
        items.map { StateLook($0).led.peak }.max() ?? 0
    }

    /// The layout Settings' Sessions on notch gives `items`' lit ones under `notch`.
    static func layout(_ items: [ActivityItem], notch: CGRect) -> NotchLEDLayout {
        NotchFit.current.layout(count: shown(items).count, flatWidth: NotchStyle.flatWidth(notch))
    }

    /// Group centers from left to right below `notch`, as many as fit between the corners.
    static func positions(count: Int, notch: CGRect, layout: NotchLEDLayout) -> [CGPoint] {
        let flat = NotchStyle.flatWidth(notch)
        // Below a hardware notch the LEDs hang in the rim; in a stand-in they sit in the bar,
        // centered on its depth.
        let y = NotchStyle.bare ? notch.midY : notch.maxY + rim / 2
        return layout.centers(count: count, flatWidth: flat).map { CGPoint(x: notch.midX + $0, y: y) }
    }

    /// Each lit item's place in the beat, by item key: its middle LED's `slot` on the strip. Only
    /// lit items count, so the beat runs on from one to the next however many unlit ones sit
    /// between them in the list. Items past the strip's end carry on at the same pitch.
    static func slots(_ items: [ActivityItem], notch: CGRect) -> [String: Double] {
        let layout = layout(items, notch: notch)
        let order = shown(items)
        let mid = Double(positions(count: order.count, notch: notch, layout: layout).count - 1) / 2
        return Dictionary(order.enumerated().map { ($1.key, (Double($0) - mid) * slot(layout.pitch)) }, uniquingKeysWith: { a, _ in a })
    }

    /// One group's LEDs on the strip.
    private struct Entry {
        let name: String
        let look: String
        let center: CGPoint
        let targets: [CGPoint]
        let make: (CGPoint) -> CALayer
        let pulse: (CALayer, CGPoint) -> Void
    }

    /// Brings `layer`'s LEDs to `layout`, or the one Settings gives them. Each group is named by
    /// its item's key and keeps its LEDs while its look holds. When `animated`, new groups grow out of their center
    /// and down, groups that moved slide to their new place, and groups that left draw back into
    /// their center; otherwise everything is placed at once.
    static func render(_ items: [ActivityItem], notch: CGRect, into layer: CALayer,
                       layout: NotchLEDLayout? = nil, animated: Bool = false) {
        let layout = layout ?? Self.layout(items, notch: notch)
        // Left to right in the store's order, the list's order, so the sweep keeps it.
        let order = shown(items)
        let placed = zip(order, positions(count: order.count, notch: notch, layout: layout))
        let motion = LEDWave.Motion.current.rawValue
        let look = { (item: ActivityItem) in "\(layout.rawValue) \(item.state.rawValue) \(item.knownReason?.rawValue ?? "") \(item.color ?? "") \(motion)" }
        let offsets = layout.offsets
        let entries: [Entry] = placed.map { item, p in
            Entry(name: item.key, look: look(item), center: p,
                  targets: offsets.map { CGPoint(x: p.x + $0, y: p.y) },
                  make: { makeLED(Palette.led(item), at: $0, layout: layout) },
                  pulse: { led, at in cascade(led, item, slot: slot(at.x - notch.midX)) })
        }
        var old: [String: CALayer] = [:]
        for g in layer.sublayers ?? [] where g.value(forKey: "leaving") == nil {
            if let id = g.name { old[id] = g }
        }
        var arrivals = 0
        for e in entries {
            if let group = old.removeValue(forKey: e.name), group.value(forKey: "look") as? String == e.look {
                group.frame = layer.bounds
                for (led, to) in zip(group.sublayers ?? [], e.targets) where led.position != to {
                    if animated { slide(led, to: to, delay: 0) } else { led.position = to }
                    // Its place in the beat moves with it.
                    e.pulse(led, to)
                }
                continue
            } else if let stale = layer.sublayers?.first(where: { $0.name == e.name }) {
                stale.removeFromSuperlayer()
            }
            let group = CALayer()
            group.name = e.name
            group.setValue(e.look, forKey: "look")
            group.frame = layer.bounds
            // In the tree first, so the arrival's start times are in the panel's timebase.
            layer.addSublayer(group)
            for (k, to) in e.targets.enumerated() {
                let led = e.make(to)
                group.addSublayer(led)
                e.pulse(led, to)
                if animated { appear(led, from: e.center, delay: Double(arrivals) * 0.06 + Double(k) * 0.05) }
            }
            if animated { arrivals += 1 }
        }
        for group in old.values {
            guard animated else { group.removeFromSuperlayer(); continue }
            group.setValue(true, forKey: "leaving")
            CATransaction.begin()
            CATransaction.setCompletionBlock { group.removeFromSuperlayer() }
            let leds = group.sublayers ?? []
            let center = leds.isEmpty ? .zero : CGPoint(x: leds.map(\.position.x).reduce(0, +) / CGFloat(leds.count),
                                                         y: leds[0].position.y)
            for (k, led) in leds.reversed().enumerated() { vanish(led, into: center, delay: Double(k) * 0.04) }
            CATransaction.commit()
        }
    }

    /// The dim status light between two rows of the list: the color of the light above it at one
    /// end and of the light below it at the other, each fading to nothing toward the middle. A nil
    /// neighbor lends no color.
    static func dimLight(above: NSColor?, below: NSColor?) -> CALayer {
        let dot = CALayer()
        dot.name = "dot"
        dot.bounds = CGRect(x: 0, y: 0, width: statusThickness, height: statusLength)
        dot.cornerRadius = statusThickness / 2
        dot.masksToBounds = true
        for (name, color, first) in [("tintL", above, true), ("tintR", below, false)] {
            guard let color else { continue }
            let t = CALayer()
            t.name = name
            t.frame = dot.bounds
            t.backgroundColor = color.cgColor
            let mask = CAGradientLayer()
            mask.frame = t.bounds
            let fade = first ? dimTintFade : dimTintFade.reversed().map { (1 - $0.0, $0.1) }
            mask.colors = fade.map { NSColor(white: 1, alpha: $0.1).cgColor }
            mask.locations = fade.map { NSNumber(value: Double($0.0)) }
            // Flipped list rows run top to bottom.
            mask.startPoint = CGPoint(x: 0.5, y: 0)
            mask.endPoint = CGPoint(x: 0.5, y: 1)
            t.mask = mask
            dot.addSublayer(t)
        }
        return dot
    }

    /// The arrival: the LED spreads out of its group's center while its glow drops down the screen.
    private static func appear(_ led: CALayer, from center: CGPoint, delay: CFTimeInterval) {
        let t = led.convertTime(CACurrentMediaTime(), from: nil) + delay
        let move = CASpringAnimation(keyPath: "position")
        move.fromValue = NSValue(point: center)
        move.toValue = NSValue(point: led.position)
        move.damping = 14
        move.stiffness = 220
        move.duration = move.settlingDuration
        move.beginTime = t
        move.fillMode = .backwards
        led.add(move, forKey: "appear")
        for sub in led.sublayers ?? [] where sub.name != "dot" {
            let on = CABasicAnimation(keyPath: "opacity")
            on.fromValue = 0
            on.toValue = sub.opacity
            on.duration = sub.name == "glow" ? 0.45 : 0.18
            on.beginTime = t
            on.fillMode = .backwards
            sub.add(on, forKey: "appear")
            if sub.name == "glow" {
                let drop = CABasicAnimation(keyPath: "transform.scale.y")
                drop.fromValue = 0
                drop.toValue = 1
                drop.duration = 0.45
                drop.timingFunction = CAMediaTimingFunction(name: .easeOut)
                drop.beginTime = t
                drop.fillMode = .backwards
                sub.add(drop, forKey: "drop")
            }
        }
    }

    /// The departure: the LED slides into its group's center, its glow drawing back up, and goes out.
    private static func vanish(_ led: CALayer, into center: CGPoint, delay: CFTimeInterval) {
        let t = led.convertTime(CACurrentMediaTime(), from: nil) + delay
        let move = CABasicAnimation(keyPath: "position")
        move.fromValue = NSValue(point: led.presentation()?.position ?? led.position)
        move.toValue = NSValue(point: center)
        move.duration = 0.3
        move.timingFunction = CAMediaTimingFunction(name: .easeIn)
        move.beginTime = t
        move.fillMode = .both
        move.isRemovedOnCompletion = false
        led.add(move, forKey: "vanish")
        for sub in led.sublayers ?? [] where sub.name != "dot" {
            let off = CABasicAnimation(keyPath: "opacity")
            off.fromValue = sub.opacity
            off.toValue = 0
            off.duration = 0.3
            off.beginTime = t
            off.fillMode = .both
            off.isRemovedOnCompletion = false
            sub.add(off, forKey: "vanish")
            if sub.name == "glow" {
                let lift = CABasicAnimation(keyPath: "transform.scale.y")
                lift.toValue = 0
                lift.duration = 0.25
                lift.beginTime = t
                lift.fillMode = .both
                lift.isRemovedOnCompletion = false
                sub.add(lift, forKey: "lift")
            }
        }
    }

    /// Slides an LED to a new place along the strip, from wherever it is now.
    private static func slide(_ led: CALayer, to p: CGPoint, delay: CFTimeInterval) {
        let move = CASpringAnimation(keyPath: "position")
        move.fromValue = NSValue(point: led.presentation()?.position ?? led.position)
        move.toValue = NSValue(point: p)
        move.damping = 18
        move.stiffness = 200
        move.duration = move.settlingDuration
        move.beginTime = led.convertTime(CACurrentMediaTime(), from: nil) + delay
        move.fillMode = .backwards
        led.position = p
        led.add(move, forKey: "slide")
    }

    /// One LED, positioned by its core. Sublayers: `glow`, `lamp`, `core`, and `dot`, the status
    /// light it turns into when it flies to the list (hidden until then).
    private static func makeLED(_ color: NSColor, at p: CGPoint, layout: NotchLEDLayout, gain: CGFloat = 1) -> CALayer {
        // Narrower halos keep the added groups visually distinct without shrinking the cores.
        let w = layout == .comfortable ? glowWidth : 20
        let lampWidth = min(Self.lampWidth, w)
        let h = rim + glowDepth
        let led = CALayer()
        led.bounds = CGRect(x: 0, y: 0, width: w, height: h)
        led.anchorPoint = CGPoint(x: 0.5, y: rim / 2 / h)
        led.position = p
        // Every part draws in EDR. A gradient's colors are clamped to SDR, so each part is a
        // solid layer of HDR color, shaped by a gradient mask of plain alpha.
        let diffuse = Palette.ledGlow(color, brightness: glowBrightness * gain)
        // The glow: a half ellipse of the LED's color, fading out below the strip.
        let glow = hdrLayer("glow", diffuse, frame: CGRect(x: 0, y: rim, width: w, height: glowDepth),
                            fade: glowFade.map { ($0.0, $0.1 * glowStrength) }, radial: true)
        light(glow, .glow, color, gain: gain)
        glow.anchorPoint = CGPoint(x: 0.5, y: 0)
        glow.frame = CGRect(x: 0, y: rim, width: w, height: glowDepth)
        // The strip is two pixel rows on a Retina display: the color fading out to each side.
        let lamp = hdrLayer("lamp", diffuse, frame: CGRect(x: w / 2 - lampWidth / 2, y: 0, width: lampWidth, height: rim),
                            fade: [(0, 0), (0.22, 0.03), (0.36, 0.3), (0.5, 1), (0.64, 0.3), (0.78, 0.03), (1, 0)]
                                .map { ($0.0, $0.1 * glowStrength) }, radial: false)
        light(lamp, .glow, color, gain: gain)
        pureLight(glow)
        pureLight(lamp)
        // The core: a near-white rounded rectangle, brighter still. Its top corners sit inside the
        // notch, clipped off, so only the flat bottom and its two rounded corners show.
        let hot = CALayer()
        hot.name = "core"
        hot.frame = CGRect(x: w / 2 - coreWidth / 2, y: 0, width: coreWidth, height: rim + overhang)
        hot.masksToBounds = true
        let disc = CALayer()
        disc.frame = CGRect(x: 0, y: -coreCorner, width: coreWidth, height: rim + overhang + coreCorner)
        disc.cornerRadius = coreCorner
        disc.backgroundColor = Palette.ledCore(color, brightness: coreBrightness * gain)
        light(disc, .core, color, gain: gain)
        askForEDR(disc)
        hot.addSublayer(disc)
        // Lying along the strip: the quarter turn of the sweep stands it upright.
        let dot = statusLight(color, upright: false)
        dot.position = CGPoint(x: w / 2, y: rim / 2)
        dot.opacity = 0
        if NotchStyle.bare {
            // Inside the stand-in's bar: a whole rounded core centered on the anchor. The strip
            // and the glow stay, so the color still bleeds out along the bar and down past it.
            let h = rim + overhang
            hot.frame = CGRect(x: w / 2 - coreWidth / 2, y: rim / 2 - h / 2, width: coreWidth, height: h)
            disc.frame = hot.bounds
            disc.cornerRadius = min(coreCorner * 1.25, h / 2)
        }
        for l in [glow, lamp, hot, dot] { led.addSublayer(l) }
        return led
    }

    /// A layer of solid HDR `color`, faded by a gradient mask: along x, or out from the top
    /// center when `radial`.
    private static func hdrLayer(_ name: String, _ color: CGColor, frame: CGRect,
                                 fade: [(CGFloat, CGFloat)], radial: Bool) -> CALayer {
        let l = CALayer()
        l.name = name
        l.frame = frame
        l.backgroundColor = color
        let mask = CAGradientLayer()
        mask.frame = l.bounds
        mask.colors = fade.map { NSColor(white: 1, alpha: $0.1).cgColor }
        mask.locations = fade.map { NSNumber(value: Double($0.0)) }
        if radial {
            mask.type = .radial
            mask.startPoint = CGPoint(x: 0.5, y: 0)
            mask.endPoint = CGPoint(x: 1, y: 1)
        } else {
            mask.startPoint = CGPoint(x: 0, y: 0.5)
            mask.endPoint = CGPoint(x: 1, y: 0.5)
        }
        l.mask = mask
        askForEDR(l)
        return l
    }

    /// Core Animation's private `plusLIgnoreAlphaSourceOverBlend` filter, or nil if a release of
    /// macOS no longer has it. Made once and shared.
    private static let additive: NSObject? = (NSClassFromString("CAFilter") as? NSObject.Type)?
        .perform(NSSelectorFromString("filterWithType:"), with: "plusLIgnoreAlphaSourceOverBlend")?
        .takeUnretainedValue() as? NSObject

    /// Makes `l` pure light: its color adds to whatever is behind the window and never darkens it.
    /// With plain source-over, a red glow at 70% over a white desktop takes 70% of the green and
    /// blue out of it. The public blend modes (`plusL`, `screenBlendMode`) only blend within the
    /// window, so over the desktop they still darken; this filter adds the color and leaves the
    /// window's alpha alone, so the WindowServer adds it too. Without the filter, `l` stays
    /// source-over.
    private static func pureLight(_ l: CALayer) {
        if let additive { l.compositingFilter = additive }
    }

    /// EDR applies per layer, not to sublayers, so each lit layer asks for it itself.
    private static func askForEDR(_ l: CALayer) {
        if #available(macOS 26.0, *) {
            l.preferredDynamicRange = .high
        } else {
            l.wantsExtendedDynamicRangeContent = true
        }
    }

    /// A status light in the list: a rounded bar with a soft glow, upright or lying flat.
    static func statusLight(_ color: NSColor, upright: Bool = true) -> CALayer {
        let dot = CALayer()
        dot.name = "dot"
        dot.bounds = upright ? CGRect(x: 0, y: 0, width: statusThickness, height: statusLength)
                             : CGRect(x: 0, y: 0, width: statusLength, height: statusThickness)
        dot.cornerRadius = statusThickness / 2
        dot.backgroundColor = color.cgColor
        dot.shadowColor = color.cgColor
        dot.shadowOpacity = 0.9
        dot.shadowRadius = 2.5
        dot.shadowOffset = .zero
        // A fixed shadow path, so the halo isn't traced from the layer's alpha on every frame.
        dot.shadowPath = CGPath(roundedRect: dot.bounds, cornerWidth: dot.cornerRadius, cornerHeight: dot.cornerRadius, transform: nil)
        light(dot, .dot, color)
        return dot
    }

    /// The parts of a light that the cascade dims: the cast light (`glow`: the glow and the
    /// strip), which goes out with the level, and the lamp itself (`core` under the notch, `dot`
    /// in the list), which mixes toward black and is `StateLook.offMix` black when off.
    enum LightPart: String { case glow, core, dot }

    /// Marks `l` as a part of a light in `color`, for `cascade` to find.
    static func light(_ l: CALayer, _ part: LightPart, _ color: NSColor, gain: CGFloat = 1) {
        l.setValue(part.rawValue, forKey: "lightPart")
        l.setValue(color, forKey: "lightColor")
        l.setValue(gain, forKey: "lightGain")
    }

    private static let litName = "lit"

    /// The lit colour of a lamp `l`, moved onto a sublayer the same shape so `l` itself is the
    /// black base it fades toward. Made once; later calls return the same layer.
    private static func litLayer(_ l: CALayer) -> CALayer {
        if let lit = l.sublayers?.first(where: { $0.name == litName }) { return lit }
        let lit = CALayer()
        lit.name = litName
        lit.frame = l.bounds
        lit.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        lit.cornerRadius = l.cornerRadius
        lit.maskedCorners = l.maskedCorners
        lit.backgroundColor = l.backgroundColor
        if #available(macOS 26.0, *) {
            lit.preferredDynamicRange = l.preferredDynamicRange
        } else {
            lit.wantsExtendedDynamicRangeContent = l.wantsExtendedDynamicRangeContent
        }
        l.insertSublayer(lit, at: 0)
        l.backgroundColor = NSColor.black.cgColor
        return lit
    }

    /// A distance along the strip counted in LED spacings, so the beat takes as long to cross the
    /// gap between two groups as its width asks.
    static func slot(_ x: CGFloat) -> Double { Double(x / spacing) }

    /// One period of `LEDWave.level`, sampled finely enough that linear steps follow the flare.
    static func levels(_ led: StateLook.LED, slot: Double) -> [Double] {
        let n = Int((LEDWave.period / 0.01).rounded())
        let motion = LEDWave.Motion.current
        return (0...n).map { LEDWave.level(led, slot: slot, t: LEDWave.period * Double($0) / Double(n), motion: motion) }
    }

    /// Runs `l`, an LED under the notch or a status light in the list, on the shared clock: each
    /// of its parts (`LightPart`) changes colour with the level, so the light dims toward black
    /// rather than turning transparent. Call it once `l` is in the layer tree.
    static func cascade(_ l: CALayer, _ item: ActivityItem, slot: Double) {
        cascade(l, led: StateLook(item).led, slot: slot)
    }

    static func cascade(_ l: CALayer, led: StateLook.LED, slot: Double) {
        let values = levels(led, slot: slot)
        // Every part animates opacity, which the compositor runs without redrawing a layer.
        // Animating colours instead (backgroundColor, shadowColor) more than doubled
        // WindowServer's load and made clicks lag on Hg. The cast light (glow, strip) and the
        // dot's halo go out with the level. The lamp itself (core, dot) is a black base under
        // its lit colour (`litLayer`), so fading the colour mixes it toward black, never to
        // transparent, and off (`StateLook.shade(0)`) is `StateLook.offMix` black.
        // With no motion the lamp holds its peak and the cast light the beat's average.
        let cast = LEDWave.Motion.current == .still ? [LEDWave.average(led)] : values
        let opacities = cast.map { max(0, min(1, $0)) }
        let lamp = values.map { Double(StateLook.shade($0)) }
        func walk(_ x: CALayer) {
            guard x.name != litName else { return }
            if let part = (x.value(forKey: "lightPart") as? String).flatMap(LightPart.init) {
                switch part {
                case .glow:
                    // On its gradient mask, so the layer's own opacity stays free for `appear`
                    // and `vanish`.
                    let target = x.mask ?? x
                    run("opacity", opacities, on: target, as: "pulse")
                case .core, .dot:
                    let lit = litLayer(x)
                    run("opacity", lamp, on: lit, as: "pulse")
                    if part == .dot, x.shadowPath != nil { run("shadowOpacity", opacities.map { $0 * 0.9 }, on: x, as: "pulseShadow") }
                }
            }
            x.sublayers?.forEach(walk)
        }
        walk(l)
    }

    /// Runs `values` on `layer`'s clock. Values that never change are set once, with no animation
    /// for the WindowServer to run.
    private static func run(_ path: String, _ values: [Double], on layer: CALayer, as key: String) {
        guard let first = values.first else { return }
        guard values.contains(where: { $0 != first }) else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.removeAnimation(forKey: key)
            layer.setValue(first, forKeyPath: path)
            CATransaction.commit()
            return
        }
        layer.add(clocked(path, values, layer), forKey: key)
    }

    /// A keyframe animation of one cascade period, pinned to the shared clock rather than to when
    /// its layer appeared, so groups stay in step however and whenever they arrived.
    private static func clocked(_ key: String, _ values: [Any], _ layer: CALayer) -> CAKeyframeAnimation {
        let a = CAKeyframeAnimation(keyPath: key)
        a.values = values
        a.duration = LEDWave.period
        a.repeatCount = .infinity
        // Every beat starts at media time 0; the window may run the panel's clock slower, so the
        // start is converted into the layer's own time.
        a.beginTime = layer.convertTime(0, from: nil)
        return a
    }

    /// The list's dim light's tint from the neighbor `item`: on only while the neighbor is above
    /// `tintThreshold`, so the color shows when it is near fully lit and is gone otherwise.
    static func follow(_ l: CALayer, _ item: ActivityItem, slot: Double) {
        let values = levels(StateLook(item).led, slot: slot).map { max(0, min(1, ($0 - tintThreshold) / (1 - tintThreshold))) }
        run("opacity", values, on: l, as: "pulse")
    }

    /// Sweeps each group's LEDs from the strip to `targets`, its status lights in the list, around
    /// `pivot`; with `back`, from the status lights to the strip. They leave as an even cascade,
    /// one LED every `step` seconds in strip order both ways, left and top first, each with
    /// the same length and easing. Groups with no target fade out.
    static func fly(_ layer: CALayer, to targets: [String: [CGPoint]], pivot: CGPoint, duration: CFTimeInterval,
                    back: Bool = false, step: CFTimeInterval = 0.012, completion: @escaping () -> Void) {
        CATransaction.begin()
        CATransaction.setCompletionBlock(completion)
        let groups = (layer.sublayers ?? []).filter { $0.value(forKey: "leaving") == nil }
            .sorted { ($0.sublayers?.first?.position.x ?? 0) < ($1.sublayers?.first?.position.x ?? 0) }
        let easing = CAMediaTimingFunction(controlPoints: 0.4, 0, 0.2, 1)
        var index = 0
        for group in groups {
            let leds = group.sublayers ?? []
            guard let to = group.name.flatMap({ targets[$0] }), to.count == leds.count else {
                if back { fade(group, to: 1, duration: duration / 2, delay: 0) } else { fade(group, to: 0, duration: duration / 2, delay: 0) }
                index += leds.count
                continue
            }
            // Each LED turns a quarter turn on the way, the way the sweep turns, so the strip's
            // flat cores stand upright as the row becomes the column.
            // A rotation turns the same way as increasing angles in the layer's coordinates, which
            // is the way the arc turns when its angle grows.
            let a = leds.first?.position ?? .zero, b = to[0]
            var sweep = atan2(b.y - pivot.y, b.x - pivot.x) - atan2(a.y - pivot.y, a.x - pivot.x)
            if sweep > .pi { sweep -= 2 * .pi } else if sweep < -.pi { sweep += 2 * .pi }
            let turn: CGFloat = sweep >= 0 ? .pi / 2 : -.pi / 2
            for (led, p) in zip(leds, to) {
                let order = index
                index += 1
                let delay = Double(order) * step
                let strip = led.position
                let move = CAKeyframeAnimation(keyPath: "position")
                let path = arc(from: strip, to: p, around: pivot)
                move.values = (back ? path.reversed() : path).map { NSValue(point: $0) }
                move.timingFunction = easing
                move.duration = duration
                move.beginTime = led.convertTime(CACurrentMediaTime(), from: nil) + delay
                move.fillMode = .backwards
                led.position = back ? strip : p
                led.add(move, forKey: "fly")
                let spin = CABasicAnimation(keyPath: "transform.rotation.z")
                spin.fromValue = back ? turn : 0
                spin.toValue = back ? 0 : turn
                spin.timingFunction = easing
                spin.duration = duration
                spin.beginTime = move.beginTime
                spin.fillMode = .backwards
                led.setValue(back ? 0 : turn, forKeyPath: "transform.rotation.z")
                led.add(spin, forKey: "spin")
                for sub in led.sublayers ?? [] {
                    // The status light hands over to the strip LED partway through, so a light
                    // shows the whole way: late on the way out, early on the way back.
                    let isDot = sub.name == "dot"
                    let show = back ? !isDot : isDot
                    if back { sub.opacity = isDot ? 1 : 0 }
                    let at = back ? (show ? 0.1 : 0.2) : (show ? 0.4 : 0.55)
                    fade(sub, to: show ? 1 : 0, duration: duration * 0.35, delay: delay + duration * at)
                }
            }
        }
        CATransaction.commit()
    }

    /// Points along the arc from `a` to `b` around `pivot`, turning the short way, with the
    /// distance from the pivot changing in step with the angle.
    static func arc(from a: CGPoint, to b: CGPoint, around pivot: CGPoint, steps: Int = 32) -> [CGPoint] {
        let r0 = hypot(a.x - pivot.x, a.y - pivot.y), r1 = hypot(b.x - pivot.x, b.y - pivot.y)
        let t0 = atan2(a.y - pivot.y, a.x - pivot.x)
        var turn = atan2(b.y - pivot.y, b.x - pivot.x) - t0
        if turn > .pi { turn -= 2 * .pi } else if turn < -.pi { turn += 2 * .pi }
        return (0...steps).map { i in
            let f = CGFloat(i) / CGFloat(steps)
            let r = r0 + (r1 - r0) * f, t = t0 + turn * f
            return CGPoint(x: pivot.x + r * cos(t), y: pivot.y + r * sin(t))
        }
    }

    /// Fades `l` in over whatever opacity its pulse gives it: an additive ramp from fully out,
    /// held out until `delay` passes.
    static func fadeIn(_ l: CALayer, duration: CFTimeInterval, delay: CFTimeInterval) {
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = -1
        a.toValue = 0
        a.isAdditive = true
        a.duration = duration
        a.timingFunction = CAMediaTimingFunction(name: .easeOut)
        a.beginTime = l.convertTime(CACurrentMediaTime(), from: nil) + delay
        a.fillMode = .backwards
        l.add(a, forKey: "reveal")
    }

    private static func fade(_ l: CALayer, to opacity: Float, duration: CFTimeInterval, delay: CFTimeInterval) {
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = l.opacity
        a.toValue = opacity
        a.duration = duration
        a.beginTime = l.convertTime(CACurrentMediaTime(), from: nil) + delay
        a.fillMode = .backwards
        l.opacity = opacity
        l.add(a, forKey: "fade")
    }


}

/// Repeatable spread for the sweep: the same LEDs move the same way every time the panel opens.
struct Jitter {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    /// A value in `lo...hi`.
    mutating func next(_ lo: Double, _ hi: Double) -> Double {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return lo + (hi - lo) * Double(state >> 11) / Double(1 << 53)
    }
}
