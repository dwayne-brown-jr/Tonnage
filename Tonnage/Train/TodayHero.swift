import SwiftUI
import TonnageCore

// MARK: - Greeting

/// Date eyebrow + time-of-day greeting that opens the Train tab.
struct TodayGreeting<Trailing: View>: View {
    @AppStorage(ProfileStore.Key.name) private var name = ""
    @Environment(\.dynamicTypeSize) private var typeSize
    @ViewBuilder var trailing: Trailing

    private var firstName: String {
        name.split(separator: " ").first.map(String.init) ?? ""
    }
    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: .now)
        let part = hour < 12 ? "Good morning" : (hour < 18 ? "Good afternoon" : "Good evening")
        return firstName.isEmpty ? part : "\(part), \(firstName)"
    }

    var body: some View {
        if typeSize.isAccessibilitySize {
            // No room beside the greeting: let it wrap and put the block menu under it.
            VStack(alignment: .leading, spacing: DS.Spacing.sm) {
                titles
                trailing
            }
        } else {
            HStack(alignment: .lastTextBaseline) {
                titles
                Spacer(minLength: DS.Spacing.sm)
                trailing
            }
        }
    }

    private var titles: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(Date.now.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()))
                .font(.system(.subheadline, weight: .medium))
                .foregroundStyle(Color.textSecondary)
            Text(greeting)
                .font(.system(.title, weight: .bold))
                .foregroundStyle(Color.textPrimary)
                .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                .minimumScaleFactor(0.7)
        }
    }
}

// MARK: - Week strip

/// This calendar week, one pill per day: trained days tinted with a check, today solid.
struct WeekDayStrip: View {
    let workouts: [LoggedWorkout]
    /// Tapping a past day or today opens what was logged that day.
    var onSelect: ((Date) -> Void)? = nil

    var body: some View {
        let cal = Calendar.current
        let trained = TrainingCalendar.setsByDay(workouts, calendar: cal)
        let days = TrainingCalendar.weekDays(containing: .now, calendar: cal)
        let rested = Set(workouts.filter { $0.dayType != .lift }.map { cal.startOfDay(for: $0.date) })
        HStack(spacing: 6) {
            ForEach(days, id: \.self) { day in
                let isToday = cal.isDateInToday(day)
                let done = trained[cal.startOfDay(for: day)] != nil
                let rest = !done && rested.contains(cal.startOfDay(for: day))
                VStack(spacing: 6) {
                    Text(day.formatted(.dateTime.weekday(.narrow)))
                        .font(.system(.caption2, weight: .semibold))
                        .foregroundStyle(isToday ? Color.onAccent.opacity(0.7) : Color.textTertiary)
                    ZStack {
                        if done {
                            Image(systemName: "checkmark")
                                .font(.system(.footnote, weight: .heavy))
                                .foregroundStyle(isToday ? Color.onAccent : Color.accent)
                                .transition(.scale(scale: 0.2).combined(with: .opacity))
                        } else if rest {
                            Image(systemName: "moon.zzz.fill")
                                .font(.system(.footnote, weight: .bold))
                                .foregroundStyle(isToday ? Color.onAccent : Color.textSecondary)
                                .transition(.scale(scale: 0.2).combined(with: .opacity))
                        } else {
                            Text(day.formatted(.dateTime.day()))
                                .font(.system(.subheadline, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(isToday ? Color.onAccent : (day > .now ? Color.textTertiary : Color.textSecondary))
                        }
                    }
                    .frame(height: 20)
                    .animation(.spring(response: 0.4, dampingFraction: 0.5), value: done)
                    .animation(.spring(response: 0.4, dampingFraction: 0.5), value: rest)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(
                    isToday ? Color.accent : (done ? Color.accent.opacity(0.14) : Color.surfaceElevated),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(isToday || done ? Color.clear : Color.hairline, lineWidth: DS.Stroke.hairline))
                .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .onTapGesture {
                    guard day <= .now, let onSelect else { return }
                    Haptics.selection()
                    onSelect(day)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityAddTraits(day <= .now && onSelect != nil ? .isButton : [])
                .accessibilityLabel(day.formatted(.dateTime.weekday(.wide).month().day()))
                .accessibilityIdentifier(isToday ? "train.day.today" : "train.day")
                .accessibilityValue((isToday ? "Today. " : "") + (done ? "Trained" : (rest ? "Rest day" : "No lift logged")))
            }
        }
    }
}

// MARK: - Session hero

/// The session on deck as one big card with a single Start / Resume action that opens
/// the workout player.
struct SessionHeroCard: View {
    let sessionName: String
    let focus: String
    let weekLabel: String
    let exerciseCount: Int
    let doneSets: Int
    let totalSets: Int
    let onStart: () -> Void

    private var fraction: Double { totalSets > 0 ? Double(doneSets) / Double(totalSets) : 0 }
    private var isDone: Bool { totalSets > 0 && doneSets >= totalSets }
    private var inProgress: Bool { doneSets > 0 && !isDone }

    private var eyebrow: String {
        (isDone ? "Completed" : (inProgress ? "In progress" : "Up next")) + " · " + weekLabel
    }
    private var detail: String {
        var parts: [String] = []
        if !focus.isEmpty { parts.append(focus) }
        parts.append("\(exerciseCount) \(exerciseCount == 1 ? "exercise" : "exercises")")
        if inProgress || isDone { parts.append("\(Int((fraction * 100).rounded()))% done") }
        else { parts.append("\(totalSets) sets") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.sm) {
            Text(eyebrow)
                .font(.system(.footnote, weight: .semibold))
                .foregroundStyle(Color.accent)
            Text(sessionName)
                .font(.system(.largeTitle, weight: .bold))
                .foregroundStyle(Color.textPrimary)
                .lineLimit(2)
                .minimumScaleFactor(0.6)
            Text(detail)
                .font(.system(.subheadline))
                .foregroundStyle(Color.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.14))
                    Capsule().fill(Color.accent).frame(width: geo.size.width * fraction)
                }
            }
            .frame(height: 4)
            .padding(.top, DS.Spacing.sm)
            .animation(DS.spring, value: fraction)

            Button {
                Haptics.impact(.medium)
                onStart()
            } label: {
                Label(isDone ? "View summary" : (inProgress ? "Resume" : "Start workout"),
                      systemImage: isDone ? "checkmark" : "play.fill")
                    .font(.system(.headline, weight: .semibold))
                    .foregroundStyle(Color.onAccent)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(Color.accent, in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(.top, DS.Spacing.sm)
            .accessibilityIdentifier("train.hero.start")
        }
        .padding(DS.Spacing.lg)
        .padding(.top, 96)   // room for the backdrop to read as the card's "image"
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { SessionArtwork(sessionName: sessionName, focus: focus, dim: 0.3) }
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
    }
}

// MARK: - Plan lists

/// "Next in your plan": the week's other sessions. Tapping one puts it in the hero.
struct PlanList: View {
    struct Item: Identifiable {
        let id: Int            // index into the program's sessions
        let name: String
        let focus: String
        let exerciseCount: Int
        let done: Bool
    }
    let items: [Item]
    let onSelect: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.sm) {
            Text("Next in your plan")
                .font(.system(.title3, weight: .bold))
                .foregroundStyle(Color.textPrimary)
            VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { n, item in
                    Button {
                        Haptics.selection()
                        onSelect(item.id)
                    } label: {
                        HStack(spacing: DS.Spacing.md) {
                            SessionArtwork(sessionName: item.name, focus: item.focus, dim: 0.35, glyphSize: 44)
                                .frame(width: 52, height: 52)
                                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name)
                                    .font(.system(.headline, weight: .semibold))
                                    .foregroundStyle(Color.textPrimary)
                                Text([item.focus, "\(item.exerciseCount) exercises"].filter { !$0.isEmpty }.joined(separator: " · "))
                                    .font(.system(.footnote))
                                    .foregroundStyle(Color.textSecondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                            if item.done {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(.title3))
                                    .foregroundStyle(Color.accent)
                                    .accessibilityLabel("Done this week")
                            } else {
                                Image(systemName: "chevron.right")
                                    .font(.system(.footnote, weight: .bold))
                                    .foregroundStyle(Color.textTertiary)
                            }
                        }
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if n < items.count - 1 {
                        Rectangle().fill(Color.hairline).frame(height: DS.Stroke.hairline).padding(.leading, 68)
                    }
                }
            }
            .padding(.horizontal, DS.Spacing.md)
            .padding(.vertical, DS.Spacing.xs)
            .background(Color.surfaceElevated, in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
        }
    }
}

/// "Recently completed": the last few logged lifts. Tapping one opens that day.
struct RecentSessionsList: View {
    let workouts: [LoggedWorkout]
    let onSelect: (Date) -> Void

