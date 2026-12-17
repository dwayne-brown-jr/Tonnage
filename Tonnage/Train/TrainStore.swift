import Foundation
import SwiftUI
import SwiftData
import TonnageCore

/// Display-only guidance bundle for one exercise (not persisted).
struct ExerciseGuidance: Equatable {
    let call: CoachsCall
    let last: LastTopSet?
    /// Last comparable session's completed working sets in order, so set row N can show
    /// (and one-tap apply) what you actually did on set N last time.
    let lastSets: [LastTopSet]

    init(call: CoachsCall, last: LastTopSet?, lastSets: [LastTopSet] = []) {
        self.call = call
        self.last = last
        self.lastSets = lastSets
    }
}

/// A just-logged set that beat the lifetime e1RM for its exercise — drives the PR toast.
struct PRCelebration: Equatable {
    let exerciseName: String
    let weight: Double
    let reps: Int
    let estimatedOneRM: Double
}

/// Owns the SwiftData side of the TRAIN screen: resolving / creating the
/// `LoggedWorkout` for a (week, session), pre-filling sets from the Coach's Call,
/// caching per-exercise guidance, and pruning empty auto-created workouts so
/// browsing weeks doesn't litter history.
@MainActor
@Observable
final class TrainStore {
    private(set) var workout: LoggedWorkout?
    private(set) var guidance: [String: ExerciseGuidance] = [:]

    /// When true (low readiness from HealthKit), the Coach's Call + set cues hold loads
    /// instead of adding. Set by TrainView from the day's readiness read.
    var readinessHoldsProgression = false

    /// When true (user started an early deload for this block+week), the Coach's Call
    /// treats this week like W5: ~60% loads, big reserve. Set by TrainView.
    var deloadOverridden = false
    /// A weighted lift with no history (e.g. just swapped in) whose sets are all still at
    /// 0 lb: the app has nothing to suggest, so the user needs to pick a starting weight.
    func needsStartingWeight(_ ex: LoggedExercise) -> Bool {
        guard !ex.isCardio, !ExerciseLibrary.isTimedHold(ex.name), !ExerciseLibrary.isBodyweight(ex.name),
              (guidance[ex.name]?.lastSets ?? []).isEmpty else { return false }
        let working = ex.orderedSets.filter { !$0.isWarmup && !$0.isDropSet }
        return !working.isEmpty && working.allSatisfy { !$0.completed && $0.weight <= 0 }
    }

    /// Shown wherever a lift needs a starting weight; in a deload, aim lighter.
    var startingWeightHint: String {
        "New lift: set a starting weight you could lift for the top of the rep range with \(isDeloadWeek ? "4–5" : "2–3") reps left."
    }

    /// A deload week, early (manual) or the block's planned W5: set cues hold, never add.
    var isDeloadWeek: Bool { deloadOverridden || (workout?.weekNumber ?? 0) >= 5 }
    /// How long you've been away, recomputed each load. Drives the returning-lifter load
    /// scaling in the Coach's Call and the welcome-back card on TRAIN.
    private(set) var layoff: Layoff?

    /// Non-nil right after a logged set beats the lifetime e1RM — TrainView shows a toast.
    private(set) var celebration: PRCelebration?
    @ObservationIgnored private var celebratedSetIDs: Set<PersistentIdentifier> = []
    @ObservationIgnored private var celebrationDismissTask: Task<Void, Never>?

    private var context: ModelContext?

    func configure(_ context: ModelContext) {
        if self.context == nil { self.context = context }
    }

    // MARK: Loading

    /// Find-or-create the lift workout for (block, week, session) and ensure it's populated.
    func loadLift(block: Int, week: Int, session: SessionTemplate) {
        guard let context else { return }
        pruneIfEmpty(workout)
        refreshLayoff()

        let w = findOrCreate(block: block, week: week, session: session, dayType: .lift)

        // First visit to this (block, week, session): snapshot the template into logged exercises.
        if (w.exercises ?? []).isEmpty {
            w.exercises = session.orderedExercises.enumerated().map { index, t in
                makeLoggedExercise(template: t, index: index, block: block, week: week, sessionName: session.name)
            }
#if DEBUG
            if DemoData.wantsDropSet,
               let ex = w.orderedExercises.first(where: { !$0.isCardio && !ExerciseLibrary.isTimedHold($0.name) }),
               let first = ex.orderedSets.first(where: { !$0.isWarmup }) {
                DemoData.wantsDropSet = false
                context.insert(w)
                addDropSet(after: first, in: ex)
            }
#endif
        }
        context.saveOrReport()
        rebuildGuidance(for: w, block: block, week: week)
        workout = w
    }

