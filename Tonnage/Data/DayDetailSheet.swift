import SwiftUI
import TonnageCore

/// What actually happened on one calendar day — reached by tapping a day in the DATA
/// "Last 7 days" strip. Sessions are otherwise only reachable by rebuilding their program
/// slot (block → week → day chip), which is no help when the question is "what did I lift
/// on Tuesday?".
struct DayDetailSheet: View {
    let day: Date
    let workouts: [LoggedWorkout]
    let activities: [Activity]
    /// Start (or continue) the next lift session with this day as its date. Today screen only.
    var onLogWorkout: ((Date) -> Void)? = nil
    /// Log a rest day for this day. Today screen only.
    var onLogRest: ((DayType, Date) -> Void)? = nil

    @Environment(HealthKitManager.self) private var health: HealthKitManager?
    @State private var entryKind: ActivityKind?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    /// The workout waiting on delete confirmation.
    @State private var pendingDelete: LoggedWorkout?

    private var cal: Calendar { .current }
    private var dayWorkouts: [LoggedWorkout] {
        // Rest days have no sets or notes, so `hasContent` alone hid them from their own day.
        workouts.filter { cal.isDate($0.date, inSameDayAs: day) && ($0.dayType != .lift || $0.hasContent) }
    }
    private var hasRestEntry: Bool { dayWorkouts.contains { $0.dayType != .lift } }
    private var isToday: Bool { cal.isDateInToday(day) }
    private var canLog: Bool { day <= .now }
    /// When a backdated entry is stamped: now for today, midday for a past day.
    private var logDate: Date {
        isToday ? .now : (cal.date(bySettingHour: 12, minute: 0, second: 0, of: day) ?? day)
    }
    private var dayActivities: [Activity] {
        activities.filter { cal.isDate($0.date, inSameDayAs: day) }
            .sorted { $0.date < $1.date }
    }
    private var isEmpty: Bool { dayWorkouts.isEmpty && dayActivities.isEmpty }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.surface.ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: DS.Spacing.lg) {
                        if isEmpty { emptyState }
                        ForEach(dayWorkouts) { workout in workoutCard(workout) }
                        ForEach(dayActivities) { activity in activityCard(activity) }
                        if canLog { logActions }
                    }
                    .padding(DS.Spacing.lg)
                }
            }
            .navigationTitle(day.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()))
            .navigationBarTitleDisplayMode(.inline)
            .confirmationDialog("Delete this workout?",
                                isPresented: Binding(get: { pendingDelete != nil },
                                                     set: { if !$0 { pendingDelete = nil } }),
                                titleVisibility: .visible,
                                presenting: pendingDelete) { workout in
                Button("Delete workout", role: .destructive) { delete(workout) }
                Button("Cancel", role: .cancel) { pendingDelete = nil }
            } message: { workout in
                Text("Removes \(workout.sessionName.isEmpty ? "this day" : workout.sessionName) and all \(workout.completedSetCount) logged sets from Tonnage. Anything already saved to Apple Health stays there. This can't be undone.")
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.fontWeight(.semibold)
                }
            }
            .sheet(item: $entryKind) { kind in
                if let health {
                    ActivityEntrySheet(kind: kind, date: logDate).environment(health)
                }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: DS.Spacing.sm) {
            Image(systemName: "calendar")
                .font(.system(.largeTitle, weight: .semibold))
                .foregroundStyle(Color.textTertiary)
            Text("Nothing logged").font(DSFont.title).foregroundStyle(Color.textPrimary)
            Text("No lift, rest day, or cardio recorded for this day.")
                .font(.system(.subheadline))
                .foregroundStyle(Color.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, DS.Spacing.xl)
    }

    /// Add something to this day after the fact: a missed workout, a walk, a rest day.
    private var logActions: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.sm) {
            Text(isToday ? "Add to today" : "Forgot to log something?").dsLabel()
            if let onLogWorkout {
                Button {
                    let target = logDate
                    dismiss()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { onLogWorkout(target) }
                } label: { logRow("dumbbell.fill", "Log a workout") }
                .buttonStyle(.plain)
                .accessibilityIdentifier("day.log.workout")
            }
            if health != nil {
                Menu {
                    ForEach(ActivityKind.allCases) { kind in
                        Button { entryKind = kind } label: { Label(kind.label, systemImage: kind.systemImage) }
                    }
                } label: { logRow("figure.walk", "Log an activity") }
                .accessibilityIdentifier("day.log.activity")
            }
            if let onLogRest, !hasRestEntry {
                Menu {
                    Button { onLogRest(.activeRest, logDate) } label: { Label("Active rest", systemImage: "figure.walk") }
                    Button { onLogRest(.fullRest, logDate) } label: { Label("Full rest", systemImage: "bed.double.fill") }
                } label: { logRow("moon.zzz.fill", "Log a rest day") }
                .accessibilityIdentifier("day.log.rest")
            }
        }
    }

    private func logRow(_ icon: String, _ title: String) -> some View {
        HStack(spacing: DS.Spacing.md) {
            Image(systemName: icon)
                .font(.system(.subheadline, weight: .semibold))
                .foregroundStyle(Color.accent)
                .frame(width: 28)
            Text(title).font(.system(.subheadline, weight: .semibold)).foregroundStyle(Color.textPrimary)
            Spacer()
            Image(systemName: "plus").font(.system(.footnote, weight: .bold)).foregroundStyle(Color.textTertiary)
        }
        .padding(DS.Spacing.lg)
        .frame(maxWidth: .infinity)
        .background(Color.surfaceElevated, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
        .contentShape(Rectangle())
    }

    private func delete(_ workout: LoggedWorkout) {
        pendingDelete = nil
        context.delete(workout)
        if context.saveOrReport() {
            Haptics.warning()
            PhoneConnectivity.shared.pushContext()   // the watch drops it too
        } else {
            context.rollback()
        }
    }

    @ViewBuilder private func workoutCard(_ workout: LoggedWorkout) -> some View {
        VStack(alignment: .leading, spacing: DS.Spacing.md) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(workout.dayType == .lift
                         ? (workout.sessionName.isEmpty ? "Workout" : workout.sessionName)
                         : (workout.dayType == .activeRest ? "Active recovery" : "Full rest"))
                        .font(DSFont.title).foregroundStyle(Color.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Block \(String(format: "%02d", workout.blockNumber)) · Week \(workout.weekNumber)")
                        .dsLabel()
                }
                Spacer(minLength: DS.Spacing.sm)
                Menu {
                    Button(role: .destructive) { pendingDelete = workout } label: {
                        Label("Delete workout", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(.subheadline, weight: .bold))
                        .foregroundStyle(Color.textSecondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Workout options")
            }

            if workout.dayType == .lift && workout.completedSetCount > 0 {
                HStack(spacing: DS.Spacing.sm) {
                    totals("\(workout.completedSetCount)", "Sets")
                    totals("\(workout.totalReps)", "Reps")
                    totals(workout.totalVolume.formatted(.number.precision(.fractionLength(0))), "Volume · lb")
                }
                VStack(spacing: DS.Spacing.sm) {
                    ForEach(workout.orderedExercises.filter { $0.completedSetCount > 0 }) { ex in
                        exerciseRow(ex)
                    }
                }
            }

            if !workout.notes.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Notes").dsLabel()
                    Text(workout.notes)
                        .font(.system(.subheadline))
                        .foregroundStyle(Color.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(DS.Spacing.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.surfaceElevated, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
    }

    private func totals(_ value: String, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(DSFont.number).monospacedDigit()
                .foregroundStyle(Color.textPrimary)
                .lineLimit(1).minimumScaleFactor(0.6)
            Text(label).dsLabel()
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, DS.Spacing.sm)
        .background(Color.surfaceElevated2, in: RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous))
    }

    private func exerciseRow(_ ex: LoggedExercise) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(ex.name)
                .font(.system(.subheadline, weight: .semibold))
                .foregroundStyle(Color.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Text(ex.orderedSets.filter { $0.completed && !$0.isWarmup }
                    .map { setSummary($0, in: ex) }
                    .joined(separator: "   "))
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(Color.accent)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// One set in the units that exercise is logged in: load × reps for lifts, the hold
    /// time for planks, time / distance / flights for cardio (never "0 × 0").
    private func setSummary(_ set: LoggedSet, in ex: LoggedExercise) -> String {
        ExerciseLibrary.setSummary(name: ex.name, isCardio: ex.isCardio, weight: set.weight, reps: set.reps,
                                   durationSeconds: set.durationSeconds, distanceMiles: set.distanceMiles,
                                   flights: set.flights)
    }

    private func activityCard(_ activity: Activity) -> some View {
        HStack(spacing: DS.Spacing.md) {
            Image(systemName: activity.kind.systemImage)
                .font(.system(.title3, weight: .semibold))
                .foregroundStyle(Color.accent)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(activity.name.isEmpty ? activity.kind.label : activity.name)
                    .font(.system(.subheadline, weight: .semibold))
                    .foregroundStyle(Color.textPrimary)
                Text(activity.date.formatted(date: .omitted, time: .shortened))
                    .dsLabel()
            }
            Spacer(minLength: DS.Spacing.sm)
            Text("\(activity.durationMinutes) min")
                .font(.system(.subheadline, weight: .bold).monospacedDigit())
                .foregroundStyle(Color.textSecondary)
        }
        .padding(DS.Spacing.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.surfaceElevated, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
    }
}
