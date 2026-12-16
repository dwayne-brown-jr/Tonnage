import SwiftUI
import SwiftData
import Charts
import UIKit
import TonnageCore

/// Which curve the progression chart plots: the raw heaviest set, or its estimated 1RM
/// (which normalizes across rep ranges, so it's the truer strength trend).
private enum ProgressionMetric: String, CaseIterable {
    case topSet = "Top Set"
    case e1RM = "e1RM"
}

/// DATA: block summary, adherence + PR feed, weekly volume, and per-exercise top-set
/// progression. PRs span all blocks (lifetime); everything else is block-scoped.
struct DataView: View {
    @Query(sort: \LoggedWorkout.weekNumber) private var workouts: [LoggedWorkout]
    @Query(sort: \Program.createdAt) private var programs: [Program]
    @Query(sort: \Activity.date, order: .reverse) private var activities: [Activity]
    @Environment(HealthKitManager.self) private var health
    @AppStorage("currentBlock") private var currentBlock = 1

    @State private var selectedExercise: String?
    @State private var scrubWeek: Int?
    @State private var showWeightEntry = false
    @State private var shareItem: ShareImageItem?
    @State private var showWorkoutPicker = false
    @State private var progressionMetric: ProgressionMetric = .topSet
    @State private var detailDay: DayRef?

    /// DATA is scoped to the active block so volume/progression don't mix mesocycles.
    private var scoped: [LoggedWorkout] { workouts.filter { $0.blockNumber == currentBlock } }
    private var names: [String] { Analytics.loggedExerciseNames(scoped) }
    private var volume: [Analytics.WeekVolume] { Analytics.weeklyVolume(scoped) }
    private var hasData: Bool { Analytics.totalSets(scoped) > 0 }
    /// Sets per day across every block — the month cards are calendar-scoped, not block-scoped.
    private var monthSets: [Date: Int] { TrainingCalendar.setsByDay(workouts) }
    private var muscleWeek: Int? { Analytics.latestLoggedWeek(scoped) }
    private var weekSummary: Analytics.WeekSummary? { muscleWeek.map { Analytics.weekSummary(scoped, week: $0) } }
    private var weeklyPRs: [PRMoment] {
        guard let wk = muscleWeek else { return [] }
        return recentPRs.filter { $0.blockNumber == currentBlock && $0.weekNumber == wk }
    }
    private var muscleVolume: [Analytics.MuscleVolume] {
        guard let wk = muscleWeek else { return [] }
        return Analytics.setsPerMuscle(scoped.filter { $0.weekNumber == wk })
    }

