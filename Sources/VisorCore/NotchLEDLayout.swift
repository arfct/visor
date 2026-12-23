import CoreGraphics

/// How many LEDs represent a lit item on the closed notch strip.
public enum NotchLEDLayout: Int, CaseIterable {
    case standard = 3, compact = 2, single = 1

    /// Center-to-center spacing within a group, also the unit of the LED beat.
    public static let spacing: CGFloat = 8
    private var span: CGFloat { CGFloat(rawValue - 1) * Self.spacing }
    /// Center-to-center spacing between groups. Compact groups leave a full core-width gap.
    public var pitch: CGFloat { span + (self == .standard ? 12 : 14) }
    /// Space from the outer LED's center to the start of the notch's curve.
    private static let edgeRoom: CGFloat = 7

    public var offsets: [CGFloat] {
        (0..<rawValue).map { CGFloat($0) * Self.spacing - span / 2 }
    }

    /// Maximum number of whole groups that fit between the notch's corners.
    public func capacity(flatWidth: CGFloat) -> Int {
        let groupWidth = span + 2 * Self.edgeRoom
        guard flatWidth.isFinite, flatWidth >= groupWidth else { return 0 }
        return 1 + Int((flatWidth - groupWidth) / pitch)
    }

    /// Group centers from left to right, relative to the strip's midpoint. Keep the whole group
    /// on the flat part of the strip, and show as many items as fit without changing their order.
    public func centers(count: Int, flatWidth: CGFloat) -> [CGFloat] {
        let n = max(0, min(count, capacity(flatWidth: flatWidth)))
        let mid = CGFloat(n - 1) / 2
        return (0..<n).map { (CGFloat($0) - mid) * pitch }
    }

    /// The lit items that fit on the strip, in display order (left to right).
    public func indicatedItems(in items: [ActivityItem], flatWidth: CGFloat) -> [ActivityItem] {
        Array(items.lazy.filter { StateLook($0).led.isLit }.prefix(capacity(flatWidth: flatWidth)))
    }

    /// Where the strip's LEDs land in the list, whose rows always have three lights.
    public var statusIndices: [Int] {
        switch self {
        case .standard: return [0, 1, 2]
        case .compact: return [0, 2]
        case .single: return [1]
        }
    }
}
