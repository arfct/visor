import AppKit
import VisorCore

/// Images for icon URLs, fetched once per URL and kept for the life of the app. Each records
/// whether its bytes were SVG or raster, for icons that don't say whether they are templates.
final class IconCache {
    static let shared = IconCache()

    struct Loaded { let image: NSImage; let isSVG: Bool; let isRaster: Bool }

    private var images: [String: Loaded] = [:]
    private var failed: Set<String> = []
    private var waiting: [String: [(Loaded) -> Void]] = [:]

    /// The image for `url` if it has loaded; otherwise starts the fetch and calls `done` on the
    /// main queue when it arrives. A URL that failed once isn't fetched again.
    func image(for url: String, done: @escaping (Loaded) -> Void) -> Loaded? {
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

    static func decode(_ data: Data) -> Loaded? {
        guard let img = NSImage(data: data) else { return nil }
        let svg = isSVG(data)
        return Loaded(image: img, isSVG: svg, isRaster: !svg && !isPDF(data))
    }

    static func isSVG(_ data: Data) -> Bool {
        guard let head = String(data: data.prefix(512), encoding: .utf8) else { return false }
        return head.contains("<svg")
    }

    static func isPDF(_ data: Data) -> Bool { data.starts(with: Array("%PDF".utf8)) }
}

/// How an icon draws (protocol 2.1, `icon`): a template is a mask filled with the tint of
/// `ActivityIcon.tint(for:)`; a real image draws as-is, with app-icon corners when it is raster.
enum IconLook {
    static func image(_ loaded: IconCache.Loaded, icon: ActivityIcon, item: ActivityItem?) -> (image: NSImage, corner: Bool) {
        if icon.isTemplate(sniffedSVG: loaded.isSVG) {
            return (tinted(loaded.image, tintColor(icon.tint(for: item), item: item)), false)
        }
        let img = loaded.image.copy() as! NSImage
        img.isTemplate = false
        return (img, loaded.isRaster)
    }

    static func tintColor(_ t: ActivityIcon.Tint, item: ActivityItem?) -> NSColor {
        switch t {
        case .hex(let h):
            let c = HexColor(h)!
            return NSColor(displayP3Red: c.red, green: c.green, blue: c.blue, alpha: c.alpha)
        case .state(let s): return Palette.color(s)
        case .text: return item?.state == .idle ? Palette.dim : Palette.text
        }
    }

    /// The image's alpha filled with `color`, so PNG and PDF templates tint like SVG ones.
    static func tinted(_ src: NSImage, _ color: NSColor) -> NSImage {
        let out = NSImage(size: src.size, flipped: false) { r in
            src.draw(in: r)
            color.set()
            r.fill(using: .sourceAtop)
            return true
        }
        out.isTemplate = false
        return out
    }
}

/// An item's icon in its row, or a directory icon (a project's icon or symbol, a person's
/// avatar) shown for an item. Empty, but still holding its place, until the image loads or
/// when there is none.
final class ItemIconView: NSImageView {
    static let side: CGFloat = 22
    private let item: ActivityItem?
    private let icon: ActivityIcon?

    convenience init(item: ActivityItem) { self.init(icon: item.icon, item: item) }

    init(icon: ActivityIcon?, item: ActivityItem?) {
        self.item = item; self.icon = icon
        super.init(frame: .zero)
        imageScaling = .scaleProportionallyUpOrDown
        wantsLayer = true
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        guard let icon else { return }
        if let img = IconCache.shared.image(for: icon.url, done: { [weak self] in self?.show($0) }) { show(img) }
    }

    required init?(coder: NSCoder) { fatalError() }

    private func show(_ loaded: IconCache.Loaded) {
        guard let icon else { return }
        let look = IconLook.image(loaded, icon: icon, item: item)
        image = look.image
        // App icons get the squircle's 26% corner; templates and vector art draw without a frame.
        layer?.cornerRadius = look.corner ? Self.side * 0.26 : 0
    }
}