    private var sessionsPerWeek: Int { programs.first?.orderedSessions.count ?? 0 }
    private var adherence: BlockAdherence {
        AdherenceEngine.computeBlock(workouts: workouts, blockNumber: currentBlock,
                                     sessionsPerWeek: sessionsPerWeek)
    }
    /// PRs are tracked across the whole training history, not just the current block.
    private var recentPRs: [PRMoment] { PersonalRecords.recentPRs(in: workouts, limit: 5) }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.surface.ignoresSafeArea()
                ScrollView {
                    VStack(spacing: DS.Spacing.lg) {
                        if hasData {
                            headline
                            highlights
                            if !tickerItems.isEmpty {
                                // Full-bleed: runs edge to edge past the screen margin.
                                TickerBand(items: tickerItems)
                                    .padding(.horizontal, -DS.Spacing.screen)
                            }
                        }
                        if monthSets.values.contains(where: { $0 > 0 }) {
                            ProgressSection(workouts: workouts) { day in
                                detailDay = DayRef(date: day)
                            }
                        }
                        if hasRecentDays { weekStripCard }
                        if hasData {
                            weeklyCard
                            if sessionsPerWeek > 0 { adherenceCard }
                            if !recentPRs.isEmpty { prsCard }
                            muscleVolumeCard
                            volumeCard
                            progressionCard
                            standardsCard
                            bodyweightCard
                        } else {
                            EmptyStateView(systemImage: "chart.line.uptrend.xyaxis",
                                           title: "No Data Yet",
                                           message: "Log a few sets in Train and your progression shows up here.")
                                .frame(minHeight: 360)
                        }
                        bodyNavCard
                    }
                    .padding(.horizontal, DS.Spacing.screen)
                    .padding(.vertical, DS.Spacing.lg)
                    .padding(.bottom, DS.Spacing.xxl)
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) { header }
            .toolbar(.hidden, for: .navigationBar)
        }
        .tint(.accent)
        .onAppear { syncSelection() }
        .onChange(of: names) { _, _ in syncSelection() }
        .task { if health.hasRequested { await health.refresh() } }
        .sheet(isPresented: $showWeightEntry) {
            WeightEntrySheet { pounds in Task { await health.saveBodyMass(pounds: pounds) } }
        }
        .sheet(item: $shareItem) { ShareSheet(items: [$0.activityItem]) }
        .sheet(isPresented: $showWorkoutPicker) { WorkoutPickerSheet(workouts: shareableWorkouts) }
        .sheet(item: $detailDay) { ref in
            DayDetailSheet(day: ref.date, workouts: workouts, activities: activities)
        }
    }

    // MARK: Last 7 days strip

    private enum DayStatus { case lift, activeRest, fullRest, cardio, empty }

    private var last7Days: [Date] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: .now)
        return (0..<7).reversed().compactMap { cal.date(byAdding: .day, value: -$0, to: today) }
    }
    private var hasRecentDays: Bool { last7Days.contains { dayStatus(on: $0) != .empty } }

    private func dayStatus(on day: Date) -> DayStatus {
        let cal = Calendar.current
        if workouts.contains(where: { cal.isDate($0.date, inSameDayAs: day) && $0.dayType == .lift && $0.completedSetCount > 0 }) { return .lift }
        if workouts.contains(where: { cal.isDate($0.date, inSameDayAs: day) && $0.dayType == .fullRest }) { return .fullRest }
        if workouts.contains(where: { cal.isDate($0.date, inSameDayAs: day) && $0.dayType == .activeRest }) { return .activeRest }
        if activities.contains(where: { cal.isDate($0.date, inSameDayAs: day) }) { return .cardio }
        return .empty
    }

    private var weekStripCard: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.md) {
            HStack(spacing: 0) {
                Text("Last 7 Days").dsLabel()
                InfoPopoverButton(title: "Last 7 Days",
                    message: "Your week at a glance — Lift, Active Rest, Full Rest, or Cardio per day. Rest days you log in Train show up here, and a long run without a full rest will nudge you to take one.")
            }
            HStack(spacing: DS.Spacing.xs) {
                ForEach(last7Days, id: \.self) { day in
                    Button {
                        Haptics.selection()
                        detailDay = DayRef(date: day)
                    } label: {
                        dayCell(day)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(DS.Spacing.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.surfaceElevated, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous).strokeBorder(Color.hairline, lineWidth: DS.Stroke.hairline))
    }

    private func dayCell(_ day: Date) -> some View {
        let status = dayStatus(on: day)
        let isToday = Calendar.current.isDateInToday(day)
        let letter = day.formatted(.dateTime.weekday(.narrow))
        return VStack(spacing: 6) {
            Text(letter)
                .font(.system(.caption2, weight: .semibold))
                .foregroundStyle(isToday ? Color.accent : Color.textTertiary)
            ZStack {
                Circle()
                    .fill(status == .lift ? Color.accent.opacity(0.18) : Color.surfaceElevated2)
                    .overlay(Circle().strokeBorder(isToday ? Color.accent : Color.clear, lineWidth: 1.5))
                Image(systemName: dayIcon(status))
                    .font(.system(.subheadline, weight: .semibold))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(dayTint(status))
            }
            .frame(width: 38, height: 38)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(day.formatted(.dateTime.weekday(.wide).month().day()))
        .accessibilityValue(dayStatusWord(status))
        .accessibilityHint("Opens what you logged this day")
    }

    private func dayStatusWord(_ s: DayStatus) -> String {
        switch s {
        case .lift:       "Lift"
        case .activeRest: "Active rest"
        case .fullRest:   "Full rest"
        case .cardio:     "Cardio"
        case .empty:      "Nothing logged"
        }
    }

    private func dayIcon(_ s: DayStatus) -> String {
        switch s {
        case .lift:       "dumbbell.fill"
        case .activeRest: "figure.walk"
        case .fullRest:   "bed.double.fill"
        case .cardio:     "figure.run"
        case .empty:      "minus"
        }
    }
    private func dayTint(_ s: DayStatus) -> Color {
        switch s {
        case .lift:                          Color.accent
        case .activeRest, .fullRest, .cardio: Color.textSecondary
        case .empty:                          Color.textTertiary
        }
    }

    // MARK: Sharing

    /// Logged lift sessions with completed sets, most recent first — what's shareable.
    private var shareableWorkouts: [LoggedWorkout] {
        workouts.filter { $0.dayType == .lift && $0.completedSetCount > 0 }
            .sorted { $0.date > $1.date }
    }

    private var shareMenu: some View {
        Menu {
            if !shareableWorkouts.isEmpty {
                Button { showWorkoutPicker = true } label: { Label("Share a Workout…", systemImage: "dumbbell.fill") }
            }
            if let s = weekSummary {
                Button { shareWeekSummary(s) } label: { Label("Share This Week", systemImage: "calendar") }
            }
            if hasData {
                Button { shareBlockSummary() } label: { Label("Share Block Check-In", systemImage: "chart.bar.fill") }
            }
        } label: {
            Image(systemName: "square.and.arrow.up")
                .font(.system(.subheadline, weight: .semibold))
                .foregroundStyle(Color.textSecondary)
                .frame(width: 34, height: 34)
                .background(Circle().fill(Color.surfaceElevated2))
        }
        .disabled(shareableWorkouts.isEmpty && !hasData)
    }

    @MainActor private func shareBlockSummary() {
        let card = BlockShareCard(block: currentBlock,
                                  volume: Analytics.totalVolume(scoped),
                                  sets: Analytics.totalSets(scoped),
                                  sessions: Analytics.sessionsLogged(scoped),
                                  prs: recentPRs)
        guard let img = ShareCardRenderer.image(card) else { return }
        Haptics.impact(.light)
        shareItem = ShareImageItem(image: img)
    }

    private func syncSelection() {
        if selectedExercise == nil || !(names.contains(selectedExercise ?? "")) {
            selectedExercise = names.first
        }
    }

    // MARK: Header

    private var header: some View { TonnageHeader("Data") { shareMenu } }

    // MARK: Summary

    // MARK: Headline

    /// The block in one line, poster-style: "BLOCK 01:" over "151,260 LB MOVED", with only the
    /// number in orange — the one accent on the screen's most important fact.
    private var headline: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Block \(String(format: "%02d", currentBlock)):")
                .font(.system(.largeTitle, weight: .semibold))
                .foregroundStyle(Color.textPrimary)
            (Text(Analytics.totalVolume(scoped).formatted(.number.precision(.fractionLength(0))))
                .foregroundStyle(Color.accent)
             + Text(" lb moved").foregroundStyle(Color.textPrimary))
                .font(.system(.largeTitle, weight: .semibold).monospacedDigit())
                .lineLimit(1).minimumScaleFactor(0.6)
            Text(headlineDetail)
                .font(.system(.footnote, weight: .medium))
                .foregroundStyle(Color.textSecondary)
                .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var headlineDetail: String {
        let prs = blockPRs.count
        return "\(Analytics.totalSets(scoped)) hard sets · \(Analytics.sessionsLogged(scoped)) sessions · \(prs) PR\(prs == 1 ? "" : "s")"
    }

    /// PRs set during the active block (the headline + tile count them; the PR card below
    /// keeps the lifetime feed).
    private var blockPRs: [PRMoment] {
        PersonalRecords.recentPRs(in: workouts, limit: 500).filter { $0.blockNumber == currentBlock }
    }

    // MARK: Ticker

    /// The block's wins for the ticker band: each lift's gain (biggest first), then PRs and
    /// sessions. Empty — so no band — until some lift has actually gone up.
    private var tickerItems: [String] {
        let gains = BlockProgress.liftGains(from: workouts, block: currentBlock)
        guard !gains.isEmpty else { return [] }
        var items = gains.map { g -> String in
            var name = g.name
            if name.hasPrefix("Barbell ") { name.removeFirst("Barbell ".count) }
            return "\(name) +\(CoachEngine.fmt(g.gainLb)) lb"
        }
        if !blockPRs.isEmpty { items.append("\(blockPRs.count) PR\(blockPRs.count == 1 ? "" : "s")") }
        if sessionsPerWeek > 0 { items.append("\(adherence.sessionsCompleted)/\(adherence.sessionsPlanned) sessions") }
        return items
    }

    // MARK: Highlights

    /// Four at-a-glance tiles: PRs, streak, adherence, and the muscle getting the most work.
    private var highlights: some View {
        let streak = FatigueEngine.trainingStreak(workouts: workouts)
        let topMuscle = muscleVolume.filter { $0.group != nil }.max { $0.sets < $1.sets }
        let best = blockPRs.first
        return LazyVGrid(columns: [GridItem(.flexible(), spacing: DS.Spacing.sm),
                                   GridItem(.flexible(), spacing: DS.Spacing.sm)],
                         spacing: DS.Spacing.sm) {
            highlightTile("trophy.fill",
                          title: blockPRs.isEmpty ? "No PRs yet" : "\(blockPRs.count) new PR\(blockPRs.count == 1 ? "" : "s")",
                          detail: best.map { "\($0.exerciseName) \(CoachEngine.fmt($0.weight))×\($0.reps)" } ?? "This block")
            highlightTile("flame.fill",
                          title: "\(streak)-day streak",
                          detail: FatigueEngine.recommendsRest(streak) ? "Time for a full rest day" : "Without a full rest",
                          progress: Double(streak) / Double(FatigueEngine.restNudgeThreshold),
                          tint: FatigueEngine.recommendsRest(streak) ? .warning : .accent)
            if sessionsPerWeek > 0 {
                highlightTile("target",
                              title: "\(Int((adherence.completionPct * 100).rounded()))% adherence",
                              detail: "\(adherence.sessionsCompleted) of \(adherence.sessionsPlanned) sessions",
                              progress: adherence.completionPct)
            }
            if let top = topMuscle, let group = top.group {
                highlightTile("chart.bar.fill",
                              title: "\(group.label) leads",
                              detail: "\(top.sets) hard sets this week",
                              progress: Double(top.sets) / Double(Analytics.weeklySetsMAV),
                              tint: top.sets > Analytics.weeklySetsMAV ? .warning : .accent)
            }
        }
    }

    /// `progress` (0…1) draws a meter along the tile's foot so the stat reads at a glance.
    private func highlightTile(_ symbol: String, title: String, detail: String,
                               progress: Double? = nil, tint: Color = .accent) -> some View {
        VStack(alignment: .leading, spacing: DS.Spacing.sm) {
            Image(systemName: symbol)
                .font(.system(.subheadline, weight: .bold))
                .foregroundStyle(tint)
                .frame(width: 32, height: 32)
                .background(Color.surfaceElevated2, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(.subheadline, weight: .bold))
                    .foregroundStyle(Color.textPrimary)
                    .lineLimit(1).minimumScaleFactor(0.75)
                Text(detail)
                    .font(.system(.caption))
                    .foregroundStyle(Color.textTertiary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let progress {
                Spacer(minLength: 0)
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.10))
                        Capsule().fill(tint).frame(width: geo.size.width * min(1, max(0.03, progress)))
                    }
                }
                .frame(height: 5)
                .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 104, alignment: .topLeading)
        .padding(DS.Spacing.md)
        .background(Color.surfaceElevated, in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
            .strokeBorder(Color.hairline, lineWidth: DS.Stroke.hairline))
        .accessibilityElement(children: .combine)
    }

    private func stat(value: String, label: String, accent: Bool) -> some View {
        VStack(spacing: 2) {
            Text(value).font(DSFont.numberXL).monospacedDigit()
                .foregroundStyle(accent ? Color.accent : Color.textPrimary)
                .lineLimit(1).minimumScaleFactor(0.5)
            Text(label).font(.system(.caption2, weight: .semibold))
                .foregroundStyle(Color.textTertiary)
        }
        .frame(maxWidth: .infinity)
    }

    private var divider: some View { Rectangle().fill(Color.hairline).frame(width: DS.Stroke.hairline, height: 32) }

    // MARK: This week

    @ViewBuilder private var weeklyCard: some View {
        if let s = weekSummary {
            VStack(alignment: .leading, spacing: DS.Spacing.md) {
                HStack(alignment: .firstTextBaseline) {
                    Text("This Week").dsLabel()
                    InfoPopoverButton(title: "This Week",
                        message: "This week's training — sessions done, hard working sets, and total tonnage. Aim to complete your planned sessions and keep volume steady or climbing.")
                    Spacer()
                    Text("Week \(s.week)")
                        .font(.system(.caption2, weight: .semibold)).foregroundStyle(Color.textTertiary)
                }
                HStack(spacing: DS.Spacing.sm) {
                    stat(value: "\(s.sessions)", label: "Sessions", accent: false)
                    divider
                    stat(value: "\(s.sets)", label: "Sets", accent: false)
                    divider
                    stat(value: s.volume.formatted(.number.precision(.fractionLength(0))), label: "lb", accent: true)
                }
                Button { shareWeekSummary(s) } label: {
                    Label("Share This Week", systemImage: "square.and.arrow.up")
                        .font(.system(.subheadline, weight: .semibold)).foregroundStyle(Color.accent)
                        .frame(maxWidth: .infinity).padding(.vertical, DS.Spacing.sm)
                        .background(Color.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: DS.Radius.sm))
                }
                .buttonStyle(.plain)
            }
            .padding(DS.Spacing.lg)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.surfaceElevated, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous)
                .strokeBorder(Color.hairline, lineWidth: DS.Stroke.hairline))
        }
    }

    @MainActor private func shareWeekSummary(_ summary: Analytics.WeekSummary) {
        let card = WeekShareCard(block: currentBlock, summary: summary, prs: weeklyPRs)
        guard let img = ShareCardRenderer.image(card) else { return }
        Haptics.impact(.light)
        shareItem = ShareImageItem(image: img)
    }

    // MARK: Adherence

    private var adherenceCard: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.md) {
            HStack(alignment: .firstTextBaseline) {
                Text("Adherence").dsLabel()
                InfoPopoverButton(title: "Adherence",
                    message: "How much of the block you've completed — logged sessions vs the plan (sessions/week × weeks). Consistency drives results; aim for 80%+.")
                Spacer()
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text("\(adherence.sessionsCompleted)")
                        .font(DSFont.number).monospacedDigit().foregroundStyle(Color.accent)
                    Text("/ \(adherence.sessionsPlanned)")
                        .font(DSFont.numberSm).monospacedDigit().foregroundStyle(Color.textTertiary)
                }
            }
            progressBar(pct: adherence.completionPct)
            HStack(spacing: DS.Spacing.xs) {
                Text("\(adherence.trainingDays)")
                    .font(DSFont.numberSm).monospacedDigit().foregroundStyle(Color.textSecondary)
                Text("days lifted this block")
                    .font(.system(.caption2)).foregroundStyle(Color.textTertiary)
                Spacer(minLength: 0)
                Text("\(Int((adherence.completionPct * 100).rounded()))%")
                    .font(DSFont.numberSm).monospacedDigit().foregroundStyle(Color.textPrimary)
            }
        }
        .padding(DS.Spacing.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.surfaceElevated, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous)
            .strokeBorder(Color.hairline, lineWidth: DS.Stroke.hairline))
    }

    private func progressBar(pct: Double) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.surfaceElevated2)
                Capsule().fill(Color.accent)
                    .frame(width: max(0, geo.size.width * min(1, max(0, pct))))
            }
        }
        .frame(height: 6)
    }

    // MARK: PR moments

    private var prsCard: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.md) {
            HStack(alignment: .firstTextBaseline) {
                Text("PR Moments").dsLabel()
                InfoPopoverButton(title: "PR Moments",
                    message: "Personal records — when a lift's estimated 1RM beats all your prior sets. Proof the work is paying off. High-rep pump sets are excluded.")
                Spacer()
                Text("lifetime").font(.system(.caption2)).foregroundStyle(Color.textTertiary)
            }
            VStack(spacing: 0) {
                ForEach(Array(recentPRs.enumerated()), id: \.element.id) { i, pr in
                    prRow(pr)
                    if i < recentPRs.count - 1 {
                        Rectangle().fill(Color.hairline).frame(height: DS.Stroke.hairline)
                    }
                }
            }
        }
        .padding(DS.Spacing.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.surfaceElevated, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous)
            .strokeBorder(Color.hairline, lineWidth: DS.Stroke.hairline))
    }

    private func prRow(_ pr: PRMoment) -> some View {
        HStack(alignment: .center, spacing: DS.Spacing.md) {
            Image(systemName: "arrow.up.right.circle.fill")
                .font(.system(.title3, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(Color.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text(pr.exerciseName)
                    .font(.system(.subheadline, weight: .bold))
                    .foregroundStyle(Color.textPrimary)
                    .lineLimit(1).minimumScaleFactor(0.8)
                HStack(spacing: DS.Spacing.xs) {
                    Text("\(CoachEngine.fmt(pr.weight)) × \(pr.reps)")
                        .font(DSFont.numberSm).monospacedDigit().foregroundStyle(Color.textSecondary)
                    Text("·").font(.system(.caption2)).foregroundStyle(Color.textTertiary)
                    Text("e1RM \(CoachEngine.fmt(pr.estimatedOneRM.rounded()))")
                        .font(DSFont.numberSm).monospacedDigit().foregroundStyle(Color.accent)
                }
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 2) {
                Text("W\(pr.weekNumber)")
                    .font(.system(.caption2, weight: .bold))
                    .foregroundStyle(Color.textTertiary)
                Text(pr.date.formatted(.dateTime.month(.abbreviated).day()))
                    .font(.system(.caption2)).foregroundStyle(Color.textTertiary)
            }
        }
        .padding(.vertical, DS.Spacing.sm)
    }

    // MARK: Sets per muscle (weekly hard-set volume vs the 10–20 landmark)

    @ViewBuilder private var muscleVolumeCard: some View {
        if let wk = muscleWeek, !muscleVolume.isEmpty {
            VStack(alignment: .leading, spacing: DS.Spacing.md) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Sets per Muscle").dsLabel()
                        InfoPopoverButton(title: "Sets per Muscle",
                            message: "Hard working sets per muscle this week. For growth, target ~10–20 per muscle weekly — the shaded zone. Gray = under, orange = over.")
                        Spacer()
                        Text("Week \(wk)")
                            .font(.system(.caption2, weight: .semibold)).foregroundStyle(Color.textTertiary)
                    }
                    Text("Hard sets this week · productive range \(Analytics.weeklySetsMEV)–\(Analytics.weeklySetsMAV)")
                        .font(.system(.caption2)).foregroundStyle(Color.textTertiary)
                }
                muscleHeatMap
                VStack(spacing: DS.Spacing.sm) {
                    ForEach(muscleVolume) { muscleRow($0) }
                }
            }
            .padding(DS.Spacing.lg)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.surfaceElevated, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous)
                .strokeBorder(Color.hairline, lineWidth: DS.Stroke.hairline))
        }
    }

    /// Body heat map for the same week, driven by the same per-group counts as the bars
    /// below it, so the brightest region is always the longest bar.
    private var muscleHeatMap: some View {
        VStack(spacing: DS.Spacing.xs) {
            MuscleMapView(.heat(Analytics.muscleHeat(muscleVolume)))
                .frame(height: 210)
                .frame(maxWidth: .infinity)
            Text("Brighter = more hard sets this week")
                .font(.system(.caption2)).foregroundStyle(Color.textTertiary)
        }
        .padding(.bottom, DS.Spacing.xs)
    }

    private func muscleRow(_ mv: Analytics.MuscleVolume) -> some View {
        // Scale the track so the 10–20 band sits mid-bar, with headroom past 20.
        let maxScale = Double(max(Analytics.weeklySetsMAV + 4, mv.sets))
        let color = volumeColor(mv.sets)
        return HStack(spacing: DS.Spacing.md) {
            Text(mv.label)
                .font(.system(.caption, weight: .semibold))
                .foregroundStyle(Color.textSecondary)
                .frame(width: 76, alignment: .leading)
                .lineLimit(1).minimumScaleFactor(0.8)
            GeometryReader { geo in
                let w = geo.size.width
                let lo = w * Double(Analytics.weeklySetsMEV) / maxScale
                let hi = w * Double(Analytics.weeklySetsMAV) / maxScale
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.surfaceElevated2)
                    Rectangle().fill(Color.success.opacity(0.16))   // productive zone
                        .frame(width: max(0, hi - lo)).offset(x: lo)
                    Capsule().fill(color)
                        .frame(width: max(4, w * Double(mv.sets) / maxScale))
                }
            }
            .frame(height: 10)
            Text("\(mv.sets)")
                .font(DSFont.numberSm).monospacedDigit()
                .foregroundStyle(color)
                .frame(width: 26, alignment: .trailing)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(mv.label)
        .accessibilityValue("\(mv.sets) sets, \(volumeStatus(mv.sets))")
    }

    /// VoiceOver wording for the bar's color-coded status.
    private func volumeStatus(_ sets: Int) -> String {
        if sets < Analytics.weeklySetsMEV { return "below the productive range" }
        if sets <= Analytics.weeklySetsMAV { return "in the productive range" }
        return "above the productive range"
    }

    /// Under the minimum effective volume → muted; in the 10–20 range → green; over → amber.
    private func volumeColor(_ sets: Int) -> Color {
        if sets < Analytics.weeklySetsMEV { return Color.textSecondary }
        if sets <= Analytics.weeklySetsMAV { return Color.success }
        return Color.warning
    }

    // MARK: Weekly volume

    private var volumeCard: some View {
        chartCard(title: "Weekly Volume", subtitle: "Total tonnage per week",
                  info: "Total tonnage (weight × reps of every working set) per week. A workload gauge — gradually trending up across a block is a good sign.") {
            Chart(volume) { item in
                // Categorical x ("W1"…"W5") gives BarMark a band to size against.
                BarMark(
                    x: .value("Week", "W\(item.week)"),
                    y: .value("Volume", item.volume),
                    width: .ratio(0.6)
                )
                .foregroundStyle(Color.accent.gradient)
                .cornerRadius(DS.Radius.sm)
            }
            .chartXAxis {
                AxisMarks { _ in
                    AxisValueLabel()
                        .font(.system(.caption2, weight: .semibold))
                        .foregroundStyle(Color.textTertiary)
                }
            }
            .chartYAxis { volumeAxis }
            .frame(height: 180)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Weekly volume")
            .accessibilityValue(volume.map { "Week \($0.week), \(Int($0.volume)) pounds" }.joined(separator: "; "))
        }
    }

    // MARK: Progression

    private var progressionCard: some View {
        let series = selectedExercise.map { Analytics.topSetSeries(for: $0, in: scoped) } ?? []
        let highlight = series.first { $0.week == scrubWeek } ?? series.last
        let projection = projectedNext(series)

        return chartCard(title: "Progression",
                         subtitle: progressionMetric == .e1RM ? "Estimated 1RM — normalizes across rep ranges"
                                                              : "Heaviest set per week",
                         info: "Your top set — or its estimated 1RM — per week for one lift. e1RM normalizes rep ranges, so it's the truer strength trend. You want this climbing over the block.") {
            VStack(alignment: .leading, spacing: DS.Spacing.md) {
                HStack {
                    exercisePicker
                    Spacer(minLength: DS.Spacing.sm)
                    Picker("", selection: $progressionMetric) {
                        ForEach(ProgressionMetric.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 148)
                }
                if let highlight {
                    HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.sm) {
                        Text("W\(highlight.week)").font(DSFont.numberSm).foregroundStyle(Color.textTertiary)
                        Text("\(CoachEngine.fmt(highlight.weight)) × \(highlight.reps)")
                            .font(DSFont.number).foregroundStyle(Color.textPrimary)
                        Text("e1RM \(CoachEngine.fmt(highlight.estimatedOneRepMax.rounded()))")
                            .font(DSFont.numberSm)
                            .foregroundStyle(progressionMetric == .e1RM ? Color.accent : Color.textTertiary)
                    }
                }
                Chart(series) { point in
                    AreaMark(x: .value("Week", point.week), y: .value(progressionMetric.rawValue, metricValue(point)))
                        .foregroundStyle(.linearGradient(colors: [Color.accent.opacity(0.35), Color.accent.opacity(0.02)],
                                                          startPoint: .top, endPoint: .bottom))
                        .interpolationMethod(.monotone)
                    LineMark(x: .value("Week", point.week), y: .value(progressionMetric.rawValue, metricValue(point)))
                        .foregroundStyle(Color.accent)
                        .lineStyle(StrokeStyle(lineWidth: 2.5))
                        .interpolationMethod(.monotone)
                    PointMark(x: .value("Week", point.week), y: .value(progressionMetric.rawValue, metricValue(point)))
                        .foregroundStyle(Color.accent)
                        .symbolSize(scrubWeek == point.week ? 160 : 70)
                    if let highlight, scrubWeek == highlight.week {
                        RuleMark(x: .value("Week", highlight.week))
                            .foregroundStyle(Color.textTertiary.opacity(0.5))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    }
                    // "If this trend holds" — dashed reach from the last logged week
                    // to next week's least-squares projection.
                    if let projection, let last = series.last {
                        LineMark(x: .value("Week", last.week),
                                 y: .value(progressionMetric.rawValue, metricValue(last)),
                                 series: .value("Series", "Projection"))
                            .foregroundStyle(Color.textTertiary)
                            .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 4]))
                        LineMark(x: .value("Week", projection.week),
                                 y: .value(progressionMetric.rawValue, projection.value),
                                 series: .value("Series", "Projection"))
                            .foregroundStyle(Color.textTertiary)
                            .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 4]))
                        PointMark(x: .value("Week", projection.week),
                                  y: .value(progressionMetric.rawValue, projection.value))
                            .foregroundStyle(Color.surfaceElevated)
                            .symbolSize(70)
                        PointMark(x: .value("Week", projection.week),
                                  y: .value(progressionMetric.rawValue, projection.value))
                            .symbol {
                                Circle().strokeBorder(Color.textTertiary, style: StrokeStyle(lineWidth: 1.5, dash: [2, 2]))
                                    .frame(width: 10, height: 10)
                            }
                    }
                }
                .chartXScale(domain: 0.5...5.5)
                .chartXSelection(value: $scrubWeek)
                .chartXAxis { weekAxis }
                .chartYAxis { weightAxis }
                .frame(height: 180)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(selectedExercise ?? "Exercise") \(progressionMetric.rawValue) by week")
                .accessibilityValue(series.map { "Week \($0.week), \(CoachEngine.fmt(metricValue($0).rounded()))" }.joined(separator: "; "))

                if let projection {
                    HStack(spacing: DS.Spacing.xs) {
                        Image(systemName: "chart.line.uptrend.xyaxis")
                            .font(.system(.caption2, weight: .bold))
                        Text("On trend: ~\(CoachEngine.fmt(projection.value.rounded())) \(progressionMetric == .e1RM ? "e1RM" : "lb") by W\(projection.week)")
                            .font(.system(.caption2, weight: .semibold))
                    }
                    .foregroundStyle(Color.textTertiary)
                    .accessibilityLabel("Projected \(progressionMetric.rawValue) next week: \(CoachEngine.fmt(projection.value.rounded()))")
                }
            }
        }
    }

    /// Next week's least-squares projection — only mid-block (nothing to project past W5)
    /// and only with ≥ 2 logged weeks behind it.
    private func projectedNext(_ series: [Analytics.TopSetPoint]) -> (week: Int, value: Double)? {
        guard let last = series.last, last.week < 5 else { return nil }
        let points = series.map { (x: Double($0.week), y: metricValue($0)) }
        guard let value = Analytics.linearProjection(points: points, toX: Double(last.week + 1)) else { return nil }
        return (last.week + 1, value)
    }

    private func metricValue(_ p: Analytics.TopSetPoint) -> Double {
        progressionMetric == .e1RM ? p.estimatedOneRepMax.rounded() : p.weight
    }

    private var exercisePicker: some View {
        Menu {
            ForEach(names, id: \.self) { name in
                Button(name) { selectedExercise = name; scrubWeek = nil }
            }
        } label: {
            HStack(spacing: DS.Spacing.xs) {
                Text(selectedExercise ?? "Select exercise")
                    .font(.system(.subheadline, weight: .bold))
                    .foregroundStyle(Color.textPrimary)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(.caption2, weight: .bold))
                    .foregroundStyle(Color.textTertiary)
            }
            .padding(.horizontal, DS.Spacing.md)
            .padding(.vertical, DS.Spacing.sm)
            .background(Color.surfaceElevated2, in: RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: Bodyweight (HealthKit lands in M5)

    // MARK: Strength standards

    /// Latest bodyweight — Apple Health first, profile intake as fallback.
    private var standardsBodyweight: Double? {
        if let latest = health.bodyweight.last?.pounds, latest > 0 { return latest }
        let profileWeight = ProfileStore.current.bodyweightLb
        return profileWeight > 0 ? Double(profileWeight) : nil
    }

    @ViewBuilder private var standardsCard: some View {
        let ratings = standardsRatings
        chartCard(title: "Strength Standards", subtitle: "Best e1RM vs bodyweight",
                  info: "Where your best estimated 1RM on the big lifts stands relative to your bodyweight, using widely used strength-level tables (e.g. a 1.5× bodyweight bench is advanced territory for men; thresholds adjust for females). Lifetime bests, not just this block.") {
            if standardsBodyweight == nil {
                placeholder(icon: "scalemass",
                            text: "Log a bodyweight (here or in your profile) to rate your lifts against strength standards.")
            } else if ratings.isEmpty {
                placeholder(icon: "trophy",
                            text: "Log barbell squat, bench, deadlift, or overhead press sets to see where you stand.")
            } else {
                VStack(spacing: DS.Spacing.md) {
                    ForEach(ratings, id: \.lift) { standardRow($0) }
                }
            }
        }
    }

    private var standardsRatings: [StrengthStandards.Rating] {
        guard let bodyweight = standardsBodyweight else { return [] }
        let sex = ProfileStore.current.sex
        let bests = StrengthStandards.bestE1RMs(in: workouts)   // lifetime, all blocks
        return StrengthStandards.Lift.allCases.compactMap { lift in
            bests[lift].flatMap {
                StrengthStandards.rating(lift: lift, e1RM: $0, bodyweightLb: bodyweight, sex: sex)
            }
        }
    }

    private func standardRow(_ r: StrengthStandards.Rating) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(r.lift.label)
                    .font(.system(.subheadline, weight: .semibold))
                    .foregroundStyle(Color.textPrimary)
                Spacer()
                Text(r.level.label)
                    .font(.system(.caption2, weight: .semibold))
                    .foregroundStyle(r.level >= .advanced ? Color.onAccent : Color.textSecondary)
                    .padding(.horizontal, DS.Spacing.sm).padding(.vertical, 3)
                    .background(Capsule().fill(r.level >= .advanced ? Color.accent : Color.surfaceElevated2))
            }
            HStack(spacing: DS.Spacing.xs) {
                Text("e1RM \(CoachEngine.fmt(r.estimatedOneRM.rounded()))")
                    .font(DSFont.numberSm).foregroundStyle(Color.textSecondary)
                Text("· \(String(format: "%.2f", r.bodyweightMultiple))× BW")
                    .font(DSFont.numberSm).foregroundStyle(Color.textTertiary)
                Spacer()
                if let next = r.nextLevelE1RM {
                    Text("next at \(CoachEngine.fmt(next.rounded()))")
                        .font(.system(.caption2)).foregroundStyle(Color.textTertiary)
                }
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.surfaceElevated2)
                    Capsule().fill(Color.accent.gradient)
                        .frame(width: max(6, geo.size.width * r.progressToNext))
                }
            }
            .frame(height: 5)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(r.lift.label): \(r.level.label)")
        .accessibilityValue("Estimated one rep max \(CoachEngine.fmt(r.estimatedOneRM.rounded())) pounds, \(String(format: "%.2f", r.bodyweightMultiple)) times bodyweight")
    }

    @ViewBuilder private var bodyweightCard: some View {
        chartCard(title: "Bodyweight", subtitle: "Recomp trend",
                  info: "Your bodyweight trend from Apple Health. Read it against your goal: recomp = steady weight while strength climbs; bulk = slow gain; cut = slow loss.") {
            if !health.isAvailable {
                placeholder(icon: "heart.slash", text: "Apple Health isn't available on this device.")
            } else if health.bodyweight.count >= 2 {
                VStack(alignment: .leading, spacing: DS.Spacing.md) {
                    bodyweightChart
                    logWeightButton
                }
            } else if !health.bodyweight.isEmpty {
                // One sample would plot as a lone dot — ask for a second to start the trend.
                VStack(spacing: DS.Spacing.md) {
                    placeholder(icon: "scalemass", text: "One weight logged — add another to start the trend.")
                    logWeightButton
                }
            } else if health.hasRequested {
                VStack(spacing: DS.Spacing.md) {
                    placeholder(icon: "scalemass", text: "No bodyweight in Health yet — log one to start the trend.")
                    logWeightButton
                }
            } else {
                VStack(spacing: DS.Spacing.md) {
                    placeholder(icon: "heart.text.square.fill",
                                text: "Connect Apple Health to track your recomp — strength up, weight steady.")
                    Button { Task { await health.requestAuthorization() } } label: {
                        Text("Connect Apple Health")
                            .font(.system(.subheadline, weight: .bold)).foregroundStyle(Color.onAccent)
                            .frame(maxWidth: .infinity).padding(.vertical, DS.Spacing.md)
                            .background(Color.accent, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var bodyweightChart: some View {
        Chart(health.bodyweight) { sample in
            AreaMark(x: .value("Date", sample.date), y: .value("lb", sample.pounds))
                .foregroundStyle(.linearGradient(colors: [Color.accent.opacity(0.3), Color.accent.opacity(0.02)],
                                                 startPoint: .top, endPoint: .bottom))
                .interpolationMethod(.monotone)
            LineMark(x: .value("Date", sample.date), y: .value("lb", sample.pounds))
                .foregroundStyle(Color.accent)
                .lineStyle(StrokeStyle(lineWidth: 2.5))
                .interpolationMethod(.monotone)
            PointMark(x: .value("Date", sample.date), y: .value("lb", sample.pounds))
                .foregroundStyle(Color.accent).symbolSize(50)
        }
        .chartYScale(domain: .automatic(includesZero: false))
        .chartXAxis {
            AxisMarks { _ in
                AxisGridLine().foregroundStyle(Color.hairline)
                AxisValueLabel(format: .dateTime.month().day())
                    .font(.system(.caption2)).foregroundStyle(Color.textTertiary)
            }
        }
        .chartYAxis { weightAxis }
        .frame(height: 160)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Bodyweight trend")
        .accessibilityValue(health.bodyweight.last.map { "Latest \(CoachEngine.fmt($0.pounds)) pounds" } ?? "No data")
    }

    private var logWeightButton: some View {
        Button { showWeightEntry = true } label: {
            Label("Log Weight", systemImage: "plus")
                .font(.system(.subheadline, weight: .semibold)).foregroundStyle(Color.accent)
                .frame(maxWidth: .infinity).padding(.vertical, DS.Spacing.sm)
                .background(Color.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: DS.Radius.sm))
        }
        .buttonStyle(.plain)
    }

    private func placeholder(icon: String, text: String) -> some View {
        VStack(spacing: DS.Spacing.sm) {
            Image(systemName: icon)
                .font(.system(.largeTitle, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(Color.textTertiary)
            Text(text).font(DSFont.caption).foregroundStyle(Color.textSecondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, DS.Spacing.md)
    }

    // MARK: Body measurements entry

    private var bodyNavCard: some View {
        NavigationLink {
            BodyView()
        } label: {
            HStack(spacing: DS.Spacing.md) {
                Image(systemName: "ruler.fill")
                    .font(.system(.title3, weight: .semibold))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(Color.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Body Measurements")
                        .font(.system(.headline, weight: .semibold)).foregroundStyle(Color.textPrimary)
                    Text("Waist, arms, body fat & progress photos")
                        .font(.system(.caption2)).foregroundStyle(Color.textTertiary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(.footnote, weight: .bold)).foregroundStyle(Color.textTertiary)
            }
            .padding(DS.Spacing.lg)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.surfaceElevated, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous).strokeBorder(Color.hairline, lineWidth: DS.Stroke.hairline))
        }
        .buttonStyle(.plain)
    }

    // MARK: Chart chrome

    private func chartCard<Content: View>(title: String, subtitle: String?, info: String? = nil,
                                          @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: DS.Spacing.md) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 0) {
                    Text(title).dsLabel()
                    if let info { InfoPopoverButton(title: title, message: info) }
                }
                if let subtitle {
                    Text(subtitle).font(.system(.caption2)).foregroundStyle(Color.textTertiary)
                }
            }
            content()
        }
        .padding(DS.Spacing.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.surfaceElevated, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous).strokeBorder(Color.hairline, lineWidth: DS.Stroke.hairline))
    }

    private var weekAxis: some AxisContent {
        AxisMarks(values: Array(1...5)) { value in
            AxisGridLine().foregroundStyle(Color.hairline)
            AxisValueLabel {
                if let w = value.as(Int.self) {
                    Text("W\(w)").font(.system(.caption2, weight: .semibold)).foregroundStyle(Color.textTertiary)
                }
            }
        }
    }

    private var volumeAxis: some AxisContent {
        AxisMarks { _ in
            AxisGridLine().foregroundStyle(Color.hairline)
            AxisValueLabel().foregroundStyle(Color.textTertiary)
        }
    }

    private var weightAxis: some AxisContent {
        AxisMarks { _ in
            AxisGridLine().foregroundStyle(Color.hairline)
            AxisValueLabel().foregroundStyle(Color.textTertiary)
        }
    }
}

/// Quick bodyweight entry → writes to Apple Health.
/// Picks a specific logged session to share as a card.
private struct WorkoutPickerSheet: View {
    let workouts: [LoggedWorkout]
    @Environment(\.dismiss) private var dismiss
    @State private var shareItem: ShareImageItem?

    var body: some View {
        NavigationStack {
            ZStack {
                Color.surface.ignoresSafeArea()
                if workouts.isEmpty {
                    EmptyStateView(systemImage: "dumbbell",
                                   title: "No Workouts Yet",
                                   message: "Log a session and you can share it from here.")
                } else {
                    ScrollView {
                        VStack(spacing: DS.Spacing.sm) {
                            ForEach(workouts) { row($0) }
                        }
                        .padding(DS.Spacing.lg)
                    }
                }
            }
            .navigationTitle("Share a Workout")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }.foregroundStyle(Color.textSecondary)
                }
            }
        }
        .tint(.accent)
        .preferredColorScheme(.dark)
        .sheet(item: $shareItem) { ShareSheet(items: [$0.activityItem]) }
    }

    private func row(_ w: LoggedWorkout) -> some View {
        Button {
            if let img = ShareCardRenderer.image(WorkoutShareCard(workout: w)) {
                Haptics.impact(.light)
                shareItem = ShareImageItem(image: img)
            }
        } label: {
            HStack(spacing: DS.Spacing.md) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(w.sessionName.isEmpty ? "Workout" : w.sessionName)
                        .font(.system(.subheadline, weight: .bold)).foregroundStyle(Color.textPrimary)
                    Text("Block \(String(format: "%02d", w.blockNumber)) · Week \(w.weekNumber) · \(w.date.formatted(.dateTime.month(.abbreviated).day()))")
                        .font(.system(.caption2)).foregroundStyle(Color.textTertiary)
                }
                Spacer(minLength: 0)
                Text("\(Int(w.totalVolume).formatted()) lb")
                    .font(DSFont.numberSm).monospacedDigit().foregroundStyle(Color.textSecondary)
                Image(systemName: "square.and.arrow.up")
                    .font(.system(.footnote, weight: .bold)).foregroundStyle(Color.accent)
            }
            .padding(DS.Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.surfaceElevated, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous)
                .strokeBorder(Color.hairline, lineWidth: DS.Stroke.hairline))
        }
        .buttonStyle(.plain)
    }
}

private struct WeightEntrySheet: View {
    let onSave: (Double) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var pounds: Double = 180

    var body: some View {
        NavigationStack {
            ZStack {
                Color.surface.ignoresSafeArea()
                VStack(spacing: DS.Spacing.lg) {
                    Text("Today's Weight").dsLabel()
                    StepperField(value: $pounds, step: 0.5, range: 50...600, unit: "lb", isDecimal: true)
                        .scaleEffect(1.2)
                    Spacer()
                }
                .padding(DS.Spacing.xl)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("Log Weight")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }.foregroundStyle(Color.textSecondary)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Save") { onSave(pounds); dismiss() }
                        .fontWeight(.bold).foregroundStyle(Color.accent)
                }
            }
        }
        .presentationDetents([.height(260)])
        .preferredColorScheme(.dark)
    }
}

#Preview("Data") {
    DataView()
        .modelContainer(TonnageStore.makeContainer(inMemory: true))
        .environment(HealthKitManager())
        .preferredColorScheme(.dark)
}


/// Identifiable wrapper so a tapped calendar day can drive `.sheet(item:)`.
struct DayRef: Identifiable {
    let date: Date
    var id: Date { date }
}
