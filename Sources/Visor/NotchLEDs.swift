import AppKit
import VisorCore

/// Activity as LEDs under the notch. The black extends one point (two Retina pixels) below the
/// notch. Each running, waiting, or failed item lights three LEDs in that strip; each LED is a
/// near-white rounded rectangle right under the notch's edge, its color bleeding sideways along the strip and
/// down the screen in a diffuse glow. The three pulse in a cascade. The most urgent sit at the
/// center. When the panel opens, the LEDs fly down to the item's status lights in the list.
enum NotchLEDs {
    /// How far the black extends below the notch: the strip the LEDs are drawn in.
    /// Two Retina pixels.
    static let rim: CGFloat = 1
    /// How far the cores reach past the black, over whatever is below it: three Retina pixels.
    static let overhang: CGFloat = 1.5
    /// LEDs per item, the spacing between them, and the spacing between items.
    static let perItem = 3
    static let spacing: CGFloat = 8
    static let pitch: CGFloat = 32
    /// How far each LED's color bleeds along the strip.
    static let bleed: CGFloat = 14
    /// The core: a rounded rectangle 14 Retina pixels wide whose top runs up into the notch, so
    /// only its flat bottom five pixels show: two on the black strip and three past it, with the
    /// bottom corners rounded at `coreCorner`. Its brightness is relative to SDR white.
    static let coreWidth: CGFloat = 7
    static let coreCorner: CGFloat = 1
    /// `-LEDBrightness <n>` at launch overrides it, for tuning on an EDR display.
    static var coreBrightness: CGFloat {
        let v = UserDefaults.standard.double(forKey: "LEDBrightness")
        return v > 0 ? CGFloat(v) : 2.5
    }
    /// The diffuse light's brightness relative to the color's SDR value; `-GlowBrightness <n>`
    /// at launch overrides it.
    static var glowBrightness: CGFloat {
        let v = UserDefaults.standard.double(forKey: "GlowBrightness")
        return v > 0 ? CGFloat(v) : 2
    }
    /// The glow's reach below the strip, and its width.
    static let glowDepth: CGFloat = 16
    static let glowWidth: CGFloat = 28
    /// How far in from each side of the hardware notch the shape's flat bottom starts; LEDs stay
    /// on the flat part.
    static var corner: CGFloat { NotchStyle.flatStart }
    /// A status light in the list: an upright rounded bar. Three of them, with their gaps, fill
    /// most of a 44 point row.
    static let statusLength: CGFloat = 12
    static let statusThickness: CGFloat = 4
    static let statusGap: CGFloat = 2
    /// The column of an item's three status lights, top to bottom.
    static var statusColumn: CGFloat { CGFloat(perItem) * statusLength + CGFloat(perItem - 1) * statusGap }

    static func shown(_ items: [ActivityItem]) -> [ActivityItem] {
        items.filter { [.waiting, .running, .failed].contains($0.state) }
    }

    /// `items` in the order the strip below `notch` shows them, left to right; the panel lists
    /// them in this order, so the sweep turns the strip's left end into the list's top. Items
    /// the strip has no room for follow, then the unlit ones in their own order.
    static func stripOrder(_ items: [ActivityItem], notch: CGRect) -> [ActivityItem] {
        let lit = shown(items).sorted { rank($0.state) < rank($1.state) }
        let points = positions(count: lit.count, notch: notch)
        let placed = zip(lit, points).sorted { $0.1.x < $1.1.x }.map(\.0)
        let litIDs = Set(lit.map(\.id))
        return placed + lit.dropFirst(points.count) + items.filter { !litIDs.contains($0.id) }
    }

    /// Group centers for `count` items along the strip below `notch` (the view's flipped
    /// coordinates), filled from the center outward, as many as fit between the corners.
    static func positions(count: Int, notch: CGRect) -> [CGPoint] {
        let flat = notch.width - 2 * corner
        let group = CGFloat(perItem - 1) * spacing + bleed
        let n = min(count, max(0, Int((flat - group) / pitch) + 1))
        // Below a hardware notch the LEDs hang in the rim; in a stand-in they sit in the bar,
        // centered on its depth.
        let y = NotchStyle.bare ? notch.midY : notch.maxY + rim / 2
        let mid = CGFloat(n - 1) / 2
        let slots: [CGFloat] = (0..<n).map { (CGFloat($0) - mid) * pitch }
            .sorted { (a: CGFloat, b: CGFloat) -> Bool in abs(a) != abs(b) ? abs(a) < abs(b) : a < b }
        return slots.map { CGPoint(x: notch.midX + $0, y: y) }
    }

    /// Offsets of an item's LEDs from its center.
    static func offsets(spacing: CGFloat = spacing) -> [CGFloat] {
        (0..<perItem).map { (CGFloat($0) - CGFloat(perItem - 1) / 2) * spacing }
    }

