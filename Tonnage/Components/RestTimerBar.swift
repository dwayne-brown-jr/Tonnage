import SwiftUI
import TonnageCore

/// Floating rest-timer bar: time left, a progress bar, the exercise and controls.
/// Sits above the tab bar while a rest is active.
struct RestTimerBar: View {
    @Environment(RestTimer.self) private var timer

    var body: some View {
        HStack(spacing: DS.Spacing.sm) {
            ring
            VStack(alignment: .leading, spacing: 2) {
                Text(timer.phase == .done ? "Rest Complete" : "Resting").dsLabel()
                // Wraps to a second line rather than truncating — the exercise name is
                // the point of this label.
                Text(displayLabel)
                    .font(.system(.subheadline, weight: .semibold))
                    .foregroundStyle(Color.textPrimary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                progressBar.padding(.top, 2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            controls
        }
        .padding(.leading, DS.Spacing.md)
        .padding(.trailing, DS.Spacing.sm)
        .padding(.vertical, DS.Spacing.sm)
        // Opaque top step, not a material: the bar floats over cards, and a blur at card
        // brightness let the content scrolling beneath read through at the same level.
        .background(Color.surfaceElevated2, in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
                .strokeBorder(Color.accent.opacity(0.45), lineWidth: 1)
        )
        .padding(.horizontal, DS.Spacing.md)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private var displayLabel: String {
        if timer.phase == .done { return "Go — next set" }
        return timer.label.isEmpty ? "Next set" : timer.label
    }

    /// Time left as a plain number (a check when done).
    private var ring: some View {
        Group {
            if timer.phase == .done {
                Image(systemName: "checkmark")
                    .font(.system(.title2, weight: .bold))
                    .foregroundStyle(Color.accent)
                    .symbolEffect(.bounce, value: timer.phase == .done)
            } else {
                Text(mmss(timer.remainingSeconds))
                    .font(.system(.title2, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(Color.textPrimary)
                    .contentTransition(.numericText(countsDown: true))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
        }
        .frame(width: 62, alignment: .leading)
    }

    /// How much of the rest has gone, along the foot of the bar.
    private var progressBar: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.10))
                Capsule().fill(Color.accent)
                    .frame(width: geo.size.width * (timer.phase == .done ? 1 : 1 - timer.progress))
                    .animation(.linear(duration: 0.25), value: timer.progress)
            }
        }
        .frame(height: 4)
    }

    @ViewBuilder private var controls: some View {
        if timer.phase == .running {
            pill("+30") { timer.addTime(30) }
                .accessibilityLabel("Add 30 seconds")
            pill("Skip", prominent: true) { withAnimation(DS.spring) { timer.skip() } }
        } else {
            pill("Done", prominent: true) { withAnimation(DS.spring) { timer.skip() } }
        }
    }

    private func pill(_ title: String, prominent: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(.subheadline, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(prominent ? Color.onAccent : Color.textPrimary)
                .lineLimit(1)
                .padding(.horizontal, 12)
                .frame(minWidth: 52, minHeight: 44)    // full tap target; never squeezed by the label
                .background(
                    RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous)
                        .fill(prominent ? Color.accent : Color.surfaceElevated)
                )
                .overlay {
                    if !prominent {
                        RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous)
                            .strokeBorder(Color.hairline, lineWidth: DS.Stroke.hairline)
                    }
                }
        }
        .buttonStyle(.plain)
        .fixedSize()
    }

    private func mmss(_ seconds: Int) -> String {
        String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}
