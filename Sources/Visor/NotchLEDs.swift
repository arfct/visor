import AppKit
import VisorCore

/// Activity as LEDs under the notch. The black extends one point (two Retina pixels) below the
/// notch. Each running, waiting, or failed item lights three LEDs in that strip; each LED is a
/// near-white core right under the notch's edge, its color bleeding sideways along the strip and
/// down the screen in a diffuse glow. The three pulse in a cascade. The most urgent sit at the
/// center. When the panel opens, the LEDs fly down to the item's status lights in the list.
enum NotchLEDs {
    /// How far the black extends below the notch: the strip the LEDs are drawn in.
    static let rim: CGFloat = 1
    /// LEDs per item, the spacing between them, and the spacing between items.
    static let perItem = 3
    static let spacing: CGFloat = 6
    static let pitch: CGFloat = 28
    /// How far each LED's color bleeds along the strip.
    static let bleed: CGFloat = 14
    /// Width of the near-white core, and its brightness relative to SDR white.
    static let core: CGFloat = 3
    /// `-LEDBrightness <n>` at launch overrides it, for tuning on an EDR display.
    static var coreBrightness: CGFloat {
        let v = UserDefaults.standard.double(forKey: "LEDBrightness")
        return v > 0 ? CGFloat(v) : 2.5
    }
    /// The glow's reach below the strip, and its width.
    static let glowDepth: CGFloat = 16
    static let glowWidth: CGFloat = 28
    /// The radius of the notch's bottom corners; LEDs stay on the flat part between them.
    static let corner: CGFloat = 9
    /// Diameter of a status light in the list.
    static let statusDot: CGFloat = 3.5

    static func shown(_ items: [ActivityItem]) -> [ActivityItem] {
        items.filter { [.waiting, .running, .failed].contains($0.state) }
    }

