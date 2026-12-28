import AppKit
import VisorCore

/// The picture on a standard notification: the chat's icon, as its row draws it, on a dark tile
/// lit in the state's colour, with the state's symbol in a badge at the bottom right. macOS shows
/// it about 40 points wide beside the words, and large when the notification is expanded, so the
/// badge is a large part of it.
enum NoticeArt {
    static let side: CGFloat = 512
    /// How long a notification waits for an icon that is still loading.
    static let patience: TimeInterval = 2

    /// Calls `done` once, on the main thread: at once when the icon is loaded or there is none to
    /// load, else when it arrives or `patience` runs out, with the row's fallback in its place.
    static func image(for n: ChatNotice, projectIcon: ActivityIcon?, done: @escaping (CGImage?) -> Void) {
        let item = n.item
        guard let icon = ItemIconView.icon(for: item, projectIcon: projectIcon) else {
            done(draw(n, icon: ItemIconView.fallback(for: item, side: side), framed: false))
            return
        }
        var finished = false
        func finish(_ loaded: IconCache.Loaded?) {
            guard !finished else { return }
            finished = true
            guard let loaded else { done(draw(n, icon: ItemIconView.fallback(for: item, side: side), framed: false)); return }
            let look = NSAppearance(named: .darkAqua)!.drawing { IconLook.image(loaded, icon: icon, item: item) }
            done(draw(n, icon: look.image, framed: look.corner))
        }
        if let loaded = IconCache.shared.image(for: icon.url, done: { finish($0) }) { finish(loaded); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + patience) { finish(nil) }
    }

    /// `framed`: an app icon, drawn larger and with its corners.
    private static func draw(_ n: ChatNotice, icon: NSImage?, framed: Bool) -> CGImage? {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(side), pixelsHigh: Int(side), bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = ctx
        ctx.imageInterpolation = .high
        let look = n.look, hue = look.tone.swatch.hue
        NSAppearance(named: .darkAqua)!.drawing {
            let r = NSRect(x: 0, y: 0, width: side, height: side)
            // Lit from the badge's corner.
            NSGradient(colors: [Palette.euclid(hue, 700), Palette.euclid(hue, 900), Palette.euclid(.neutral, 950)],
                       atLocations: [0, 0.55, 1], colorSpace: .deviceRGB)?
                .draw(fromCenter: NSPoint(x: side * 0.8, y: side * 0.2), radius: 0,
                      toCenter: NSPoint(x: side * 0.8, y: side * 0.2), radius: side * 1.15,
                      options: [.drawsAfterEndingLocation])
            let w = side * (framed ? 0.74 : 0.66)
            let box = NSRect(x: side * 0.07, y: side * 0.93 - w, width: w, height: w)
            if let icon, icon.size.width > 0, icon.size.height > 0 {
                let k = min(w / icon.size.width, w / icon.size.height)
                let size = NSSize(width: icon.size.width * k, height: icon.size.height * k)
                let to = NSRect(x: box.midX - size.width / 2, y: box.midY - size.height / 2, width: size.width, height: size.height)
                NSGraphicsContext.saveGraphicsState()
                if framed { NSBezierPath(roundedRect: to, xRadius: w * 0.26, yRadius: w * 0.26).addClip() }
                icon.draw(in: to)
                NSGraphicsContext.restoreGraphicsState()
            }
            let d = side * 0.46
            let badge = NSRect(x: r.maxX - d - side * 0.05, y: side * 0.05, width: d, height: d)
            // A dark ring keeps the badge apart from the icon it overlaps.
            Palette.euclid(.neutral, 950).setFill()
            NSBezierPath(ovalIn: badge.insetBy(dx: -side * 0.03, dy: -side * 0.03)).fill()
            Palette.tone(look.tone).setFill()
            NSBezierPath(ovalIn: badge).fill()
            let config = NSImage.SymbolConfiguration(pointSize: d * 0.5, weight: .bold)
            if let s = NSImage(systemSymbolName: look.symbol, accessibilityDescription: nil)?.withSymbolConfiguration(config) {
                let k = min(1, d * 0.6 / max(s.size.width, s.size.height))
                let size = NSSize(width: s.size.width * k, height: s.size.height * k)
                IconLook.tinted(s, Palette.euclid(.neutral, 950))
                    .draw(in: NSRect(x: badge.midX - size.width / 2, y: badge.midY - size.height / 2, width: size.width, height: size.height))
            }
        }
        return rep.cgImage
    }

    /// A PNG in the temporary folder; macOS moves it into its own store when the notification is made.
    static func write(_ image: CGImage) -> URL? {
        guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("visor-notice-\(UUID().uuidString).png")
        return (try? png.write(to: url)) == nil ? nil : url
    }
}

private extension NSAppearance {
    /// Runs `body` with this as the drawing appearance and returns what it makes.
    func drawing<T>(_ body: () -> T) -> T {
        var out: T!
        performAsCurrentDrawingAppearance { out = body() }
        return out
    }
}
