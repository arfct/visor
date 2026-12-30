import AppKit
import AudioToolbox
import OSLog
import VisorCore

/// The Mac's chosen theme (`-NoticeSound paper|pencil|glitch|chime|system` at launch), Paper until set.
extension NoticeSound {
    private static let key = "NoticeSound"

    static var current: NoticeSound {
        get { UserDefaults.standard.string(forKey: key).flatMap(NoticeSound.init) ?? .standard }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
    }

    private static let log = Logger(subsystem: "com.artifact.visor", category: "sound")
    /// Each file's system sound, made the first time it plays.
    private static var sounds: [String: SystemSoundID] = [:]
    private static var last: (at: TimeInterval, change: ChatNotice.Change)?
    /// The latest preview; an earlier one's second sound is dropped.
    private static var previewing: UUID?

    /// Plays a notification's sound. macOS's own (`UNNotificationSound(named:)`) finds no file an app
    /// names and plays the default. Notices that come together make one sound, except that input is
    /// heard over a done. Main thread only.
    func play(_ change: ChatNotice.Change) {
        let now = ProcessInfo.processInfo.systemUptime
        if let last = Self.last, now - last.at < 1, change == .done || last.change == .input { return }
        Self.last = (now, change)
        start(change)
    }

    /// Plays done, then input a second later, for choosing a theme. The system sound has no name
    /// to play it by, so `system` is silent here.
    func preview() {
        let id = UUID()
        Self.previewing = id
        start(.done)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            if Self.previewing == id { start(.input) }
        }
    }

    /// At the alert volume and on the sound effects' output, as Notification Center plays its own.
    private func start(_ change: ChatNotice.Change) {
        guard let file = file(change), let sound = Self.sound(file) else { return }
        AudioServicesPlayAlertSoundWithCompletion(sound) { Self.log.notice("played \(file, privacy: .public)") }
    }

    private static func sound(_ file: String) -> SystemSoundID? {
        if let id = sounds[file] { return id }
        var id: SystemSoundID = 0
        guard let url = Bundle.main.url(forResource: file, withExtension: nil),
              AudioServicesCreateSystemSoundID(url as CFURL, &id) == noErr else {
            log.error("couldn't load \(file, privacy: .public)")
            return nil
        }
        sounds[file] = id
        return id
    }
}
