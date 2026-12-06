import AppKit
import VisorCore

/// Images for items' `icon` URLs, fetched once per URL and kept for the life of the app. An SVG
/// becomes a template image, so it draws in the tint of the view that shows it.
final class IconCache {
    static let shared = IconCache()

    private var images: [String: NSImage] = [:]
    private var failed: Set<String> = []
    private var waiting: [String: [(NSImage) -> Void]] = [:]

    /// The image for `url` if it has loaded; otherwise starts the fetch and calls `done` on the
    /// main queue when it arrives. A URL that failed once isn't fetched again.
    func image(for url: String, done: @escaping (NSImage) -> Void) -> NSImage? {
        if let img = images[url] { return img }
        if failed.contains(url) { return nil }
        if waiting[url] != nil { waiting[url]?.append(done); return nil }
        guard let u = URL(string: url) else { failed.insert(url); return nil }
        waiting[url] = [done]
        URLSession.shared.dataTask(with: u) { data, response, _ in
            let ok = (response as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } ?? true
            let img = ok ? data.flatMap(Self.decode) : nil
            DispatchQueue.main.async {
                let callbacks = self.waiting.removeValue(forKey: url) ?? []
                guard let img else { self.failed.insert(url); return }
                self.images[url] = img
                callbacks.forEach { $0(img) }
            }
        }.resume()
        return nil
    }

    static func decode(_ data: Data) -> NSImage? {
        guard let img = NSImage(data: data) else { return nil }
        img.isTemplate = isSVG(data)
        return img
    }

    static func isSVG(_ data: Data) -> Bool {
        guard let head = String(data: data.prefix(512), encoding: .utf8) else { return false }
        return head.contains("<svg")
    }
}

/// An item's icon in its row: an app icon as a rounded square, or a line symbol in the row's
/// text color. An item with no icon, or one that fails to load, shows its agent's mark when its
/// source names one, and otherwise a placeholder: the first letter of its project, or else its
/// title, in a line-drawn rounded square.
final class ItemIconView: NSImageView {
    static let side: CGFloat = 22

    init(item: ActivityItem) {
        super.init(frame: .zero)
        imageScaling = .scaleProportionallyUpOrDown
        contentTintColor = item.state == .idle ? Palette.dim : Palette.text
        wantsLayer = true
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        let placeholder = AgentMark.match(item.source)?.image(side: Self.side) ?? Self.placeholder(for: item)
        guard let url = item.icon else { show(placeholder); return }
        if let img = IconCache.shared.image(for: url, done: { [weak self] in self?.show($0) }) { show(img); return }
        // Still loading, or it failed: the placeholder shows unless the image arrives first.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            if let self, self.image == nil { self.show(placeholder) }
        }
    }

    /// The letter an item's placeholder shows: the first letter or digit of its project, or of its
    /// title when it has no project.
    static func initial(of item: ActivityItem) -> String {
        let name = item.project.flatMap { $0.isEmpty ? nil : $0 } ?? item.title
        return name.first(where: { $0.isLetter || $0.isNumber }).map { String($0).uppercased() } ?? ""
    }

    private static var placeholders: [String: NSImage] = [:]

    /// A template image, so it takes the row's tint like the board's line symbols: their rounded
    /// square at their stroke weight, 16 units in 192, with the item's initial inside.
    static func placeholder(for item: ActivityItem) -> NSImage {
        let letter = initial(of: item)
        if let img = placeholders[letter] { return img }
        let img = NSImage(size: NSSize(width: side, height: side), flipped: false) { r in
            let unit = r.width / 192
            let frame = r.insetBy(dx: 24 * unit, dy: 24 * unit)
            let path = NSBezierPath(roundedRect: frame, xRadius: 36 * unit, yRadius: 36 * unit)
            path.lineWidth = 16 * unit
            NSColor.black.setStroke()
            path.stroke()
            let base = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
            let font = base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: 10.5) } ?? base
            let text = NSAttributedString(string: letter, attributes: [.font: font, .foregroundColor: NSColor.black])
            let size = text.size()
            // The capitals centered: the baseline sits half the cap height below the middle, and
            // `draw(at:)` takes the line's bottom, a descender below the baseline.
            text.draw(at: NSPoint(x: frame.midX - size.width / 2, y: frame.midY - font.capHeight / 2 + font.descender))
            return true
        }
        img.isTemplate = true
        placeholders[letter] = img
        return img
    }

    required init?(coder: NSCoder) { fatalError() }

    private func show(_ img: NSImage) {
        image = img
        // App icons get the squircle's 26% corner; symbols draw on the panel without a frame.
        layer?.cornerRadius = img.isTemplate ? 0 : Self.side * 0.26
    }
}