    /// Sentinel session name for standalone rest-day logs — a rest day is a calendar day,
    /// not one of the program's sessions.
    static let restSlotName = "Rest Day"

    /// For active/full-rest days: surface the rest entry for `date` (if any). Never auto-creates.
    /// `date` defaults to today; pass a past day to retroactively review/log a missed rest.
    func loadRest(block: Int, week: Int, date: Date = .now) {
        guard context != nil else { return }
        pruneIfEmpty(workout)
        guidance = [:]
        workout = restEntry(block: block, on: date)
    }

    /// Persist a standalone rest day for `date` — decoupled from any session, so logging a
    /// rest never touches your Upper/Lower workouts. One entry per calendar day; `date`
    /// defaults to today but can be backdated (e.g. logging yesterday's rest the next morning).
    func logRestDay(block: Int, week: Int, dayType: DayType, date: Date = .now) {
        guard let context else { return }
        let w = restEntry(block: block, on: date)
            ?? {
                let new = LoggedWorkout(date: date, blockNumber: block, weekNumber: week,
                                        dayType: dayType, sessionName: Self.restSlotName)
                context.insert(new)
                return new
            }()
        w.dayType = dayType
        context.saveOrReport()
        workout = w
        Haptics.success()
    }

    /// Undo a rest day logged by mistake.
    func removeRestDay(block: Int, date: Date) {
        guard let context, let w = restEntry(block: block, on: date) else { return }
        context.delete(w)
        context.saveOrReport()
        if workout === w { workout = nil }
        Haptics.selection()
    }

    /// The standalone rest entry for this block on a given calendar day, if one exists.
    /// Keyed on (block, calendar-day) — NOT week — so backdating a rest into a day that
    /// fell in a different program-week can't create a second entry for the same real day.
    private func restEntry(block: Int, on date: Date) -> LoggedWorkout? {
        guard let context else { return nil }
        let name = Self.restSlotName
        let descriptor = FetchDescriptor<LoggedWorkout>(
            predicate: #Predicate { $0.blockNumber == block && $0.sessionName == name }
        )
        let cal = Calendar.current
        return (try? context.fetch(descriptor))?.first { cal.isDate($0.date, inSameDayAs: date) }
    }

    // MARK: Set editing

    func addSet(to exercise: LoggedExercise) {
        guard let context else { return }
        let next = ((exercise.sets ?? []).map(\.sortOrder).max() ?? -1) + 1
        let last = exercise.orderedSets.last
        let set = LoggedSet(weight: last?.weight ?? 0, reps: last?.reps ?? 0, rpe: nil,
                            durationSeconds: last?.durationSeconds,
                            distanceMiles: last?.distanceMiles,
                            flights: last?.flights,
                            completed: false, sortOrder: next)
        context.insert(set)
        exercise.sets = (exercise.sets ?? []) + [set]
        context.saveOrReport()
        Haptics.impact(.light)
    }

    /// Re-prefill untouched exercises from the (re-derived) Coach's Call — used when
    /// toggling an early deload so the suggested loads actually land in the set rows.
    /// Anything with a completed set is left alone.
    func applySuggestedWeights() {
        guard let w = workout else { return }
        for ex in w.orderedExercises where !ex.isCardio && ex.completedSetCount == 0 {
            guard let call = guidance[ex.name]?.call, let weight = call.suggestedWeight else { continue }
            for s in (ex.sets ?? []) where !s.completed && !s.isWarmup && !s.isDropSet {
                s.weight = weight
                if let reps = call.suggestedReps { s.reps = reps }
            }
        }
        save()
    }

