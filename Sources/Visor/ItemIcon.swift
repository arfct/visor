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
/// text color. Empty, but still holding its place, until the image loads or when there is none.
final class ItemIconView: NSImageView {
    static let side: CGFloat = 22

    init(item: ActivityItem) {
        super.init(frame: .zero)
        imageScaling = .scaleProportionallyUpOrDown
        contentTintColor = item.state == .idle ? Palette.dim : Palette.text
        wantsLayer = true
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        guard let url = item.icon else { return }
        if let img = IconCache.shared.image(for: url, done: { [weak self] in self?.show($0) }) { show(img) }
    }

    required init?(coder: NSCoder) { fatalError() }

    private func show(_ img: NSImage) {
        image = img
        // App icons get the squircle's 26% corner; symbols draw on the panel without a frame.
        layer?.cornerRadius = img.isTemplate ? 0 : Self.side * 0.26
    }
}
