import AppKit
import UserNotifications
import VisorCore

/// How done and input notices show: out of the notch, as standard macOS notifications, or not at
/// all. `ChatNotices` (`-ChatNotices NO` at launch) turns them off; `ChatNoticeStyle`
/// (`-ChatNoticeStyle notch|standard`) picks between the other two, the notch until set.
enum ChatNoticeStyle: String, CaseIterable {
    case notch, standard, off

    private static let onKey = "ChatNotices", styleKey = "ChatNoticeStyle"

    static var current: ChatNoticeStyle {
        get {
            let d = UserDefaults.standard
            if d.object(forKey: onKey) != nil, !d.bool(forKey: onKey) { return .off }
            return d.string(forKey: styleKey) == standard.rawValue ? .standard : .notch
        }
        set {
            UserDefaults.standard.set(newValue != .off, forKey: onKey)
            if newValue != .off { UserDefaults.standard.set(newValue.rawValue, forKey: styleKey) }
        }
    }

    var title: String {
        switch self {
        case .notch: return "Notch"
        case .standard: return "Notifications"
        case .off: return "Off"
        }
    }
}

/// Done and input notices as standard notifications: one per chat, with the chat's icon and state
/// as its picture, up until the chat's state moves on (`NoticeLedger`) or a person dismisses it.
/// Main thread only.
final class StandardNotices: NSObject, UNUserNotificationCenterDelegate {
    /// What macOS lets Visor show.
    enum Permission: Equatable {
        case unknown, denied
        /// Allowed; `persistent` when alerts stay on screen until dismissed.
        case allowed(persistent: Bool)
    }

    /// Opens a notice's chat, as a click on its row does.
    var onOpen: ((ActivityItem) -> Void)?
    /// Called once a click on a notification is handled, with when macOS delivered it.
    var onClick: ((Date) -> Void)?
    /// Opens the panel.
    var onShowPanel: (() -> Void)?
    var onPermission: ((Permission) -> Void)?
    private(set) var permission = Permission.unknown {
        didSet { if permission != oldValue { onPermission?(permission) } }
    }

    /// Nil outside an app bundle (`swift run`), where asking for the center raises an exception.
    private let center: UNUserNotificationCenter? = Bundle.main.bundleIdentifier == nil ? nil : .current()
    private var ledger = NoticeLedger()
    /// The items up, for the click.
    private var items: [String: ActivityItem] = [:]
    /// The latest posting of each key; one whose picture arrives after it was cleared or replaced is dropped.
    private var postings: [String: UUID] = [:]

    private static let openAction = "open", panelAction = "panel"
    /// `userInfo`'s key for the chat's link, for a click that comes once Visor has let the chat go.
    private static let linkKey = "link"
    /// With and without an Open button: a chat may have no link this Mac can open.
    private static let linked = "chat.linked", unlinked = "chat"

