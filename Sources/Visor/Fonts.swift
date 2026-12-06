import AppKit
import CoreText

/// Fonts Visor carries in its bundle (`App/Fonts`, copied to Resources by `scripts/build-app.sh`).
enum Fonts {
    /// Noto Emoji (google/fonts, SIL OFL 1.1; `App/Fonts/NotoEmoji-OFL.txt`): monochrome emoji,
    /// drawn in the text colour. Registered for this process on first use.
    static func emoji(size: CGFloat) -> NSFont {
        _ = registered
        return NSFont(name: "NotoEmoji-Regular", size: size)
            ?? NSFont(name: "Noto Emoji", size: size)
            ?? NSFont(name: "AppleColorEmoji", size: size)
            ?? .systemFont(ofSize: size)
    }

    private static let registered: Bool = {
        guard let url = Bundle.main.url(forResource: "NotoEmoji", withExtension: "ttf") else {
            NSLog("Visor: NotoEmoji.ttf not in the bundle; emoji icons use Apple Color Emoji")
            return false
        }
        var error: Unmanaged<CFError>?
        let ok = CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error)
        if !ok { NSLog("Visor: could not register Noto Emoji: \(String(describing: error?.takeRetainedValue()))") }
        return ok
    }()
}