    /// Generate a warm-up ramp toward the exercise's working weight and insert it
    /// before the working sets. No-op if warm-ups already exist or the weight is too
    /// light to need one.
    func addWarmupRamp(to exercise: LoggedExercise) {
        guard let context, !exercise.isCardio,
              !(exercise.sets ?? []).contains(where: { $0.isWarmup }) else { return }
        let workingWeight = (exercise.sets ?? []).filter { !$0.isWarmup }.map(\.weight).max() ?? 0
        let steps = WarmupRamp.steps(workingWeight: workingWeight, barFloor: barFloor(for: exercise))
        guard !steps.isEmpty else { return }

        for s in (exercise.sets ?? []) { s.sortOrder += steps.count }   // make room up front
        let warmups = steps.enumerated().map { i, step in
            LoggedSet(weight: step.weight, reps: step.reps, isWarmup: true, sortOrder: i)
        }
        for w in warmups { context.insert(w) }
        exercise.sets = (exercise.sets ?? []) + warmups
        context.saveOrReport()
        Haptics.impact(.light)
    }

    /// Can a ramp be offered for this exercise right now?
    func canAddWarmupRamp(to exercise: LoggedExercise) -> Bool {
        guard !exercise.isCardio,
              !(exercise.sets ?? []).contains(where: { $0.isWarmup }) else { return false }
        let workingWeight = (exercise.sets ?? []).filter { !$0.isWarmup }.map(\.weight).max() ?? 0
        return !WarmupRamp.steps(workingWeight: workingWeight, barFloor: barFloor(for: exercise)).isEmpty
    }

    /// The empty bar for barbell lifts, so ramps and back-offs never go below it.
    private func barFloor(for exercise: LoggedExercise) -> Double? {
        let floor = LoadProfile.forExercise(named: exercise.name, isCompound: exercise.isCompound).floor
        return floor > 0 ? floor : nil
    }

    /// Same movement, allowing for spelling variants ("Bench Press" / "bench press").
    static func sameExercise(_ a: String, _ b: String) -> Bool {
        a == b || ExerciseLibrary.historyKey(for: a) == ExerciseLibrary.historyKey(for: b)
    }

    /// Insert a drop set right after `set`: classic ~20% back-off (plate-rounded),
    /// same rep target, performed with no rest between.
    func addDropSet(after set: LoggedSet, in exercise: LoggedExercise) {
        guard let context, !exercise.isCardio, !set.isWarmup else { return }
        let ordered = exercise.orderedSets
        guard let i = ordered.firstIndex(where: { $0 === set }) else { return }
        for (k, s) in ordered.enumerated() { s.sortOrder = k }          // normalize
        for s in ordered[(i + 1)...] { s.sortOrder += 1 }               // make room
        let load = LoadProfile.forExercise(named: exercise.name, isCompound: exercise.isCompound)
        let dropWeight = set.weight > 0 ? load.rounded(set.weight * 0.8) : 0
        let drop = LoggedSet(weight: dropWeight, reps: set.reps, sortOrder: i + 1)
        drop.isDropSet = true
        context.insert(drop)
        exercise.sets = (exercise.sets ?? []) + [drop]
        context.saveOrReport()
        Haptics.impact(.light)
    }

    func deleteSet(_ set: LoggedSet, from exercise: LoggedExercise) {
        guard let context else { return }
        exercise.sets?.removeAll { $0 === set }
        context.delete(set)
        context.saveOrReport()
    }

    func save() { context?.saveOrReport() }

    // MARK: Completing a set (shared by the exercise cards and the workout player)

    /// What should happen on screen after a set is toggled.
    enum SetOutcome {
        /// The set was un-checked.
        case uncompleted
        /// Completed with nothing to follow (warm-up, cardio, or a drop set comes straight after).
        case carryOn
        /// Mid-superset: no rest, go straight to this partner movement.
        case supersetPartner(LoggedExercise)
        /// Rest started. `refocus` is the head of a superset chain to swing back to, if any.
        case rest(refocus: LoggedExercise?)
    }

