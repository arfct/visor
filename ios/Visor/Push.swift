import Foundation
import UIKit
import UserNotifications
import VisorCore

/// Registers this install with the relay (the plan's push contract), when the relay can push.
@MainActor @Observable
final class Push {
    static let shared = Push()

    enum Support { case unknown, no, yes }
    /// Whether the server offers `push_devices`.
    private(set) var support = Support.unknown
    /// The server has this install and will push alerts.
    private(set) var registered = false
    private(set) var allowed: Bool?
    var failure: String?

    @ObservationIgnored var alertToken: String? { didSet { if alertToken != oldValue { send() } } }
    @ObservationIgnored var startToken: String? { didSet { if startToken != oldValue { send() } } }
    @ObservationIgnored var activityToken: String? { didSet { if activityToken != oldValue { send() } } }
    @ObservationIgnored private var endpoint: URL?
    @ObservationIgnored private var sent: Data?
    @ObservationIgnored private var sending: Task<Void, Never>?

    nonisolated static func hex(_ d: Data) -> String { d.map { String(format: "%02x", $0) }.joined() }

    private var device: String {
        if let d = Prefs.defaults.string(forKey: "device") { return d }
        let d = UUID().uuidString.lowercased()
        Prefs.defaults.set(d, forKey: "device")
        return d
    }

    func start() {
        BoardLiveActivity.shared.watchPushes()
        UIApplication.shared.registerForRemoteNotifications()
    }

    func ask() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
        await readAllowed()
        send()
    }

    private func readAllowed() async {
        switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
        case .notDetermined: allowed = nil
        case .denied: allowed = false
        default: allowed = true
        }
    }

    /// Asks the server again whether it can push, and registers.
    func refresh() {
        Task {
            await readAllowed()
            if allowed == nil { await ask() }
            guard let base = URL(string: Prefs.server + "/"), let u = URL(string: ".well-known/activity", relativeTo: base),
                  let (data, _) = try? await URLSession.shared.data(from: u),
                  let d = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
            let path = (d["endpoints"] as? [String: String])?["push_devices"]
            guard (d["capabilities"] as? [String] ?? []).contains("push_devices"), let path else {
                support = .no; registered = false; endpoint = nil
                return
            }
            support = .yes
            endpoint = URL(string: path + "/" + device, relativeTo: base)?.absoluteURL
            // The server may have dropped this install since.
            sent = nil
            send()
        }
    }

    /// Sends the registration a moment after the last change, so the tokens go together.
    func send() {
        guard endpoint != nil else { return }
        sending?.cancel()
        sending = Task {
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, let endpoint else { return }
            let notify = allowed == true ? Notices.Kind.allCases.filter(Notices.enabled).map(\.rawValue) : []
            let sounds = Dictionary(uniqueKeysWithValues: Notices.Kind.allCases.map { ($0.rawValue, NoticeSound.current.file($0) ?? "default") })
            let body: [String: Any?] = [
                "platform": "ios", "topic": "com.artifact.visor", "environment": Self.environment,
                "alert_token": alertToken, "start_token": startToken, "activity_token": activityToken,
                "widget_token": Prefs.widgetToken, "person": Prefs.person, "notify": notify, "sounds": sounds,
                "live_activity": Prefs.liveActivity,
            ]
            guard let data = try? JSONSerialization.data(withJSONObject: body.mapValues { $0 ?? NSNull() }, options: .sortedKeys),
                  data != sent else { return }
            var r = URLRequest(url: endpoint)
            r.httpMethod = "PUT"
            r.httpBody = data
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            guard let (_, response) = try? await URLSession.shared.data(for: r) else { return }
            let ok = (response as? HTTPURLResponse)?.statusCode == 204
            registered = ok && alertToken != nil && allowed == true
            if ok { sent = data }
        }
    }

    func unregister() {
        registered = false; support = .unknown; sent = nil
        sending?.cancel()
        guard let endpoint else { return }
        self.endpoint = nil
        var r = URLRequest(url: endpoint)
        r.httpMethod = "DELETE"
        Task { _ = try? await URLSession.shared.data(for: r) }
    }

    /// Which of Apple's servers this build's tokens belong to. A development build carries its
    /// profile, which says; an App Store or TestFlight build has none.
    static let environment: String = {
        guard let u = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let d = try? Data(contentsOf: u) else {
            #if targetEnvironment(simulator)
            return "sandbox"
            #else
            return "production"
            #endif
        }
        let s = String(decoding: d, as: UTF8.self)
        guard let k = s.range(of: "<key>aps-environment</key>") else { return "production" }
        return s[k.upperBound...].prefix(80).contains("development") ? "sandbox" : "production"
    }()
}
