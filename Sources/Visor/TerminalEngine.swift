import AppKit
import SwiftTerm

/// The terminal engine behind Visor's shell. SwiftTerm today; libghostty can replace it behind this protocol.
protocol TerminalEngine: AnyObject {
    var view: NSView { get }
    func start()
    func focus(in window: NSWindow)
    /// Types text into the shell as if from the keyboard.
    func send(_ text: String)
    /// Takes the colors for the app's current appearance.
    func applyAppearance()
}

/// One login shell in a SwiftTerm view. The shell survives the panel closing and restarts if it exits.
final class SwiftTermEngine: NSObject, TerminalEngine, LocalProcessTerminalViewDelegate {
    private let term: LocalProcessTerminalView

    var view: NSView { term }

    override init() {
        term = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 480, height: 300))
        super.init()
        term.processDelegate = self
        term.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        term.nativeBackgroundColor = .black
        // The panel's fill shows through; text, caret and explicit cell colors stay opaque.
        term.backgroundOpacity = 0
        applyAppearance()
        term.caretColor = Palette.ok
        term.optionAsMetaKey = true
    }

    /// The text color for the panel's appearance: light gray on dark, near black on light. SwiftTerm
    /// reads its colors once, so the panel calls this again when the appearance changes.
    func applyAppearance() {
        term.nativeForegroundColor = NSApp.effectiveAppearance.isLight ? NSColor(white: 0.12, alpha: 1) : NSColor(white: 0.88, alpha: 1)
    }

    func start() {
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        var env = ProcessInfo.processInfo.environment
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "Visor"
        if env["LANG"] == nil { env["LANG"] = "en_US.UTF-8" }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        // A leading dash in argv[0] makes it a login shell, as Terminal.app does.
        term.startProcess(executable: shell, args: [], environment: env.map { "\($0.key)=\($0.value)" },
                          execName: "-" + (shell as NSString).lastPathComponent, currentDirectory: home)
    }

    func focus(in window: NSWindow) { window.makeFirstResponder(term) }

    func send(_ text: String) { term.send(txt: text) }

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func processTerminated(source: TerminalView, exitCode: Int32?) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.start() }
    }
    func processFailedToStart(source: TerminalView, error: LocalProcessError) {
        NSLog("Visor: shell failed to start: \(error)")
    }
}
