import SwiftUI
import WatchKit
import TonnageCore

/// Crown-driven set logging: spin the Digital Crown for weight, tap for reps,
/// log the set (starts the rest timer), say how many reps were left, and advance.
struct WatchSetLogger: View {
    let model: WatchSessionModel
    let exerciseIndex: Int
    let rest: WatchRestTimer

    @Environment(\.dismiss) private var dismiss
    @State private var setIndex = 0
    @State private var weight = 0.0
    @State private var reps = 0
    /// The set just logged, waiting on its reps-left answer.
    @State private var askingRepsLeftFor: Int?
    @FocusState private var crownFocused: Bool

    private var exercise: WatchSessionModel.Exercise { model.exercises[exerciseIndex] }
    private var isLastSet: Bool { setIndex + 1 >= exercise.sets.count }

    var body: some View {
        ScrollView {
            VStack(spacing: DS.Spacing.sm) {
                // The rest countdown lives where the lifter actually is between sets —
                // right on the logger — with the two actions that matter mid-rest.
                if rest.isRunning { restRow }

                Text("Set \(setIndex + 1) / \(exercise.sets.count)")
                    .font(.system(.caption2, weight: .bold))
                    .foregroundStyle(.secondary)

                // Weight — tappable −/+ (step by 5 lb), with the Digital Crown as a
                // power-user shortcut. Without the buttons, sweaty fingers or a quick
                // glance had no obvious way to adjust weight at all.
                HStack(spacing: DS.Spacing.md) {
                    crownButton("minus") { weight = max(0, weight - 5) }
                    Text("\(Int(weight))")
                        .font(.system(size: 40, weight: .bold).monospacedDigit())
                        .foregroundStyle(Color.textPrimary)   // values white, lime for actions (as on iPhone)
                        .focusable()
                        .focused($crownFocused)
                        .digitalCrownRotation($weight, from: 0, through: 2000, by: 5,
                                              sensitivity: .low, isContinuous: false)
                        .frame(minWidth: 80)
                    crownButton("plus") { weight = min(2000, weight + 5) }
                }
                Text("lb").font(.system(.caption2, weight: .semibold)).foregroundStyle(.secondary)

                // Reps — steppers
                HStack(spacing: DS.Spacing.md) {
                    crownButton("minus") { reps = max(0, reps - 1) }
                    Text("\(reps)").font(.system(.title2, weight: .bold).monospacedDigit()).frame(minWidth: 40)
                    crownButton("plus") { reps += 1 }
                }
                Text("Reps").font(.system(.caption2, weight: .semibold)).foregroundStyle(.secondary)

                Button(action: logSet) {
                    Text(isLastSet ? "Log · finish exercise" : "Log set")
                        .font(.system(.body, weight: .bold))
                        .frame(maxWidth: .infinity)
                }
                .tint(Color.accent)
                .padding(.top, DS.Spacing.xs)
            }
            .padding(.horizontal, 4)
        }
        .navigationTitle(exercise.name)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: Binding(get: { askingRepsLeftFor != nil },
                                    set: { if !$0 { finishRepsLeft(nil) } })) {
            RepsLeftPicker(target: targetRepsLeft) { finishRepsLeft($0) }
        }
        .onAppear {
            // Resume at the next set that hasn't been logged (on the phone OR the watch).
            // Without this we'd default to set 1 and a "Log Set" tap would silently
            // overwrite already-completed work. If every set is done, sit on the last
            // one so a correction is still possible.
            setIndex = exercise.sets.firstIndex(where: { !$0.completed })
                ?? max(0, exercise.sets.count - 1)
            crownFocused = true
            load()
        }
    }

    private var restRow: some View {
        HStack(spacing: DS.Spacing.sm) {
            Image(systemName: "timer").foregroundStyle(Color.accent)
            // OS-driven countdown — keeps ticking on the Always-On display.
            if let end = rest.endDate {
                Text(timerInterval: Date.now...end, countsDown: true)
                    .font(.system(.headline, weight: .bold).monospacedDigit())
                    .foregroundStyle(Color.accent)
            } else {
                Text("\(rest.remaining)s")
                    .font(.system(.headline, weight: .bold).monospacedDigit())
                    .foregroundStyle(Color.accent)
            }
            Spacer()
            Button("+30s") {
                rest.add(30)
                WKInterfaceDevice.current().play(.click)
            }
            .font(.caption).buttonStyle(.borderless).tint(.accent)
            Button("Skip") { rest.skip() }.font(.caption).buttonStyle(.borderless).tint(.accent)
        }
        .padding(.horizontal, 4)
    }

    private func crownButton(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 14, weight: .bold)) }
            .buttonStyle(.bordered)
            .tint(.gray)
    }

    private func load() {
        guard exercise.sets.indices.contains(setIndex) else { return }
        weight = exercise.sets[setIndex].weight
        reps = exercise.sets[setIndex].reps
    }

    /// Reps-left target for the current set, from the prescription ("7→8→8" → 3, 2, 2).
    private var targetRepsLeft: Int? {
        CoachEngine.targetRPE(forSetIndex: setIndex, in: exercise.rpeTarget).map { Int((10 - $0).rounded()) }
    }

    private func logSet() {
        guard model.exercises.indices.contains(exerciseIndex),
              model.exercises[exerciseIndex].sets.indices.contains(setIndex) else { return }
        model.exercises[exerciseIndex].sets[setIndex].weight = weight
        model.exercises[exerciseIndex].sets[setIndex].reps = reps
        model.exercises[exerciseIndex].sets[setIndex].completed = true
        model.exercises[exerciseIndex].sets[setIndex].editedOnWatch = true

        if !exercise.isCardio {
            let compound = UserDefaults.standard.object(forKey: "rest.compound") as? Int ?? 180
            let isolation = UserDefaults.standard.object(forKey: "rest.isolation") as? Int ?? 75
            rest.start(seconds: exercise.isCompound ? compound : isolation)
        }
        WKInterfaceDevice.current().play(.success)
        WatchConnectivityClient.shared.syncLive(model.payload())   // auto-sync to phone
        WatchWidgetSync.refresh(inProgress: model.payload())       // complication totals now

        // Strength sets ask for effort, which next week's Coach's Call needs.
        let set = model.exercises[exerciseIndex].sets[setIndex]
        if !exercise.isCardio && !set.isWarmup {
            askingRepsLeftFor = setIndex
        } else {
            advance()
        }
    }

    /// Records the answer (nil = skipped), re-syncs, then moves on.
    private func finishRepsLeft(_ repsLeft: Int?) {
        guard let index = askingRepsLeftFor else { return }
        askingRepsLeftFor = nil
        if let repsLeft, model.exercises[exerciseIndex].sets.indices.contains(index) {
            model.exercises[exerciseIndex].sets[index].rpe = Double(10 - repsLeft)
            WatchConnectivityClient.shared.syncLive(model.payload())
        }
        advance()
    }

    private func advance() {
        if isLastSet {
            dismiss()
        } else {
            setIndex += 1
            load()
        }
    }
}

