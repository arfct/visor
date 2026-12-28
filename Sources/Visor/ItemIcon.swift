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
/// avatar) shown for an item. An item with no icon, or one that fails to load, shows its
/// agent's mark when its source names one, and otherwise a placeholder: the first letter of its
/// project, or else its title, in a line-drawn rounded square. A directory icon with no image
/// stays empty, still holding its place.
final class ItemIconView: NSImageView {
    static let side: CGFloat = 32
    private let item: ActivityItem?
    private let icon: ActivityIcon?

    /// An item's row icon: its own icon; else its agent's mark; else its project's icon from the
    /// directory (`projectIcon`); else its title's emoji; else the letter placeholder.
    convenience init(item: ActivityItem, projectIcon: ActivityIcon? = nil) {
        self.init(icon: Self.icon(for: item, projectIcon: projectIcon), item: item)
    }

    /// The icon to load for an item: its own, else its project's when no agent's mark stands in.
    static func icon(for item: ActivityItem, projectIcon: ActivityIcon?) -> ActivityIcon? {
        item.icon ?? (AgentMark.match(item.source) == nil ? projectIcon : nil)
    }

    /// What an item with no loaded icon shows, tinted: its agent's mark, its title's emoji, or its letter.
    static func fallback(for item: ActivityItem, side: CGFloat = ItemIconView.side) -> NSImage? {
        (AgentMark.match(item.source)?.image(side: side) ?? emojiImage(for: item) ?? placeholder(for: item))
            .map { IconLook.tinted($0, IconLook.tintColor(.text, item: item)) }
    }

    init(icon: ActivityIcon?, item: ActivityItem?) {
        self.item = item; self.icon = icon
        super.init(frame: .zero)
        imageScaling = .scaleProportionallyUpOrDown
        wantsLayer = true
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        let placeholder = item.flatMap { Self.fallback(for: $0) }
        guard let icon else { if let placeholder { show(placeholder) }; return }
        if let img = IconCache.shared.image(for: icon.url, done: { [weak self] in self?.show($0) }) { show(img); return }
        guard let placeholder else { return }
        // Still loading, or it failed: the placeholder shows unless the image arrives first.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            if let self, self.image == nil { self.show(placeholder) }
        }
    }

    /// The letter an item's placeholder shows: the first letter or digit of its project, or of its
    /// title when it has no project.
    static func initial(of item: ActivityItem) -> String {
        // A private item's title stays hidden, so its letter is the private title's.
        let name = item.project.flatMap { $0.isEmpty ? nil : $0 } ?? (item.isPrivate ? RowText.privateTitle : item.title)
        return name.first(where: { $0.isLetter || $0.isNumber }).map { String($0).uppercased() } ?? ""
    }

    private static var placeholders: [String: NSImage] = [:]

    /// The emoji an item's row draws as its icon: its title's leading emoji (`RowText.prefixEmoji`)
    /// when it has no icon, agent mark or project icon, and its title is shown. The row's title drops it.
    static func emoji(for item: ActivityItem, revealed: Bool = false, projectIcon: ActivityIcon? = nil) -> String? {
        guard item.icon == nil, projectIcon == nil, AgentMark.match(item.source) == nil, !item.isPrivate || revealed else { return nil }
        return RowText.prefixEmoji(item.title)?.emoji
    }

    /// An item's leading emoji drawn in Noto Emoji (`Fonts.emoji`), monochrome, as a template
    /// image, so it takes the row's tint like the letter placeholder does.
    static func emojiImage(for item: ActivityItem) -> NSImage? {
        guard let e = emoji(for: item) else { return nil }
        if let img = placeholders["emoji:" + e] { return img }
        let font = Fonts.emoji(size: 22)
        let text = NSAttributedString(string: e, attributes: [.font: font, .foregroundColor: NSColor.black])
        let img = NSImage(size: NSSize(width: side, height: side), flipped: false) { r in
            let size = text.size()
            text.draw(at: NSPoint(x: r.midX - size.width / 2, y: r.midY - size.height / 2))
            return true
        }
        img.isTemplate = true
        placeholders["emoji:" + e] = img
        return img
    }

    /// A template image, so it takes the row's tint like the board's line symbols: their rounded
    /// square at their stroke weight, 16 units in 192, with the item's initial inside.
    static func placeholder(for item: ActivityItem) -> NSImage? {
        let letter = initial(of: item)
        if let img = placeholders[letter] { return img }
        let img = NSImage(size: NSSize(width: side, height: side), flipped: false) { r in
            let unit = r.width / 192
            let frame = r.insetBy(dx: 24 * unit, dy: 24 * unit)
            let path = NSBezierPath(roundedRect: frame, xRadius: 36 * unit, yRadius: 36 * unit)
            path.lineWidth = 16 * unit
            NSColor.black.setStroke()
            path.stroke()
            let base = NSFont.systemFont(ofSize: 15, weight: .semibold)
            let font = base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: 15) } ?? base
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

    private func show(_ loaded: IconCache.Loaded) {
        guard let icon else { return }
        let look = IconLook.image(loaded, icon: icon, item: item)
        image = look.image
        // App icons get the squircle's 26% corner; templates and vector art draw without a frame.
        layer?.cornerRadius = look.corner ? Self.side * 0.26 : 0
    }

    /// Shows a placeholder or agent mark, already tinted: drawn on the panel without a frame.
    private func show(_ img: NSImage) {
        image = img
        layer?.cornerRadius = 0
    }
}
