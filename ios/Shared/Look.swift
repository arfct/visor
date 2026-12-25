import SwiftUI
import VisorCore

extension Color {
    init(_ c: Euclid.P3) { self.init(.displayP3, red: c.red, green: c.green, blue: c.blue) }
    init?(hex: String?) {
        guard let h = hex.flatMap(HexColor.init) else { return nil }
        self.init(.displayP3, red: h.red, green: h.green, blue: h.blue, opacity: h.alpha)
    }
    static func euclid(_ hue: Euclid.Hue, _ step: Int) -> Color { Color(Euclid.color(hue, step)) }
}

/// The Mac panel's text colors on black.
enum Ink {
    static let strong = Color.white
    static let text = Color.euclid(.neutral, 150)
    /// A step lighter than the Mac's 600, which is too dark to read at arm's length outdoors.
    static let dim = Color.euclid(.neutral, 500)
    /// `dim` over the widget's glass, which takes the wallpaper's lightness.
    static let onGlass = Color.white.opacity(0.75)
    static let line = Color.euclid(.neutral, 900)
}
