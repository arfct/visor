import Foundation

/// Tells a person opening Visor again from the reopen macOS may send because its notification was
/// clicked. The two look the same, and the reopen can come before or after the click.
public struct ReopenGate {
    /// How far apart a click and its reopen can be. A reopen waits this long before it counts.
    public static let window: TimeInterval = 0.4
    private var lastClick: Date?

    public init() {}

    public mutating func clicked(at t: Date) { lastClick = t }

    /// Whether a reopen that came at `t` belongs to a click, asked once `window` has passed.
    public func isFromClick(reopenedAt t: Date) -> Bool {
        lastClick.map { abs($0.timeIntervalSince(t)) <= Self.window } ?? false
    }
}
