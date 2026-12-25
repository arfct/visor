import Foundation

/// How a state and reason are drawn (plan 2026-12-05-state-reasons, V3), as data with no AppKit,
/// so the app maps tones to colours and symbol names to images and the tables can be tested.
/// Colour comes from the state; the reason changes the symbol and, for `blocked` + `rate_limit`,
/// the tone.
public struct StateLook: Equatable, Sendable {
    public enum Tone: String, Sendable, CaseIterable {
        case white, green, greenDim, orange, amber, red, blue, purple, secondary, tertiary

        /// Where the tone sits in the Euclid palette (arfct/quantum): its hue, the step an LED
        /// lights at, and the step it takes as a symbol or text on the dark panel. Chromatic LEDs
        /// light at their hue's natural step, where it has the most chroma; symbols at the 400,
        /// as the catalogue draws a project's mark on dark. A dim tone is a darker step of its hue,
        /// never the bright one made transparent.
        public var swatch: (hue: Euclid.Hue, led: Int, text: Int) {
            switch self {
            // Running's light: the palette's lightest neutral, bright white.
            case .white: return (.neutral, 50, 100)
            case .green: return (.green, Euclid.natural[.green]!, 400)
            case .greenDim: return (.green, 700, 700)
            case .orange: return (.orange, Euclid.natural[.orange]!, 400)
            case .amber: return (.amber, Euclid.natural[.amber]!, 300)
            case .red: return (.red, Euclid.natural[.red]!, 450)
            // Blue's natural step, the 750, is dark on black; it lights at the 600, red's row.
            case .blue: return (.blue, 600, 450)
            case .purple: return (.purple, Euclid.natural[.purple]!, 400)
            case .secondary: return (.neutral, 550, 550)
            case .tertiary: return (.neutral, 750, 750)
            }
        }

        /// The tone's LED colour.
        public var led: Euclid.P3 { let s = swatch; return Euclid.color(s.hue, s.led) }
        /// The tone as a symbol or text.
        public var text: Euclid.P3 { let s = swatch; return Euclid.color(s.hue, s.text) }
    }

    public enum LED: Equatable, Sendable {
        /// No LED under the notch; the item is listed only.
        case none
        /// Active: beats hard (`LEDWave.working`). A flashing one beats twice as often and goes
        /// nearly dark between beats (`LEDWave.attention`).
        case active(flashing: Bool)
        /// Lit at `brightness` (0...1), with a shallow beat (`LEDWave.quiet`).
        case steady(brightness: Double)

        public var isLit: Bool { self != .none }

        /// The light's beat as `BoardSummary.beats` names it; nil when unlit.
        public var name: String? {
            switch self {
            case .none: return nil
            case let .active(flashing): return flashing ? "attention" : "working"
            case let .steady(brightness): return brightness < 1 ? "faint" : "quiet"
            }
        }

        /// The lit LED of that name; nil for a name this version doesn't know.
        public init?(name: String) {
            switch name {
            case "attention": self = StateLook.flashing
            case "working": self = StateLook.marquee
            case "quiet": self = .steady(brightness: 1)
            case "faint": self = .steady(brightness: 0.4)
            default: return nil
            }
        }

        /// The brightest the light gets on its wave, 0 to 1.
        public var peak: Double {
            switch self {
            case .none: return 0
            case .active: return 1
            case let .steady(brightness): return brightness
            }
        }
    }

    /// The LED's colour, when it has one.
    public var ledTone: Tone
    public var led: LED
    /// The row's colour: its status lights when unlit, and its state symbol.
    public var rowTone: Tone
    /// An SF Symbols name for the row, or none.
    public var symbol: String?

    /// Reasons that clear by themselves: `blocked` is drawn amber, not red, for these.
    public static let selfClearing: Set<ActivityItem.Reason> = [.rateLimit]

    /// The light of something that wants the person: `needs_input` in amber, `blocked` in red,
    /// and an unread item that is waiting or otherwise unlit in green.
    public static let flashing = LED.active(flashing: true)
    /// Work going on: the slower beat.
    public static let marquee = LED.active(flashing: false)

    /// The LED and row colour of each state (V3 table, first columns).
    static let byState: [ActivityItem.State: (led: LED, ledTone: Tone, row: Tone)] = [
        // A to-do that can stay open for days: a shallow beat, so it marks the strip without
        // pulling the eye the way `needs_input` does.
        .userAction: (.steady(brightness: 1), .purple, .purple),
        .needsInput: (flashing, .amber, .amber),
        .blocked: (flashing, .red, .red),
        .running: (marquee, .white, .green),
        .queued: (.steady(brightness: 0.4), .green, .greenDim),
        // Running's white, dim and with the shallow beat: open, with nothing under way.
        .waiting: (.steady(brightness: 0.4), .white, .secondary),
        .failed: (.steady(brightness: 1), .red, .red),
        .cancelled: (.none, .tertiary, .tertiary),
        .done: (.none, .tertiary, .tertiary),
        .idle: (.none, .tertiary, .tertiary),
    ]

