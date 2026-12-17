import SwiftUI
import SwiftData
import TonnageCore

/// Focus mode for a session: one set on screen at a time, a full-screen rest countdown
/// between sets, then the workout-complete summary. It logs through the same `TrainStore`
/// as the exercise cards, so everything done here shows up on Train (and vice versa).
struct WorkoutPlayerView: View {
    let store: TrainStore
    /// Block-week position for the summary's eyebrow, e.g. "Week 3 of 5".
    let weekLabel: String
    /// Open straight on the finish screen (the session is already fully logged).
    var startAtSummary = false

    @Environment(RestTimer.self) private var restTimer
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @Query private var allWorkouts: [LoggedWorkout]

    /// The exercise on screen. Nil follows the first one with a set still to do.
    @State private var focusID: PersistentIdentifier?
    @State private var showComplete = false
    @State private var confirmEarlyFinish = false
    @State private var openedAt = Date.now
    /// The exercise whose directions sheet is open (from the rest screen's "How to do it").
    @State private var demo: LoggedExercise?

    private var workout: LoggedWorkout? { store.workout }
    /// True when this session is being entered for an earlier day.
    private var isBackdated: Bool {
        guard let workout else { return false }
        return !Calendar.current.isDateInToday(workout.date)
    }
    private var backdatedLabel: String {
        (workout?.date ?? .now).formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
    }
    private var exercises: [LoggedExercise] { workout?.orderedExercises ?? [] }

    private var current: LoggedExercise? {
        exercises.first { $0.persistentModelID == focusID }
            ?? exercises.first { !$0.isFullyLogged }
            ?? exercises.last
    }
    private var currentSet: LoggedSet? { current?.orderedSets.first { !$0.completed } }