    /// Takes the center over. Notifications left by an earlier run go, because nothing cleared
    /// them while Visor was away.
    func start() {
        guard let center else { return }
        center.delegate = self
        center.removeAllDeliveredNotifications()
        let open = UNNotificationAction(identifier: Self.openAction, title: "Open", options: [],
                                        icon: UNNotificationActionIcon(systemImageName: "arrow.up.forward.app"))
        let panel = UNNotificationAction(identifier: Self.panelAction, title: "Show in Visor", options: [],
                                         icon: UNNotificationActionIcon(systemImageName: "list.bullet.rectangle"))
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.linked, actions: [open, panel], intentIdentifiers: []),
            UNNotificationCategory(identifier: Self.unlinked, actions: [panel], intentIdentifiers: []),
        ])
        styleChanged()
    }

    /// Asks for permission when notifications are chosen, the first time only, and takes down what
    /// is up when they aren't.
    func styleChanged() {
        guard ChatNoticeStyle.current == .standard else { clearAll(); return }
        // `-ProvisionalNotices YES`: straight to Notification Center with no prompt, for testing.
        let quiet = UserDefaults.standard.bool(forKey: "ProvisionalNotices")
        center?.requestAuthorization(options: quiet ? [.alert, .sound, .provisional] : [.alert, .sound]) { [weak self] _, error in
            if let error { NSLog("Visor: notifications: \(error.localizedDescription)") }
            DispatchQueue.main.async { self?.checkPermission() }
        }
    }

    /// Reads what System Settings allows now.
    func checkPermission() {
        center?.getNotificationSettings { s in
            let p: Permission
            switch s.authorizationStatus {
            case .denied: p = .denied
            case .notDetermined: p = .unknown
            // Allowed, with the desktop style None: nothing would appear on screen.
            case .authorized where s.alertStyle == .none: p = .denied
            default: p = .allowed(persistent: s.alertStyle == .alert)
            }
            DispatchQueue.main.async { self.permission = p }
        }
    }

    var canPost: Bool { if case .allowed = permission { return true } else { return false } }

    func post(_ n: ChatNotice, projectIcon: ActivityIcon?, elsewhere: String?) {
        ledger.post(n)
        send(n, projectIcon: projectIcon, elsewhere: elsewhere, sound: true)
    }

    /// Takes down the notifications `items` no longer bear out, and rewords those of chats that
    /// ask something new.
    func sync(_ items: [ActivityItem], projectIcon: (ActivityItem) -> ActivityIcon?, elsewhere: (ActivityItem) -> String?) {
        let out = ledger.sync(items)
        withdraw(out.cleared)
        for n in out.changed { send(n, projectIcon: projectIcon(n.item), elsewhere: elsewhere(n.item), sound: true) }
    }

    /// Takes down one chat's notification, because it was opened.
    func clear(_ item: ActivityItem) { if ledger.remove(item.key) { withdraw([item.key]) } }

    func clearAll() {
        ledger.removeAll()
        items = [:]
        postings = [:]
        center?.removeAllDeliveredNotifications()
    }

    private func withdraw(_ keys: [String]) {
        guard !keys.isEmpty else { return }
        for k in keys { items[k] = nil; postings[k] = nil }
        center?.removeDeliveredNotifications(withIdentifiers: keys)
    }

    private func send(_ n: ChatNotice, projectIcon: ActivityIcon?, elsewhere: String?, sound: Bool) {
        let key = n.item.key, posting = UUID()
        items[key] = n.item
        postings[key] = posting
        let c = UNMutableNotificationContent()
        c.title = n.item.isPrivate ? RowText.privateTitle : n.item.title
        c.subtitle = n.subtitle(elsewhere: elsewhere)
        c.body = n.body
        // Visor plays a theme itself, once the notification is in (`NoticeSound.play`).
        let theme = NoticeSound.current
        if sound, theme == .system { c.sound = .default }
        // Each chat stands alone, so one never hides under another in a stack.
        c.threadIdentifier = key
        let link = Opener.url(for: n.item, elsewhere: elsewhere)
        if let link { c.userInfo = [Self.linkKey: link.absoluteString] }
        c.categoryIdentifier = link != nil || Opener.host(of: n.item, elsewhere: elsewhere) != nil ? Self.linked : Self.unlinked
        // Past Focus when macOS allows it, which takes the Time Sensitive entitlement; without it, as any other.
        c.interruptionLevel = n.change == .input ? .timeSensitive : .active
        NoticeArt.image(for: n, projectIcon: projectIcon) { [weak self] image in
            guard let self, self.postings[key] == posting else { return }
            if let file = image.flatMap(NoticeArt.write),
               let a = try? UNNotificationAttachment(identifier: "icon", url: file) { c.attachments = [a] }
            self.center?.add(UNNotificationRequest(identifier: key, content: c, trigger: nil)) { error in
                if let error { NSLog("Visor: notification: \(error.localizedDescription)") }
                DispatchQueue.main.async {
                    // Cleared while macOS was still taking it: the withdrawal may have come first.
                    if self.postings[key] == nil {
                        self.center?.removeDeliveredNotifications(withIdentifiers: [key])
                    } else if sound, error == nil {
                        self.center?.getNotificationSettings { s in
                            guard s.soundSetting == .enabled else { return }
                            DispatchQueue.main.async { theme.play(n.change) }
                        }
                    }
                }
            }
        }
    }

    // MARK: Clicks

    /// Shown even while a Visor window has the keyboard.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .list, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler done: @escaping () -> Void) {
        let request = response.notification.request, action = response.actionIdentifier, at = Date()
        DispatchQueue.main.async {
            self.clicked(request.identifier, link: request.content.userInfo[Self.linkKey] as? String, action: action, at: at)
            done()
        }
    }

    private func clicked(_ key: String, link: String?, action: String, at: Date) {
        defer { onClick?(at) }
        let item = items[key]
        if let item { clear(item) }
        if action == Self.panelAction { onShowPanel?(); return }
        if let item { onOpen?(item); return }
        if let url = link.flatMap(URL.init(string:)), NSWorkspace.shared.open(url) { return }
        onShowPanel?()
    }

    /// Visor's page in System Settings → Notifications.
    static func openSystemSettings() {
        let id = Bundle.main.bundleIdentifier ?? ""
        if let u = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)") { NSWorkspace.shared.open(u) }
    }
}