    /// Toggle a set's completion and run everything that hangs off it: timestamps, the
    /// session re-anchor, the Fuel hand-off, the rest timer, carry-forward and the PR check.
    @discardableResult
    func toggleComplete(_ set: LoggedSet, in exercise: LoggedExercise, restTimer: RestTimer) -> SetOutcome {
        // Is this the FIRST working set being completed on this workout? If so, the session
        // shell was dated when it was first opened (could be a different day than you actually
        // train). Re-anchor the workout to NOW so the week strip, "days lifted," and the
        // Apple Health workout time all reflect the real training day — not a preview tap.
        // Skip this if the user backdated the workout (date isn't today) — then it's intentional.
        let isFirstCompletion = !set.completed && !set.isWarmup
            && (exercise.workout?.completedSetCount ?? 0) == 0
        withAnimation(DS.spring) { set.completed.toggle() }
        guard set.completed else {
            Haptics.impact(.rigid)
            save()
            return .uncompleted
        }
        set.timestamp = .now   // when it was done — the session's real length for Health
        Haptics.success()
        if isFirstCompletion, let workout = exercise.workout,
           Calendar.current.isDateInToday(workout.date) {
            workout.date = .now
        }
        // First working set of the day = the session is live. Tell Fuel so it can
        // shift today's macros (idempotent — later sets don't move the timestamp).
        if isFirstCompletion, let workout = exercise.workout, workout.dayType == .lift {
            FuelBridge.markSessionStarted(sessionName: workout.sessionName)
        }
        var outcome = SetOutcome.carryOn
        if !exercise.isCardio && !set.isWarmup {
            if hasPendingDropSet(after: set, in: exercise) {
                // A drop set follows immediately — strip weight and go, no rest.
            } else if exercise.supersetWithNext, let partner = nextExercise(after: exercise) {
                // Mid-superset: no rest — go straight to the partner movement.
                outcome = .supersetPartner(partner)
            } else {
                // Warm-ups don't trigger the rest timer; superset chains rest here, at the end.
                restTimer.startRest(forCompound: exercise.isCompound, label: exercise.name)
                let head = supersetHead(of: exercise)
                outcome = .rest(refocus: head !== exercise && !head.isFullyLogged ? head : nil)
            }
        }
        carryForward(from: set, in: exercise)
        checkForPR(set, exercise: exercise)   // lifetime PR? celebrate in the moment
        save()
        return outcome
    }

    /// Seeds the next set with what you just lifted. Prescribed sets are all created up front
    /// from the Coach's Call, so with no history to draw on they start at 0 and you'd retype
    /// the same load every set — worst on a first-ever session, which has no history at all.
    /// Only fills sets still sitting at the untouched default, so it never overwrites your own
    /// entry, a warm-up ramp, a drop set's reduced load, or a cue you tapped.
    private func carryForward(from set: LoggedSet, in exercise: LoggedExercise) {
        guard !exercise.isCardio, !set.isWarmup, set.weight > 0 else { return }
        let ordered = exercise.orderedSets
        guard let i = ordered.firstIndex(where: { $0 === set }) else { return }
        for next in ordered[(i + 1)...] where !next.isWarmup {
            guard !next.completed, next.weight == 0 else { return }   // stop at the first set already set up
            next.weight = set.weight
            if next.reps == 0 { next.reps = set.reps }
            return
        }
    }

    func hasPendingDropSet(after set: LoggedSet, in exercise: LoggedExercise) -> Bool {
        let sets = exercise.orderedSets
        guard let i = sets.firstIndex(where: { $0 === set }), i + 1 < sets.count else { return false }
        return sets[i + 1].isDropSet && !sets[i + 1].completed
    }

    /// Record the "how hard was it?" answer for the session on screen.
    func setEffort(_ effort: Int?) {
        workout?.effort = effort
        save()
    }

    /// This exercise's top set week by week across the block on screen (same session), for
    /// the week bars and the "+15 LB THIS BLOCK" chip. Fetches only that block + session,
    /// so it's cheap enough to read on every render and is always current.
    func blockProgress(for exercise: LoggedExercise) -> BlockProgress? {
        guard let context, let w = workout, w.dayType == .lift, !exercise.isCardio,
              !ExerciseLibrary.isTimedHold(exercise.name) else { return nil }
        let block = w.blockNumber, session = w.sessionName
        let descriptor = FetchDescriptor<LoggedWorkout>(
            predicate: #Predicate { $0.blockNumber == block && $0.sessionName == session }
        )
        let workouts = (try? context.fetch(descriptor)) ?? []
        return BlockProgress.build(from: workouts, exercise: exercise.name, sessionName: session,
                                   block: block, currentWeek: w.weekNumber)
    }

