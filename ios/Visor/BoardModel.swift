import SwiftUI
import UIKit
import VisorCore
import WidgetKit

/// The board on screen: one activity server's items, filtered and sorted, and what follows from
/// each change (the Live Activity, notifications, the widget).
@MainActor @Observable
final class BoardModel {
    static let shared = BoardModel()

    private(set) var items: [ActivityItem] = []
    /// `items` with those idle for more than an hour apart, for the More line.
    private(set) var split = ActivitySplit()
    private(set) var summary = BoardSummary()
    private(set) var directory = ActivityDirectory()
    /// The people the server's items can be shown for.
    private(set) var users: [ActivityFilter.Person] = []
    /// Whether the board asks whose items to show: once per server, when it has two or more people's.
    private(set) var asking = false
    private(set) var status = SourceStatus(id: "server")
    /// Private items whose words the person has asked to see, until the app closes.
    var revealed: Set<String> = []
    /// What a `visor://add` link asks for, until the person answers.
    var proposal: AddLink.Proposal?
    var linkError: String?

    @ObservationIgnored let store = ActivityStore(origin: "phone")
    @ObservationIgnored private var source: ActivitySource?
    @ObservationIgnored private var notices = ChatNotices()
    @ObservationIgnored private var failed: Set<String>?
    @ObservationIgnored private var savedAt = Date.distantPast
    @ObservationIgnored private var saveLater: Task<Void, Never>?
    /// The screen a feedback report names.
    var route = "/board"
    let demo = ProcessInfo.processInfo.arguments.contains("-demo")
    /// With `-demo`, asks whose items to show, as if for the first time.
    private let demoAsks = ProcessInfo.processInfo.arguments.contains("-ask")

    private init() {
        if let c = Prefs.defaults.dictionary(forKey: "cleared") as? [String: String] { store.restoreCleared(c) }
        store.onCleared = { Prefs.defaults.set($0, forKey: "cleared") }
        store.observe { MainActor.assumeIsolated { BoardModel.shared.changed() } }
    }

    // MARK: Connection

    func start() {
        if demo {
            if items.isEmpty {
                if demoAsks { Prefs.person = nil; Prefs.personAsked = false }
                Demo.seed(store)
            }
            return
        }
        if source == nil {
            source = ActivitySource(Prefs.source(), store: store)
            source?.start()
        }
        Push.shared.refresh()
    }

    /// iOS is about to suspend the app: close the stream so it reconnects at once on return.
    func pause() {
        source?.stop()
        source = nil
        save()
    }

    /// Switches to another server.
    func use(server: String) {
        pause()
        // Removal belongs to the old server, so it goes before the address changes.
        Push.shared.unregister()
        store.removePath("remote:server")
        store.setStatus(SourceStatus(id: "server"))
        Prefs.server = server
        Prefs.person = nil
        Prefs.personAsked = false
        notices = ChatNotices()
        failed = nil
        start()
    }

    /// Shows only this person's items, or everyone's for nil, and doesn't ask again.
    func choose(person: String?) {
        Prefs.person = person
        Prefs.personAsked = true
        changed()
        Push.shared.send()
    }

    // MARK: Changes

    /// Reads the store again; also called when a filter setting changes.
    func changed() {
        let all = store.visible(sort: Prefs.sort)
        directory = store.directory()
        users = ActivityFilter.users(in: all, directory: directory)
        let ask = users.count > 1 && Prefs.person == nil && !Prefs.personAsked && (!demo || demoAsks)
        if ask != asking { withAnimation(.snappy) { asking = ask } }
        let shown = Prefs.filter.apply(all)
        if shown != items { withAnimation(.snappy) { items = shown } }
        resplit()
        let sum = BoardSummary(shown)
        if sum != summary { summary = sum }
        if let s = store.status(of: "server") { status = s }
        guard status.lastOK != nil || demo else { return }
        BoardLiveActivity.shared.show(sum, server: serverName)
        announce(shown)
        saveSoon()
    }

    /// Moves rows under the More line as they pass the hour; the view calls this twice a minute,
    /// because no change arrives for a row that sits idle.
    func resplit() {
        let parts = ActivitySplit(items)
        if parts != split { withAnimation(.snappy) { split = parts } }
    }

    var serverName: String {
        items.first { !$0.origin.isEmpty && $0.via == nil }.map { store.originName($0.origin) } ?? Prefs.serverHost
    }

    /// Posts what changed, unless the server pushes it.
    private func announce(_ shown: [ActivityItem]) {
        let changes = notices.changes(in: shown)
        let failing = shown.filter { $0.state == .failed }
        let new = failed.map { old in failing.filter { !old.contains($0.key) } } ?? []
        failed = Set(failing.map(\.key))
        guard !Push.shared.registered, !demo else { return }
        for c in changes {
            let kind: Notices.Kind = c.change == .input ? .input : .done
            if Notices.enabled(kind) { Notices.post(c.item, kind, line: c.line) }
        }
        if Notices.enabled(.failed) { new.forEach { Notices.post($0, .failed, line: BoardSummary.line($0) ?? "Failed") } }
    }

    // MARK: The widget's copy

    /// The widget's board, at most every 20 seconds while the app is open. iOS doesn't count
    /// reloads from an app in front against the widget's budget.
    private func saveSoon() {
        guard saveLater == nil else { return }
        let wait = max(1, 20 - Date().timeIntervalSince(savedAt))
        saveLater = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            self?.save()
        }
    }

    private func save() {
        saveLater?.cancel(); saveLater = nil
        guard status.lastOK != nil || demo else { return }
        savedAt = Date()
        let board = Board(items, directory: directory, demo: demo)
        if let old = Prefs.board, old.summary == board.summary, old.rows == board.rows, old.demo == board.demo { return }
        Prefs.board = board
        WidgetCenter.shared.reloadAllTimelines()
    }

    // MARK: Opening

    func tap(_ item: ActivityItem) {
        if item.isPrivate, !revealed.contains(item.key) { revealed.insert(item.key); return }
        store.markRead(item)
        open(item.url, web: item.webURL)
    }

    /// Opens the item in its own app, or its web page when no app takes it.
    func open(_ url: String?, web: String? = nil) {
        attempt(PhoneLink.candidates(url: url, web: web)[...])
    }

    private func attempt(_ rest: ArraySlice<(url: URL, appOnly: Bool)>) {
        guard let next = rest.first else { return }
        UIApplication.shared.open(next.url, options: next.appOnly ? [.universalLinksOnly: true] : [:]) { ok in
            if !ok { self.attempt(rest.dropFirst()) }
        }
    }

    /// A tap on a widget row. The widget's own copy has the address when the app has just started.
    private func open(key: String) {
        if let i = items.first(where: { $0.key == key }) {
            guard !i.isPrivate else { return }
            store.markRead(i)
            open(i.url, web: i.webURL)
        } else if let r = Prefs.board?.rows.first(where: { $0.id == key }) { open(r.url, web: r.web) }
    }

    func open(link: URL) {
        if let key = PhoneLink.itemKey(link) { return open(key: key) }
        do {
            switch try AddLink.parse(link.absoluteString, existing: [Prefs.source()]) {
            case .open: break
            case .add(let p) where p.source.kind == "activity": proposal = p
            case .add: linkError = "Visor for iPhone reads activity servers only."
            }
        } catch { linkError = "\(error)" }
    }
}
