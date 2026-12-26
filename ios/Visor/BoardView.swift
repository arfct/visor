import SwiftUI
import VisorCore

struct BoardView: View {
    @Bindable var model: BoardModel
    /// Whether the rows under the More line are on show, until the app leaves the screen.
    @State private var more = false
    @Environment(\.scenePhase) private var phase
    @State private var settings = ProcessInfo.processInfo.arguments.contains("-settings")

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .top) {
                Color.black
                list(top: geo.safeAreaInsets.top)
                LightStrip(items: model.items)
                    .frame(height: 150)
                    .padding(.top, geo.safeAreaInsets.top)
            }
            .ignoresSafeArea()
        }
        .onChange(of: phase) { if phase == .background { more = false } }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                model.resplit()
            }
        }
        .sheet(isPresented: $settings) { SettingsView(model: model) }
        .alert("Use this server?", isPresented: Binding(get: { model.proposal != nil }, set: { if !$0 { model.proposal = nil } }),
               presenting: model.proposal) { p in
            Button("Use \(p.name)") { model.use(server: p.source.url) }
            Button("Cancel", role: .cancel) {}
        } message: { p in
            Text("\(p.source.url)\nIt replaces \(Prefs.serverHost).")
        }
        .alert("The link didn't work", isPresented: Binding(get: { model.linkError != nil }, set: { if !$0 { model.linkError = nil } })) {
            Button("OK") {}
        } message: { Text(model.linkError ?? "") }
    }

    private func list(top: CGFloat) -> some View {
        List {
            header.padding(.top, top + 30).padding(.bottom, 10).plainRow()
            if model.asking { PersonPrompt(users: model.users, save: model.choose).padding(.bottom, 10).plainRow() }
            if model.split.current.isEmpty { empty.plainRow() }
            rows(model.split.current)
            if !model.split.older.isEmpty {
                moreLine(model.split.older.count).plainRow()
                if more { rows(model.split.older) }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollIndicators(.hidden)
        .environment(\.defaultMinListRowHeight, 1)
        .contentMargins(.bottom, 40, for: .scrollContent)
    }

    private func rows(_ items: [ActivityItem]) -> some View {
        ForEach(items, id: \.key) { item in
            Button { model.tap(item) } label: {
                RowView(item: item, revealed: model.revealed.contains(item.key), elsewhere: nil, directory: model.directory)
            }
            .buttonStyle(RowPress())
            .plainRow()
            .swipeActions(edge: .trailing) {
                if ActivityStore.clearable(item) {
                    Button("Clear") { model.store.clearError(item) }.tint(.euclid(.neutral, 700))
                }
            }
            .contextMenu { menu(item) }
        }
    }

    /// Shows or hides the rows idle for more than an hour, below it.
    private func moreLine(_ count: Int) -> some View {
        Button { withAnimation(.snappy) { more.toggle() } } label: {
            HStack(spacing: 12) {
                Color.clear.frame(width: 4, height: 1)  // `RowLights`' column
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                    .rotationEffect(.degrees(more ? 90 : 0)).frame(width: 34)
                Text("\(count) more").font(.subheadline.weight(.medium))
                Spacer(minLength: 0)
            }
            .foregroundStyle(Ink.dim)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPress())
        .accessibilityLabel("\(count) more, idle for more than an hour")
        .accessibilityValue(more ? "Expanded" : "Collapsed")
    }

    @ViewBuilder private func menu(_ item: ActivityItem) -> some View {
        if !item.isPrivate || model.revealed.contains(item.key) {
            ForEach(Array((item.links ?? []).enumerated()), id: \.offset) { _, l in
                Button(l.label) { model.open(l.url) }
            }
            if let u = (item.webURL ?? item.url).flatMap(URL.init), u.scheme?.hasPrefix("http") == true { ShareLink(item: u) }
        }
        if item.unread { Button("Mark as read") { model.store.markRead(item) } }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 3) {
                Text(model.status.lastOK == nil && !model.demo ? "Visor" : model.summary.headline)
                    .font(.largeTitle.weight(.semibold)).foregroundStyle(Ink.strong)
                    .contentTransition(.numericText())
                Text(subtitle).font(.subheadline).foregroundStyle(reachable ? Ink.dim : Color(StateLook.Tone.amber.text))
            }
            Spacer()
            Button { settings = true } label: {
                Image(systemName: "gearshape").font(.title3).foregroundStyle(Ink.dim).frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Settings")
        }
    }

    private var reachable: Bool { model.demo || model.status.health != .unavailable }

    private var subtitle: String {
        if !reachable {
            let when = model.status.lastOK.map { ". Last heard \($0.formatted(date: .omitted, time: .shortened))" } ?? ""
            return "Can't reach \(Prefs.serverHost)\(when)"
        }
        if model.status.lastOK == nil && !model.demo { return "Connecting to \(Prefs.serverHost)" }
        var parts: [String] = []
        if model.summary.needs > 0 { parts.append("\(model.summary.working) working") }
        if let p = Prefs.person { parts.append(model.directory.people[p]?.name ?? p) }
        parts.append(model.serverName)
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private var empty: some View {
        if !reachable {
            VStack(alignment: .leading, spacing: 12) {
                Text("This server is on your tailnet. Connect Tailscale on this phone, then come back.")
                    .foregroundStyle(Ink.text)
                Button("Open Tailscale") { model.open("tailscale://", web: "https://apps.apple.com/app/tailscale/id1470499037") }
                    .buttonStyle(.bordered)
            }.padding(.top, 20)
        } else if model.status.lastOK != nil {
            Text("Nothing is running, and nothing needs you.").foregroundStyle(Ink.dim).padding(.top, 20)
        }
    }
}

private extension View {
    func plainRow() -> some View {
        listRowBackground(Color.clear).listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 16))
    }
}

