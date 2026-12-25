import AppKit
import VisorCore

/// The agents' marks (`AgentMark.svg`) as template images, drawn in the tint of the view that
/// shows them.
extension AgentMark {
    private static var images: [AgentMark: NSImage] = [:]

    var image: NSImage? {
        if let img = Self.images[self] { return img }
        guard let img = IconCache.decode(Data(svg.utf8))?.image else { return nil }
        img.isTemplate = true
        Self.images[self] = img
        return img
    }

    private static var padded: [AgentMark: NSImage] = [:]

    /// The mark in a square `side` points wide, inset a sixteenth of the side each way: the
    /// marks leave their own margin inside the 24-unit box, so this matches the board's line
    /// symbols in the list.
    func image(side: CGFloat) -> NSImage? {
        if let img = Self.padded[self] { return img }
        guard let mark = image else { return nil }
        let img = NSImage(size: NSSize(width: side, height: side), flipped: false) { r in
            mark.draw(in: r.insetBy(dx: side / 16, dy: side / 16))
            return true
        }
        img.isTemplate = true
        Self.padded[self] = img
        return img
    }
}
