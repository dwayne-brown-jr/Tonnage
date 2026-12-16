import SwiftUI
import SwiftData
import TonnageCore

/// Expandable exercise card: collapsed shows prescription + progress + Coach's Call
/// teaser; expanded reveals the call banner, last-week reference, and set logging.
struct ExerciseLogCard: View {
    @Bindable var exercise: LoggedExercise
    let guidance: ExerciseGuidance?
    @Binding var expandedID: PersistentIdentifier?
    let store: TrainStore

    @Environment(RestTimer.self) private var restTimer

    @State private var showingDirections = false
    @State private var showingPlates = false
    @State private var formMode: ExerciseFormMode?
    @State private var confirmRemove = false
    /// One-time "how logging works" hint, shown the first time an exercise is expanded.
    @AppStorage("tip.logging.seen") private var loggingTipSeen = false

    private var isExpanded: Bool { expandedID == exercise.persistentModelID }
    private var metrics: [SetMetric] { ExerciseLibrary.metrics(for: exercise.name, isCardio: exercise.isCardio) }
    /// Planks, hangs and other holds log time — no plates, ghosts, drop sets or load cues.
    private var isTimedHold: Bool { !exercise.isCardio && ExerciseLibrary.isTimedHold(exercise.name) }
    /// Weight × reps logging, where the load tools apply.
    private var isLoaded: Bool { !exercise.isCardio && !isTimedHold }

