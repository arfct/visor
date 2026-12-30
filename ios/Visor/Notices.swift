import CryptoKit
import UserNotifications
import VisorCore

/// Local notifications, for a server that can't push. iOS suspends the app soon after it leaves
/// the screen, so these arrive only while it is open.
enum Notices {
    enum Kind: String, CaseIterable, Sendable {
        case input, done, failed
        var title: String {
            switch self {
            case .input: return "Needs me"
            case .done: return "Finishes"
            case .failed: return "Fails"
            }
        }
        var key: String { "notify." + rawValue }
        var standard: Bool { self != .failed }
    }

    static func enabled(_ k: Kind) -> Bool { Prefs.flag(k.key, k.standard) }

    @MainActor static func post(_ item: ActivityItem, _ kind: Kind, line: String) {
        let c = UNMutableNotificationContent()
        c.title = item.isPrivate ? RowText.privateTitle : item.title
        c.body = item.isPrivate ? BoardSummary.line(item) ?? line : line
        c.sound = NoticeSound.current.notificationSound(kind)
        c.threadIdentifier = item.project ?? item.source
        c.userInfo = ["key": item.key, "url": item.url ?? ""]
        let id = SHA256.hash(data: Data(item.key.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: c, trigger: nil))
    }
}
