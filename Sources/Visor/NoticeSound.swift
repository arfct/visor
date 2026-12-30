import AppKit
import UserNotifications
import VisorCore

/// The Mac's chosen theme (`-NoticeSound paper|pencil|glitch|chime|system` at launch), Paper until set.
extension NoticeSound {
    private static let key = "NoticeSound"

    static var current: NoticeSound {
        get { UserDefaults.standard.string(forKey: key).flatMap(NoticeSound.init) ?? .standard }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
    }

    /// What a notification of `change` plays. macOS finds a named sound in the bundle's Resources.
    func notificationSound(_ change: ChatNotice.Change) -> UNNotificationSound {
        file(change).map { UNNotificationSound(named: UNNotificationSoundName($0)) } ?? .default
    }

    private static var playing: [NSSound] = []

    /// Plays done, then input a second later, for choosing a theme. The system sound has no name
    /// to play it by, so `system` is silent here.
    func preview() {
        Self.playing.forEach { $0.stop() }
        Self.playing = [ChatNotice.Change.done, .input].compactMap(file).compactMap {
            Bundle.main.url(forResource: $0, withExtension: nil).flatMap { NSSound(contentsOf: $0, byReference: true) }
        }
        Self.playing.first?.play()
        guard let input = Self.playing.dropFirst().first else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            // Another theme chosen meanwhile plays its own.
            if Self.playing.last === input { input.play() }
        }
    }
}