    /// The row symbol of each state with no reason, or a reason not in `symbols`.
    static let defaultSymbol: [ActivityItem.State: String] = [
        .userAction: "flag",
        .needsInput: "ellipsis.bubble",
        .blocked: "exclamationmark.triangle",
        .queued: "clock",
        .failed: "xmark",
        .cancelled: "circle.slash",
        .done: "checkmark",
    ]

    /// The row symbol for a reason with a state (V3 table, last column).
    static let symbols: [ActivityItem.State: [ActivityItem.Reason: String]] = [
        .needsInput: [.permission: "lock", .question: "questionmark", .plan: "checklist", .review: "eye", .auth: "key"],
        .blocked: [.checks: "xmark.circle", .rateLimit: "hourglass", .quota: "hourglass", .auth: "key",
                   .offline: "wifi.slash", .conflict: "arrow.triangle.merge", .stalled: "pause",
                   .budget: "gauge.with.dots.needle.67percent"],
        .running: [.background: "square.stack", .delegated: "arrow.triangle.branch", .starting: "circle.dotted"],
        .queued: [.starting: "circle.dotted"],
        .waiting: [.interrupted: "stop", .review: "eye", .error: "exclamationmark.circle"],
        .failed: [.timeout: "clock.badge.exclamationmark"],
        .done: [.skipped: "forward"],
        .idle: [.scheduled: "calendar", .paused: "pause", .external: "arrow.up.forward.square", .snoozed: "moon.zzz"],
    ]

    /// A short phrase for the row's second line when the item has no `ask` or `detail`.
    public static let phrases: [ActivityItem.Reason: String] = [
        .permission: "Needs permission", .question: "Has a question", .plan: "Plan to approve",
        .review: "Ready for review", .auth: "Needs sign-in", .rateLimit: "Rate limited",
        .quota: "Out of quota", .checks: "Checks failed", .conflict: "Merge conflict",
        .stalled: "Stalled", .offline: "Offline", .error: "Error", .budget: "Over budget",
        .timeout: "Timed out", .refused: "Refused", .starting: "Waiting for a runner",
        .background: "Working in the background", .interrupted: "Interrupted",
        .scheduled: "Scheduled", .paused: "Paused", .user: "Cancelled",
        .superseded: "Superseded", .expired: "Expired", .skipped: "Skipped",
        .external: "Waiting elsewhere", .snoozed: "Snoozed", .delegated: "Delegated",
    ]

    public init(state: ActivityItem.State, reason: ActivityItem.Reason?) {
        let s = Self.byState[state]!
        led = s.led
        ledTone = s.ledTone
        rowTone = s.row
        if state == .blocked, let reason, Self.selfClearing.contains(reason) {
            ledTone = .amber
            rowTone = .amber
        }
        symbol = reason.flatMap { Self.symbols[state]?[$0] } ?? Self.defaultSymbol[state]
    }

    /// The look of an item: its state with its reason when that is known and valid (3.2). An
    /// unread item (2.6) that is `waiting`, or whose state lights no LED, flashes green like
    /// `needs_input`, so a finished turn nobody has read stands out under the notch; any other lit
    /// state keeps its own colour.
    public init(_ item: ActivityItem) {
        self.init(state: item.state, reason: item.knownReason)
        if item.unread && (item.state == .waiting || !led.isLit) {
            led = Self.flashing
            ledTone = .green
        }
    }

    /// How dark a light is when off: its colour mixed this far toward black. Lights dim by mixing
    /// toward black, not by turning transparent, so an off light is still its own colour.
    public static let offMix = 0.5

    /// The factor a light's colour is multiplied by at `level` (0 off, 1 fully lit): 1 when lit,
    /// `1 - offMix` when off, in a straight line between.
    public static func shade(_ level: Double) -> Double {
        1 - offMix * (1 - max(0, min(1, level)))
    }

    /// The row's second line: `ask`, else `detail`, else the reason's phrase.
    public static func line(_ item: ActivityItem) -> String? {
        item.ask ?? item.detail ?? item.knownReason.flatMap { phrases[$0] }
    }

    /// The order of lit items under the notch, most urgent first.
    public static func ledRank(_ s: ActivityItem.State) -> Int {
        [ActivityItem.State.userAction, .needsInput, .blocked, .failed, .running, .queued, .waiting].firstIndex(of: s) ?? 7
    }
}
