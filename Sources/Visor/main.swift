import AppKit
import VisorCore

// `Visor hooks install|remove <tool>` edits a tool's settings and exits without starting the app.
let cli = CommandLine.arguments
if cli.count >= 2, cli[1] == "hooks" {
    guard cli.count == 4 else {
        FileHandle.standardError.write(Data("usage: visor hooks install|remove <\(HookInstaller.tools.joined(separator: "|"))>\n".utf8))
        exit(2)
    }
    let port = ((try? VisorConfig.load()) ?? .defaults).listen.port
    do {
        // $HOME first, so the installer can be tried against a scratch home.
        let home = ProcessInfo.processInfo.environment["HOME"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser
        for path in try HookInstaller(home: home, port: port).run(cli[2], tool: cli[3]) { print("\(cli[2] == "install" ? "installed" : "removed"): \(path)") }
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("visor hooks: \(error)\n".utf8))
        exit(1)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
