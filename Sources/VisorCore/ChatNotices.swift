import Foundation

/// A chat that just finished its work or started asking for a person, for the notice that drops
/// out of the notch.
public struct ChatNotice: Equatable, Sendable {
    public enum Change: String, Equatable, Sendable {
        /// The chat's turn ended (`waiting`) or the session ended (`done`) after it was working.
        case done
        /// The chat asks a person for something (`needs_input`, `user_action`).
        case input
    }

    public var item: ActivityItem
    public var change: Change

    public init(item: ActivityItem, change: Change) { self.item = item; self.change = change }

    /// The line under the title: the question when the chat asked one, else the change.
    public var line: String {
        switch change {
        case .done: return item.state == .done ? "Ended" : "Done"
        case .input:
            if let a = item.ask?.trimmingCharacters(in: .whitespacesAndNewlines), !a.isEmpty, !item.isPrivate { return a }
            return "Needs input"
        }
    }
}

/// Watches the store's items and reports chats that move into a done or input state. The first
/// look only records what is there, so items already finished or asking at launch say nothing.
/// An item seen for the first time later counts only when its state is newer than `freshFor`, so
/// a source that connects late doesn't announce everything it already held.
public final class ChatNotices {
    private var last: [String: ActivityItem.State] = [:]
    private var primed = false
    private let now: () -> Date
    public static let freshFor: TimeInterval = 60

    public init(now: @escaping () -> Date = Date.init) { self.now = now }

    /// Whether `item` is a chat: a conversation or session, or an item with no kind that isn't
    /// CI. Subagents, jobs, runs, PRs and the like are not.
    public static func isChat(_ item: ActivityItem) -> Bool {
        if let k = item.kind { return k == "conversation" || k == "session" }
        return !ActivityFilter.isCI(item)
    }

    /// The change `item` makes coming from `previous` (nil when the item is new), if any.
    public static func change(from previous: ActivityItem.State?, to item: ActivityItem) -> ChatNotice.Change? {
        let s = item.state
        let asking: Set<ActivityItem.State> = [.needsInput, .userAction]
        if asking.contains(s) {
            if let p = previous, asking.contains(p) { return nil }
            return .input
        }
        // A turn that ended after work, not one a person stopped.
        if s == .waiting || s == .done, let p = previous, p == .running || p == .queued,
           item.reason != ActivityItem.Reason.interrupted.rawValue {
            return .done
        }
        return nil
    }

    /// The notices for `items`, the store's visible items now, against the last call.
    public func changes(in items: [ActivityItem]) -> [ChatNotice] {
        var seen: [String: ActivityItem.State] = [:]
        var out: [ChatNotice] = []
        let t = now()
        for item in items where Self.isChat(item) {
            seen[item.key] = item.state
            guard primed else { continue }
            let previous = last[item.key]
            if previous == item.state { continue }
            if previous == nil, t.timeIntervalSince(item.stateSince ?? item.updatedAt) > Self.freshFor { continue }
            if let c = Self.change(from: previous, to: item) { out.append(ChatNotice(item: item, change: c)) }
        }
        last = seen
        primed = true
        return out
    }
}