/// Asks whose items to show. Everyone's show until Save.
private struct PersonPrompt: View {
    var users: [ActivityFilter.Person]
    var save: (String?) -> Void
    @State private var person: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text("Show items for").foregroundStyle(Ink.text)
                Picker("Show items for", selection: $person) {
                    Text("Everyone").tag(String?.none)
                    ForEach(users, id: \.id) { Text($0.name).tag(String?.some($0.id)) }
                }
                .labelsHidden().pickerStyle(.menu).tint(Ink.strong)
                Spacer(minLength: 0)
                Button("Save") { save(person) }.buttonStyle(.bordered).tint(Color(StateLook.Tone.green.led))
            }
            Text("You can change this in Settings.").font(.footnote).foregroundStyle(Ink.dim)
        }
        .padding(.leading, 16).padding(.trailing, 12).padding(.vertical, 12)
        .background(Color.euclid(.neutral, 950), in: RoundedRectangle(cornerRadius: 20))
    }
}

private struct RowPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.5 : 1)
    }
}

struct RowView: View {
    var item: ActivityItem
    var revealed: Bool
    var elsewhere: String?
    var directory: ActivityDirectory

    var body: some View {
        let text = RowText(item, revealed: revealed, elsewhere: elsewhere)
        let look = StateLook(item)
        let icon = RowIcon.of(item, directory: directory)
        // A title's emoji stands in for a missing icon, and then leaves the title.
        let emoji = icon == nil && !text.redacted ? RowText.prefixEmoji(text.title) : nil
        HStack(spacing: 12) {
            RowLights(item: item)
            Group {
                if let emoji { Text(emoji.emoji).font(.system(size: 26)) } else { IconView(icon: icon, item: item) }
            }
            .frame(width: 34, height: 34)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(emoji?.rest ?? text.title).font(.body.weight(.medium))
                        .foregroundStyle(item.state == .idle ? Ink.dim : Ink.text).lineLimit(1)
                    if item.unread { Circle().fill(Color(StateLook.Tone.green.led)).frame(width: 7, height: 7).accessibilityLabel("unread") }
                    if item.pinned { Image(systemName: "pin.fill").font(.caption2).foregroundStyle(Ink.dim).accessibilityLabel("pinned") }
                }
                TimelineView(.periodic(from: .now, by: 30)) { time in
                    Text((text.parts + [Self.age(item.updatedAt, now: time.date)]).joined(separator: " · "))
                        .font(.footnote).foregroundStyle(Ink.dim).lineLimit(1)
                }
                if let p = item.progress, item.state == .running, !text.redacted {
                    ProgressView(value: p).tint(Color(hex: item.color) ?? Color(look.ledTone.led)).padding(.top, 3)
                }
            }
            Spacer(minLength: 0)
            if let s = look.symbol {
                Image(systemName: s).font(.footnote.weight(.semibold)).foregroundStyle(Color(look.rowTone.text))
                    .frame(width: 24).accessibilityLabel(item.knownReason?.rawValue ?? item.state.rawValue)
            }
        }
        .frame(minHeight: 60)
        .contentShape(Rectangle())
    }

    static func age(_ d: Date, now: Date = Date()) -> String {
        let s = now.timeIntervalSince(d)
        if s < 60 { return "now" }
        if s < 3600 { return "\(Int(s / 60))m" }
        if s < 86400 { return "\(Int(s / 3600))h" }
        return "\(Int(s / 86400))d"
    }
}
