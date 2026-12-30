import Revision
import SwiftUI
import UIKit
import VisorCore

struct SettingsView: View {
    let model: BoardModel
    @State private var push = Push.shared
    @State private var server = Prefs.server
    @AppStorage("person", store: Prefs.defaults) private var person: String?
    @AppStorage("sort", store: Prefs.defaults) private var sort = ActivitySort.status.rawValue
    @AppStorage("showBackground", store: Prefs.defaults) private var background = false
    @AppStorage("showCI", store: Prefs.defaults) private var ci = false
    @AppStorage("liveActivity", store: Prefs.defaults) private var live = true
    @AppStorage("notify.input", store: Prefs.defaults) private var input = true
    @AppStorage("notify.done", store: Prefs.defaults) private var done = true
    @AppStorage("notify.failed", store: Prefs.defaults) private var failed = false
    @AppStorage(NoticeSound.key, store: Prefs.defaults) private var sound = NoticeSound.standard.rawValue
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Show") {
                    Picker("Sort by", selection: $sort) {
                        ForEach(ActivitySort.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
                    }
                    Toggle("Background tasks", isOn: $background)
                    Toggle("CI runs", isOn: $ci)
                }
                Section {
                    if push.allowed == false {
                        Button("Allow notifications in Settings") {
                            if let u = URL(string: UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(u) }
                        }
                    }
                    Toggle(Notices.Kind.input.title, isOn: $input)
                    Toggle(Notices.Kind.done.title, isOn: $done)
                    Toggle(Notices.Kind.failed.title, isOn: $failed)
                    Picker("Sound", selection: $sound) {
                        ForEach(NoticeSound.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
                    }
                } header: { Text("Notify when a chat") } footer: { Text(pushNote) }
                Section {
                    Toggle("Live Activity", isOn: $live)
                } footer: { Text("Shows on the Lock Screen and in the Dynamic Island while something is working or needs you.") }
                Section {
                    TextField("Address", text: $server)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .onSubmit(connect)
                    if server != Prefs.server { Button("Connect", action: connect).disabled(address == nil) }
                    Picker("Show items for", selection: $person) {
                        Text("Everyone").tag(String?.none)
                        ForEach(choices, id: \.id) { Text($0.name).tag(String?.some($0.id)) }
                    }
                } header: { Text("Server") } footer: { Text(serverNote) }
                Section { FeedbackButton() } footer: { Text("You can also take a screenshot or shake the phone. The picture shows what is on screen, so check it before you send.") }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .onChange(of: person) { model.choose(person: person) }
            .onChange(of: sound) {
                NoticeSound.current.preview()
                push.send()
            }
            .onChange(of: [sort, "\(background)", "\(ci)", "\(live)", "\(input)", "\(done)", "\(failed)"]) {
                model.changed()
                push.send()
            }
        }
        .tint(Color(StateLook.Tone.green.led))
        .onAppear { model.route = "/settings" }
        .onDisappear { model.route = "/board" }
    }

    /// The people who have items now, and the chosen one when none of theirs is listed.
    private var choices: [ActivityFilter.Person] {
        guard let person, !model.users.contains(where: { $0.id == person }) else { return model.users }
        return model.users + [.init(id: person, name: model.directory.people[person]?.name ?? person)]
    }

    private var address: String? {
        let s = server.trimmingCharacters(in: .whitespaces)
        guard let u = URL(string: s), ["http", "https"].contains(u.scheme ?? ""), u.host != nil else { return nil }
        return s.hasSuffix("/") ? String(s.dropLast()) : s
    }

    private func connect() {
        guard let a = address, a != Prefs.server else { return }
        server = a
        model.use(server: a)
    }

    private var pushNote: String {
        switch push.support {
        case .no: return "This server can't push yet, so notifications arrive only while Visor is open."
        case .yes where push.registered: return "Sent by \(Prefs.serverHost), also while Visor is closed."
        case .yes: return "This phone isn't registered for push. \(push.failure ?? "")"
        case .unknown: return ""
        }
    }

    private var serverNote: String {
        switch model.status.health {
        case .ok: return "Connected."
        case .unavailable: return "Not answering: \(model.status.message ?? "unknown")."
        default: return "Connecting."
        }
    }
}
