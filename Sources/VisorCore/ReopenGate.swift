import Foundation

/// Tells a person opening Visor again from the reopen macOS may send because its notification was
/// clicked. The two look the same, and the reopen can come before or after the click.
public struct ReopenGate {
    /// How long before its click a reopen can come. A reopen waits this long before it counts.
    public static let lead: TimeInterval = 0.4
    /// How long after its click was handled a reopen can come. Opening the chat's app can hold
    /// the main thread, so Visor may see the reopen well after macOS sent it.
    public static let trail: TimeInterval = 2
    private var click: ClosedRange<Date>?

    public init() {}

    /// A click that macOS delivered at `start` and Visor finished handling at `end`.
    public mutating func clicked(from start: Date, to end: Date) { click = start...max(start, end) }

    /// Whether a reopen seen at `t` belongs to a click, asked once `lead` has passed.
    public func isFromClick(reopenedAt t: Date) -> Bool {
        guard let click else { return false }
        return t >= click.lowerBound.addingTimeInterval(-Self.lead) && t <= click.upperBound.addingTimeInterval(Self.trail)
    }
}
