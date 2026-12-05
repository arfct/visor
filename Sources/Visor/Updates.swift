import AppKit

#if canImport(Sparkle)
import Sparkle

/// Sparkle 2 for the Developer ID build (`App/project.yml` links it; the
/// package's `swift build` does not, so `scripts/build-app.sh` makes a build
/// that never updates).
///
/// Updates install themselves without asking unless that is turned off in the
/// menu bar item's menu: Info.plist's `SUEnableAutomaticChecks` and
/// `SUAutomaticallyUpdate` are on, so Sparkle checks on its schedule and
/// downloads what it finds without a prompt. Sparkle then installs a
/// downloaded update when the app quits, and Visor seldom quits, so Visor
/// installs it and reopens the first time the panel is found closed.
final class Updates: NSObject, SPUUpdaterDelegate {
    static let shared = Updates()
    static let isAvailable = true

    /// Set by AppDelegate: whether the panel is open, when an update waits.
    var isInUse: () -> Bool = { false }

    private lazy var controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
    private var installWhenIdle: Timer?
    private var install: (() -> Void)?

    func start() { controller.startUpdater() }

    func checkNow() { controller.checkForUpdates(nil) }

    /// Whether updates are checked for, downloaded and installed without asking.
    var updatesAutomatically: Bool {
        get { controller.updater.automaticallyChecksForUpdates && controller.updater.automaticallyDownloadsUpdates }
        set {
            controller.updater.automaticallyChecksForUpdates = newValue
            controller.updater.automaticallyDownloadsUpdates = newValue
        }
    }

    /// `defaults write com.artifact.visor VisorUpdateFeed <url>` points this
    /// copy at another appcast, for trying an update against a local feed.
    func feedURLString(for updater: SPUUpdater) -> String? {
        UserDefaults.standard.string(forKey: "VisorUpdateFeed")
    }

    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem, immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        install = immediateInstallHandler
        installWhenIdle?.invalidate()
        installWhenIdle = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            self?.installIfNotInUse()
        }
        installIfNotInUse()
        return true
    }

    private func installIfNotInUse() {
        guard let install, !isInUse() else { return }
        installWhenIdle?.invalidate()
        installWhenIdle = nil
        self.install = nil
        NSLog("Visor: installing an update and relaunching")
        install()
    }
}

#else

/// The package build has no Sparkle; it never updates.
final class Updates {
    static let shared = Updates()
    static let isAvailable = false
    var isInUse: () -> Bool = { false }
    var updatesAutomatically = false
    func start() {}
    func checkNow() {}
}

#endif