    private var prescription: String {
        if exercise.isCardio { return "\(exercise.repRange) · \(exercise.rpeTarget)" }
        if isTimedHold { return "\(exercise.prescribedSets) × \(exercise.repRange)" }
        // A deload week leaves 4–5 in reserve whatever the plan's usual target says.
        let left = store.isDeloadWeek ? "4–5" : CoachEngine.repsLeftTarget(from: exercise.rpeTarget)
        return "\(exercise.prescribedSets) × \(exercise.repRange) · \(left) left"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if isExpanded {
                expandedBody
                    .padding(.top, DS.Spacing.md)
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .move(edge: .top)),
                        removal: .opacity
                    ))
            }
        }
        .padding(DS.Spacing.md)
        // Fill only: the open card stands out by being open, not by an outline.
        .background(Color.surfaceElevated, in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
        .sheet(isPresented: $showingDirections) {
            ExerciseDirectionsSheet(name: exercise.name, isCardio: exercise.isCardio,
                                    coachNote: exercise.prescriptionNotes)
        }
        .sheet(isPresented: $showingPlates) {
            PlateCalculatorSheet(initialTarget: initialPlateTarget, onApply: applyPlateWeight)
        }
        .sheet(item: $formMode) { mode in
            EditExerciseSheet(store: store, exercise: exercise, mode: mode)
        }
        .confirmationDialog("Remove \(exercise.name)?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove", role: .destructive) { withAnimation(DS.spring) { store.removeExercise(exercise) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Removes this exercise and any sets you've logged for it this session.")
        }
    }

    /// Apply a loadable weight from the Plate Calculator to this exercise's not-yet-logged
    /// working sets, so the tool's result flows back into logging instead of being copied by hand.
    private func applyPlateWeight(_ weight: Double) {
        let targets = (exercise.sets ?? []).filter { !$0.isWarmup && !$0.completed }
        let applyTo = targets.isEmpty ? (exercise.sets ?? []).filter { !$0.isWarmup } : targets
        for s in applyTo { s.weight = weight }
        store.save()
        Haptics.success()
    }

    private var initialPlateTarget: Double {
        let heaviest = (exercise.sets ?? []).map(\.weight).max() ?? 0
        return heaviest > 0 ? heaviest : 135
    }

    // MARK: Header

    /// Whole row toggles expand; the info button and ••• menu tap independently.
    private var header: some View {
        HStack(alignment: .center, spacing: DS.Spacing.xs) {
            VStack(alignment: .leading, spacing: 4) {
                eyebrow
                Text(exercise.name)
                    .font(.system(.title3, weight: .bold))
                    .foregroundStyle(Color.textPrimary)
                    .multilineTextAlignment(.leading)
                Text(prescription)
                    .font(.system(.subheadline))
                    .monospacedDigit()
                    .foregroundStyle(Color.textSecondary)
            }
            Spacer(minLength: DS.Spacing.xs)
            progressBadge
            iconButton("info.circle") { showingDirections = true }
            actionsMenu
            Image(systemName: "chevron.down")
                .font(.system(.footnote, weight: .bold))
                .foregroundStyle(Color.textTertiary)
                .rotationEffect(.degrees(isExpanded ? 0 : -90))
                .padding(.leading, 2)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(DS.spring) {
                expandedID = isExpanded ? nil : exercise.persistentModelID
            }
            Haptics.impact(.light)
        }
    }

    private var actionsMenu: some View {
        Menu {
            if isLoaded {
                Button { showingPlates = true } label: { Label("Plate calculator", systemImage: "circle.hexagongrid.fill") }
            }
            Button { formMode = .edit } label: { Label("Edit prescription", systemImage: "slider.horizontal.3") }
            Button { formMode = .swap } label: { Label("Swap exercise", systemImage: "arrow.triangle.2.circlepath") }
            if exercise.supersetWithNext {
                Button { withAnimation(DS.spring) { store.toggleSuperset(exercise) } } label: {
                    Label("Unlink superset", systemImage: "scissors")
                }
            } else if store.canSupersetWithNext(exercise) {
                Button { withAnimation(DS.spring) { store.toggleSuperset(exercise) } } label: {
                    Label("Superset with next", systemImage: "link")
                }
            }
            Divider()
            if store.canMoveExercise(exercise, by: -1) {
                Button { withAnimation(DS.spring) { store.moveExercise(exercise, by: -1) } } label: {
                    Label("Move up", systemImage: "arrow.up")
                }
            }
            if store.canMoveExercise(exercise, by: 1) {
                Button { withAnimation(DS.spring) { store.moveExercise(exercise, by: 1) } } label: {
                    Label("Move down", systemImage: "arrow.down")
                }
            }
            Divider()
            Button(role: .destructive) { confirmRemove = true } label: { Label("Remove", systemImage: "trash") }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(.body, weight: .bold))
                .foregroundStyle(Color.textSecondary)
                .frame(width: 40, height: 44)
                .contentShape(Rectangle())
        }
    }

    private func iconButton(_ systemName: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(.body, weight: .semibold))
                .foregroundStyle(Color.textSecondary)
                .frame(width: 40, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// "COMPOUND · SUPERSET  ↗ +10 LB": one small tracked line instead of a row of pills.
    @ViewBuilder private var eyebrow: some View {
        let kinds = [
            exercise.isCompound ? "Compound" : nil,
            exercise.isCardio ? "Cardio" : nil,
            ((exercise.supersetWithNext && store.nextExercise(after: exercise) != nil)
                || store.isSupersetContinuation(exercise)) ? "Superset" : nil,
        ].compactMap { $0 }
        let gain = progress?.chipText
        if !kinds.isEmpty || gain != nil {
            let kindText = Text(kinds.joined(separator: " · ").uppercased()).foregroundStyle(Color.accent)
            let gainText = gain.map {
                Label($0.uppercased(), systemImage: "arrow.up.right")
                    .labelStyle(.titleAndIcon)
                    .foregroundStyle(Color.textSecondary)
                    .accessibilityLabel(progress?.chipSpokenText ?? $0)
            }
            // One line when it fits; otherwise the gain drops under the kinds rather than truncating.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: DS.Spacing.sm) {
                    if !kinds.isEmpty { kindText }
                    gainText
                }
                VStack(alignment: .leading, spacing: 2) {
                    if !kinds.isEmpty { kindText }
                    gainText
                }
            }
            .font(.system(.caption2, weight: .bold))
            .tracking(0.8)
            .lineLimit(1)
        }
    }

    private var progressBadge: some View {
        let done = exercise.completedSetCount                                    // working, completed
        let total = (exercise.sets ?? []).filter { !$0.isWarmup }.count          // working sets only
        let complete = total > 0 && done >= total
        return Text("\(done)/\(total)")
            .font(DSFont.numberSm)
            .monospacedDigit()
            .foregroundStyle(complete ? Color.onAccent : Color.textSecondary)
            .padding(.horizontal, DS.Spacing.sm)
            .padding(.vertical, 4)
            .background(Capsule().fill(complete ? Color.success : Color.surfaceElevated2))
    }

    /// This block's week-by-week top sets (nil for cardio and timed holds).
    private var progress: BlockProgress? { store.blockProgress(for: exercise) }

    /// The block so far: one bar per week for this exercise's top set, this week in green.
    /// Empty weeks keep their slot so W1–W5 always line up.
    private func weekBars(_ p: BlockProgress) -> some View {
        HStack(alignment: .bottom, spacing: DS.Spacing.xs) {
            ForEach(p.weeks) { w in
                let isCurrent = w.week == p.currentWeek
                VStack(spacing: 4) {
                    if let weight = w.weight {
                        Text(weight > 0 ? CoachEngine.fmt(weight) : "\(w.reps ?? 0)r")
                            .font(.system(.caption2, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(isCurrent ? Color.textPrimary : Color.textTertiary)
                            .lineLimit(1).minimumScaleFactor(0.7)
                    }
                    // Narrow pill bars, as in the reference progress charts.
                    Capsule()
                        .fill(w.weight == nil ? Color.surfaceElevated2
                              : (isCurrent ? Color.accent : Color.textPrimary.opacity(0.85)))
                        .frame(width: 16, height: max(6, 56 * p.barFraction(w)))
                    Text("W\(w.week)")
                        .font(.system(.caption2, weight: .semibold))
                        .foregroundStyle(isCurrent ? Color.textPrimary : Color.textTertiary)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .frame(height: 92, alignment: .bottom)
        .animation(DS.spring, value: p)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Top set by week: " + p.weeks.compactMap { w in
            w.weight.map { "week \(w.week) \($0 > 0 ? "\(CoachEngine.fmt($0)) pounds" : "\(w.reps ?? 0) reps")" }
        }.joined(separator: ", "))
    }

    // MARK: Expanded

    private var expandedBody: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.md) {
            if let p = progress, p.hasHistory { weekBars(p) }
            if guidance?.call != nil || guidance?.last != nil {
                coachsCall(guidance?.call, last: guidance?.last)
            }
            if !exercise.prescriptionNotes.isEmpty {
                Text(exercise.prescriptionNotes)
                    .font(.system(.caption))
                    .foregroundStyle(Color.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider().overlay(Color.hairline)

            if store.needsStartingWeight(exercise) {
                Label(store.startingWeightHint, systemImage: "scalemass")
                    .font(.system(.caption, weight: .medium))
                    .foregroundStyle(Color.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !loggingTipSeen && isLoaded { loggingTipBanner }

            VStack(spacing: DS.Spacing.xs) {
                ForEach(Array(exercise.orderedSets.enumerated()), id: \.element.persistentModelID) { i, set in
                    VStack(spacing: 4) {
                        if let result = nextSetCue(forIndex: i) {
                            nextSetCueChip(result.cue, targetWeight: result.weight, set: set)
                        }
                        SetRow(
                            set: set,
                            label: setLabel(set, at: i),
                            metrics: metrics,
                            ghost: ghost(forIndex: i),
                            previousRPE: previousRPE(forIndex: i),
                            onToggleComplete: { toggleComplete(set) },
                            onToggleWarmup: { toggleWarmup(set) },
                            onDelete: { store.deleteSet(set, from: exercise) },
                            onApplyGhost: { applyGhost($0, to: set) },
                            onMetaChanged: { store.save() },
                            onAddDropSet: !isLoaded ? nil : {
                                withAnimation(DS.spring) { store.addDropSet(after: set, in: exercise) }
                            }
                        )
                    }
                }
            }

            HStack(spacing: DS.Spacing.xs) {
                Button {
                    store.addSet(to: exercise)
                } label: {
                    Label("Add set", systemImage: "plus")
                        .font(.system(.subheadline, weight: .semibold))
                        .foregroundStyle(Color.textPrimary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, DS.Spacing.sm)
                        .background(Color.surfaceElevated2, in: Capsule())
                }
                .buttonStyle(.plain)

                // One-tap warm-up ramp toward the working weight — disappears once
                // warm-ups exist so it never duplicates a ramp.
                if store.canAddWarmupRamp(to: exercise) {
                    Button {
                        withAnimation(DS.spring) { store.addWarmupRamp(to: exercise) }
                    } label: {
                        Label("Warm-up ramp", systemImage: "flame")
                            .font(.system(.subheadline, weight: .semibold))
                            .foregroundStyle(Color.textPrimary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, DS.Spacing.sm)
                            .background(Color.surfaceElevated2, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Adds warm-up sets stepping up to your working weight")
                }
            }
        }
    }

    /// First-expand coach-mark for the three things people miss: logging reps-left, the
    /// tappable set-to-set cue, and the long-press warm-up toggle.
    private var loggingTipBanner: some View {
        HStack(alignment: .top, spacing: DS.Spacing.sm) {
            Image(systemName: "lightbulb")
                .font(.system(.footnote, weight: .semibold)).foregroundStyle(Color.textSecondary)
            VStack(alignment: .leading, spacing: 3) {
                Text("How logging works")
                    .font(.system(.caption, weight: .bold)).foregroundStyle(Color.textPrimary)
                Text("Tap **Left** to log reps in reserve — it powers next week's call. Tap a cue or a **Last wk** line to auto-fill a set. Long-press a set to mark a warm-up or delete it.")
                    .font(.system(.caption2)).foregroundStyle(Color.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button {
                withAnimation(DS.spring) { loggingTipSeen = true }
                Haptics.selection()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(.caption2, weight: .bold)).foregroundStyle(Color.textTertiary)
                    .padding(4).padding(10).contentShape(Rectangle()).padding(-10)
            }
            .buttonStyle(.plain)
        }
        .padding(DS.Spacing.sm)
        .background(Color.surfaceElevated2, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
    }

    private func toggleComplete(_ set: LoggedSet) {
        switch store.toggleComplete(set, in: exercise, restTimer: restTimer) {
        case .supersetPartner(let partner):
            withAnimation(DS.spring) { expandedID = partner.persistentModelID }
        case .rest(let refocus?):
            // Round done — swing the focus back to the top of the chain.
            withAnimation(DS.spring) { expandedID = refocus.persistentModelID }
        case .rest(nil), .carryOn, .uncompleted:
            break
        }
    }

    private func toggleWarmup(_ set: LoggedSet) {
        withAnimation(DS.spring) { set.isWarmup.toggle() }
        store.save()
        Haptics.selection()
    }

    /// Is the set right after this one an incomplete drop set? (Then rest waits.)
    /// "W" for warm-ups, "D" for drop sets; working sets number 1, 2, 3… ignoring both
    /// (a drop set belongs to the set above it: "1, D, 2").
    private func setLabel(_ set: LoggedSet, at index: Int) -> String {
        if set.isWarmup { return "W" }
        if set.isDropSet { return "D" }
        return "\(exercise.orderedSets.prefix(index + 1).filter { !$0.isWarmup && !$0.isDropSet }.count)"
    }

    // MARK: Last-week ghosts & effort shortcut

    /// Last week's matching working set for the set at `index` (warm-ups don't consume
    /// a ghost slot, so working set N always lines up with last week's working set N).
    private func ghost(forIndex index: Int) -> LastTopSet? {
        // In a deload, last week's numbers are the load to avoid: don't offer them.
        guard isLoaded, !store.isDeloadWeek, let lastSets = guidance?.lastSets, !lastSets.isEmpty else { return nil }
        let sets = exercise.orderedSets
        guard index < sets.count, !sets[index].isWarmup, !sets[index].isDropSet else { return nil }
        let workingIndex = sets.prefix(index + 1).filter { !$0.isWarmup && !$0.isDropSet }.count - 1
        guard lastSets.indices.contains(workingIndex) else { return nil }
        return lastSets[workingIndex]
    }

    /// Fill a set with last week's numbers in one tap.
    private func applyGhost(_ ghost: LastTopSet, to set: LoggedSet) {
        withAnimation(DS.snappySpring) {
            set.weight = ghost.weight
            set.reps = ghost.reps
        }
        store.save()
        Haptics.impact(.light)
    }

    /// The previous completed working set's logged effort — powers the "same as last
    /// set" shortcut in the reps-left menu.
    private func previousRPE(forIndex index: Int) -> Double? {
        let sets = exercise.orderedSets
        // A row can outlive its set for one pass (deload trims sets), so bounds-check.
        guard isLoaded, index > 0, index < sets.count else { return nil }
        let prev = sets[..<index].last { $0.completed && !$0.isWarmup }
        return prev?.rpe
    }

    // MARK: Set-to-set cue

    /// The reactive cue to show above set `i` — only when it's the next set to do and
    /// the set just before it was completed with a logged RPE. `weight` is the
    /// suggested load (previous set's weight + the cue's delta).
    private func nextSetCue(forIndex i: Int) -> (cue: NextSetCue, weight: Double)? {
        guard isLoaded, i > 0 else { return nil }
        let sets = exercise.orderedSets
        guard i < sets.count, !sets[i].completed, !sets[i].isWarmup, !sets[i].isDropSet else { return nil }
        // Anchor the cue to the last real working set — a drop set's reduced load
        // would otherwise suggest a nonsense target for the next set.
        guard let prev = sets[..<i].last(where: { !$0.isWarmup && !$0.isDropSet }),
              prev.completed, let rpe = prev.rpe else { return nil }
        let target = CoachEngine.targetRPE(forSetIndex: i - 1, in: exercise.rpeTarget)
        let load = LoadProfile.forExercise(named: exercise.name, isCompound: exercise.isCompound)
        let cue = CoachEngine.nextSetCue(loggedRPE: rpe, targetRPE: target, isCompound: exercise.isCompound,
                                         holdProgression: store.readinessHoldsProgression,
                                         isDeload: store.isDeloadWeek,
                                         increment: load.increment(from: prev.weight),
                                         isBodyweight: prev.weight <= 0)
        let next = prev.weight + cue.weightDeltaLb
        return (cue, prev.weight > 0 ? max(load.floor, next) : 0)
    }

    /// Tappable cue chip: applying it sets the next set's weight to the suggestion.
    private func nextSetCueChip(_ cue: NextSetCue, targetWeight: Double, set: LoggedSet) -> some View {
        let canApply = cue.weightDeltaLb != 0
        return Button {
            guard canApply else { return }
            withAnimation(DS.snappySpring) { set.weight = targetWeight }
            store.save()
            Haptics.impact(.light)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: cueIcon(cue.direction)).font(.system(.caption2, weight: .bold))
                Text(cue.label).font(.system(.caption, weight: .bold))
                if canApply {
                    Text("· tap → \(CoachEngine.fmt(targetWeight)) lb")
                        .font(.system(.caption2, weight: .medium)).opacity(0.85)
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(cueForeground(cue.direction))
            .padding(.horizontal, DS.Spacing.sm)
            .padding(.vertical, 5)
            .background(cueBackground(cue.direction), in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!canApply)
    }

    private func cueIcon(_ d: NextSetCue.Direction) -> String {
        switch d {
        case .up:   "arrow.up"
        case .hold: "equal"
        case .down: "arrow.down"
        }
    }
    private func cueForeground(_ d: NextSetCue.Direction) -> Color {
        switch d {
        case .up:   Color.onAccent
        case .hold: Color.textSecondary
        case .down: Color.danger
        }
    }
    private func cueBackground(_ d: NextSetCue.Direction) -> Color {
        switch d {
        case .up:   Color.accent
        case .hold: Color.surfaceElevated2
        case .down: Color.danger.opacity(0.16)
        }
    }

    /// "COACH'S CALL" eyebrow, the call itself, and last week's top set under it: plain
    /// text on the card, with lime only on the direction glyph.
    private func coachsCall(_ call: CoachsCall?, last: LastTopSet?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("COACH'S CALL")
                .font(.system(.caption2, weight: .bold)).tracking(0.8)
                .foregroundStyle(Color.textTertiary)
            if let call {
                HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.xs) {
                    Image(systemName: emphasisIcon(call.emphasis))
                        .font(.system(.subheadline, weight: .bold))
                        .foregroundStyle(Color.accent)
                    Text(call.headline)
                        .font(.system(.subheadline, weight: .semibold))
                        .foregroundStyle(Color.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let last {
                Text(lastWeekText(last))
                    .font(.system(.caption))
                    .monospacedDigit()
                    .foregroundStyle(Color.textSecondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func lastWeekText(_ last: LastTopSet) -> String {
        var text = "Last week \(CoachEngine.fmt(last.weight)) × \(last.reps)"
        if let rpe = last.rpe { text += " · \(CoachEngine.repsLeftLabel(fromRPE: rpe)) left" }
        return text
    }

    private func emphasisIcon(_ e: CoachsCall.Emphasis) -> String {
        switch e {
        case .ramp:     "arrow.up.forward"
        case .progress: "arrow.up.right"
        case .hold:     "equal"
        case .deload:   "arrow.down.right"
        case .neutral:  "info.circle"
        }
    }
}

