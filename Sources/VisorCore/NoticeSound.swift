/// The sounds done and input notifications play. A theme has two files in App/Sounds,
/// `<theme>-done.wav` and `<theme>-input.wav`, the input one louder; `system` is the system's
/// notification sound for both. The Mac and iPhone apps carry the same files.
public enum NoticeSound: String, CaseIterable, Sendable {
    case paper, pencil, glitch, chime, system

    public static let standard = NoticeSound.paper

    public var title: String {
        switch self {
        case .paper: return "Paper"
        case .pencil: return "Pencil"
        case .glitch: return "Glitch"
        case .chime: return "Chime"
        case .system: return "System"
        }
    }

    /// The file a notification of `change` plays, in the app's bundle; nil for the system's sound.
    public func file(_ change: ChatNotice.Change) -> String? {
        self == .system ? nil : "\(rawValue)-\(change.rawValue).wav"
    }
}