    /// Brings `layer`'s LEDs to three per shown item. Each item's group is named by its id and
    /// keeps its LEDs while the item's state and color hold. When `animated`, new groups grow out
    /// of their center and down, groups that moved slide to their new place, and groups that left
    /// draw back into their center; otherwise everything is placed at once.
    static func render(_ items: [ActivityItem], notch: CGRect, into layer: CALayer, animated: Bool = false) {
        // `sorted` is stable, so items of one state keep the store's order here and in `stripOrder`.
        let order = shown(items).sorted { rank($0.state) < rank($1.state) }
        let points = positions(count: order.count, notch: notch)
        var old: [String: CALayer] = [:]
        for g in layer.sublayers ?? [] where g.value(forKey: "leaving") == nil {
            if let id = g.name { old[id] = g }
        }
        var arrivals = 0
        for (item, p) in zip(order, points) {
            let look = "\(item.state.rawValue) \(item.color ?? "")"
            let targets = offsets().map { CGPoint(x: p.x + $0, y: p.y) }
            if let group = old.removeValue(forKey: item.id), group.value(forKey: "look") as? String == look {
                group.frame = layer.bounds
                for (led, to) in zip(group.sublayers ?? [], targets) where led.position != to {
                    if animated { slide(led, to: to, delay: 0) } else { led.position = to }
                    // Its place in the wave moves with it.
                    cascade(led, state: item.state, slot: slot(to.x))
                }
                continue
            } else if let stale = layer.sublayers?.first(where: { $0.name == item.id }) {
                stale.removeFromSuperlayer()
            }
            let group = CALayer()
            group.name = item.id
            group.setValue(look, forKey: "look")
            group.frame = layer.bounds
            // In the tree first, so the arrival's start times are in the panel's timebase.
            layer.addSublayer(group)
            for (k, to) in targets.enumerated() {
                let led = makeLED(Palette.led(item), at: to)
                group.addSublayer(led)
                cascade(led, state: item.state, slot: slot(to.x))
                if animated { appear(led, from: p, delay: Double(arrivals) * 0.06 + Double(k) * 0.05) }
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
    private static func makeLED(_ color: NSColor, at p: CGPoint) -> CALayer {
        let w = glowWidth, h = rim + glowDepth
        let led = CALayer()
        led.bounds = CGRect(x: 0, y: 0, width: w, height: h)
        led.anchorPoint = CGPoint(x: 0.5, y: rim / 2 / h)
        led.position = p
        // Every part draws in EDR. A gradient's colors are clamped to SDR, so each part is a
        // solid layer of HDR color, shaped by a gradient mask of plain alpha.
        let diffuse = Palette.ledGlow(color, brightness: glowBrightness)
        // The glow: a half ellipse of the LED's color, fading out below the strip.
        let glow = hdrLayer("glow", diffuse, frame: CGRect(x: 0, y: rim, width: w, height: glowDepth),
                            fade: [(0, 0.5), (0.25, 0.26), (0.55, 0.09), (1, 0)], radial: true)
        glow.anchorPoint = CGPoint(x: 0.5, y: 0)
        glow.frame = CGRect(x: 0, y: rim, width: w, height: glowDepth)
        // The strip is two pixel rows on a Retina display: the color fading out to each side.
        let lamp = hdrLayer("lamp", diffuse, frame: CGRect(x: w / 2 - bleed / 2, y: 0, width: bleed, height: rim),
                            fade: [(0, 0), (0.3, 0.5), (0.5, 1), (0.7, 0.5), (1, 0)], radial: false)
        // The core: a near-white rounded rectangle, brighter still. Its top corners sit inside the
        // notch, clipped off, so only the flat bottom and its two rounded corners show.
        let hot = CALayer()
        hot.name = "core"
        hot.frame = CGRect(x: w / 2 - coreWidth / 2, y: 0, width: coreWidth, height: rim + overhang)
        hot.masksToBounds = true
        let disc = CALayer()
        disc.frame = CGRect(x: 0, y: -coreCorner, width: coreWidth, height: rim + overhang + coreCorner)
        disc.cornerRadius = coreCorner
        disc.backgroundColor = Palette.ledCore(color, brightness: coreBrightness)
        askForEDR(disc)
        hot.addSublayer(disc)
        // Lying along the strip: the quarter turn of the sweep stands it upright.
        let dot = statusLight(color, upright: false)
        dot.position = CGPoint(x: w / 2, y: rim / 2)
        dot.opacity = 0
        if NotchStyle.bare {
            // Inside the stand-in's bar: a whole rounded core centered on the anchor, with no
            // glow or strip spilling past the black.
            let h = rim + overhang
            hot.frame = CGRect(x: w / 2 - coreWidth / 2, y: rim / 2 - h / 2, width: coreWidth, height: h)
            disc.frame = hot.bounds
            disc.cornerRadius = min(coreCorner * 1.25, h / 2)
            glow.isHidden = true
            lamp.isHidden = true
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
        return dot
    }

    /// How long the cascade takes to move one LED spacing to the right.
    static let wavestep: CFTimeInterval = 0.1

    /// An LED's place along the strip, counted in LED spacings, so the gaps between groups count
    /// as the slots an LED would fill there.
    static func slot(_ x: CGFloat) -> Double { Double(x / spacing) }

    /// The cascade: one wave that runs left to right across every lit LED at `wavestep` a slot.
    /// Each pulse is pinned to the shared clock rather than to when its LED appeared, so groups
    /// stay in step however and whenever they arrived. Call it once `l` is in the layer tree.
    static func cascade(_ l: CALayer, state: ActivityItem.State, slot: Double) {
        switch state {
        case .running: pulse(l, period: 1.8, low: 0.25, delay: slot * wavestep)
        case .waiting: pulse(l, period: 0.9, low: 0.1, delay: slot * wavestep)
        default: break
        }
    }

    /// Moves each item's LEDs to `targets` (the item's status lights, in the layer's coordinates),
    /// turning each from a strip LED into a status light on the way. Items without targets fade.
    /// Each LED travels on an arc around `pivot`: its angle and its distance from the pivot change
    /// together, so the row along the notch sweeps down like a hand turning about the pivot and
    /// ends as the column of status lights.
    static func fly(_ layer: CALayer, to targets: [String: [CGPoint]], pivot: CGPoint, duration: CFTimeInterval,
                    completion: @escaping () -> Void) {
        CATransaction.begin()
        CATransaction.setCompletionBlock(completion)
        // Rows nearer the top start a moment sooner, so the column fills from the pivot outward.
        // Within that, every LED keeps its own start, length and easing, so they arrive as a
        // loose cascade rather than in rigid rows.
        let rows = Set(targets.values.compactMap(\.first?.y)).sorted()
        var jitter = Jitter(seed: 0x5eed)
        let groups = (layer.sublayers ?? []).filter { $0.value(forKey: "leaving") == nil }
        for group in groups {
            let leds = group.sublayers ?? []
            guard let to = group.name.flatMap({ targets[$0] }), to.count == leds.count else {
                fade(group, to: 0, duration: duration / 2, delay: 0)
                continue
            }
            let row = rows.firstIndex(of: to[0].y) ?? 0
            // Each LED turns a quarter turn on the way, the way the sweep turns, so the strip's
            // flat cores stand upright as the row becomes the column.
            // A rotation turns the same way as increasing angles in the layer's coordinates, which
            // is the way the arc turns when its angle grows.
            let a = leds.first?.position ?? .zero, b = to[0]
            var sweep = atan2(b.y - pivot.y, b.x - pivot.x) - atan2(a.y - pivot.y, a.x - pivot.x)
            if sweep > .pi { sweep -= 2 * .pi } else if sweep < -.pi { sweep += 2 * .pi }
            let turn: CGFloat = sweep >= 0 ? .pi / 2 : -.pi / 2
            for (k, (led, p)) in zip(leds, to).enumerated() {
                let delay = Double(row) * 0.05 + Double(k) * 0.03 + jitter.next(0, 0.05)
                let length = duration * jitter.next(0.85, 1.15)
                let move = CAKeyframeAnimation(keyPath: "position")
                move.values = arc(from: led.position, to: p, around: pivot).map { NSValue(point: $0) }
                move.timingFunction = CAMediaTimingFunction(controlPoints: Float(jitter.next(0.35, 0.55)), 0,
                                                            Float(jitter.next(0.15, 0.3)), 1)
                move.duration = length
                move.beginTime = led.convertTime(CACurrentMediaTime(), from: nil) + delay
                move.fillMode = .backwards
                led.position = p
                led.add(move, forKey: "fly")
                let spin = CABasicAnimation(keyPath: "transform.rotation.z")
                spin.fromValue = 0
                spin.toValue = turn
                spin.timingFunction = move.timingFunction
                spin.duration = length
                spin.beginTime = move.beginTime
                spin.fillMode = .backwards
                led.setValue(turn, forKeyPath: "transform.rotation.z")
                led.add(spin, forKey: "spin")
                for sub in led.sublayers ?? [] {
                    let show = sub.name == "dot"
                    // The strip LED stays lit through most of the sweep and hands over to the
                    // status light in the last stretch, so the light is visible the whole way.
                    fade(sub, to: show ? 1 : 0, duration: length * (show ? 0.4 : 0.35),
                         delay: delay + length * (show ? 0.4 : 0.55))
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

    private static func pulse(_ l: CALayer, period: CFTimeInterval, low: Float, delay: CFTimeInterval) {
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = 1
        a.toValue = low
        a.duration = period / 2
        a.autoreverses = true
        a.repeatCount = .infinity
        a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        // Every pulse started at media time 0, plus its delay; the window may run the panel's
        // clock slower, so the start is converted into the layer's own time.
        a.beginTime = l.convertTime(delay, from: nil)
        l.add(a, forKey: "pulse")
    }

    private static func rank(_ s: ActivityItem.State) -> Int {
        switch s { case .waiting: return 0; case .failed: return 1; default: return 2 }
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