    private var recent: [LoggedWorkout] {
        Array(workouts.filter { $0.dayType == .lift && $0.completedSetCount > 0 }
            .sorted { $0.date > $1.date }
            .prefix(3))
    }

    var body: some View {
        if !recent.isEmpty {
            VStack(alignment: .leading, spacing: DS.Spacing.sm) {
                Text("Recently completed")
                    .font(.system(.title3, weight: .bold))
                    .foregroundStyle(Color.textPrimary)
                VStack(spacing: 0) {
                    ForEach(Array(recent.enumerated()), id: \.element.persistentModelID) { n, w in
                        Button {
                            Haptics.selection()
                            onSelect(w.date)
                        } label: {
                            HStack(spacing: DS.Spacing.md) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(w.sessionName.isEmpty ? "Workout" : w.sessionName)
                                        .font(.system(.headline, weight: .semibold))
                                        .foregroundStyle(Color.textPrimary)
                                    Text(w.date.formatted(.relative(presentation: .named, unitsStyle: .wide)).capitalized(with: nil)
                                         + " · \(w.completedSetCount) sets")
                                        .font(.system(.footnote))
                                        .foregroundStyle(Color.textSecondary)
                                }
                                Spacer(minLength: 0)
                                Text(w.totalVolume.formatted(.number.precision(.fractionLength(0))))
                                    .font(.system(.headline, weight: .bold))
                                    .monospacedDigit()
                                    .foregroundStyle(Color.textPrimary)
                                + Text(" lb")
                                    .font(.system(.footnote))
                                    .foregroundStyle(Color.textSecondary)
                            }
                            .padding(.vertical, 12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if n < recent.count - 1 {
                            Rectangle().fill(Color.hairline).frame(height: DS.Stroke.hairline)
                        }
                    }
                }
                .padding(.horizontal, DS.Spacing.md)
                .padding(.vertical, DS.Spacing.xs)
                .background(Color.surfaceElevated, in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
            }
        }
    }
}
