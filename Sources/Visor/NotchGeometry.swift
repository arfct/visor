import AppKit
import VisorCore

/// Where the panel attaches on a screen: the camera housing on a notched display, or on any
/// other display a stand-in: a small black notch centered on the top edge, for the LEDs to hang from.
struct NotchGeometry {
    /// The notch, in screen coordinates (origin bottom-left, like every NSScreen frame).
    let notch: NSRect
    let hasHardwareNotch: Bool
    let screen: NSScreen

    static let fallbackWidth: CGFloat = 200
    /// How far the stand-in reaches down from the top edge, the small curve's full height at a
    /// quarter size; the LED strip goes below it.
    static let fallbackDepth: CGFloat = 4

    static var simulatedNotch: CGFloat? {
        let v = UserDefaults.standard.double(forKey: "SimulateNotch")
        return v > 0 ? CGFloat(v) : nil
    }

    init(screen: NSScreen) {
        self.screen = screen
        let f = screen.frame
        if #available(macOS 12.0, *),
           let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea,
           screen.safeAreaInsets.top > 0 {
            let h = screen.safeAreaInsets.top
            notch = NSRect(x: f.minX + left.width, y: f.maxY - h, width: f.width - left.width - right.width, height: h)
            hasHardwareNotch = true
        } else if let h = Self.simulatedNotch {
            // `-SimulateNotch <points>` at launch: a 185 point hardware notch that tall, so a
            // display without one can show and photograph the tall curve.
            notch = NSRect(x: f.midX - 92.5, y: f.maxY - h, width: 185, height: h)
            hasHardwareNotch = true
        } else {
            let h = Self.fallbackDepth
            notch = NSRect(x: f.midX - Self.fallbackWidth / 2, y: f.maxY - h, width: Self.fallbackWidth, height: h)
            hasHardwareNotch = false
        }
    }

    /// Where the LEDs go, as chosen in Settings: the first screen with a hardware notch, falling
    /// back to the menu bar's screen; or always the menu bar's screen.
    static func preferred() -> NotchGeometry? {
        let screens = NSScreen.screens.map(NotchGeometry.init(screen:))
        let menuBar = screens.first
        switch LEDDisplay.current {
        case .notch: return screens.first(where: \.hasHardwareNotch) ?? menuBar
        case .menuBar: return menuBar
        }
    }

    /// One line per screen: its name, size, and the notch as measured, in points.
    static func describeScreens() -> [String] {
        NSScreen.screens.map { s in
            let g = NotchGeometry(screen: s), n = g.notch
            return "\(s.localizedName) \(Int(s.frame.width))x\(Int(s.frame.height)) scale \(s.backingScaleFactor): "
                + (g.hasHardwareNotch ? "notch" : "stand-in") + " \(n.width) by \(n.height) at x \(n.minX - s.frame.minX)"
        }
    }

    static func logScreens() {
        for line in describeScreens() { Log.geometry.notice("\(line, privacy: .public)") }
    }

    /// The screen the pointer is on, falling back to the main screen.
    static func screenUnderPointer() -> NSScreen? {
        let p = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(p, $0.frame, false) } ?? NSScreen.main
    }

    /// The open panel: centered under the notch, top flush with the screen edge.
    func openFrame(preferred: NSSize) -> NSRect {
        let f = screen.frame
        let w = min(preferred.width, f.width - 24)
        let h = min(preferred.height, f.height - 24)
        let x = min(max(notch.midX - w / 2, f.minX + 12), f.maxX - 12 - w)
        return NSRect(x: x, y: f.maxY - h, width: w, height: h)
    }

    /// The closed indicator: the notch widened by `extra` on each side.
    func peekFrame(extra: CGFloat) -> NSRect {
        notch.insetBy(dx: -extra, dy: 0)
    }
}

/// Which display shows the LEDs; chosen in Settings and kept in the `LEDDisplay` default.
enum LEDDisplay: String, CaseIterable {
    case notch, menuBar
    static let key = "LEDDisplay"
    static var current: LEDDisplay {
        get { LEDDisplay(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .notch }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
    }
    var title: String { self == .notch ? "Notch" : "Menu bar" }
}

/// The saved LED strip capacity. Existing values still select the same fixed layout.
enum LEDStripCapacity: Equatable {
    case automatic
    case fixed(NotchLEDLayout)

    static let options: [Self] = [.automatic] + NotchLEDLayout.allCases.map { .fixed($0) }
    static let key = "NotchLEDsPerItem"

    static var current: Self {
        get {
            let raw = UserDefaults.standard.string(forKey: key) ?? ""
            if raw == "auto" { return .automatic }
            return .fixed(Int(raw).flatMap(NotchLEDLayout.init(rawValue:)) ?? .standard)
        }
        set {
            switch newValue {
            case .automatic: UserDefaults.standard.set("auto", forKey: key)
            case let .fixed(layout): UserDefaults.standard.set(layout.rawValue, forKey: key)
            }
        }
    }

    func layout(litCount: Int, flatWidth: CGFloat) -> NotchLEDLayout {
        switch self {
        case .automatic: return .automatic(litCount: litCount, flatWidth: flatWidth)
        case let .fixed(layout): return layout
        }
    }
}
