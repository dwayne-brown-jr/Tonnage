import SwiftUI
import TonnageCore

/// DATA's Progress block: a Week / Month / Year switch over a "so far" card (numbers and
/// bars) and a consistency view — the month calendar, or day / month bars.
struct ProgressSection: View {
    let workouts: [LoggedWorkout]
    let onSelectDay: (Date) -> Void

    @AppStorage("data.progressPeriod") private var periodRaw = TrainingCalendar.Period.month.rawValue
    private var period: TrainingCalendar.Period { TrainingCalendar.Period(rawValue: periodRaw) ?? .month }

    var body: some View {
        VStack(spacing: DS.Spacing.md) {
            picker
            PeriodSoFarCard(period: period, summary: TrainingCalendar.summary(period, workouts: workouts))
                .id("sofar-\(periodRaw)")
            Group {
                switch period {
                case .month:
                    MonthHeatmapCard(setsByDay: TrainingCalendar.setsByDay(workouts),
                                     streak: TrainingCalendar.weekStreak(workouts: workouts),
                                     sessions: TrainingCalendar.summary(.month, workouts: workouts).sessions,
                                     onSelect: onSelectDay)
                case .week, .year:
                    PeriodBarsCard(period: period,
                                   buckets: TrainingCalendar.buckets(period, workouts: workouts),
                                   onSelectDay: period == .week ? onSelectDay : nil)
                }
            }
            .id("detail-\(periodRaw)")
            .transition(.opacity)
        }
    }

