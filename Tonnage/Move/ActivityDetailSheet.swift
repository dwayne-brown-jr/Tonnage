import SwiftUI
import SwiftData
import TonnageCore

/// Read-only detail for a logged MOVE activity — tap a row to open it. Shows what Tonnage
/// actually stores (duration, distance, derived pace, flights, notes). Rich Apple-only stats
/// (heart rate, elevation, per-mile splits) live in the Fitness app and aren't duplicated here.
struct ActivityDetailSheet: View {
    let activity: Activity
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @State private var shareItem: ShareImageItem?
    @State private var confirmDelete = false

    /// The import path stamps this exact string into `detail`; treat it as provenance, not notes.
    private var isImported: Bool { activity.detail == "Imported from Apple Health" }
    private var hasNotes: Bool {
        !activity.detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isImported
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.surface.ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: DS.Spacing.lg) {
                        hero
                        metricsGrid
                        if isImported { importedBadge }
                        if hasNotes { notesCard }
                        Button(role: .destructive) {
                            confirmDelete = true
                        } label: {
                            Label("Delete activity", systemImage: "trash")
                                .font(.system(.subheadline, weight: .semibold))
                                .foregroundStyle(Color.danger)
                                .frame(maxWidth: .infinity, minHeight: 48)
                                .background(Color.danger.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .padding(.top, DS.Spacing.sm)
                    }
                    .padding(DS.Spacing.lg)
                    .padding(.bottom, DS.Spacing.xl)
                }
            }
            .navigationTitle("Activity")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(action: share) {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .tint(.accent)
                    .accessibilityLabel("Share activity")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }.fontWeight(.semibold).tint(.accent)
                }
            }
        }
        .tint(.accent)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .preferredColorScheme(.dark)
        .sheet(item: $shareItem) { ShareSheet(items: [$0.activityItem]) }
        .confirmationDialog("Delete this activity?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                context.delete(activity)
                context.saveOrReport()
                Haptics.warning()
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    /// Share this activity as a branded card — same flow as a logged lift on TRAIN.
    @MainActor private func share() {
        guard let img = ShareCardRenderer.image(ActivityShareCard(activity: activity)) else { return }
        Haptics.impact(.light)
        shareItem = ShareImageItem(image: img)
    }

    // MARK: Hero

    private var hero: some View {
        HStack(spacing: DS.Spacing.md) {
            ZStack {
                Circle().fill(Color.accent.opacity(0.15))
                Image(systemName: activity.kind.systemImage)
                    .font(.system(.title, weight: .semibold))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(Color.accent)
            }
            .frame(width: 60, height: 60)

            VStack(alignment: .leading, spacing: 3) {
                Text(activity.name)
                    .font(DSFont.title)
                    .foregroundStyle(Color.textPrimary)
                    .lineLimit(2).minimumScaleFactor(0.7)
                Text(dateLine)
                    .font(DSFont.callout)
                    .foregroundStyle(Color.textSecondary)
                Text(timeRange)
                    .font(DSFont.numberSm)
                    .monospacedDigit()
                    .foregroundStyle(Color.textTertiary)
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: Metrics

    private var metricsGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: DS.Spacing.sm) {
            stat("Duration", durationText, "")
            if let d = activity.distanceMiles, d > 0 {
                stat("Distance", CoachEngine.fmt(d), "mi")
                if let pace = paceText { stat("Avg pace", pace, "/mi") }
            }
            if let c = activity.activeCalories, c > 0 {
                stat("Active cal", "\(c)", "cal")
            }
            if let f = activity.flights, f > 0 {
                stat("Flights", "\(f)", "")
            }
        }
    }

    private func stat(_ label: String, _ value: String, _ unit: String) -> some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            Text(label)
                .font(.system(.caption2, weight: .semibold))
                .foregroundStyle(Color.textTertiary)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(DSFont.numberXL)
                    .monospacedDigit()
                    .foregroundStyle(Color.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)   // shrink long values (e.g. pace "23'40\"") instead of wrapping
                if !unit.isEmpty {
                    Text(unit)
                        .font(DSFont.numberSm)
                        .foregroundStyle(Color.textSecondary)
                }
            }
        }
        // maxHeight fills each grid cell to its row's height so every card matches, even if one
        // value is taller; lineLimit(1) above keeps them uniform in the first place.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .padding(DS.Spacing.md)
        .background(Color.surfaceElevated, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label): \(value) \(unit)")
    }

    private var importedBadge: some View {
        HStack(spacing: DS.Spacing.sm) {
            Image(systemName: "heart.fill")
                .font(.system(.caption, weight: .semibold))
                .foregroundStyle(Color.accent)
            Text("Imported from Apple Health. Open the Fitness app for heart rate, elevation, and splits.")
                .font(.system(.caption2))
                .foregroundStyle(Color.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(DS.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.surfaceElevated, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
    }

    private var notesCard: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            Text("Notes").dsLabel()
            Text(activity.detail)
                .font(DSFont.body)
                .foregroundStyle(Color.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(DS.Spacing.md)
        .background(Color.surfaceElevated, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
    }

    // MARK: Derived

    private var dateLine: String {
        activity.date.formatted(.dateTime.weekday(.wide).month(.wide).day())
    }

    /// Apple-style "1:44 PM – 2:55 PM", treating the stored date as the start.
    private var timeRange: String {
        let start = activity.date.formatted(.dateTime.hour().minute())
        guard activity.durationMinutes > 0 else { return start }
        let end = activity.date.addingTimeInterval(Double(activity.durationMinutes) * 60)
        return "\(start) – \(end.formatted(.dateTime.hour().minute()))"
    }

    private var durationText: String {
        let m = activity.durationMinutes
        return m >= 60 ? "\(m / 60)h \(m % 60)m" : "\(m)m"
    }

    /// Min/mile in Apple's mm'ss"/mi form. Nil when there's no distance to divide by.
    private var paceText: String? {
        guard let d = activity.distanceMiles, d > 0, activity.durationMinutes > 0 else { return nil }
        let secPerMile = (Double(activity.durationMinutes) * 60) / d
        return String(format: "%d'%02d\"", Int(secPerMile) / 60, Int(secPerMile) % 60)
    }
}

#Preview("Activity detail") {
    ActivityDetailSheet(activity: Activity(
        name: "Outdoor Walk", kind: .walk, durationMinutes: 69,
        distanceMiles: 3.69, detail: "Imported from Apple Health",
        date: .now.addingTimeInterval(-4200)))
        .preferredColorScheme(.dark)
}
