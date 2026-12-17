import AppKit
import CoreGraphics
import os

/// Hides the pointer while it's over the notch's black, where the window server would otherwise
/// draw it on top: no window level reaches above the pointer. Visor is never the active app, and
/// `CGDisplayHideCursor` from a background app does nothing, so it first sets the window server's
/// private `SetsCursorInBackground` connection property.
final class CursorHider {
    /// Whether this hider has the pointer hidden; hides and shows are counted, so each hide is
    /// paired with one show.
    private(set) var hidden = false

    init() {
        let err = CGSSetConnectionProperty(_CGSDefaultConnection(), _CGSDefaultConnection(),
                                           "SetsCursorInBackground" as CFString, kCFBooleanTrue)
        Log.cursor.notice("cursor: SetsCursorInBackground returned \(err, privacy: .public)")
    }

    func set(hidden hide: Bool) {
        guard hide != hidden else { return }
        hidden = hide
        let err = hide ? CGDisplayHideCursor(CGMainDisplayID()) : CGDisplayShowCursor(CGMainDisplayID())
        if err != .success { Log.cursor.error("cursor: \(hide ? "hide" : "show", privacy: .public) failed \(err.rawValue, privacy: .public)") }
    }
}

// Private CoreGraphics (SkyLight) calls; Visor ships outside the App Store.
@_silgen_name("_CGSDefaultConnection")
private func _CGSDefaultConnection() -> Int32
@_silgen_name("CGSSetConnectionProperty")
@discardableResult
private func CGSSetConnectionProperty(_ cid: Int32, _ target: Int32, _ key: CFString, _ value: CFTypeRef) -> Int32
