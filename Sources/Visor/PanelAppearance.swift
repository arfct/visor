import AppKit

/// Settings' Appearance: the open panel light, dark, or following the system. Visor's
/// appearance is the app's (`NSApp.appearance`), so the panel, its menus and its controls all
/// follow it; the notch, its edge and the LEDs draw in fixed colors and look the same in both.
enum PanelAppearance: String, CaseIterable {
    case system, light, dark

    static let key = "PanelAppearance"
    /// Dark until set, as the panel was before it had a choice.
    static var current: PanelAppearance {
        get { UserDefaults.standard.string(forKey: key).flatMap(PanelAppearance.init) ?? .dark }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: key); apply() }
    }

    var title: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    /// Sets the app's appearance from the setting; `-PanelAppearance light` at launch overrides it.
    static func apply() {
        switch current {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

extension NSAppearance {
    /// Whether this is a light appearance.
    var isLight: Bool { bestMatch(from: [.darkAqua, .aqua]) == .aqua }
}

/// A view filled with a color, and optionally bordered, that follows the appearance: a layer's
/// colors are fixed `CGColor`s, so it sets them again whenever the appearance changes.
class FillView: NSView {
    var fill: NSColor { didSet { applyColors() } }
    var border: NSColor? { didSet { applyColors() } }

    init(fill: NSColor, border: NSColor? = nil) {
        self.fill = fill
        self.border = border
        super.init(frame: .zero)
        wantsLayer = true
        applyColors()
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    private func applyColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = fill.cgColor
            layer?.borderColor = border?.cgColor
        }
    }
}
