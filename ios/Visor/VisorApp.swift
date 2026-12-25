import RevisionKit
import SwiftUI
@preconcurrency import UserNotifications
import VisorCore

@main
struct VisorApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            BoardView(model: .shared)
                .preferredColorScheme(.dark)
                .statusBarHidden()
                .persistentSystemOverlays(.hidden)
                .onOpenURL { BoardModel.shared.open(link: $0) }
        }
        // `initial`, because a launch can begin in its final phase and then nothing changes. Inactive
        // counts as on screen: a system alert over the app leaves it there. `start` can repeat.
        .onChange(of: phase, initial: true) { _, now in
            if now == .background { BoardModel.shared.pause() } else { BoardModel.shared.start() }
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate, @preconcurrency UNUserNotificationCenterDelegate {
    func application(_ app: UIApplication, didFinishLaunchingWithOptions o: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        Push.shared.start()
        // A screenshot or a shake starts a report. The relay files `visor` in a private repo, because
        // a picture of the board names people's work.
        Feedback.configure(product: "visor")
        Feedback.route = { BoardModel.shared.route }
        return true
    }

    func application(_ app: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken token: Data) {
        Push.shared.alertToken = Push.hex(token)
    }

    func application(_ app: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        Push.shared.failure = error.localizedDescription
    }

    // The completion-handler forms: UIKit wants both answered on the main thread.
    func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .sound])
    }

    func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse,
                                withCompletionHandler done: @escaping () -> Void) {
        if let url = r.notification.request.content.userInfo["url"] as? String { BoardModel.shared.open(url) }
        done()
    }
}
