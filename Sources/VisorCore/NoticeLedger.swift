import Foundation

/// The standard notifications Visor has up, by item, and when each has to come down: a
/// notification says what a chat's state is, so it goes when that stops being true.
public struct NoticeLedger: Sendable {
    struct Entry: Equatable, Sendable {
        var change: ChatNotice.Change
        var body: String
        /// The item has been unread since the notice went up, so its being read ends the notice.
        var sawUnread: Bool
    }

    private var up: [String: Entry] = [:]

    public init() {}

    /// The keys of the items with a notification up.
    public var keys: Set<String> { Set(up.keys) }

    public mutating func post(_ n: ChatNotice) {
        up[n.item.key] = Entry(change: n.change, body: n.body, sawUnread: n.item.unread)
    }

    /// Forgets one item's notification, because a person opened it. Returns whether it had one.
    @discardableResult
    public mutating func remove(_ key: String) -> Bool { up.removeValue(forKey: key) != nil }

    public mutating func removeAll() { up = [:] }

    /// Checks what is up against `items`, the store's items now. `cleared` are the keys whose
    /// notification no longer holds, already forgotten here; `changed` are chats still asking,
    /// but asking something else, whose notification needs its new words.
    public mutating func sync(_ items: [ActivityItem]) -> (cleared: [String], changed: [ChatNotice]) {
        guard !up.isEmpty else { return ([], []) }
        let now = Dictionary(items.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        var cleared: [String] = [], changed: [ChatNotice] = []
        for (key, entry) in up.sorted(by: { $0.key < $1.key }) {
            guard let item = now[key], Self.holds(entry, item) else {
                up[key] = nil
                cleared.append(key)
                continue
            }
            if item.unread { up[key]?.sawUnread = true }
            let n = ChatNotice(item: item, change: entry.change)
            if entry.change == .input, n.body != entry.body {
                up[key]?.body = n.body
                changed.append(n)
            }
        }
        return (cleared, changed)
    }

    /// An ask holds while the chat asks. A finished turn holds until the chat works, asks or
    /// fails, or is read; going idle is only time passing, so it holds through that.
    static func holds(_ e: Entry, _ item: ActivityItem) -> Bool {
        switch e.change {
        case .input: return item.state == .needsInput || item.state == .userAction
        case .done:
            guard [.waiting, .done, .idle].contains(item.state) else { return false }
            return item.unread || !e.sawUnread
        }
    }
}

/// A notice's words as a standard notification, which has room for more than the bubble's line.
extension ChatNotice {
    /// The app, the machine when it isn't this Mac, the project, and why the chat asks.
    public func subtitle(elsewhere: String? = nil) -> String {
        let why = change == .input ? item.knownReason.flatMap { StateLook.phrases[$0] } : nil
        // A private chat's row shows its project, so its notification does too.
        return [RowText.lead(item, elsewhere: elsewhere), item.project, why == line ? nil : why]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// The question, or what the finished turn did when its source says.
    public var body: String {
        guard change == .done, !item.isPrivate, let s = item.summary?.filter({ !$0.isEmpty }), !s.isEmpty else { return line }
        return s.joined(separator: "\n")
    }

    /// The symbol and colour of the change: the state's own when asking, a green check when done.
    public var look: (symbol: String, tone: StateLook.Tone) {
        guard change == .input else { return ("checkmark", .green) }
        let l = StateLook(item)
        return (l.symbol ?? "ellipsis.bubble", l.rowTone)
    }
}
