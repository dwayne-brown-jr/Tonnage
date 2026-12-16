import Testing
import Foundation
@testable import TonnageCore

@Suite("Training calendar: streaks and month summary")
struct TrainingCalendarTests {

    private var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        c.firstWeekday = 2   // Monday
        return c
    }
    private func date(_ y: Int, _ m: Int, _ d: Int) -> Date {
        cal.date(from: DateComponents(year: y, month: m, day: d, hour: 12))!
    }
    private func lift(_ date: Date, weight: Double = 100, reps: Int = 5, work: Bool = true) -> LoggedWorkout {
        let w = LoggedWorkout(date: date, blockNumber: 1, weekNumber: 1, dayType: .lift, sessionName: "Upper")
        if work {
            let ex = LoggedExercise(name: "Bench", sortOrder: 0)
            ex.sets = [LoggedSet(weight: weight, reps: reps, completed: true, sortOrder: 0)]
            w.exercises = [ex]
        }
        return w
    }

    @Test("Week streak counts consecutive trained weeks")
    func streakCounts() {
        // Wed 16 Dec 2026, with lifts this week and the two before.
        let logs = [lift(date(2026, 12, 15)), lift(date(2026, 12, 8)), lift(date(2026, 12, 1))]
        let s = TrainingCalendar.weekStreak(workouts: logs, asOf: date(2026, 12, 16), calendar: cal)
        #expect(s.current == 3)
        #expect(s.best == 3)
    }

    @Test("An empty current week does not break the streak")
    func emptyThisWeek() {
        let logs = [lift(date(2026, 12, 8)), lift(date(2026, 12, 1))]
        let s = TrainingCalendar.weekStreak(workouts: logs, asOf: date(2026, 12, 14), calendar: cal)
        #expect(s.current == 2)
    }

    @Test("A missed week resets current but best is remembered")
    func missedWeek() {
        let logs = [lift(date(2026, 12, 15)),
                    lift(date(2026, 11, 24)), lift(date(2026, 11, 17)), lift(date(2026, 11, 10))]
        let s = TrainingCalendar.weekStreak(workouts: logs, asOf: date(2026, 12, 16), calendar: cal)
        #expect(s.current == 1)
        #expect(s.best == 3)
    }

    @Test("Opened-but-empty sessions and no history count for nothing")
    func emptySessions() {
        let s = TrainingCalendar.weekStreak(workouts: [lift(date(2026, 12, 15), work: false)],
                                            asOf: date(2026, 12, 16), calendar: cal)
        #expect(s == TrainingCalendar.WeekStreak(current: 0, best: 0))
        #expect(TrainingCalendar.setsByDay([lift(date(2026, 12, 15), work: false)], calendar: cal).isEmpty)
    }

    @Test("Month summary compares against last month through the same day")
    func monthPace() {
        let logs = [lift(date(2026, 12, 3), weight: 100, reps: 6),    // 600 this month
                    lift(date(2026, 12, 10), weight: 100, reps: 6),   // 600 this month
                    lift(date(2026, 11, 5), weight: 100, reps: 10),   // 1000 last month, in pace window
                    lift(date(2026, 11, 28), weight: 100, reps: 10)]  // 1000 last month, after it
        let m = TrainingCalendar.monthSummary(workouts: logs, asOf: date(2026, 12, 15), calendar: cal)
        #expect(m.sessions == 2)
        #expect(m.sets == 2)
        #expect(m.volume == 1200)
        #expect(m.previousVolume == 2000)
        #expect(m.previousVolumeToDate == 1000)
        #expect(abs((m.paceDelta ?? 0) - 0.2) < 0.0001)
    }

    @Test("No pace without a previous month")
    func noPace() {
        let m = TrainingCalendar.monthSummary(workouts: [lift(date(2026, 12, 3))],
                                              asOf: date(2026, 12, 15), calendar: cal)
        #expect(m.paceDelta == nil)
    }

    @Test("Week and year break into day and month bars")
    func buckets() {
        let logs = [lift(date(2026, 12, 15), weight: 100, reps: 6), lift(date(2026, 3, 2), weight: 100, reps: 10)]
        let week = TrainingCalendar.buckets(.week, workouts: logs, asOf: date(2026, 12, 16), calendar: cal)
        #expect(week.count == 7)
        #expect(week[1].volume == 600)              // Tuesday on a Monday-first week
        #expect(week.filter(\.isCurrent).count == 1 && week[2].isCurrent)
        let year = TrainingCalendar.buckets(.year, workouts: logs, asOf: date(2026, 12, 16), calendar: cal)
        #expect(year.count == 12)
        #expect(year[2].volume == 1000 && year[11].volume == 600 && year[11].isCurrent)
    }

    @Test("Week summary compares with last week to the same point")
    func weekPace() {
        let logs = [lift(date(2026, 12, 15), weight: 100, reps: 6),    // Tue this week
                    lift(date(2026, 12, 7), weight: 100, reps: 5),     // Mon last week — in window
                    lift(date(2026, 12, 11), weight: 100, reps: 5)]    // Fri last week — after it
        let w = TrainingCalendar.summary(.week, workouts: logs, asOf: date(2026, 12, 16), calendar: cal)
        #expect(w.volume == 600 && w.previousVolume == 1000 && w.previousVolumeToDate == 500)
    }

    @Test("Month grid pads to the first weekday")
    func grid() {
        // 1 Dec 2026 is a Tuesday → one leading blank on a Monday-first calendar.
        let g = TrainingCalendar.monthGrid(for: date(2026, 12, 15), calendar: cal)
        #expect(g.count == 32)
        #expect(g.first! == nil)
        #expect(g[1] != nil)
        #expect(TrainingCalendar.weekDays(containing: date(2026, 12, 16), calendar: cal).count == 7)
    }
}
