import Foundation

/// The whole board in a few words and lights: what the phone's Live Activity and widget show
/// (docs/plans/2026-12-25-ios-app.md). Its JSON is the Live Activity's content state, which the
/// relay's push sender writes too (arfct/multiplexer, `mux/push.py`): change one, change both.
public struct BoardSummary: Codable, Hashable, Sendable {
    /// `running` and `queued` items.
    public var working: Int
    /// `user_action`, `needs_input`, `blocked` and `failed` items.
    public var needs: Int
    /// The tones of the lit items, most urgent first, at most `maxLights`.
    public var lights: [String]
    /// How each of `lights` beats (`StateLook.LED.name`), in the same order: a blocked item and a
    /// failed one are both red, but only the first flashes. Nil from a sender that leaves it out.
    public var beats: [String]?
    /// The most urgent lit item: its title, second line, row tone, symbol, and when it entered its
    /// state, in epoch seconds. All nil when nothing is lit.
    public var title: String?
    public var line: String?
    public var tone: String?
    public var symbol: String?
    public var since: Double?

    public static let maxLights = 12
    public static let maxText = 120

    public static let needing: Set<ActivityItem.State> = [.userAction, .needsInput, .blocked, .failed]
    public static let workingStates: Set<ActivityItem.State> = [.running, .queued]

    public init(working: Int = 0, needs: Int = 0, lights: [String] = [], beats: [String]? = nil, title: String? = nil, line: String? = nil,
                tone: String? = nil, symbol: String? = nil, since: Double? = nil) {
        self.working = working; self.needs = needs; self.lights = lights; self.beats = beats; self.title = title
        self.line = line; self.tone = tone; self.symbol = symbol; self.since = since
    }

    /// `items` in the store's order, already filtered. A private item's words are hidden (2.7).
    public init(_ items: [ActivityItem]) {
        let lit = Self.urgent(items.filter { StateLook($0).led.isLit })
        self.init(working: items.filter { Self.workingStates.contains($0.state) }.count,
                  needs: items.filter { Self.needing.contains($0.state) }.count,
                  lights: lit.prefix(Self.maxLights).map { StateLook($0).ledTone.rawValue },
                  beats: lit.prefix(Self.maxLights).compactMap { StateLook($0).led.name })
        guard let lead = lit.first else { return }
        let look = StateLook(lead)
        title = ActivityItem.clip(lead.isPrivate ? RowText.privateTitle : lead.title, Self.maxText)
        line = Self.line(lead).map { ActivityItem.clip($0, Self.maxText) }
        tone = look.rowTone.rawValue
        symbol = look.symbol
        since = lead.stateSince?.timeIntervalSince1970
    }

    /// `items` by `StateLook.ledRank`, then the newest state first. Not `updatedAt`, which moves with
    /// every tool call and would keep changing the lead. The relay orders them the same way.
    public static func urgent(_ items: [ActivityItem]) -> [ActivityItem] {
        items.sorted {
            let a = StateLook.ledRank($0.state), b = StateLook.ledRank($1.state)
            if a != b { return a < b }
            let s = $0.stateSince ?? .distantPast, t = $1.stateSince ?? .distantPast
            return s != t ? s > t : $0.key < $1.key
        }
    }

    /// An item's second line outside the app: only the reason or state of a private one.
    public static func line(_ item: ActivityItem) -> String? {
        guard item.isPrivate else { return StateLook.line(item) }
        return item.knownReason.flatMap { StateLook.phrases[$0] } ?? item.state.rawValue.replacingOccurrences(of: "_", with: " ")
    }

    /// Whether there is anything for a Live Activity to show.
    public var isQuiet: Bool { working == 0 && needs == 0 }

    /// "2 need you", "3 working", or "All quiet".
    public var headline: String {
        if needs > 0 { return needs == 1 ? "1 needs you" : "\(needs) need you" }
        return working > 0 ? "\(working) working" : "All quiet"
    }

    public var lightTones: [StateLook.Tone] { lights.map { StateLook.Tone(rawValue: $0) ?? .secondary } }

    /// Each light's tone and beat. Without `beats`, running's white works and the rest hold a shallow beat.
    public var leds: [(tone: StateLook.Tone, led: StateLook.LED)] {
        lightTones.enumerated().map { n, tone in
            let named = beats.flatMap { n < $0.count ? StateLook.LED(name: $0[n]) : nil }
            return (tone, named ?? (tone == .white ? StateLook.marquee : .steady(brightness: 1)))
        }
    }
    public var rowTone: StateLook.Tone { tone.flatMap(StateLook.Tone.init) ?? .secondary }
}