/// "How many reps were left?" — one tap after each working set. Five big targets
/// (0 … 4+), the prescribed target ringed in accent, and Skip for when it doesn't matter.
/// Answers map to RPE 10 … 6, the scale Coach's Call reads.
struct RepsLeftPicker: View {
    let target: Int?
    let onPick: (Int?) -> Void

    private let options = [0, 1, 2, 3, 4]

    var body: some View {
        ScrollView {
            VStack(spacing: DS.Spacing.sm) {
                VStack(spacing: 2) {
                    Text("Reps left?")
                        .font(.system(.headline, weight: .semibold))
                    if let target {
                        Text("Target \(target == 4 ? "4+" : "\(target)")")
                            .font(.system(.caption2, weight: .semibold))
                            .foregroundStyle(Color.accent)
                    }
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                    ForEach(options, id: \.self) { n in
                        Button {
                            WKInterfaceDevice.current().play(.click)
                            onPick(n)
                        } label: {
                            Text(n == 4 ? "4+" : "\(n)")
                                .font(.system(.title3, weight: .bold).monospacedDigit())
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.bordered)
                        .tint(n == target ? Color.accent : Color.textTertiary)
                        .accessibilityLabel(n == 4 ? "4 or more reps left" : "\(n) reps left")
                    }
                }
                Button("Skip") { onPick(nil) }
                    .font(.caption)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 2)
        }
    }
}

#Preview("Reps left") {
    RepsLeftPicker(target: 2) { _ in }
}
