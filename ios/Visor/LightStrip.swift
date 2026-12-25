import SwiftUI
import VisorCore

/// The lights across the top of the screen: each lit item gets one to three LEDs, beating on
/// the clock the Mac's notch and the SidePulse use (`LEDWave`), with their light falling below.
struct LightStrip: View {
    var items: [ActivityItem]
    @Environment(\.accessibilityReduceMotion) private var still

    private struct Light { var led: StateLook.LED; var color: Color; var core: Color; var group: Int }

    private var lights: [Light] {
        let lit = BoardSummary.urgent(items.filter { StateLook($0).led.isLit }).prefix(24)
        let each = lit.count <= 5 ? 3 : lit.count <= 9 ? 2 : 1
        return lit.enumerated().flatMap { n, item in
            let look = StateLook(item)
            let c = item.color.flatMap(HexColor.init).map { Euclid.P3($0.red, $0.green, $0.blue) } ?? look.ledTone.led
            func mix(_ v: Double) -> Double { 0.7 + 0.3 * v }
            let core = Color(.displayP3, red: mix(c.red), green: mix(c.green), blue: mix(c.blue))
            return (0..<each).map { _ in Light(led: look.led, color: Color(c), core: core, group: n) }
        }
    }

    var body: some View {
        let lights = self.lights
        TimelineView(.animation(minimumInterval: 1 / 60, paused: still || lights.isEmpty)) { time in
            Canvas { ctx, size in
                draw(lights, in: &ctx, size: size, t: time.date.timeIntervalSinceReferenceDate)
            }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private func draw(_ lights: [Light], in ctx: inout GraphicsContext, size: CGSize, t: Double) {
        guard let last = lights.last else { return }
        let groups = last.group + 1
        let gap: CGFloat = 10, between: CGFloat = 4
        let gaps = CGFloat(groups - 1) * gap + CGFloat(lights.count - groups) * between
        let w = min(26, (size.width - 48 - gaps) / CGFloat(lights.count))
        var x = (size.width - (w * CGFloat(lights.count) + gaps)) / 2
        for (n, l) in lights.enumerated() {
            let slot = Double(x + w / 2 - size.width / 2) / 18
            let level = LEDWave.level(l.led, slot: slot, t: t, motion: still ? .still : .full)
            let mid = CGPoint(x: x + w / 2, y: 0)
            var glow = ctx
            glow.blendMode = .plusLighter
            glow.translateBy(x: mid.x, y: 2)
            glow.scaleBy(x: 1, y: 1.5)
            let r = w * 1.4 + 22
            glow.fill(Path(ellipseIn: CGRect(x: -r, y: -r, width: 2 * r, height: 2 * r)), with: .radialGradient(
                Gradient(stops: [.init(color: l.color.opacity(0.5 * level), location: 0), .init(color: l.color.opacity(0.16 * level), location: 0.4),
                                 .init(color: l.color.opacity(0), location: 1)]), center: .zero, startRadius: 0, endRadius: r))
            var bar = ctx
            bar.addFilter(.colorMultiply(Color(white: StateLook.shade(level))))
            bar.fill(Path(roundedRect: CGRect(x: x, y: 0, width: w, height: 4), cornerRadius: 2), with: .color(level > 0.5 ? l.core : l.color))
            x += w + (n + 1 < lights.count && lights[n + 1].group != l.group ? gap : between)
        }
    }
}

/// A row's three lights, beating in step with the strip.
struct RowLights: View {
    var item: ActivityItem
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        let look = StateLook(item)
        let lit = look.led.isLit
        let color = lit ? Color(hex: item.color) ?? Color(look.ledTone.led) : Color(look.rowTone.led)
        TimelineView(.animation(minimumInterval: 1 / 30, paused: still || !lit)) { time in
            let t = time.date.timeIntervalSinceReferenceDate
            VStack(spacing: 3) {
                ForEach(0..<3, id: \.self) { n in
                    let level = lit ? LEDWave.level(look.led, slot: Double(n), t: t, motion: still ? .still : .full) : 0
                    Capsule().fill(color).colorMultiply(Color(white: lit ? StateLook.shade(level) : 0.6))
                        .shadow(color: color.opacity(0.7 * level), radius: 5)
                }
            }
        }
        .frame(width: 4, height: 42)
        .accessibilityHidden(true)
    }
}
