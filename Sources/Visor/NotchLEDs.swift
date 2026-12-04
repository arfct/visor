import AppKit
import VisorCore

/// Activity as LEDs on the notch's rim: one per item that is running, waiting, or failed,
/// placed along a U around the notch's sides and bottom, the most urgent at the bottom center.
enum NotchLEDs {
    /// Width of the band around the notch the LEDs sit in.
    static let rim: CGFloat = 8
    static let diameter: CGFloat = 5
    static let spacing: CGFloat = 10

    static func shown(_ items: [ActivityItem]) -> [ActivityItem] {
        items.filter { [.waiting, .running, .failed].contains($0.state) }
    }

    /// Points along the rim's centerline for `count` LEDs, filled from the bottom center outward.
    /// `notch` is in the view's flipped coordinates.
    static func positions(count: Int, notch: CGRect) -> [CGPoint] {
        let c = rim / 2
        let top: CGFloat = 5
        let pts = [
            CGPoint(x: notch.minX - c, y: top),
            CGPoint(x: notch.minX - c, y: notch.maxY - 3),
            CGPoint(x: notch.minX + 3, y: notch.maxY + c),
            CGPoint(x: notch.maxX - 3, y: notch.maxY + c),
            CGPoint(x: notch.maxX + c, y: notch.maxY - 3),
            CGPoint(x: notch.maxX + c, y: top),
        ]
        var lengths: [CGFloat] = []
        for i in 1..<pts.count { lengths.append(hypot(pts[i].x - pts[i - 1].x, pts[i].y - pts[i - 1].y)) }
        let total = lengths.reduce(0, +)
        func point(at s: CGFloat) -> CGPoint {
            var s = max(0, min(total, s))
            for (i, l) in lengths.enumerated() {
                if s <= l || i == lengths.count - 1 {
                    let t = l > 0 ? s / l : 0
                    return CGPoint(x: pts[i].x + (pts[i + 1].x - pts[i].x) * t, y: pts[i].y + (pts[i + 1].y - pts[i].y) * t)
                }
                s -= l
            }
            return pts[0]
        }
        let capacity = Int(total / spacing)
        let n = min(count, capacity)
        // A symmetric row of n slots centered on the bottom edge; the first items take the middle slots.
        let slots = (0..<n).map { (CGFloat($0) - CGFloat(n - 1) / 2) * spacing }
            .sorted { abs($0) != abs($1) ? abs($0) < abs($1) : $0 < $1 }
        return slots.map { point(at: total / 2 + $0) }
    }

    /// Replaces `layer`'s LEDs with one per item.
    static func render(_ items: [ActivityItem], notch: CGRect, into layer: CALayer) {
        layer.sublayers?.forEach { $0.removeFromSuperlayer() }
        let order = shown(items).sorted { rank($0.state) < rank($1.state) }
        for (i, (item, p)) in zip(order, positions(count: order.count, notch: notch)).enumerated() {
            let led = CALayer()
            let color = Palette.color(item.state).cgColor
            led.bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
            led.position = p
            led.cornerRadius = diameter / 2
            led.backgroundColor = color
            led.shadowColor = color
            led.shadowOpacity = 1
            led.shadowRadius = 3
            led.shadowOffset = .zero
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