    // MARK: PR celebration

    /// Did this just-completed set beat the exercise's lifetime e1RM? Mirrors the
    /// `PersonalRecords` rules (working sets only, reps ≤ 12, first-ever set is a
    /// baseline not a PR) so the toast never disagrees with the DATA tab's PR feed.
    func checkForPR(_ set: LoggedSet, exercise: LoggedExercise) {
        guard let context, set.completed, !set.isWarmup, !exercise.isCardio,
              set.weight > 0, set.reps > 0, set.reps <= PersonalRecords.maxRepsForReliableE1RM,
              !celebratedSetIDs.contains(set.persistentModelID) else { return }
        let e1RM = PersonalRecords.epley(weight: set.weight, reps: set.reps)
        let name = exercise.name

        var best = 0.0
        let all = (try? context.fetch(FetchDescriptor<LoggedWorkout>())) ?? []
        for w in all {
            for ex in (w.exercises ?? []) where Self.sameExercise(ex.name, name) && !ex.isCardio {
                for s in (ex.sets ?? []) where s.completed && !s.isWarmup && s !== set {
                    guard s.weight > 0, s.reps > 0, s.reps <= PersonalRecords.maxRepsForReliableE1RM else { continue }
                    best = max(best, PersonalRecords.epley(weight: s.weight, reps: s.reps))
                }
            }
        }
        guard best > 0, e1RM > best else { return }

        celebratedSetIDs.insert(set.persistentModelID)   // one celebration per set, even after un/re-complete
        celebration = PRCelebration(exerciseName: name, weight: set.weight, reps: set.reps, estimatedOneRM: e1RM)
        Haptics.impact(.heavy)
        celebrationDismissTask?.cancel()
        celebrationDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            self?.celebration = nil
        }
    }

    func dismissCelebration() {
        celebrationDismissTask?.cancel()
        celebration = nil
    }

    // MARK: Per-week edits (mutate this week's workout only; base template untouched)

    func addCustomExercise(name rawName: String, isCompound: Bool, isCardio: Bool,
                           sets: Int, repRange: String, rpeTarget: String, notes: String, block: Int, week: Int) {
        guard let context, let w = workout else { return }
        // Canonicalize so "Dumbbell Incline Press" and "Incline DB Press" share one history.
        let name = ExerciseLibrary.canonicalDisplayName(for: rawName)
        let order = ((w.exercises ?? []).map(\.sortOrder).max() ?? -1) + 1
        let ex = LoggedExercise(name: name, isCompound: isCompound, isCardio: isCardio, sortOrder: order,
                                prescribedSets: sets, repRange: repRange, rpeTarget: rpeTarget, prescriptionNotes: notes)
        ex.sets = makeSets(name: name, isCompound: isCompound, isCardio: isCardio, sets: sets, repRange: repRange, block: block, week: week, sessionName: w.sessionName)
        context.insert(ex)
        w.exercises = (w.exercises ?? []) + [ex]
        w.isCustomized = true
        save()
        rebuildGuidance(for: w, block: block, week: week)
        Haptics.success()
    }

    /// Used for both "edit prescription" (resetSets = false) and "swap" (resetSets = true).
    func editExercise(_ ex: LoggedExercise, name rawName: String, isCompound: Bool, isCardio: Bool,
                      sets: Int, repRange: String, rpeTarget: String, notes: String,
                      block: Int, week: Int, resetSets: Bool) {
        guard let context, let w = workout else { return }
        let name = ExerciseLibrary.canonicalDisplayName(for: rawName)
        if ex.name != name { ex.exerciseTemplate = nil }   // swapped to a different movement
        ex.name = name; ex.isCompound = isCompound; ex.isCardio = isCardio
        ex.prescribedSets = sets; ex.repRange = repRange; ex.rpeTarget = rpeTarget; ex.prescriptionNotes = notes
        if resetSets {
            for s in (ex.sets ?? []) { context.delete(s) }
            ex.sets = makeSets(name: name, isCompound: isCompound, isCardio: isCardio, sets: sets, repRange: repRange, block: block, week: week, sessionName: w.sessionName)
        } else if !isCardio {   // cardio has no Sets field: its one row stays as is
            matchWorkingSetCount(of: ex, to: sets, in: context)
        }
        w.isCustomized = true
        save()
        rebuildGuidance(for: w, block: block, week: week)
        Haptics.impact(.rigid)
    }

    /// After an edit changes the set count, add rows (copying the last one) or drop
    /// trailing unlogged working sets so today matches the prescription. Logged sets,
    /// warm-ups and drop sets are never removed.
    private func matchWorkingSetCount(of ex: LoggedExercise, to target: Int, in context: ModelContext) {
        let working = { ex.orderedSets.filter { !$0.isWarmup && !$0.isDropSet } }
        var count = working().count
        while count < target {
            let next = ((ex.sets ?? []).map(\.sortOrder).max() ?? -1) + 1
            let last = working().last ?? ex.orderedSets.last
            let set = LoggedSet(weight: last?.weight ?? 0, reps: last?.reps ?? 0, rpe: nil,
                                durationSeconds: last?.durationSeconds, distanceMiles: last?.distanceMiles,
                                flights: last?.flights, completed: false, sortOrder: next)
            context.insert(set)
            ex.sets = (ex.sets ?? []) + [set]
            count += 1
        }
        while count > target, let drop = working().last(where: { !$0.completed }) {
            ex.sets?.removeAll { $0 === drop }
            context.delete(drop)
            count -= 1
        }
    }

    // MARK: Supersets

    /// Link/unlink this exercise with the NEXT one as a superset (alternate sets,
    /// rest after the chain's last movement). Mirrored onto the template so the
    /// pairing persists into future weeks.
    func toggleSuperset(_ ex: LoggedExercise) {
        ex.supersetWithNext.toggle()
        ex.exerciseTemplate?.supersetWithNext = ex.supersetWithNext
        workout?.isCustomized = true
        save()
        Haptics.selection()
    }

    /// Pairing requires a next exercise, and neither side can be cardio.
    func canSupersetWithNext(_ ex: LoggedExercise) -> Bool {
        guard !ex.isCardio, let next = nextExercise(after: ex) else { return false }
        return !next.isCardio
    }

    func nextExercise(after ex: LoggedExercise) -> LoggedExercise? {
        guard let w = workout else { return nil }
        let ordered = w.orderedExercises
        guard let i = ordered.firstIndex(where: { $0 === ex }), i + 1 < ordered.count else { return nil }
        return ordered[i + 1]
    }

    /// True when the PREVIOUS exercise chains into this one (this is A2/A3 of a superset).
    func isSupersetContinuation(_ ex: LoggedExercise) -> Bool {
        guard let w = workout else { return false }
        let ordered = w.orderedExercises
        guard let i = ordered.firstIndex(where: { $0 === ex }), i > 0 else { return false }
        return ordered[i - 1].supersetWithNext
    }

    /// The first movement of the superset chain containing `ex` (itself if unchained).
    func supersetHead(of ex: LoggedExercise) -> LoggedExercise {
        guard let w = workout else { return ex }
        let ordered = w.orderedExercises
        guard var i = ordered.firstIndex(where: { $0 === ex }) else { return ex }
        while i > 0 && ordered[i - 1].supersetWithNext { i -= 1 }
        return ordered[i]
    }

    /// Shift an exercise up (-1) or down (+1) within this session's order.
    func moveExercise(_ ex: LoggedExercise, by offset: Int) {
        guard let w = workout else { return }
        let ordered = w.orderedExercises
        guard let i = ordered.firstIndex(where: { $0 === ex }),
              ordered.indices.contains(i + offset) else { return }
        for (k, e) in ordered.enumerated() { e.sortOrder = k }   // normalize before swapping
        ordered[i].sortOrder = i + offset
        ordered[i + offset].sortOrder = i
        w.isCustomized = true
        save()
        Haptics.selection()
    }

    func canMoveExercise(_ ex: LoggedExercise, by offset: Int) -> Bool {
        guard let w = workout else { return false }
        let ordered = w.orderedExercises
        guard let i = ordered.firstIndex(where: { $0 === ex }) else { return false }
        return ordered.indices.contains(i + offset)
    }

    func removeExercise(_ ex: LoggedExercise) {
        guard let context, let w = workout else { return }
        w.exercises?.removeAll { $0 === ex }
        context.delete(ex)
        w.isCustomized = true
        save()
        Haptics.impact(.rigid)
    }

    // MARK: Pruning

    func pruneIfEmpty(_ candidate: LoggedWorkout?) {
        guard let candidate, let context else { return }
        if candidate.dayType == .lift && !candidate.hasContent {
            context.delete(candidate)
            context.saveOrReport()
        }
        if workout === candidate { workout = nil }
    }

    // MARK: Private helpers

    private func findOrCreate(block: Int, week: Int, session: SessionTemplate, dayType: DayType) -> LoggedWorkout {
        if let existing = existingWorkout(block: block, week: week, sessionName: session.name) {
            existing.dayType = dayType
            existing.sessionTemplate = session
            return existing
        }
        let new = LoggedWorkout(blockNumber: block, weekNumber: week, dayType: dayType,
                                sessionName: session.name, sessionTemplate: session)
        context?.insert(new)
        return new
    }

    private func existingWorkout(block: Int, week: Int, sessionName: String) -> LoggedWorkout? {
        guard let context else { return nil }
        let descriptor = FetchDescriptor<LoggedWorkout>(
            predicate: #Predicate { $0.blockNumber == block && $0.weekNumber == week && $0.sessionName == sessionName }
        )
        return (try? context.fetch(descriptor))?.first
    }

    private func makeLoggedExercise(template t: ExerciseTemplate, index: Int, block: Int, week: Int, sessionName: String) -> LoggedExercise {
        let exercise = LoggedExercise(name: t.name, isCompound: t.isCompound, isCardio: t.isCardio, sortOrder: index,
                                      prescribedSets: t.prescribedSets, repRange: t.repRange,
                                      rpeTarget: t.rpeTarget, prescriptionNotes: t.notes, exerciseTemplate: t)
        exercise.supersetWithNext = t.supersetWithNext
        exercise.sets = makeSets(name: t.name, isCompound: t.isCompound, isCardio: t.isCardio, sets: t.prescribedSets,
                                 repRange: t.repRange, block: block, week: week, sessionName: sessionName)
        return exercise
    }

    /// Builds pre-filled sets: cardio gets one timed set; timed holds get `sets` timed
    /// sets; strength gets `sets` sets pre-loaded from the Coach's Call.
    private func makeSets(name: String, isCompound: Bool, isCardio: Bool, sets: Int, repRange: String,
                          block: Int, week: Int, sessionName: String) -> [LoggedSet] {
        if isCardio {
            let metrics = ExerciseLibrary.metrics(for: name, isCardio: true)
            let seconds = metrics.contains(.time) ? CoachEngine.lowRep(of: repRange) * 60 : nil
            return [LoggedSet(durationSeconds: seconds, completed: false, sortOrder: 0)]
        }
        if ExerciseLibrary.isTimedHold(name) {
            // "30-45s" → 30 s; "1 min" → 60 s.
            let low = CoachEngine.lowRep(of: repRange)
            let seconds = repRange.lowercased().contains("min") ? low * 60 : low
            return (0..<max(1, sets)).map { i in
                LoggedSet(durationSeconds: seconds > 0 ? seconds : nil, completed: false, sortOrder: i)
            }
        }
        let call = guidance(name: name, isCompound: isCompound, repRange: repRange, isCardio: false,
                            block: block, week: week, sessionName: sessionName).call
        return (0..<max(1, sets)).map { i in
            LoggedSet(weight: call.suggestedWeight ?? 0, reps: call.suggestedReps ?? 0,
                      rpe: nil, completed: false, sortOrder: i)
        }
    }

    private func rebuildGuidance(for w: LoggedWorkout, block: Int, week: Int) {
        var g: [String: ExerciseGuidance] = [:]
        for ex in (w.exercises ?? []) {
            g[ex.name] = guidance(name: ex.name, isCompound: ex.isCompound, repRange: ex.repRange,
                                  isCardio: ex.isCardio, block: block, week: week, sessionName: w.sessionName)
        }
        guidance = g
    }

    /// Recomputes the training gap from the full log. Deliberately excludes the session
    /// being opened right now — an empty shell created by navigating here isn't training,
    /// and counting it would erase the very layoff we're trying to detect.
    private func refreshLayoff() {
        guard let context else { layoff = nil; return }
        let all = (try? context.fetch(FetchDescriptor<LoggedWorkout>())) ?? []
        layoff = LayoffEngine.assess(workouts: all)
    }

    private func guidance(name: String, isCompound: Bool, repRange: String, isCardio: Bool,
                          block: Int, week: Int, sessionName: String) -> ExerciseGuidance {
        let reference = lastReference(named: name, block: block, beforeWeek: week, sessionName: sessionName)
        let call = CoachEngine.call(week: week, last: reference.top, repRange: repRange, isCardio: isCardio,
                                    isTimed: ExerciseLibrary.isTimedHold(name),
                                    load: .forExercise(named: name, isCompound: isCompound),
                                    holdProgression: readinessHoldsProgression,
                                    forceDeload: deloadOverridden,
                                    layoff: layoff)
        return ExerciseGuidance(call: call, last: reference.top, lastSets: reference.sets)
    }

    /// The completed working sets of one logged exercise, in order, as display references.
    /// Drop sets are excluded so set N always lines up with last week's straight set N.
    private func ghostSets(of exercise: LoggedExercise) -> [LastTopSet] {
        exercise.orderedSets
            .filter { $0.completed && !$0.isWarmup && !$0.isDropSet }
            .map { LastTopSet(weight: $0.weight, reps: $0.reps, rpe: $0.rpe, date: exercise.workout?.date) }
    }

    /// Within a block, compares to last week's session. On a new block's Week 1, carries
    /// the heaviest top set from the previous block forward (so strength isn't lost).
    /// `sets` is the same reference session's completed working sets, for per-row ghosts.
    private func lastReference(named name: String, block: Int, beforeWeek week: Int,
                               sessionName: String) -> (top: LastTopSet?, sets: [LastTopSet]) {
        guard let context else { return (nil, []) }

        if week > 1 {
            let prevWeek = week - 1
            let descriptor = FetchDescriptor<LoggedWorkout>(
                predicate: #Predicate { $0.blockNumber == block && $0.weekNumber == prevWeek && $0.sessionName == sessionName }
            )
            guard let previous = (try? context.fetch(descriptor))?.first,
                  let exercise = previous.exercises?.first(where: { Self.sameExercise($0.name, name) }),
                  let top = exercise.topSet else { return (nil, []) }
            return (LastTopSet(weight: top.weight, reps: top.reps, rpe: top.rpe, date: previous.date), ghostSets(of: exercise))
        }

        // Week 1 of a later block → best top set from the previous block; ghosts from the
        // most recent prior session that actually logged this exercise.
        guard block > 1 else { return (nil, []) }
        let prevBlock = block - 1
        let descriptor = FetchDescriptor<LoggedWorkout>(
            predicate: #Predicate { $0.blockNumber == prevBlock && $0.sessionName == sessionName }
        )
        let prior = (try? context.fetch(descriptor)) ?? []
        let tops = prior.compactMap { $0.exercises?.first(where: { Self.sameExercise($0.name, name) })?.topSet }
        guard let best = tops.max(by: { ($0.weight, Double($0.reps)) < ($1.weight, Double($1.reps)) }) else { return (nil, []) }
        let latestWithExercise = prior.sorted { $0.date > $1.date }
            .compactMap { $0.exercises?.first(where: { Self.sameExercise($0.name, name) }) }
            .first { !ghostSets(of: $0).isEmpty }
        return (LastTopSet(weight: best.weight, reps: best.reps, rpe: best.rpe, date: best.exercise?.workout?.date),
                latestWithExercise.map(ghostSets(of:)) ?? [])
    }
}
