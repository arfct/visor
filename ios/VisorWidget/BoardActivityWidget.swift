import ActivityKit
import SwiftUI
import VisorCore
import WidgetKit

/// The board on the Lock Screen and in the Dynamic Island.
struct BoardActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: BoardAttributes.self) { context in
            LockScreen(state: context.state, server: context.attributes.server, stale: context.isStale)
                .activityBackgroundTint(.black)
                .activitySystemActionForegroundColor(.white)
                .widgetURL(URL(string: "visor://open"))
        } dynamicIsland: { context in
            let s = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Mark(state: s).font(.title2).padding(.leading, 10).padding(.top, 6) }
                DynamicIslandExpandedRegion(.trailing) { BeatLights(summary: s, width: 6, limit: 6).padding(.trailing, 10).padding(.top, 10) }
                DynamicIslandExpandedRegion(.center) { Text(s.headline).font(.headline).lineLimit(1) }
                DynamicIslandExpandedRegion(.bottom) { Lead(state: s, stale: context.isStale).padding(.horizontal, 10) }
            } compactLeading: {
                Mark(state: s)
            } compactTrailing: {
                Text("\(s.needs > 0 ? s.needs : s.working)").font(.body.weight(.semibold).monospacedDigit())
                    .foregroundStyle(Color(s.needs > 0 ? s.rowTone.text : StateLook.Tone.green.text))
                    .accessibilityLabel(s.headline)
            } minimal: {
                Mark(state: s)
            }
            .keylineTint(Color(s.lightTones.first?.led ?? StateLook.Tone.green.led))
            .widgetURL(URL(string: "visor://open"))
        }
    }
}

/// What the board comes to: the urgent item's symbol, or three lights while things only work.
private struct Mark: View {
    var state: BoardSummary
    var body: some View {
        if state.needs > 0 {
            Image(systemName: state.symbol ?? "exclamationmark.bubble").foregroundStyle(Color(state.rowTone.text))
        } else {
            HStack(spacing: 2) {
                ForEach(0..<3, id: \.self) { n in
                    BeatLight(color: Color(StateLook.Tone.green.led), led: state.working > 0 ? StateLook.marquee : .none, slot: n, width: 4, height: 12, glow: 1)
                }
            }
        }
    }
}

private struct Lead: View {
    var state: BoardSummary
    var stale: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 1) {
                if let t = state.title { Text(t).font(.subheadline.weight(.medium)).foregroundStyle(Ink.text) }
                if stale { Text("Not heard from lately").font(.footnote).foregroundStyle(Color(StateLook.Tone.amber.text)) }
                else if let l = state.line { Text(l).font(.footnote).foregroundStyle(Ink.dim) }
            }
            .lineLimit(1)
            Spacer(minLength: 8)
            if let s = state.since, !stale {
                Text(Date(timeIntervalSince1970: s), style: .relative).font(.footnote.monospacedDigit()).foregroundStyle(Ink.dim)
                    .multilineTextAlignment(.trailing).lineLimit(1).frame(maxWidth: 90, alignment: .trailing)
            }
        }
    }
}

private struct LockScreen: View {
    var state: BoardSummary
    var server: String
    var stale: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            BeatLights(summary: state, width: 18).frame(maxWidth: .infinity)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(state.headline).font(.title3.weight(.semibold)).foregroundStyle(Ink.strong)
                if state.needs > 0 { Text("\(state.working) working").font(.subheadline).foregroundStyle(Ink.dim) }
                Spacer()
                Text(server).font(.footnote).foregroundStyle(Ink.dim).lineLimit(1)
            }
            Lead(state: state, stale: stale)
        }
        .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 14)
    }
}
