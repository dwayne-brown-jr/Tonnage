import SwiftUI
import TonnageCore

/// A full-width strip that scrolls the block's wins past ("Bench Press +10 lb ·
/// Back Squat +20 lb · 4 PRs"). A quiet status bar for the Data tab: monospaced text on
/// a bordered surface, loops seamlessly, and holds still when Reduce Motion is on.
struct TickerBand: View {
    let items: [String]
    /// Points per second.
    var speed: CGFloat = 28

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var runWidth: CGFloat = 0

    var body: some View {
        // The band is a fixed-height strip; the scrolling text is laid over it, so its
        // (very wide) natural width never reaches the page's layout.
        Color.surfaceElevated
            .frame(maxWidth: .infinity)
            .frame(height: 34)
            .overlay(alignment: .top) { Color.hairline.frame(height: DS.Stroke.hairline) }
            .overlay(alignment: .bottom) { Color.hairline.frame(height: DS.Stroke.hairline) }
            .overlay(alignment: .leading) {
                if reduceMotion {
                    run.padding(.leading, DS.Spacing.screen)
                } else {
                    TimelineView(.animation) { context in
                        let t = context.date.timeIntervalSinceReferenceDate
                        let offset = runWidth > 0
                            ? -CGFloat(t).truncatingRemainder(dividingBy: runWidth / speed) * speed : 0
                        HStack(spacing: 0) { run; run }
                            .offset(x: offset)
                    }
                }
            }
            .clipped()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(items.joined(separator: ", ").lowercased())
    }

    /// One copy of the items, each followed by a separator, measured so the loop wraps
    /// exactly where the second copy starts.
    private var run: some View {
        HStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                Text(item)
                    .font(DSFont.mono)
                    .foregroundStyle(Color.textSecondary)
                Text("  ·  ")
                    .font(DSFont.mono)
                    .foregroundStyle(Color.accent)
            }
        }
        .fixedSize()
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { runWidth = $0 }
    }
}

#Preview("Ticker") {
    TickerBand(items: ["Back Squat +20 lb", "Bench Press +10 lb", "Romanian Deadlift +10 lb", "4 PRs", "12/20 sessions"])
        .padding(.vertical)
        .background(Color.surface)
        .preferredColorScheme(.dark)
}
