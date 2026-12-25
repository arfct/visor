import ActivityKit
import Foundation
import VisorCore

/// The board's Live Activity. The app starts it, or the relay does by push-to-start; the content
/// state is `BoardSummary`. The type's name and `server` are on the wire (the plan's push contract).
struct BoardAttributes: ActivityAttributes {
    typealias ContentState = BoardSummary
    var server: String

    /// An update older than this is out of date.
    static let staleAfter: TimeInterval = 15 * 60
}
