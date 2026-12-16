import Foundation

/// Calendar-shaped views of logged history: which days were trained, the weekly streak,
/// and how this month compares to last. Feeds the Today week strip, the workout-complete
/// screen and the Progress cards in DATA. Only lifts with at least one completed working
/// set count as "trained" — an opened-but-empty session never lights a day.
public enum TrainingCalendar {

    /// Completed working sets per calendar day (start of day).
    public static func setsByDay(_ workouts: [LoggedWorkout], calendar: Calendar = .current) -> [Date: Int] {
        var out: [Date: Int] = [:]
        for w in workouts where w.dayType == .lift && w.completedSetCount > 0 {
            out[calendar.startOfDay(for: w.date), default: 0] += w.completedSetCount
        }
        return out
    }

    public struct WeekStreak: Equatable, Sendable {
        /// Consecutive weeks trained, ending this week (or last week if this one is still empty).
        public let current: Int
        /// Longest run of consecutive trained weeks on record.
        public let best: Int
    }

    /// Lifters train a few days a week, so a daily streak is broken by design. The streak
    /// that means something is weeks in a row with at least one logged lift.
    public static func weekStreak(workouts: [LoggedWorkout], asOf date: Date = .now,
                                  calendar: Calendar = .current) -> WeekStreak {
        func weekStart(_ d: Date) -> Date {
            calendar.dateInterval(of: .weekOfYear, for: d)?.start ?? calendar.startOfDay(for: d)
        }
        let weeks = Set(setsByDay(workouts, calendar: calendar).keys.map(weekStart))
        guard !weeks.isEmpty else { return WeekStreak(current: 0, best: 0) }

        func previous(_ w: Date) -> Date? { calendar.date(byAdding: .weekOfYear, value: -1, to: w).map(weekStart) }

        // Current: this week may still be empty — that doesn't break the run.
        var current = 0
        var cursor: Date? = weekStart(date)
        if let c = cursor, !weeks.contains(c) { cursor = previous(c) }
        while let c = cursor, weeks.contains(c) {
            current += 1
            cursor = previous(c)
        }

        // Best: longest chain, counted from each week that starts one.
        var best = 0
        for w in weeks {
            var run = 1
            var back = previous(w)
            while let b = back, weeks.contains(b) { run += 1; back = previous(b) }
            best = max(best, run)
        }
        return WeekStreak(current: current, best: max(best, current))
    }

    /// The span a Progress view covers.
    public enum Period: String, Sendable, CaseIterable, Identifiable {
        case week = "Week", month = "Month", year = "Year"
        public var id: String { rawValue }
        var component: Calendar.Component {
            switch self {
            case .week: .weekOfYear
            case .month: .month
            case .year: .year
            }
        }
    }

    public struct PeriodSummary: Equatable, Sendable {
        /// Days trained so far this period.
        public let sessions: Int
        public let sets: Int
        public let volume: Double
        /// The previous period's full volume — the bar this one is measured against.
        public let previousVolume: Double
        /// The previous period's volume up to the same point in it.
        public let previousVolumeToDate: Double

        /// This period against the last one's pace, as a fraction (+0.12 = 12% ahead).
        /// Nil when the last period has nothing to compare to yet.
        public var paceDelta: Double? {
            guard previousVolumeToDate > 0 else { return nil }
            return (volume - previousVolumeToDate) / previousVolumeToDate
        }
    }
    public typealias MonthSummary = PeriodSummary

    public static func summary(_ period: Period, workouts: [LoggedWorkout], asOf date: Date = .now,
                               calendar: Calendar = .current) -> PeriodSummary {
        guard let current = calendar.dateInterval(of: period.component, for: date),
              let prevAnchor = calendar.date(byAdding: period.component, value: -1, to: current.start),
              let previous = calendar.dateInterval(of: period.component, for: prevAnchor) else {
            return PeriodSummary(sessions: 0, sets: 0, volume: 0, previousVolume: 0, previousVolumeToDate: 0)
        }
        // "To date" = as far into the previous period as we are into this one.
        let elapsed = date.timeIntervalSince(current.start)
        var days = Set<Date>(), sets = 0, volume = 0.0, prev = 0.0, prevToDate = 0.0
        for w in workouts where w.dayType == .lift && w.completedSetCount > 0 {
            if w.date >= current.start && w.date <= date {
                days.insert(calendar.startOfDay(for: w.date))
                sets += w.completedSetCount
                volume += w.totalVolume
            } else if w.date >= previous.start && w.date < current.start {
                prev += w.totalVolume
                if w.date.timeIntervalSince(previous.start) <= elapsed { prevToDate += w.totalVolume }
            }
        }
        return PeriodSummary(sessions: days.count, sets: sets, volume: volume,
                             previousVolume: prev, previousVolumeToDate: prevToDate)
    }

    public static func monthSummary(workouts: [LoggedWorkout], asOf date: Date = .now,
                                    calendar: Calendar = .current) -> MonthSummary {
        summary(.month, workouts: workouts, asOf: date, calendar: calendar)
    }

    /// One bar of a Progress chart: a day (week view) or a month (year view).
    public struct Bucket: Identifiable, Equatable, Sendable {
        public let start: Date
        public let volume: Double
        public let sets: Int
        /// Contains `asOf` — the bar drawn in the accent.
        public let isCurrent: Bool
        public var id: Date { start }
    }

    /// The period cut into bars: seven days for a week, twelve months for a year, and
    /// each day for a month.
    public static func buckets(_ period: Period, workouts: [LoggedWorkout], asOf date: Date = .now,
                               calendar: Calendar = .current) -> [Bucket] {
        guard let span = calendar.dateInterval(of: period.component, for: date) else { return [] }
        let step: Calendar.Component = period == .year ? .month : .day
        var starts: [Date] = []
        var cursor = span.start
        while cursor < span.end, starts.count < 400 {
            starts.append(cursor)
            guard let next = calendar.date(byAdding: step, value: 1, to: cursor) else { break }
            cursor = next
        }
        return starts.enumerated().map { i, start in
            let end = i + 1 < starts.count ? starts[i + 1] : span.end
            var volume = 0.0, sets = 0
            for w in workouts where w.dayType == .lift && w.completedSetCount > 0 && w.date >= start && w.date < end {
                volume += w.totalVolume
                sets += w.completedSetCount
            }
            return Bucket(start: start, volume: volume, sets: sets, isCurrent: date >= start && date < end)
        }
    }

    /// The month containing `date` laid out for a 7-column grid: leading `nil`s pad the
    /// first row to the calendar's first weekday, then one entry per day.
    public static func monthGrid(for date: Date, calendar: Calendar = .current) -> [Date?] {
        guard let month = calendar.dateInterval(of: .month, for: date),
              let count = calendar.range(of: .day, in: .month, for: date)?.count else { return [] }
        let weekday = calendar.component(.weekday, from: month.start)
        let lead = (weekday - calendar.firstWeekday + 7) % 7
        let days: [Date?] = (0..<count).map { calendar.date(byAdding: .day, value: $0, to: month.start) }
        return Array(repeating: nil, count: lead) + days
    }

    /// The seven days of the week containing `date`, starting on the calendar's first weekday.
    public static func weekDays(containing date: Date, calendar: Calendar = .current) -> [Date] {
        let start = calendar.dateInterval(of: .weekOfYear, for: date)?.start ?? calendar.startOfDay(for: date)
        return (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
    }
}
