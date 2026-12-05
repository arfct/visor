import AppKit
import VisorCore

/// Activity as LEDs under the notch. The black extends one point (two Retina pixels) below the
/// notch. Each running, waiting, or failed item lights that strip: a near-white core right under
/// the notch's edge, its color bleeding sideways along the strip and down the screen in a diffuse
/// glow. The most urgent sit at the center.
enum NotchLEDs {
    /// How far the black extends below the notch: the strip the LEDs are drawn in.
    static let rim: CGFloat = 1
    /// Spacing between LED centers, and how far each one's color bleeds along the strip.
    static let segment: CGFloat = 14
    static let gap: CGFloat = 2
    /// Width of the near-white core, and its brightness relative to SDR white.
    static let core: CGFloat = 1.5
    static let coreBrightness: CGFloat = 2.5
    /// The glow's reach below the strip, and past each end of its segment.
    static let glowDepth: CGFloat = 16
    static let glowSpread: CGFloat = 10
    /// The radius of the notch's bottom corners; segments stay on the flat part between them.
    static let corner: CGFloat = 9

    static func shown(_ items: [ActivityItem]) -> [ActivityItem] {
        items.filter { [.waiting, .running, .failed].contains($0.state) }
    }

    /// Segment centers for `count` LEDs along the strip below `notch` (the view's flipped
    /// coordinates), filled from the center outward, as many as fit between the corners.
    static func positions(count: Int, notch: CGRect) -> [CGPoint] {
        let flat = notch.width - 2 * corner
        let pitch = segment
        let n = min(count, max(0, Int((flat + gap) / pitch)))
        let y = notch.maxY + rim / 2
        let slots = (0..<n).map { (CGFloat($0) - CGFloat(n - 1) / 2) * pitch }
            .sorted { abs($0) != abs($1) ? abs($0) < abs($1) : $0 < $1 }
        return slots.map { CGPoint(x: notch.midX + $0, y: y) }
    }

    /// Replaces `layer`'s LEDs with one per item.
    static func render(_ items: [ActivityItem], notch: CGRect, into layer: CALayer) {
        layer.sublayers?.forEach { $0.removeFromSuperlayer() }
        let order = shown(items).sorted { rank($0.state) < rank($1.state) }
        for (i, (item, p)) in zip(order, positions(count: order.count, notch: notch)).enumerated() {
            let color = Palette.led(item)
            let led = CALayer()
            // The glow: a half ellipse of the LED's color, fading out below the strip.
            let glow = CAGradientLayer()
            glow.type = .radial
            glow.frame = CGRect(x: p.x - segment / 2 - glowSpread, y: notch.maxY + rim,
                                width: segment + 2 * glowSpread, height: glowDepth)
            let fade: [(CGFloat, CGFloat)] = [(0, 0.6), (0.25, 0.32), (0.55, 0.12), (1, 0)]
            glow.colors = fade.map { color.withAlphaComponent($0.1).cgColor }
            glow.locations = fade.map { NSNumber(value: Double($0.0)) }
            glow.startPoint = CGPoint(x: 0.5, y: 0)
            glow.endPoint = CGPoint(x: 1, y: 1)
            led.addSublayer(glow)
            // The strip: the core, then the color fading out to each side.
            let lamp = CAGradientLayer()
            let w = segment + gap
            lamp.frame = CGRect(x: p.x - w / 2, y: notch.maxY, width: w, height: rim)
            let c = core / 2 / w
            let strip: [(CGFloat, NSColor)] = [(0, color.withAlphaComponent(0)), (0.18, color.withAlphaComponent(0.45)),
                                               (0.5 - c * 3, color), (0.5 + c * 3, color),
                                               (0.82, color.withAlphaComponent(0.45)), (1, color.withAlphaComponent(0))]
            lamp.colors = strip.map { $0.1.cgColor }
            lamp.locations = strip.map { NSNumber(value: Double($0.0)) }
            lamp.startPoint = CGPoint(x: 0, y: 0.5)
            lamp.endPoint = CGPoint(x: 1, y: 0.5)
            led.addSublayer(lamp)
            // The core is its own layer, because a gradient's colors are clamped to SDR.
            let hot = CALayer()
            hot.frame = CGRect(x: p.x - core / 2, y: notch.maxY, width: core, height: rim)
            hot.backgroundColor = Palette.ledCore(color, brightness: coreBrightness)
            led.addSublayer(hot)
            switch item.state {
            case .running: pulse(led, period: 1.8, low: 0.3, phase: Double(i) * 0.23)
            case .waiting: pulse(led, period: 0.9, low: 0.15, phase: 0)
            default: break
            }
            layer.addSublayer(led)
        }
    }

    private static func pulse(_ l: CALayer, period: CFTimeInterval, low: Float, phase: CFTimeInterval) {
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = 1
        a.toValue = low
        a.duration = period / 2
        a.autoreverses = true
        a.repeatCount = .infinity
        a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        a.timeOffset = phase
        l.add(a, forKey: "pulse")
    }

    private static func rank(_ s: ActivityItem.State) -> Int {
        switch s { case .waiting: return 0; case .failed: return 1; default: return 2 }
    }
}
