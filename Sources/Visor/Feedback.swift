import AppKit
import Revision
import VisorCore

/// Revision's sheet over a picture of the open panel. Reports go to the product `visor` on the
/// relay Info.plist's `RevisionRelay` names; without that key feedback is off.
@MainActor
enum Feedback {
    static func start() {
        Revision.configure(product: "visor")
    }

    /// Pictures the panel as it is, closes it and opens the sheet. Revision's own capture leaves
    /// out glass, so the picture is the window server's, of Visor's windows only. The panel sits
    /// above every ordinary window, so it can't stay open behind the sheet.
    static func send(from panel: PanelController) {
        guard !Revision.isPresented, panel.mode == .open else { return Revision.present() }
        let screen = panel.nsWindow.screen
        let picture = Snapshot.panelPicture(panel)
        let route = panel.settings.isHidden ? "/activity" : "/settings"
        panel.close()
        if let picture {
            Revision.present(image: picture, scale: screen?.backingScaleFactor ?? 2, route: route, screen: screen)
        } else {
            NSLog("Visor: the window server gave no picture of the panel; using Revision's capture")
            Revision.present(capturing: panel.nsWindow)
        }
    }
}
