import Foundation

/// The words of an item's row, with no AppKit, so redaction and `resume_at` can be tested.
/// The app adds the age to `line`.
public struct RowText: Equatable, Sendable {
    /// The title shown for a private item until it is revealed.
    public static let privateTitle = "Private session"
    /// Reasons whose row says when the item picks up again, from `resume_at`.
    public static let resuming: Set<ActivityItem.Reason> = [.scheduled, .snoozed, .paused, .rateLimit, .external]

    /// A title's leading emoji and the title after it: "🚀 Ship 1.2" is ("🚀", "Ship 1.2"). The
    /// emoji must be the first character and be followed by a space; a digit, `#` or `*` counts
    /// only as a keycap ("1️⃣"). A row with no icon of its own draws the emoji as its icon.
    public static func prefixEmoji(_ title: String) -> (emoji: String, rest: String)? {
        guard let first = title.first, isEmoji(first) else { return nil }
        let after = title.dropFirst()
        guard let space = after.first, space.isWhitespace else { return nil }
        let rest = after.drop(while: \.isWhitespace)
        guard !rest.isEmpty else { return nil }
        return (String(first), String(rest))
    }

    static func isEmoji(_ c: Character) -> Bool {
        let scalars = c.unicodeScalars
        guard let head = scalars.first else { return false }
        if head.properties.isEmojiPresentation { return true }
        // Text-default emoji (☀, ❤) are emoji with the variation selector; keycaps carry U+20E3.
        return head.properties.isEmoji && scalars.contains { $0.value == 0xFE0F || $0.value == 0x20E3 }
    }

    public var title: String
    /// The second line's parts, before the age: project, then ask, detail or the reason's phrase,
    /// then "until 14:30" when the item resumes later.
    public var parts: [String]
    /// The tooltip's lines.
    public var tooltip: [String]
    /// A private item not yet revealed: its title, detail, summary and ask are hidden.
    public var redacted: Bool

    /// The app an item's tool names, where rows tell two apps of one source apart.
    public static let toolNames = ["claude-code": "Claude Code", "claude-desktop": "Claude desktop"]

    /// The row's lead: the app ("Claude desktop") and, for an item from another machine, which
    /// one ("on Magritte"). GitHub items belong to no machine and get no machine label.
    public static func lead(_ item: ActivityItem, elsewhere: String?) -> String? {
        let app = item.tool.flatMap { toolNames[$0] }
        let machine = item.source == "github" ? nil : elsewhere.map { "on " + $0 }
        let words = [app, machine].compactMap { $0 }
        return words.isEmpty ? nil : words.joined(separator: " ")
    }

    /// `elsewhere` is the name of the machine the item comes from, when that isn't this Mac.
    public init(_ item: ActivityItem, revealed: Bool = false, elsewhere: String? = nil, now: Date = Date(),
                locale: Locale = .current, timeZone: TimeZone = .current) {
        redacted = item.isPrivate && !revealed
        var parts: [String] = []
        let lead = Self.lead(item, elsewhere: elsewhere)
        if let lead { parts.append(lead) }
        if let p = item.project { parts.append(p) }
        if redacted {
            title = Self.privateTitle
            parts.append(item.knownReason.flatMap { StateLook.phrases[$0] } ?? item.state.rawValue)
            tooltip = [Self.privateTitle, "Click to show"]
        } else {
            title = item.title
            parts.append(StateLook.line(item) ?? item.state.rawValue)
            tooltip = [item.title, item.detail, item.url].compactMap { $0 }
        }
        if let lead, !redacted { tooltip.insert(lead, at: 1) }
        if let until = Self.until(item, now: now, locale: locale, timeZone: timeZone) { parts.append(until) }
        self.parts = parts
    }

    /// "until 14:30" (or "until Tue 14:30" on another day) for an item with a resuming reason
    /// and a `resume_at` still ahead.
    public static func until(_ item: ActivityItem, now: Date, locale: Locale = .current, timeZone: TimeZone = .current) -> String? {
        guard let r = item.knownReason, resuming.contains(r), let t = item.resumeAt, t > now else { return nil }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let f = DateFormatter()
        f.locale = locale
        f.timeZone = timeZone
        let sameDay = cal.isDate(t, inSameDayAs: now)
        let soon = t.timeIntervalSince(now) < 6 * 86400
        f.setLocalizedDateFormatFromTemplate(sameDay ? "jmm" : soon ? "EEEjmm" : "MMMdjmm")
        return "until " + f.string(from: t)
    }
}
