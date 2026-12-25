import ActivityKit
import Foundation
import VisorCore

/// Starts, updates and ends the board's one Live Activity while the app runs. Away from the app,
/// the relay's pushes do.
@MainActor
final class BoardLiveActivity {
    static let shared = BoardLiveActivity()
    typealias Live = ActivityKit.Activity<BoardAttributes>

    private var last: BoardSummary?
    private var watched: Set<String> = []
    /// The person swiped it away: it stays gone until the board has been quiet.
    private var dismissed = false

    private var current: Live? { Live.activities.first { $0.activityState == .active || $0.activityState == .stale } }

    func show(_ s: BoardSummary, server: String) {
        guard Prefs.liveActivity, ActivityAuthorizationInfo().areActivitiesEnabled else { return end() }
        if s.isQuiet { dismissed = false; return end() }
        let content = ActivityContent(state: s, staleDate: Date().addingTimeInterval(BoardAttributes.staleAfter),
                                      relevanceScore: s.needs > 0 ? 100 : 50)
        if let a = current {
            watch(a)
            guard s != last else { return }
            last = s
            let id = a.id
            Task.detached { await Live.activities.first { $0.id == id }?.update(content) }
            return
        }
        guard !dismissed else { return }
        let attributes = BoardAttributes(server: server)
        // Without the push entitlement a token can't be had; the activity still works in the app.
        guard let a = (try? Live.request(attributes: attributes, content: content, pushType: .token))
            ?? (try? Live.request(attributes: attributes, content: content, pushType: nil)) else { return }
        last = s
        watch(a)
    }

    func end() {
        last = nil
        guard !Live.activities.isEmpty else { return }
        Push.shared.activityToken = nil
        Task.detached { for a in Live.activities { await a.end(nil, dismissalPolicy: .immediate) } }
    }

    /// Follows activities the relay starts, and the token that lets it start one.
    func watchPushes() {
        Task {
            for await t in Live.pushToStartTokenUpdates { Push.shared.startToken = Push.hex(t) }
        }
        Task {
            for await a in Live.activityUpdates { watch(a) }
        }
    }

    private func watch(_ a: Live) {
        guard watched.insert(a.id).inserted else { return }
        let id = a.id
        Task {
            for await t in a.pushTokenUpdates { Push.shared.activityToken = Push.hex(t) }
        }
        Task {
            for await s in a.activityStateUpdates where s == .dismissed || s == .ended {
                if s == .dismissed, last != nil { dismissed = true }
                watched.remove(id)
            }
        }
    }
}