    var body: some View {
        ZStack {
            if showComplete, let workout {
                WorkoutCompleteView(workout: workout,
                                    weekLabel: weekLabel,
                                    streak: TrainingCalendar.weekStreak(workouts: allWorkouts),
                                    onEffort: { store.setEffort($0) },
                                    onDone: { dismiss() })
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            } else {
                player
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // As a background, not a ZStack sibling: the oversized glyph would otherwise set
        // the stack's width and push the whole screen past its edges.
        .background { backdrop }
        .animation(DS.spring, value: showComplete)
        .animation(DS.spring, value: restTimer.phase == .running)
        .onAppear { if startAtSummary { showComplete = true } }
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .preferredColorScheme(.dark)
    }

    // MARK: Layout

    private var backdrop: some View {
        // A photo for the exercise or session when the asset catalog has one; otherwise the
        // accent wash and glyph.
        SessionArtwork(exerciseName: current?.name,
                       sessionName: workout?.sessionName ?? "",
                       focus: workout?.sessionTemplate?.subtitle ?? "",
                       dim: 0.62, bottomShade: 0.8, glyphSize: 320)
            .ignoresSafeArea()
    }

    private var player: some View {
        VStack(spacing: 0) {
            topBar
            if restTimer.phase == .running {
                // Rest takes over the middle of the screen; the top bar and stats stay put.
                Spacer(minLength: DS.Spacing.sm)
                RestTakeover(upNext: current,
                             upNextDetail: current.flatMap { ex in currentSet.map { setLine($0, in: ex) } },
                             sessionName: workout?.sessionName ?? "",
                             focus: workout?.sessionTemplate?.subtitle ?? "",
                             onShowDemo: { demo = $0 })
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
                Spacer(minLength: DS.Spacing.sm)
            } else {
                if let current {
                    // The set sits low, just above the controls, so the photo fills the top
                    // of the screen. At the largest text sizes the panel can outgrow the
                    // space, so it scrolls (only then).
                    GeometryReader { geo in
                        ScrollView {
                            setPanel(current)
                                .id(currentSet?.persistentModelID ?? current.persistentModelID)
                                // Each set slides in from the right as the last one leaves.
                                .transition(reduceMotion ? .opacity : .asymmetric(
                                    insertion: .move(edge: .trailing).combined(with: .opacity),
                                    removal: .move(edge: .leading).combined(with: .opacity)))
                                .frame(maxWidth: .infinity, minHeight: geo.size.height, alignment: .bottom)
                        }
                        .scrollIndicators(.hidden)
                        .scrollBounceBehavior(.basedOnSize)
                        .defaultScrollAnchor(.bottom)
                    }
                    .padding(.top, DS.Spacing.md)
                } else {
                    Spacer(minLength: DS.Spacing.md)
                }
                if let current {
                    transport(current)
                        .padding(.top, DS.Spacing.lg)
                }
            }
            statBar
                .padding(.top, DS.Spacing.lg)
        }
        .padding(.horizontal, DS.Spacing.lg)
        .padding(.bottom, DS.Spacing.md)
        .background {
            // Darken the backdrop while resting so the countdown is the only bright thing.
            Color.black.opacity(restTimer.phase == .running ? 0.45 : 0).ignoresSafeArea()
        }
        .sheet(item: $demo) { ex in
            ExerciseDirectionsSheet(name: ex.name, isCardio: ex.isCardio, coachNote: ex.prescriptionNotes)
        }
        .overlay(alignment: .top) {
            if let pr = store.celebration {
                // Over the top bar rather than below it, so it never covers the set or the
                // rest countdown; it dismisses itself (or on tap) and the bar comes back.
                PRToast(pr: pr) { store.dismissCelebration() }
                    .padding(.horizontal, DS.Spacing.sm)
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)   // stays about the top bar's height
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(DS.spring, value: store.celebration)
    }

    // MARK: Top bar

    private var topBar: some View {
        VStack(spacing: DS.Spacing.sm) {
            HStack {
                circleButton("xmark", label: "Close workout") { dismiss() }
                Spacer()
                VStack(spacing: 1) {
                    Text(workout?.sessionName ?? "Workout")
                        .font(.system(.subheadline, weight: .semibold))
                        .foregroundStyle(Color.textPrimary)
                        .lineLimit(1)
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        // A past session shows its day instead of a clock that means nothing.
                        Text("\(isBackdated ? backdatedLabel : clock(elapsed(at: context.date))) · \(doneSets) of \(totalSets) sets")
                            .font(DSFont.mono)
                            .foregroundStyle(Color.textSecondary)
                    }
                }
                Spacer()
                Button {
                    Haptics.selection()
                    // Finishing with sets still open is easy to do by accident: confirm it.
                    if doneSets < totalSets { confirmEarlyFinish = true } else { showComplete = true }
                } label: {
                    Text("Finish")
                        .font(.system(.subheadline, weight: .semibold))
                        .foregroundStyle(Color.textPrimary)
                        .padding(.horizontal, 14)
                        .frame(height: 36)
                        .background(Color.white.opacity(0.10), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(doneSets == 0)
                .opacity(doneSets == 0 ? 0.4 : 1)
                .confirmationDialog("Finish with \(doneSets) of \(totalSets) sets logged?",
                                    isPresented: $confirmEarlyFinish, titleVisibility: .visible) {
                    Button("Finish workout") { showComplete = true }
                    Button("Keep going", role: .cancel) {}
                } message: {
                    Text("Sets you didn't log stay unlogged. You can come back and log them later today.")
                }
            }
            segments
        }
        .padding(.top, DS.Spacing.sm)
        // Fixed chrome: past this size the title, clock and Finish can't share one row.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    /// One segment per exercise, filled by how many of its sets are logged.
    private var segments: some View {
        HStack(spacing: 4) {
            ForEach(exercises, id: \.persistentModelID) { ex in
                let sets = ex.orderedSets
                let fraction = sets.isEmpty ? 0 : Double(sets.filter(\.completed).count) / Double(sets.count)
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(ex === current ? 0.28 : 0.14))
                        Capsule().fill(Color.accent).frame(width: geo.size.width * fraction)
                    }
                }
                .frame(height: 4)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(doneSets) of \(totalSets) sets logged")
    }

    // MARK: Current set

    @ViewBuilder private func setPanel(_ ex: LoggedExercise) -> some View {
        VStack(alignment: .leading, spacing: DS.Spacing.sm) {
            HStack(spacing: 6) {
                tag(kind(of: currentSet, in: ex))
                if isInSuperset(ex) { outlineTag("Superset") }
            }

            if let set = currentSet {
                if isLoaded(ex) {
                    bigLoad(set, in: ex)
                } else if let seconds = set.durationSeconds, seconds > 0 {
                    bigTime(seconds)
                }
                Text(ex.name)
                    .font(.system(.title, weight: .bold))
                    .foregroundStyle(Color.textPrimary)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                Text(setLine(set, in: ex))
                    .font(.system(.subheadline))
                    .foregroundStyle(Color.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                if store.needsStartingWeight(ex) {
                    Text(store.startingWeightHint)
                        .font(.system(.footnote, weight: .medium))
                        .foregroundStyle(Color.accent)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let next = upNext(after: ex, set: set) {
                    Text(next)
                        .font(.system(.footnote))
                        .foregroundStyle(Color.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                inputs(set, in: ex)
                    .padding(.top, DS.Spacing.md)
            } else {
                Text(ex.name)
                    .font(.system(.title, weight: .bold))
                    .foregroundStyle(Color.textPrimary)
                Text("Every set here is logged.")
                    .font(.system(.subheadline))
                    .foregroundStyle(Color.textSecondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func bigLoad(_ set: LoggedSet, in ex: LoggedExercise) -> some View {
        // "BW" only for moves done with bodyweight; an unloaded barbell lift reads "0 lb".
        let bodyweight = set.weight <= 0 && ExerciseLibrary.isBodyweight(ex.name)
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(bodyweight ? "BW" : CoachEngine.fmt(set.weight))
                .font(.system(size: 92, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(Color.textPrimary)
                .contentTransition(.numericText())
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            if !bodyweight {
                Text("lb")
                    .font(.system(.title2, weight: .semibold))
                    .foregroundStyle(Color.textSecondary)
            }
            Text("× \(set.reps)")
                .font(.system(.largeTitle, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(Color.textSecondary)
                .contentTransition(.numericText())
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(bodyweight ? "Bodyweight for \(set.reps) reps"
                                       : "\(CoachEngine.fmt(set.weight)) pounds for \(set.reps) reps")
    }

    /// Target time for cardio and timed holds, as large as the load on a lifting set.
    private func bigTime(_ seconds: Int) -> some View {
        Text(WorkoutClock.string(TimeInterval(seconds)))
            .font(.system(size: 92, weight: .bold))
            .monospacedDigit()
            .foregroundStyle(Color.textPrimary)
            .contentTransition(.numericText())
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .accessibilityLabel(Duration.seconds(seconds).formatted(.units(allowed: [.minutes, .seconds], width: .wide)))
    }

    @ViewBuilder private func inputs(_ set: LoggedSet, in ex: LoggedExercise) -> some View {
        if isLoaded(ex) {
            VStack(alignment: .leading, spacing: DS.Spacing.sm) {
                HStack(spacing: DS.Spacing.sm) {
                    StepperField(value: Binding(get: { set.weight }, set: { set.weight = $0 }),
                                 step: 5, range: 0...2000, unit: "lb")
                    StepperField(value: Binding(get: { Double(set.reps) }, set: { set.reps = Int($0) }),
                                 step: 1, range: 0...100, unit: "reps")
                }
                // Full height for the numbers: without it the fields got a squeezed height
                // and the values shrank to their minimum scale.
                .fixedSize(horizontal: false, vertical: true)
                let chipLayout = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: DS.Spacing.sm))
                    : AnyLayout(HStackLayout(spacing: DS.Spacing.sm))
                chipLayout {
                    repsLeftMenu(set)
                    if let ghost = ghost(for: set, in: ex) {
                        Button {
                            withAnimation(DS.snappySpring) { set.weight = ghost.weight; set.reps = ghost.reps }
                            store.save()
                            Haptics.impact(.light)
                        } label: {
                            chip("Last time \(CoachEngine.fmt(ghost.weight)) × \(ghost.reps)",
                                 systemImage: "clock.arrow.circlepath")
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Fills this set with last time's weight and reps")
                    }
                    Spacer(minLength: 0)
                }
            }
        } else {
            // Cardio and timed holds keep their own fields (time, distance, flights).
            SetRow(set: set,
                   label: "",
                   metrics: ExerciseLibrary.metrics(for: ex.name, isCardio: ex.isCardio),
                   onToggleComplete: { log(set, in: ex) },
                   onToggleWarmup: { set.isWarmup.toggle(); store.save() },
                   onDelete: { store.deleteSet(set, from: ex) },
                   onMetaChanged: { store.save() },
                   showsCompleteButton: false)
        }
    }

    /// Effort as "reps left", stored as RPE (10 − reps left) — what the progression engine reads.
    private func repsLeftMenu(_ set: LoggedSet) -> some View {
        Menu {
            Section("Reps left in the tank") {
                ForEach([("0 · all-out", 10.0), ("1 left", 9.0), ("2 left", 8.0),
                         ("3 left", 7.0), ("4+ · easy", 6.0)] as [(String, Double)], id: \.0) { option in
                    Button(option.0) {
                        set.rpe = option.1
                        store.save()
                        Haptics.selection()
                    }
                }
            }
            Button("Don't record effort") {
                set.rpe = nil
                store.save()
                Haptics.selection()
            }
        } label: {
            chip(set.rpe.map { "\(CoachEngine.repsLeftLabel(fromRPE: $0)) reps left" } ?? "Reps left",
                 systemImage: "gauge.with.dots.needle.50percent")
        }
        .accessibilityLabel("Reps left in reserve")
        .accessibilityValue(set.rpe.map { CoachEngine.repsLeftLabel(fromRPE: $0) } ?? "Not logged")
    }

    // MARK: Transport

    private func transport(_ ex: LoggedExercise) -> some View {
        HStack(spacing: DS.Spacing.xl) {
            circleButton("backward.end.fill", size: 52, label: "Previous exercise") { step(from: ex, by: -1) }
                .disabled(exercises.first === ex)
                .opacity(exercises.first === ex ? 0.35 : 1)

            Button {
                if let set = currentSet { log(set, in: ex) } else { advance(from: ex) }
            } label: {
                Image(systemName: currentSet == nil ? "forward.fill" : "checkmark")
                    .font(.system(.title, weight: .bold))
                    .foregroundStyle(Color.onAccent)
                    .frame(width: 84, height: 84)
                    .background(Color.textPrimary, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(currentSet == nil ? "Next exercise" : "Log set")
            .accessibilityIdentifier("player.logSet")

            circleButton("forward.end.fill", size: 52, label: "Next exercise") { step(from: ex, by: 1) }
                .disabled(exercises.last === ex)
                .opacity(exercises.last === ex ? 0.35 : 1)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Stat bar

    private var statBar: some View {
        HStack(spacing: 0) {
            stat("Sets", value: "\(doneSets)", unit: "of \(totalSets)")
            Rectangle().fill(Color.hairline).frame(width: 1, height: 30)
            stat("Volume", value: (workout?.totalVolume ?? 0).formatted(.number.precision(.fractionLength(0))), unit: "lb")
            Rectangle().fill(Color.hairline).frame(width: 1, height: 30)
            TimelineView(.periodic(from: .now, by: 1)) { context in
                stat("Elapsed", value: clock(elapsed(at: context.date)), unit: "")
            }
        }
        .padding(.vertical, DS.Spacing.md)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)     // three columns; larger breaks words
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
            .strokeBorder(Color.hairline, lineWidth: DS.Stroke.hairline))
    }

    private func stat(_ label: String, value: String, unit: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(.caption))
                .foregroundStyle(Color.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value)
                    .font(.system(.title3, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(Color.textPrimary)
                    .contentTransition(.numericText())
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                if !unit.isEmpty {
                    Text(unit)
                        .font(.system(.caption))
                        .foregroundStyle(Color.textTertiary)
                        .lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, DS.Spacing.md)
        .accessibilityElement(children: .combine)
    }

    // MARK: Pieces

    private func tag(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.system(.caption2, weight: .heavy))
            .foregroundStyle(Color.onAccent)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.accent, in: Capsule())
    }

    private func outlineTag(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.system(.caption2, weight: .heavy))
            .foregroundStyle(Color.accent)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .overlay(Capsule().strokeBorder(Color.accent, lineWidth: 1))
    }

    private func chip(_ text: String, systemImage: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage).font(.system(.caption, weight: .semibold))
            Text(text).font(.system(.footnote, weight: .semibold)).lineLimit(1)
        }
        .foregroundStyle(Color.textPrimary)
        .padding(.horizontal, 12)
        .frame(minHeight: 36)
        .background(Color.white.opacity(0.08), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.hairline, lineWidth: DS.Stroke.hairline))
    }

    private func circleButton(_ systemName: String, size: CGFloat = 40, label: String,
                              action: @escaping () -> Void) -> some View {
        Button {
            Haptics.selection()
            action()
        } label: {
            Image(systemName: systemName)
                .font(.system(size >= 50 ? .title3 : .subheadline, weight: .semibold))
                .foregroundStyle(Color.textPrimary)
                .frame(width: size, height: size)
                .background(Color.white.opacity(0.10), in: Circle())
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    // MARK: Behaviour

    private func log(_ set: LoggedSet, in ex: LoggedExercise) {
        let outcome = store.toggleComplete(set, in: ex, restTimer: restTimer)
        if isBackdated { restTimer.skip() }   // entering a past session: no rest to time
        switch outcome {
        case .supersetPartner(let partner):
            withAnimation(DS.spring) { focusID = partner.persistentModelID }
            return
        case .rest(let refocus?):
            withAnimation(DS.spring) { focusID = refocus.persistentModelID }
            return
        case .rest(nil), .carryOn, .uncompleted:
            break
        }
        if ex.isFullyLogged { advance(from: ex) }
    }

    /// Move on to the next exercise with work left; when there is none, the session is done.
    private func advance(from ex: LoggedExercise) {
        let i = exercises.firstIndex { $0 === ex } ?? 0
        let ahead = exercises[(i + 1)...].first { !$0.isFullyLogged }
        if let next = ahead ?? exercises.first(where: { !$0.isFullyLogged }) {
            withAnimation(DS.spring) { focusID = next.persistentModelID }
        } else {
            restTimer.skip()          // nothing left to rest for
            showComplete = true
        }
    }

    private func step(from ex: LoggedExercise, by offset: Int) {
        guard let i = exercises.firstIndex(where: { $0 === ex }),
              exercises.indices.contains(i + offset) else { return }
        withAnimation(DS.spring) { focusID = exercises[i + offset].persistentModelID }
    }

    // MARK: Derived

    private func isLoaded(_ ex: LoggedExercise) -> Bool {
        !ex.isCardio && !ExerciseLibrary.isTimedHold(ex.name)
    }

    private func kind(of set: LoggedSet?, in ex: LoggedExercise) -> String {
        guard let set else { return "Done" }
        if set.isWarmup { return "Warm-up" }
        if set.isDropSet { return "Drop set" }
        if ex.isCardio { return "Cardio" }
        if ExerciseLibrary.isTimedHold(ex.name) { return "Hold" }
        return "Work"
    }

    /// The run of exercises linked by "superset with next" that `ex` belongs to.
    private func supersetChain(of ex: LoggedExercise) -> [LoggedExercise] {
        guard var i = exercises.firstIndex(where: { $0 === ex }) else { return [ex] }
        while i > 0, exercises[i - 1].supersetWithNext { i -= 1 }
        var chain = [exercises[i]]
        while exercises[i].supersetWithNext, exercises.indices.contains(i + 1) {
            i += 1
            chain.append(exercises[i])
        }
        return chain
    }

    private func isInSuperset(_ ex: LoggedExercise) -> Bool { supersetChain(of: ex).count > 1 }

    private var totalSets: Int { exercises.reduce(0) { $0 + $1.orderedSets.count } }
    private var doneSets: Int { exercises.reduce(0) { $0 + $1.orderedSets.filter(\.completed).count } }

    /// "Set 2 of 3 · 8 reps · 185 lb", or the warm-up / drop-set equivalent.
    private func setLine(_ set: LoggedSet, in ex: LoggedExercise) -> String {
        let working = ex.orderedSets.filter { !$0.isWarmup && !$0.isDropSet }
        var parts: [String] = []
        if set.isWarmup {
            parts.append("Warm-up")
        } else if set.isDropSet {
            parts.append("Drop set")
        } else if let n = working.firstIndex(where: { $0 === set }) {
            parts.append("Set \(n + 1) of \(working.count)")
        }
        if isLoaded(ex) {
            parts.append(ex.repRange.isEmpty ? "\(set.reps) reps" : "\(ex.repRange) reps")
            if set.weight > 0 { parts.append("\(CoachEngine.fmt(set.weight)) lb") }
            let target = store.isDeloadWeek ? "4–5" : CoachEngine.repsLeftTarget(from: ex.rpeTarget)
            if !target.isEmpty, !set.isWarmup { parts.append("\(target) left") }
        } else if !ex.repRange.isEmpty {
            parts.append(ex.repRange)
        }
        return parts.joined(separator: " · ")
    }

    private func upNext(after ex: LoggedExercise, set: LoggedSet) -> String? {
        func left(_ e: LoggedExercise) -> Int { e.orderedSets.filter { !$0.completed && $0 !== set }.count }
        let chain = supersetChain(of: ex)
        if chain.count > 1, let k = chain.firstIndex(where: { $0 === ex }) {
            // Alternate through the pair: the next movement in the chain with work left,
            // wrapping back to the first after the last one.
            let order = Array(chain[(k + 1)...]) + Array(chain[...k])
            if let next = order.first(where: { left($0) > 0 }) { return "Up next · \(next.name)" }
        }
        // Same lift still has sets left: the "Set 1 of 3" line already says so, so name
        // what comes after it instead.
        let prefix = left(ex) > 0 ? "After this" : "Up next"
        guard let i = exercises.firstIndex(where: { $0 === (chain.last ?? ex) }),
              let next = exercises[(i + 1)...].first(where: { !$0.isFullyLogged }) else { return nil }
        return "\(prefix) · \(next.name)"
    }

    /// Last comparable session's set in the same working slot.
    private func ghost(for set: LoggedSet, in ex: LoggedExercise) -> LastTopSet? {
        // In a deload, last week's full load is the thing to avoid: don't offer it.
        guard !set.isWarmup, !set.isDropSet, !store.isDeloadWeek,
              let lastSets = store.guidance[ex.name]?.lastSets,
              let n = ex.orderedSets.filter({ !$0.isWarmup && !$0.isDropSet }).firstIndex(where: { $0 === set }),
              lastSets.indices.contains(n) else { return nil }
        let g = lastSets[n]
        return (g.weight == set.weight && g.reps == set.reps) ? nil : g
    }

    /// From whichever is earlier: the first logged set of today's session or opening the
    /// player. (Using only the first set made the clock jump back to 0:00 when it was logged.)
    private func elapsed(at now: Date) -> TimeInterval {
        let sinceOpen = max(0, now.timeIntervalSince(openedAt))
        if let w = workout, w.completedSetCount > 0, Calendar.current.isDateInToday(w.date), w.date < now {
            return max(now.timeIntervalSince(w.date), sinceOpen)
        }
        return sinceOpen
    }

    private func clock(_ interval: TimeInterval) -> String { WorkoutClock.string(interval) }
}

/// m:ss under an hour, h:mm:ss past it.
enum WorkoutClock {
    static func string(_ interval: TimeInterval) -> String {
        let s = max(0, Int(interval))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
                         : String(format: "%d:%02d", s / 60, s % 60)
    }
}

// MARK: - Rest takeover

/// The rest countdown: a ring that drains as time runs out, +15 s / Skip, and a card for
/// the set you're about to lift with a way into its directions.
private struct RestTakeover: View {
    let upNext: LoggedExercise?
    let upNextDetail: String?
    let sessionName: String
    let focus: String
    let onShowDemo: (LoggedExercise) -> Void
    @Environment(RestTimer.self) private var timer

    var body: some View {
        VStack(spacing: DS.Spacing.lg) {
            Text("REST")
                .font(.system(.footnote, weight: .heavy))
                .kerning(1)
                .foregroundStyle(Color.accent)

            ZStack {
                Circle().stroke(Color.white.opacity(0.14), lineWidth: 9)
                Circle()
                    .trim(from: 0, to: timer.progress)
                    .stroke(Color.accent, style: StrokeStyle(lineWidth: 9, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.linear(duration: 0.25), value: timer.progress)
                VStack(spacing: 2) {
                    Text(WorkoutClock.string(TimeInterval(timer.remainingSeconds)))
                        .font(.system(size: 60, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(Color.textPrimary)
                        .contentTransition(.numericText(countsDown: true))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                    Text("of \(WorkoutClock.string(TimeInterval(timer.totalSeconds)))")
                        .font(.system(.subheadline, weight: .medium))
                        .foregroundStyle(Color.textSecondary)
                }
                .padding(.horizontal, DS.Spacing.lg)
            }
            .frame(width: 230, height: 230)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Rest, \(timer.remainingSeconds) seconds left")

            HStack(spacing: DS.Spacing.sm) {
                Button { timer.addTime(15) } label: {
                    Text("+15 s")
                        .font(.system(.headline, weight: .semibold))
                        .foregroundStyle(Color.textPrimary)
                        .frame(maxWidth: .infinity, minHeight: 54)
                        .background(Color.white.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Add 15 seconds")
                Button { withAnimation(DS.spring) { timer.skip() } } label: {
                    Text("Skip rest")
                        .font(.system(.headline, weight: .semibold))
                        .foregroundStyle(Color.onAccent)
                        .frame(maxWidth: .infinity, minHeight: 54)
                        .background(Color.accent, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("rest.skip")
            }

            if let upNext { upNextCard(upNext) }
        }
    }

    private func upNextCard(_ ex: LoggedExercise) -> some View {
        VStack(alignment: .leading, spacing: DS.Spacing.sm) {
            Text("UP NEXT")
                .font(.system(.caption2, weight: .heavy))
                .kerning(0.8)
                .foregroundStyle(Color.textTertiary)
            HStack(spacing: DS.Spacing.md) {
                SessionArtwork(exerciseName: ex.name, sessionName: sessionName, focus: focus,
                               dim: 0.25, glyphSize: 60)
                    .frame(width: 88, height: 66)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text(ex.name)
                        .font(.system(.title3, weight: .semibold))
                        .foregroundStyle(Color.textPrimary)
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                    if let upNextDetail, !upNextDetail.isEmpty {
                        Text(upNextDetail)
                            .font(.system(.footnote))
                            .foregroundStyle(Color.textSecondary)
                            .lineLimit(2)
                    }
                    if ExerciseLibrary.directions(for: ex.name) != nil {
                        Button {
                            Haptics.selection()
                            onShowDemo(ex)
                        } label: {
                            Text("How to do it")
                                .font(.system(.footnote, weight: .semibold))
                                .foregroundStyle(Color.accent)
                                .padding(.vertical, 4)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .padding(DS.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.surfaceElevated.opacity(0.92), in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
            .strokeBorder(Color.hairline, lineWidth: DS.Stroke.hairline))
    }
}

// MARK: - Workout complete

/// The finish screen: what you did, the weekly streak, and a one-tap effort rating that
/// the coach reads alongside the session.
struct WorkoutCompleteView: View {
    let workout: LoggedWorkout
    let weekLabel: String
    let streak: TrainingCalendar.WeekStreak
    let onEffort: (Int?) -> Void
    let onDone: () -> Void

    @State private var appeared = false

    var body: some View {
        ZStack(alignment: .top) {
            RadialGradient(colors: [Color.accent.opacity(0.55), Color.accent.opacity(0.12), .clear],
                           center: .top, startRadius: 10, endRadius: 460)
                .ignoresSafeArea()

            ScrollView {
                VStack(spacing: DS.Spacing.lg) {
                    burst
                        .padding(.top, DS.Spacing.xl)
                    VStack(spacing: 4) {
                        Text("Nice work")
                            .font(.system(.largeTitle, weight: .bold))
                            .foregroundStyle(Color.textPrimary)
                        Text(workout.sessionName.isEmpty ? weekLabel : "\(workout.sessionName) · \(weekLabel)")
                            .font(.system(.subheadline, weight: .medium))
                            .foregroundStyle(Color.accent)
                    }
                    tiles
                    streakRow
                    effort
                }
                .padding(.horizontal, DS.Spacing.lg)
                .padding(.bottom, 96)
            }
            .scrollIndicators(.hidden)
        }
        .safeAreaInset(edge: .bottom) {
            Button {
                Haptics.success()
                onDone()
            } label: {
                Text("Done")
                    .font(.system(.headline, weight: .semibold))
                    .foregroundStyle(Color.onAccent)
                    .frame(maxWidth: .infinity, minHeight: 56)
                    .background(Color.accent, in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, DS.Spacing.lg)
            .padding(.bottom, DS.Spacing.sm)
            .accessibilityIdentifier("complete.done")
        }
        .onAppear {
            Haptics.success()
            withAnimation(.spring(response: 0.55, dampingFraction: 0.6).delay(0.1)) { appeared = true }
        }
    }

    /// Check mark in an accent disc with a ring of confetti ticks.
    private var burst: some View {
        ZStack {
            ForEach(0..<10, id: \.self) { i in
                let angle = Double(i) / 10 * 2 * .pi - .pi / 2
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(i % 3 == 0 ? Color.danger : Color.accent)
                    .frame(width: 5, height: i % 2 == 0 ? 14 : 9)
                    .rotationEffect(.radians(angle + .pi / 2))
                    .offset(x: cos(angle) * (appeared ? 74 : 30), y: sin(angle) * (appeared ? 74 : 30))
                    .opacity(appeared ? 1 : 0)
            }
            Circle()
                .fill(Color.accent)
                .frame(width: 104, height: 104)
            Image(systemName: "checkmark")
                .font(.system(size: 44, weight: .heavy))
                .foregroundStyle(Color.onAccent)
        }
        .frame(height: 170)
        .scaleEffect(appeared ? 1 : 0.7)
        .accessibilityHidden(true)
    }

    private var tiles: some View {
        let columns = [GridItem(.flexible(), spacing: DS.Spacing.sm), GridItem(.flexible())]
        return LazyVGrid(columns: columns, spacing: DS.Spacing.sm) {
            tile("Time", WorkoutClock.string(workout.sessionInterval().duration), "")
            tile("Volume", workout.totalVolume.formatted(.number.precision(.fractionLength(0))), "lb")
            // The tile label already says what the number is, so no "sets"/"reps" unit
            // (which also read "1 sets").
            tile("Sets", "\(workout.completedSetCount)", "")
            tile("Reps", "\(workout.totalReps)", "")
        }
    }

    private func tile(_ label: String, _ value: String, _ unit: String) -> some View {
        VStack(alignment: .leading, spacing: DS.Spacing.sm) {
            Text(label)
                .font(.system(.footnote))
                .foregroundStyle(Color.textSecondary)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value)
                    .font(.system(.title, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(Color.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                if !unit.isEmpty {
                    Text(unit)
                        .font(.system(.footnote))
                        .foregroundStyle(Color.textSecondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(DS.Spacing.md)
        .background(Color.surfaceElevated.opacity(0.92), in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous)
            .strokeBorder(Color.hairline, lineWidth: DS.Stroke.hairline))
        .accessibilityElement(children: .combine)
    }

    private var streakRow: some View {
        HStack(spacing: DS.Spacing.md) {
            Image(systemName: "flame.fill")
                .font(.system(.title3, weight: .bold))
                .foregroundStyle(Color.accent)
                .frame(width: 48, height: 48)
                .background(Color.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text("\(max(streak.current, 1))-week streak")
                    .font(.system(.title3, weight: .bold))
                    .foregroundStyle(Color.textPrimary)
                Text("Best: \(max(streak.best, 1)) \(max(streak.best, 1) == 1 ? "week" : "weeks") · keep it going next week")
                    .font(.system(.footnote))
                    .foregroundStyle(Color.textSecondary)
            }
            Spacer(minLength: 0)
        }
        .padding(DS.Spacing.md)
        .background(Color.surfaceElevated.opacity(0.92), in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous)
            .strokeBorder(Color.hairline, lineWidth: DS.Stroke.hairline))
        .accessibilityElement(children: .combine)
    }

    private var effort: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.sm) {
            Text("How hard was it?")
                .font(.system(.headline, weight: .semibold))
                .foregroundStyle(Color.textPrimary)
            Text("1 easy – 5 max")
                .font(.system(.footnote))
                .foregroundStyle(Color.textSecondary)
            HStack(spacing: DS.Spacing.sm) {
                ForEach(1...5, id: \.self) { n in
                    let selected = workout.effort == n
                    Button {
                        Haptics.selection()
                        onEffort(selected ? nil : n)
                    } label: {
                        Text("\(n)")
                            .font(.system(.headline, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(selected ? Color.onAccent : Color.textPrimary)
                            .frame(maxWidth: .infinity, minHeight: 52)
                            .background(selected ? Color.accent : Color.surfaceElevated,
                                        in: RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous)
                                .strokeBorder(selected ? Color.clear : Color.hairline, lineWidth: DS.Stroke.hairline))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Effort \(n) of 5")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, DS.Spacing.sm)
    }
}
