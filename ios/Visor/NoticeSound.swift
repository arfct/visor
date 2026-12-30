import AVFoundation
import UserNotifications
import VisorCore

/// The iPhone's chosen theme, Paper until set.
extension NoticeSound {
    static let key = "notify.sound"

    static var current: NoticeSound { Prefs.defaults.string(forKey: key).flatMap(NoticeSound.init) ?? .standard }

    /// The file an alert of `kind` plays; nil for the system's sound. A failure needs a person, so
    /// it sounds like input.
    func file(_ kind: Notices.Kind) -> String? { file(kind == .done ? ChatNotice.Change.done : .input) }

    func notificationSound(_ kind: Notices.Kind) -> UNNotificationSound {
        file(kind).map { UNNotificationSound(named: UNNotificationSoundName($0)) } ?? .default
    }

    @MainActor private static var playing: [AVAudioPlayer] = []

    /// Plays done, then input a second later, for choosing a theme. Ambient, so it obeys the silent
    /// switch as a notification does and leaves other audio playing. `system` is silent here.
    @MainActor func preview() {
        Self.playing.forEach { $0.stop() }
        try? AVAudioSession.sharedInstance().setCategory(.ambient)
        Self.playing = [ChatNotice.Change.done, .input].compactMap(file).compactMap {
            Bundle.main.url(forResource: $0, withExtension: nil).flatMap { try? AVAudioPlayer(contentsOf: $0) }
        }
        for (n, p) in Self.playing.enumerated() { p.play(atTime: p.deviceCurrentTime + Double(n)) }
    }
}
