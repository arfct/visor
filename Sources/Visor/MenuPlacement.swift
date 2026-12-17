import AppKit

extension NSMenu {
    /// Pops the menu up with its top left just below `view`, and never higher than the bottom of
    /// the menu bar. The panel's top row sits level with the notch, inside the menu bar's band, and
    /// a menu whose top starts there opens already scrolled, with its first items under an arrow.
    func popUp(below view: NSView, gap: CGFloat = 4) {
        guard let window = view.window else {
            popUp(positioning: nil, at: NSPoint(x: 0, y: view.bounds.height + gap), in: view)
            return
        }
        let rect = window.convertToScreen(view.convert(view.bounds, to: nil))
        var top = rect.minY - gap
        if let screen = window.screen ?? NSScreen.main {
            top = min(top, Self.menuBarBottom(on: screen))
        }
        // Positioned in `view`, not in screen coordinates: a menu with no view opens at the
        // pop-up menu level, under the panel (one level above it), and can't be seen or clicked.
        let point = view.convert(window.convertPoint(fromScreen: NSPoint(x: rect.minX, y: top)), from: nil)
        popUp(positioning: nil, at: point, in: view)
    }

    /// The lowest the menu bar reaches on `screen`, in screen coordinates: the notch's bottom on a
    /// notched display, and the menu bar's height elsewhere, whether or not the menu bar is hidden.
    static func menuBarBottom(on screen: NSScreen) -> CGFloat {
        let band = max(screen.safeAreaInsets.top, NSStatusBar.system.thickness,
                       screen.frame.maxY - screen.visibleFrame.maxY)
        return screen.frame.maxY - band
    }
}
