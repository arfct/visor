import AppKit
import UserNotifications
import VisorCore

/// The sounds done and input notifications play (`-NoticeSound paper|pencil|glitch|chime|system` at
/// launch), Paper until set. A theme has two files in App/Sounds, `<theme>-done.wav` and
/// `<theme>-input.wav`, the input one louder; `system` is the macOS notification sound for both.
enum NoticeSound: String, CaseIterable {
    case paper, pencil, glitch, chime, system

    private static let key = "NoticeSound"

    static var current: NoticeSound {
        get { UserDefaults.standard.string(forKey: key).flatMap(NoticeSound.init) ?? .paper }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
    }

    var title: String {
        switch self {
        case .paper: return "Paper"
        case .pencil: return "Pencil"
        case .glitch: return "Glitch"
        case .chime: return "Chime"
        case .system: return "System"
        }
    }

    private func file(_ change: ChatNotice.Change) -> String { "\(rawValue)-\(change.rawValue).wav" }

    /// What a notification of `change` plays. macOS finds a named sound in the bundle's Resources.
    func notificationSound(_ change: ChatNotice.Change) -> UNNotificationSound {
        self == .system ? .default : UNNotificationSound(named: UNNotificationSoundName(file(change)))
    }

    private static var playing: [NSSound] = []

    /// Plays done, then input a second later, for choosing a theme. The system sound has no name
    /// to play it by, so `system` is silent here.
    func preview() {
        Self.playing.forEach { $0.stop() }
        Self.playing = self == .system ? [] : [ChatNotice.Change.done, .input].compactMap {
            Bundle.main.url(forResource: file($0), withExtension: nil).flatMap { NSSound(contentsOf: $0, byReference: true) }
        }
        Self.playing.first?.play()
        guard let input = Self.playing.dropFirst().first else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            // Another theme chosen meanwhile plays its own.
            if Self.playing.last === input { input.play() }
        }
    }
}
