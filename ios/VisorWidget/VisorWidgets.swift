import SwiftUI
import VisorCore
import WidgetKit

@main
struct VisorWidgets: WidgetBundle {
    var body: some Widget {
        BoardWidget()
        BoardActivityWidget()
    }
}

struct BoardWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "Board", provider: BoardProvider()) { entry in
            BoardWidgetView(entry: entry)
                // Clear, so the glass shows: GlassWidgetBackground.m.
                .containerBackground(.clear, for: .widget)
                .environment(\.colorScheme, .dark)
                // The small and Lock Screen sizes have one target: the item they name.
                .widgetURL(entry.board?.rows.first.flatMap { $0.light == nil ? nil : $0.link } ?? URL(string: "visor://open"))
        }
        .configurationDisplayName("Activity")
        .description("What your agents are doing, and what needs you.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular, .accessoryCircular, .accessoryInline])
        .pushHandler(WidgetPush.self)
    }
}

/// Keeps the widget's push token where the app finds it and registers it with the relay.
struct WidgetPush: WidgetPushHandler {
    func pushTokenDidChange(_ info: WidgetPushInfo, widgets: [WidgetInfo]) {
        Prefs.widgetToken = info.token.map { String(format: "%02x", $0) }.joined()
    }
}

struct BoardEntry: TimelineEntry {
    var date: Date
    var board: Board?
    /// The server didn't answer: this is the board as the app last saw it.
    var old = false
}

struct BoardProvider: TimelineProvider {
    func placeholder(in context: Context) -> BoardEntry { BoardEntry(date: Date(), board: Prefs.board) }

    func getSnapshot(in context: Context, completion: @escaping (BoardEntry) -> Void) {
        completion(BoardEntry(date: Date(), board: Prefs.board))
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<BoardEntry>) -> Void) {
        Task {
            let entry = await Self.read()
            completion(Timeline(entries: [entry], policy: .after(Date().addingTimeInterval(15 * 60))))
        }
    }

    static func read() async -> BoardEntry {
        let saved = Prefs.board
        if let saved, saved.demo { return BoardEntry(date: Date(), board: saved) }
        let store = ActivityStore(origin: "phone")
        guard let source = ActivitySource(Prefs.source(), store: store) else { return BoardEntry(date: Date(), board: saved, old: true) }
        do {
            try await source.fetchOnce()
            let board = Board(Prefs.filter.apply(store.visible(sort: Prefs.sort)), directory: store.directory())
            Prefs.board = board
            return BoardEntry(date: Date(), board: board)
        } catch {
            return BoardEntry(date: Date(), board: saved, old: true)
        }
    }
}

struct BoardWidgetView: View {
    var entry: BoardEntry
    @Environment(\.widgetFamily) private var family

    private var summary: BoardSummary { entry.board?.summary ?? BoardSummary() }

    var body: some View {
        switch family {
        case .accessoryInline:
            Label(entry.board == nil ? "Open Visor" : summary.headline, systemImage: summary.symbol ?? "circle.grid.3x3.fill")
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                VStack(spacing: 0) {
                    Text("\(summary.needs > 0 ? summary.needs : summary.working)").font(.title2.weight(.semibold))
                    Image(systemName: summary.needs > 0 ? "exclamationmark.bubble.fill" : "waveform").font(.caption2)
                }
            }
            .accessibilityElement(children: .ignore).accessibilityLabel(summary.headline)
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.board == nil ? "Open Visor" : summary.headline).font(.headline).widgetAccentable()
                if let t = summary.title { Text(t).privacySensitive() }
                if let l = summary.line { Text(l).foregroundStyle(.secondary).privacySensitive() }
            }
            .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
        case .systemSmall: small
        case .systemMedium: rows(2)
        default: rows(6)
        }
    }

    private var small: some View {
        VStack(alignment: .leading, spacing: 4) {
            StillLights(tones: summary.lightTones, width: 11, limit: 8)
            Spacer(minLength: 0)
            if let t = summary.title {
                Text(t).font(.footnote.weight(.medium)).foregroundStyle(Ink.text).lineLimit(2).privacySensitive()
            }
            Text(entry.board == nil ? "Open Visor" : summary.headline).font(.title3.weight(.semibold)).foregroundStyle(Ink.strong)
                .minimumScaleFactor(0.8).lineLimit(1)
            foot
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var foot: some View {
        if entry.old, let at = entry.board?.at {
            Text("As of \(at.formatted(date: .omitted, time: .shortened))").font(.caption2).foregroundStyle(Ink.onGlass)
        } else if summary.needs > 0 {
            Text("\(summary.working) working").font(.caption).foregroundStyle(Ink.onGlass)
        }
    }

    private func rows(_ n: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(entry.board == nil ? "Open Visor" : summary.headline).font(.headline).foregroundStyle(Ink.strong)
                foot
                Spacer(minLength: 4)
                StillLights(tones: summary.lightTones, width: 8, height: 4, limit: 8)
            }
            ForEach(entry.board?.rows.prefix(n) ?? []) { row in
                if let u = row.link { Link(destination: u) { WidgetRow(row: row) } } else { WidgetRow(row: row) }
            }
            Spacer(minLength: 0)
        }
    }
}

struct WidgetRow: View {
    var row: Board.Row

    var body: some View {
        let tone = StateLook.Tone(rawValue: row.tone) ?? .secondary
        let light = row.light.flatMap(StateLook.Tone.init)
        HStack(spacing: 9) {
            Capsule().fill(Color((light ?? .tertiary).led)).frame(width: 4, height: 30)
                .shadow(color: Color((light ?? .tertiary).led).opacity(light == nil ? 0 : 0.7), radius: 4)
            Group {
                if let f = row.icon.flatMap(IconFiles.url), let img = UIImage(contentsOfFile: f.path) {
                    Image(uiImage: img).renderingMode(row.template ? .template : .original).resizable().scaledToFit()
                        .foregroundStyle(Color(hex: row.tint) ?? Ink.text)
                        .clipShape(RoundedRectangle(cornerRadius: row.template ? 0 : 6, style: .continuous))
                } else if let e = row.emoji { Text(e).font(.system(size: 20)) } else { Color.clear }
            }
            .frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.title).font(.subheadline.weight(.medium)).foregroundStyle(Ink.text)
                Text(row.line).font(.caption).foregroundStyle(Ink.onGlass)
            }
            .lineLimit(1).privacySensitive()
            Spacer(minLength: 0)
            if let s = row.symbol { Image(systemName: s).font(.caption.weight(.semibold)).foregroundStyle(Color(tone.text)) }
        }
    }
}