    /// Group centers for `count` items along the strip below `notch` (the view's flipped
    /// coordinates), filled from the center outward, as many as fit between the corners.
    static func positions(count: Int, notch: CGRect) -> [CGPoint] {
        let flat = notch.width - 2 * corner
        let group = CGFloat(perItem - 1) * spacing + bleed
        let n = min(count, max(0, Int((flat - group) / pitch) + 1))
        let y = notch.maxY + rim / 2
        let slots = (0..<n).map { (CGFloat($0) - CGFloat(n - 1) / 2) * pitch }
            .sorted { abs($0) != abs($1) ? abs($0) < abs($1) : $0 < $1 }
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
        let order = shown(items).sorted { rank($0.state) < rank($1.state) }
        let points = positions(count: order.count, notch: notch)
        var old: [String: CALayer] = [:]
        for g in layer.sublayers ?? [] where g.value(forKey: "leaving") == nil {
            if let id = g.name { old[id] = g }
        }
        var arrivals = 0
        for (i, (item, p)) in zip(order, points).enumerated() {
            let look = "\(item.state.rawValue) \(item.color ?? "")"
            let targets = offsets().map { CGPoint(x: p.x + $0, y: p.y) }
            if let group = old.removeValue(forKey: item.id), group.value(forKey: "look") as? String == look {
                group.frame = layer.bounds
                for (led, to) in zip(group.sublayers ?? [], targets) where led.position != to {
                    if animated { slide(led, to: to, delay: 0) } else { led.position = to }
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
                cascade(led, state: item.state, item: i, led: k)
                group.addSublayer(led)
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
        // The glow: a half ellipse of the LED's color, fading out below the strip.
        let glow = CAGradientLayer()
        glow.name = "glow"
        glow.type = .radial
        glow.anchorPoint = CGPoint(x: 0.5, y: 0)
        glow.frame = CGRect(x: 0, y: rim, width: w, height: glowDepth)
        let fade: [(CGFloat, CGFloat)] = [(0, 0.5), (0.25, 0.26), (0.55, 0.09), (1, 0)]
        glow.colors = fade.map { color.withAlphaComponent($0.1).cgColor }
        glow.locations = fade.map { NSNumber(value: Double($0.0)) }
        glow.startPoint = CGPoint(x: 0.5, y: 0)
        glow.endPoint = CGPoint(x: 1, y: 1)
        // The strip is two pixel rows on a Retina display. The lower row carries the LED: the
        // color fading out to each side of the core. The upper row, against the notch, is only
        // the color bleeding up from it: dimmer and spread wider.
        let half = rim / 2
        let lamp = CAGradientLayer()
        lamp.name = "lamp"
        lamp.frame = CGRect(x: w / 2 - bleed / 2, y: half, width: bleed, height: half)
        let strip: [(CGFloat, CGFloat)] = [(0, 0), (0.3, 0.5), (0.5, 1), (0.7, 0.5), (1, 0)]
        lamp.colors = strip.map { color.withAlphaComponent($0.1).cgColor }
        lamp.locations = strip.map { NSNumber(value: Double($0.0)) }
        lamp.startPoint = CGPoint(x: 0, y: 0.5)
        lamp.endPoint = CGPoint(x: 1, y: 0.5)
        let spill = CAGradientLayer()
        spill.name = "spill"
        spill.frame = CGRect(x: w / 2 - bleed * 0.65, y: 0, width: bleed * 1.3, height: half)
        let soft: [(CGFloat, CGFloat)] = [(0, 0), (0.25, 0.15), (0.5, 0.45), (0.75, 0.15), (1, 0)]
        spill.colors = soft.map { color.withAlphaComponent($0.1).cgColor }
        spill.locations = soft.map { NSNumber(value: Double($0.0)) }
        spill.startPoint = CGPoint(x: 0, y: 0.5)
        spill.endPoint = CGPoint(x: 1, y: 0.5)
        // The core is its own layer, because a gradient's colors are clamped to SDR. It sits on
        // the lower row, so the brightest point is the strip's bottom edge.
        let hot = CALayer()
        hot.name = "core"
        hot.frame = CGRect(x: w / 2 - core / 2, y: half, width: core, height: half)
        hot.backgroundColor = Palette.ledCore(color, brightness: coreBrightness)
        // EDR applies per layer, not to sublayers, so the core asks for it itself.
        if #available(macOS 26.0, *) {
            hot.preferredDynamicRange = .high
        } else {
            hot.wantsExtendedDynamicRangeContent = true
        }
        let dot = statusLight(color)
        dot.position = CGPoint(x: w / 2, y: rim / 2)
        dot.opacity = 0
        for l in [glow, spill, lamp, hot, dot] { led.addSublayer(l) }
        return led
    }

    /// A status light in the list: a small round LED with a soft glow.
    static func statusLight(_ color: NSColor) -> CALayer {
        let dot = CALayer()
        dot.name = "dot"
        dot.bounds = CGRect(x: 0, y: 0, width: statusDot, height: statusDot)
        dot.cornerRadius = statusDot / 2
        dot.backgroundColor = color.cgColor
        dot.shadowColor = color.cgColor
        dot.shadowOpacity = 0.9
        dot.shadowRadius = 2.5
        dot.shadowOffset = .zero
        return dot
    }

    /// The cascade: the three LEDs pulse in turn, left to right.
    static func cascade(_ l: CALayer, state: ActivityItem.State, item i: Int, led k: Int) {
        switch state {
        case .running: pulse(l, period: 1.8, low: 0.25, phase: Double(i) * 0.23 - Double(k) * 0.22)
        case .waiting: pulse(l, period: 0.9, low: 0.1, phase: -Double(k) * 0.12)
        default: break
        }
    }

    /// Moves each item's LEDs to `targets` (the item's status lights, in the layer's coordinates),
    /// turning each from a strip LED into a status light on the way. Items without targets fade.
    static func fly(_ layer: CALayer, to targets: [String: [CGPoint]], duration: CFTimeInterval,
                    completion: @escaping () -> Void) {
        CATransaction.begin()
        CATransaction.setCompletionBlock(completion)
        // The rows land top to bottom: each row's three leave in turn once the row above has left.
        let rows = Set(targets.values.compactMap(\.first?.y)).sorted()
        let groups = (layer.sublayers ?? []).filter { $0.value(forKey: "leaving") == nil }
        for group in groups {
            let leds = group.sublayers ?? []
            guard let to = group.name.flatMap({ targets[$0] }), to.count == leds.count else {
                fade(group, to: 0, duration: duration / 2, delay: 0)
                continue
            }
            for (k, (led, p)) in zip(leds, to).enumerated() {
                let row = rows.firstIndex(of: to[0].y) ?? 0
                let delay = Double(row) * 0.07 + Double(k) * 0.035
                let move = CASpringAnimation(keyPath: "position")
                move.fromValue = NSValue(point: led.position)
                move.toValue = NSValue(point: p)
                move.damping = 16
                move.stiffness = 170
                move.mass = 1
                move.duration = duration
                move.beginTime = led.convertTime(CACurrentMediaTime(), from: nil) + delay
                move.fillMode = .backwards
                led.position = p
                led.add(move, forKey: "fly")
                for sub in led.sublayers ?? [] {
                    let show = sub.name == "dot"
                    fade(sub, to: show ? 1 : 0, duration: duration * (show ? 0.5 : 0.35), delay: delay)
                }
            }
        }
        CATransaction.commit()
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

    private static func pulse(_ l: CALayer, period: CFTimeInterval, low: Float, phase: CFTimeInterval) {
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = 1
        a.toValue = low
        a.duration = period / 2
        a.autoreverses = true
        a.repeatCount = .infinity
        a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        // Negative phases wrap so every LED starts mid-cycle rather than late.
        a.timeOffset = phase < 0 ? period + phase : phase
        l.add(a, forKey: "pulse")
    }

    private static func rank(_ s: ActivityItem.State) -> Int {
        switch s { case .waiting: return 0; case .failed: return 1; default: return 2 }
    }
}