    private var picker: some View {
        HStack(spacing: 0) {
            ForEach(TrainingCalendar.Period.allCases) { p in
                let selected = p == period
                Button {
                    Haptics.selection()
                    withAnimation(DS.snappySpring) { periodRaw = p.rawValue }
                } label: {
                    Text(p.rawValue)
                        .font(.system(.subheadline, weight: .semibold))
                        .foregroundStyle(selected ? Color.surface : Color.textSecondary)
                        .frame(maxWidth: .infinity, minHeight: 38)
                        .background { if selected { Capsule().fill(Color.textPrimary) } }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(4)
        .background(Color.surfaceElevated, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.hairline, lineWidth: DS.Stroke.hairline))
    }
}

/// "So far": volume lifted this period against the last one's total, with a pace chip
/// showing whether you're ahead of or behind where the last one stood at the same point.
struct PeriodSoFarCard: View {
    let period: TrainingCalendar.Period
    let summary: TrainingCalendar.PeriodSummary
    var now: Date = .now

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false
    private static let ticks = 30

    private var previousDate: Date {
        let c: Calendar.Component = period == .week ? .weekOfYear : (period == .month ? .month : .year)
        return Calendar.current.date(byAdding: c, value: -1, to: now) ?? now
    }
    private var title: String {
        switch period {
        case .week:  "This week"
        case .month: "\(now.formatted(.dateTime.month(.wide))) so far"
        case .year:  "\(now.formatted(.dateTime.year())) so far"
        }
    }
    private var previousName: String {
        switch period {
        case .week:  "last week"
        case .month: previousDate.formatted(.dateTime.month(.abbreviated))
        case .year:  previousDate.formatted(.dateTime.year())
        }
    }
    /// The bar runs to the last period's total, or to this one's once it's passed.
    private var scale: Double { max(summary.previousVolume, summary.volume, 1) }
    private var filled: Int {
        guard summary.volume > 0 else { return 0 }
        return max(1, Int((summary.volume / scale * Double(Self.ticks)).rounded()))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.md) {
            HStack {
                Text(title)
                    .font(.system(.footnote, weight: .semibold))
                    .foregroundStyle(Color.textSecondary)
                Spacer()
                if let delta = summary.paceDelta { paceChip(delta) }
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(compact(summary.volume))
                    .font(.system(size: 52, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(Color.textPrimary)
                    .contentTransition(.numericText())
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                Text(summary.previousVolume > 0
                     ? "/ \(compact(summary.previousVolume)) lb \(period == .week ? "" : "in ")\(previousName)"
                     : "lb lifted")
                    .font(.system(.callout, weight: .medium))
                    .foregroundStyle(Color.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            HStack(spacing: 3) {
                ForEach(0..<Self.ticks, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(i < filled && shown ? Color.accent : Color.white.opacity(0.10))
                        .frame(maxWidth: .infinity)
                        .frame(height: 30)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.2).delay(Double(i) * 0.018), value: shown)
                }
            }
            .accessibilityHidden(true)
            HStack {
                Text("\(summary.sessions) \(summary.sessions == 1 ? "session" : "sessions")")
                Spacer()
                Text("\(summary.sets) sets")
            }
            .font(.system(.caption))
            .monospacedDigit()
            .foregroundStyle(Color.textTertiary)
        }
        .padding(DS.Spacing.lg)
        .background(Color.surfaceElevated, in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
            .strokeBorder(Color.hairline, lineWidth: DS.Stroke.hairline))
        .accessibilityElement(children: .combine)
        .onAppear { shown = true }
    }

    private func paceChip(_ delta: Double) -> some View {
        let up = delta >= 0
        let tint = up ? Color.accent : Color.danger
        let pct = Int((abs(delta) * 100).rounded())
        return HStack(spacing: 4) {
            Image(systemName: up ? "arrowtriangle.up.fill" : "arrowtriangle.down.fill")
                .font(.system(size: 8, weight: .bold))
            Text(period == .week ? "\(pct)% vs last week" : "\(pct)% vs \(previousName) pace")
                .font(.system(.caption, weight: .semibold))
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(tint.opacity(0.14), in: Capsule())
        .accessibilityLabel("\(pct) percent \(up ? "ahead of" : "behind") \(previousName) pace")
    }

    /// 184,250 → "184k"; small numbers stay whole.
    private func compact(_ v: Double) -> String {
        v >= 10_000 ? "\(Int((v / 1000).rounded()))k"
                    : v.formatted(.number.precision(.fractionLength(0)))
    }
}

/// Volume per day (week) or per month (year) as bars; the current one is the accent.
struct PeriodBarsCard: View {
    let period: TrainingCalendar.Period
    let buckets: [TrainingCalendar.Bucket]
    var now: Date = .now
    let onSelectDay: ((Date) -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    var body: some View {
        let peak = max(buckets.map(\.volume).max() ?? 0, 1)
        VStack(alignment: .leading, spacing: DS.Spacing.md) {
            Text(period == .week ? "Volume by day" : "Volume by month")
                .font(.system(.title3, weight: .bold))
                .foregroundStyle(Color.textPrimary)
            HStack(alignment: .bottom, spacing: period == .week ? 10 : 6) {
                ForEach(Array(buckets.enumerated()), id: \.element.id) { i, b in
                    let future = b.start > now
                    VStack(spacing: 6) {
                        GeometryReader { geo in
                            VStack {
                                Spacer(minLength: 0)
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(b.volume > 0 ? (b.isCurrent ? Color.accent : Color.white.opacity(0.30))
                                                       : Color.white.opacity(future ? 0.04 : 0.08))
                                    .frame(height: b.volume > 0
                                           ? max(8, geo.size.height * (b.volume / peak) * (shown ? 1 : 0.02))
                                           : 6)
                                    .animation(reduceMotion ? nil : DS.spring.delay(Double(i) * 0.03), value: shown)
                            }
                        }
                        Text(period == .week ? b.start.formatted(.dateTime.weekday(.narrow))
                                             : b.start.formatted(.dateTime.month(.narrow)))
                            .font(.system(.caption2, weight: b.isCurrent ? .bold : .medium))
                            .foregroundStyle(b.isCurrent ? Color.accent : Color.textTertiary)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        guard let onSelectDay, !future else { return }
                        Haptics.selection()
                        onSelectDay(b.start)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(period == .week ? b.start.formatted(.dateTime.weekday(.wide))
                                                        : b.start.formatted(.dateTime.month(.wide)))
                    .accessibilityValue(b.volume > 0 ? "\(Int(b.volume)) pounds, \(b.sets) sets" : "Nothing logged")
                }
            }
            .frame(height: 150)
        }
        .padding(DS.Spacing.lg)
        .background(Color.surfaceElevated, in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
            .strokeBorder(Color.hairline, lineWidth: DS.Stroke.hairline))
        .onAppear { shown = true }
    }
}

/// The month as a heat-map: one cell per day, brighter the more sets were logged.
struct MonthHeatmapCard: View {
    let setsByDay: [Date: Int]
    let streak: TrainingCalendar.WeekStreak
    let sessions: Int
    var now: Date = .now
    let onSelect: (Date) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 7)

    var body: some View {
        let cal = Calendar.current
        let grid = TrainingCalendar.monthGrid(for: now, calendar: cal)
        let peak = max(grid.compactMap { $0 }.compactMap { setsByDay[cal.startOfDay(for: $0)] }.max() ?? 0, 1)

        VStack(alignment: .leading, spacing: DS.Spacing.md) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(now.formatted(.dateTime.month(.wide)))
                        .font(.system(.title3, weight: .bold))
                        .foregroundStyle(Color.textPrimary)
                    Text("\(sessions) \(sessions == 1 ? "session" : "sessions") · best streak \(streak.best) wk")
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .font(.system(.footnote))
                        .foregroundStyle(Color.textSecondary)
                }
                Spacer(minLength: DS.Spacing.sm)
                if streak.current > 0 {
                    HStack(spacing: 4) {
                        Image(systemName: "flame.fill").font(.system(.caption2, weight: .bold))
                        Text("\(streak.current)-week streak").font(.system(.caption, weight: .bold))
                    }
                    .foregroundStyle(Color.onAccent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.accent, in: Capsule())
                }
            }

            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(TrainingCalendar.weekDays(containing: now, calendar: cal), id: \.self) { day in
                    Text(day.formatted(.dateTime.weekday(.narrow)))
                        .font(.system(.caption2, weight: .semibold))
                        .foregroundStyle(Color.textTertiary)
                        .accessibilityHidden(true)
                }
                ForEach(Array(grid.enumerated()), id: \.offset) { i, day in
                    if let day {
                        cell(day, sets: setsByDay[cal.startOfDay(for: day)] ?? 0, peak: peak, cal: cal)
                            .opacity(shown ? 1 : 0)
                            .scaleEffect(shown ? 1 : 0.7)
                            .animation(reduceMotion ? nil : DS.snappySpring.delay(Double(i) * 0.012), value: shown)
                    } else {
                        Color.clear.frame(height: 38)
                    }
                }
            }

            HStack(spacing: 6) {
                Spacer()
                Text("Less").font(.system(.caption2)).foregroundStyle(Color.textTertiary)
                ForEach([0.0, 0.3, 0.55, 0.8, 1.0], id: \.self) { level in
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(level == 0 ? Color.white.opacity(0.08) : Color.accent.opacity(level))
                        .frame(width: 12, height: 12)
                }
                Text("More").font(.system(.caption2)).foregroundStyle(Color.textTertiary)
            }
            .accessibilityHidden(true)
        }
        .padding(DS.Spacing.lg)
        .background(Color.surfaceElevated, in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
            .strokeBorder(Color.hairline, lineWidth: DS.Stroke.hairline))
        .onAppear { shown = true }
    }

    private func cell(_ day: Date, sets: Int, peak: Int, cal: Calendar) -> some View {
        let isToday = cal.isDateInToday(day)
        let future = day > now && !isToday
        // A light day still reads as trained.
        let level = sets == 0 ? 0 : 0.3 + 0.7 * (Double(sets) / Double(peak))
        return Button {
            Haptics.selection()
            onSelect(day)
        } label: {
            Text(day.formatted(.dateTime.day()))
                .font(.system(.caption, weight: sets > 0 ? .bold : .regular))
                .monospacedDigit()
                .foregroundStyle(level > 0.6 ? Color.onAccent
                                 : (future ? Color.textTertiary.opacity(0.6) : Color.textSecondary))
                .frame(maxWidth: .infinity)
                .frame(height: 38)
                .background(sets > 0 ? Color.accent.opacity(level) : Color.white.opacity(future ? 0.03 : 0.07),
                            in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay {
                    if isToday {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(Color.textPrimary, lineWidth: 1.5)
                    }
                }
        }
        .buttonStyle(.plain)
        .disabled(future)
        .accessibilityLabel(day.formatted(.dateTime.weekday(.wide).month().day()))
        .accessibilityValue(sets > 0 ? "\(sets) sets" : "No lift logged")
    }
}
