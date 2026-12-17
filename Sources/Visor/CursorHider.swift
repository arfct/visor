import AppKit
import CoreGraphics
import os

/// Hides the pointer while it's over the notch's black, where the window server would otherwise
/// draw it on top: no window level reaches above the pointer. `-HideCursorWith` at launch picks
/// how, to compare them: `private` (the default) asks the window server to let Visor set the
/// pointer while another app is active, then hides it with `CGDisplayHideCursor`; `cg` and `ns`
/// call `CGDisplayHideCursor` or `NSCursor.hide()` alone, which the system documents as working
/// only for the active app; `off` never hides it.
final class CursorHider {
    enum Method: String { case `private`, cg, ns, off }

    let method: Method = Method(rawValue: UserDefaults.standard.string(forKey: "HideCursorWith") ?? "") ?? .private
    /// Whether this hider has the pointer hidden; hides and shows are counted, so each hide is
    /// paired with one show.
    private(set) var hidden = false

    init() {
        guard method == .private else { return }
        let err = CGSSetConnectionProperty(_CGSDefaultConnection(), _CGSDefaultConnection(),
                                           "SetsCursorInBackground" as CFString, kCFBooleanTrue)
        Log.cursor.notice("cursor: SetsCursorInBackground returned \(err, privacy: .public)")
    }

    func set(hidden hide: Bool) {
        guard hide != hidden, method != .off else { return }
        hidden = hide
        switch method {
        case .private, .cg:
            let err = hide ? CGDisplayHideCursor(CGMainDisplayID()) : CGDisplayShowCursor(CGMainDisplayID())
            if err != .success { Log.cursor.error("cursor: \(hide ? "hide" : "show", privacy: .public) failed \(err.rawValue, privacy: .public)") }
        case .ns:
            hide ? NSCursor.hide() : NSCursor.unhide()
        case .off:
            break
        }
    }
}

// Private CoreGraphics (SkyLight) calls, in every macOS since 10.x; Visor ships outside the App Store.
@_silgen_name("_CGSDefaultConnection")
private func _CGSDefaultConnection() -> Int32
@_silgen_name("CGSSetConnectionProperty")
@discardableResult
private func CGSSetConnectionProperty(_ cid: Int32, _ target: Int32, _ key: CFString, _ value: CFTypeRef) -> Int32
