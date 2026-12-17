import SwiftUI
import SwiftData
import UIKit
import TonnageCore

/// The core screen: pick week + session + day-type, then log sets with last-week
/// ghosts, the Coach's Call, and live tonnage stats.
struct TrainView: View {
    @Environment(\.modelContext) private var context
    @Environment(HealthKitManager.self) private var health
    @Environment(RestTimer.self) private var restTimer
    @Environment(\.openURL) private var openURL
    @Query(sort: \Program.createdAt) private var programs: [Program]
    @Query private var allWorkouts: [LoggedWorkout]   // for the days-since-rest training streak
    @Query(sort: \Activity.date, order: .reverse) private var activities: [Activity]   // for the day sheet

    @AppStorage("currentBlock") private var currentBlock = 1
    // Shared with COACH so it can answer about the exact session/day on screen.
    @AppStorage("train.focusWeek") private var focusWeek = 1
    @AppStorage("train.focusSession") private var focusSession = ""
    @AppStorage("train.focusDayType") private var focusDayType = DayType.lift.rawValue
    @State private var store = TrainStore()
    @State private var selectedBlock = 1
    // Persisted so a relaunch / force-quit resumes the same week, session, and day type
    // instead of snapping back to Week 1.
    @AppStorage("train.week") private var week = 1
    @AppStorage("train.sessionIndex") private var sessionIndex = 0
    // Day type is a transient mode, NOT persisted — it resets to Lift each launch so the
    // screen never gets stuck showing a rest day.
    @State private var dayType: DayType = .lift
    /// "block:week" — when it matches the on-screen selection, this week runs as an
    /// early deload (readiness-advised from Recovery, or manual from the block menu).
    @AppStorage("train.deloadOverride") private var deloadOverrideKey = ""
    // Which calendar day a rest is being logged for. Defaults to today; backdate it to
    // record a rest you took but didn't log (e.g. yesterday). Resets to today each launch.
    @State private var restDate: Date = .now
    @State private var expandedID: PersistentIdentifier?
    /// Which workout has been pushed to Health, by persistent id — `@State` reverted the
    /// confirmation on every relaunch and invited a pointless second tap.
    @AppStorage("train.lastHealthSaveKey") private var lastHealthSaveKey = ""
    @State private var sessionSaved = false
    @State private var saveFailed = false
    @State private var collapse: CGFloat = 0   // 0 = large title expanded, 1 = collapsed to compact bar
    @State private var showRecovery = false
    @State private var showAddExercise = false
    @State private var showPlanBlock = false
    @State private var showReplanBlock = false
    @State private var confirmNewBlock = false
    /// Days-since-last-lift the user has already answered the welcome-back card for, so it
    /// asks once per return rather than nagging every launch. Reset by a longer gap.
    @AppStorage("train.layoffAcknowledgedDays") private var layoffAcknowledgedDays = 0
    @State private var shareItem: ShareImageItem?
    /// The full-screen workout player; `summary` opens it straight on the finish screen.
    @State private var player: PlayerRoute?
    @State private var detailDay: DayRef?
    @State private var backdateBlocked = false

    private var program: Program? { programs.first }
    private var sessions: [SessionTemplate] { program?.orderedSessions ?? [] }
    private var session: SessionTemplate? {
        sessions.indices.contains(sessionIndex) ? sessions[sessionIndex] : nil
    }

    // Split from `body`: the screen layout and the modifier chain each stay small
    // enough for the type-checker (one combined expression stopped compiling).
    private var screen: some View {
        NavigationStack {
            ZStack(alignment: .top) {
                Color.surface.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: DS.Spacing.lg) {
                        largeHeader
                        contentStack
                    }
                    .padding(.horizontal, DS.Spacing.screen)
                    // Exactly the screen's width: a wide child (the session row) used to
                    // stretch this column past the edges, shifting every margin by ~9pt.
                    .containerRelativeFrame(.horizontal)
                    .padding(.bottom, DS.Spacing.xxl)
                }
                .scrollDismissesKeyboard(.interactively)
                .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { _, y in
                    collapse = min(1, max(0, y / 64))
                }

                compactBar

                if let pr = store.celebration {
                    PRToast(pr: pr) { store.dismissCelebration() }
                        .padding(.horizontal, DS.Spacing.screen)
                        .padding(.top, DS.Spacing.sm)
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .zIndex(2)
                }
            }
            .toolbar(.hidden, for: .navigationBar)
        }
        .animation(DS.spring, value: store.celebration)
        .tint(.accent)
    }

    var body: some View {
        screen
        .task {
            Haptics.warmUp()                 // warm the Taptic Engine so the first tap is instant
            store.configure(context)
            selectedBlock = currentBlock
            if !sessions.indices.contains(sessionIndex) { sessionIndex = 0 }   // saved index may be stale
            store.readinessHoldsProgression = readiness.holdsProgression
            reload()
        }
        .onChange(of: readiness.holdsProgression) { _, holds in
            store.readinessHoldsProgression = holds
            // Only re-derive the Coach's Call when nothing's logged yet — never disrupt
            // an in-progress session (which would reset the expanded card).
            if (store.workout?.completedSetCount ?? 0) == 0 { reload() }
        }
        .onChange(of: selectedBlock) { reload() }
        .onChange(of: deloadOverrideKey) {            // started from Recovery's insight card
            reload()
            store.applySuggestedWeights()
        }
        .onChange(of: currentBlock) { PhoneConnectivity.shared.pushContext() }   // sync active block to watch
        .onChange(of: week) {
            reload()
            PhoneConnectivity.shared.pushContext()   // the watch's week picker follows the phone
        }
        .onChange(of: sessionIndex) { reload() }
        .onChange(of: dayType) { old, new in
            if old == .lift && new != .lift { restDate = .now }   // each rest-logging session starts at today
            reload()
        }
        .onChange(of: restDate) {
            guard dayType != .lift else { return }   // rest date only matters in rest mode
            store.loadRest(block: selectedBlock, week: week, date: restDate)
        }
        .onChange(of: sessions.count) {
            if !sessions.indices.contains(sessionIndex) { sessionIndex = 0 }
            reload()
        }
        .onChange(of: store.workout?.completedSetCount) {
            refreshWidget()                          // keep home-screen widget totals live
            PhoneConnectivity.shared.pushContext()   // mirror logged sets to the watch
        }
        .onDisappear { store.pruneIfEmpty(store.workout) }
        .sheet(isPresented: $showRecovery) { RecoveryView() }
        .sheet(isPresented: $showAddExercise) {
            EditExerciseSheet(store: store, exercise: nil, mode: .addCustom)
        }
        .sheet(isPresented: $showPlanBlock) {
            PlanBlockSheet(currentBlockNumber: currentBlock) { startNewBlock() }
        }
        .sheet(isPresented: $showReplanBlock) {
            PlanBlockSheet(currentBlockNumber: currentBlock, mode: .replanCurrent) { reload() }
        }
        .sheet(item: $shareItem) { ShareSheet(items: [$0.activityItem]) }
        .sheet(item: $detailDay) { ref in
            DayDetailSheet(day: ref.date, workouts: allWorkouts, activities: activities,
                           onLogWorkout: { logWorkout(on: $0) },
                           onLogRest: { type, day in
                               store.logRestDay(block: selectedBlock, week: week, dayType: type, date: day)
                               reload()   // logging points the store at the rest entry; put Today back
                           })
                .environment(health)
        }
        .alert("Finish your current workout first", isPresented: $backdateBlocked) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("You already have sets logged in this session. Finish it, or change its day with Workout date below the exercise list.")
        }
        .fullScreenCover(item: $player, onDismiss: {
            // Opened for a past day but nothing was logged: don't leave the session stuck there.
            if let w = store.workout, w.dayType == .lift, w.completedSetCount == 0,
               !Calendar.current.isDateInToday(w.date) {
                w.date = .now
                store.save()
            }
        }) { route in
            WorkoutPlayerView(store: store,
                              weekLabel: heroWeekLabel,
                              startAtSummary: route == .summary)
                .environment(restTimer)   // covers don't reliably inherit @Observable env
                .environment(health)
        }
        .confirmationDialog("Start Block \(String(format: "%02d", currentBlock + 1))?",
                            isPresented: $confirmNewBlock, titleVisibility: .visible) {
            Button("Start empty block", role: .destructive) { startNewBlock() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Moves you to a fresh empty Block \(String(format: "%02d", currentBlock + 1)), Week 1. Your current block is kept — switch back anytime from the block menu.")
        }
    }

    /// Identifies a session for the "already saved to Health" flag — block/week/session is
    /// stable across relaunches in a way the transient view state was not.
    private func healthSaveKey(_ workout: LoggedWorkout) -> String {
        "\(workout.blockNumber)-\(workout.weekNumber)-\(workout.sessionName)"
    }

    /// Names the shared card in the share sheet, e.g. "Pull B · Aug 21".
    private func shareTitle(_ workout: LoggedWorkout) -> String {
        let name = workout.sessionName.isEmpty ? "Workout" : workout.sessionName
        return "\(name) · \(workout.date.formatted(.dateTime.month(.abbreviated).day()))"
    }

    /// Share the session you just logged as a branded card.
    @MainActor private func shareWorkoutButton(_ workout: LoggedWorkout) -> some View {
        Button {
            if let img = ShareCardRenderer.image(WorkoutShareCard(workout: workout)) {
                Haptics.impact(.light)
                shareItem = ShareImageItem(image: img, title: shareTitle(workout))
            }
        } label: {
            Label("Share workout", systemImage: "square.and.arrow.up")
                .font(.system(.subheadline, weight: .semibold)).foregroundStyle(Color.accent)
                .frame(maxWidth: .infinity).padding(.vertical, DS.Spacing.sm)
                .background(Color.accent.opacity(0.12), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func startNewBlock() {
        store.pruneIfEmpty(store.workout)
        currentBlock += 1
        selectedBlock = currentBlock
        week = 1
        Haptics.success()
    }

    // MARK: Content

    private var readiness: Readiness { health.currentReadiness() }

    @ViewBuilder private var contentStack: some View {
        VStack(spacing: DS.Spacing.lg) {
            if let layoff = store.layoff, layoff.isSignificant, !layoffAcknowledged {
                welcomeBackCard(layoff)
            }
            if dayType == .lift, let workout = store.workout, let session {
                SessionHeroCard(sessionName: session.name,
                                focus: session.subtitle,
                                weekLabel: heroWeekLabel,
                                exerciseCount: workout.orderedExercises.count,
                                doneSets: workout.orderedExercises.reduce(0) { $0 + $1.orderedSets.filter(\.completed).count },
                                totalSets: workout.orderedExercises.reduce(0) { $0 + $1.orderedSets.count }) {
                    let sets = workout.orderedExercises.flatMap(\.orderedSets)
                    player = (!sets.isEmpty && sets.allSatisfy(\.completed)) ? .summary : .play
                }
            }
            if dayType == .lift, planItems.count > 0 {
                PlanList(items: planItems) { i in
                    withAnimation(DS.snappySpring) { sessionIndex = i }
                }
            }
            // Always shown — even with no data it reads as a "Connect Apple Health"
            // prompt and keeps the Recovery screen discoverable.
            ReadinessCard(readiness: readiness,
                          today: TodayPlan.verdict(band: readiness.band, focus: session?.name, dayType: dayType,
                                                   trainingStreak: FatigueEngine.trainingStreak(workouts: allWorkouts))) {
                showRecovery = true
            }
            switch dayType {
            case .lift:
                if deloadActive { deloadBanner }
                SessionStatsBar(workout: store.workout)
                if let workout = store.workout {
                    ForEach(workout.orderedExercises, id: \.persistentModelID) { exercise in
                        ExerciseLogCard(
                            exercise: exercise,
                            guidance: store.guidance[exercise.name],
                            expandedID: $expandedID,
                            store: store
                        )
                    }
                    addExerciseButton
                    workoutDateRow(workout)
                    SessionNotesField(workout: workout)
                    if workout.completedSetCount > 0 {
                        saveSessionButton(workout)
                        shareWorkoutButton(workout)
                    }
                }
            case .activeRest, .fullRest:
                RestDayView(
                    dayType: dayType,
                    isLogged: store.workout?.dayType == dayType,
                    date: $restDate,
                    onLog: {
                        store.logRestDay(block: selectedBlock, week: week, dayType: dayType, date: restDate)
                    },
                    onUndo: {
                        withAnimation(DS.snappySpring) { store.removeRestDay(block: selectedBlock, date: restDate) }
                    },
                    onBackToWorkout: {
                        withAnimation(DS.snappySpring) { dayType = .lift }
                    }
                )
            }
            // Surface the headline AI feature when the block is wrapping up, so it isn't
            // hidden behind the block dropdown.
            if dayType == .lift && week >= 5 { planNextBlockButton }
            RecentSessionsList(workouts: allWorkouts) { detailDay = DayRef(date: $0) }
        }
    }

    /// The week's other sessions for "Next in your plan" (the one on screen is the hero).
    private var planItems: [PlanList.Item] {
        sessions.enumerated().compactMap { i, s in
            guard i != sessionIndex else { return nil }
            let done = allWorkouts.contains {
                $0.blockNumber == selectedBlock && $0.weekNumber == week && $0.dayType == .lift
                    && $0.sessionName == s.name && $0.completedSetCount > 0
            }
            return PlanList.Item(id: i, name: s.name, focus: s.subtitle,
                                 exerciseCount: s.orderedExercises.count, done: done)
        }
    }

    /// True once the user has answered the card for this return. A materially longer gap
    /// (another two weeks away) asks again rather than staying silent forever.
    private var layoffAcknowledged: Bool {
        guard let layoff = store.layoff else { return true }
        return layoffAcknowledgedDays > 0 && layoff.days < layoffAcknowledgedDays + 14
    }

    /// Shown when you open TRAIN after real time off. The suggested loads have already been
    /// scaled down by then; this explains why, and offers the clean restart — without forcing
    /// it, since wiping someone's block for them would read as the app deleting their progress.
    private func welcomeBackCard(_ layoff: Layoff) -> some View {
        VStack(alignment: .leading, spacing: DS.Spacing.md) {
            HStack(spacing: DS.Spacing.sm) {
                Image(systemName: "hand.wave.fill")
                    .font(.system(.callout, weight: .bold))
                    .foregroundStyle(Color.accent)
                Text("Welcome back").dsLabel()
                Spacer(minLength: 0)
            }

            Text("It's been \(layoff.summary)")
                .font(DSFont.title)
                .foregroundStyle(Color.textPrimary)
                .fixedSize(horizontal: false, vertical: true)

            Text("Today's suggested loads are set to about \(layoff.loadPercent)% of where you left off — enough to rebuild without wrecking you. Start a fresh block to reset the plan, or pick up where you were.")
                .font(.system(.subheadline))
                .foregroundStyle(Color.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: DS.Spacing.sm) {
                Button {
                    Haptics.success()
                    layoffAcknowledgedDays = layoff.days
                    startNewBlock()
                } label: {
                    Text("Start a fresh block")
                        .font(.system(.subheadline, weight: .bold))
                        .foregroundStyle(Color.onAccent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, DS.Spacing.sm)
                        .background(Color.accent, in: Capsule())
                }
                .buttonStyle(.plain)

                Button {
                    Haptics.selection()
                    withAnimation(DS.spring) { layoffAcknowledgedDays = layoff.days }
                } label: {
                    Text("Pick up where I left off")
                        .font(.system(.subheadline, weight: .semibold))
                        .foregroundStyle(Color.textSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, DS.Spacing.sm)
                }
                .buttonStyle(.plain)
            }

            Text("Your history, PRs and charts are kept either way.")
                .font(.system(.caption))
                .foregroundStyle(Color.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(DS.Spacing.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.surfaceElevated, in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
        .transition(.opacity.combined(with: .move(edge: .top)))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Welcome back. It has been \(layoff.summary). Loads reduced to about \(layoff.loadPercent) percent.")
    }

    /// Early-deload state — visible, with an obvious way out.
    private var deloadBanner: some View {
        HStack(spacing: DS.Spacing.sm) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(.callout, weight: .bold))
                .foregroundStyle(Color.accent)
            VStack(alignment: .leading, spacing: 1) {
                Text("Early deload").dsLabel()
                Text("This week runs at ~60% loads with 4–5 in reserve. Recover hard.")
                    .font(.system(.caption))
                    .foregroundStyle(Color.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button { setDeload(false) } label: {
                Text("End")
                    .font(.system(.caption, weight: .bold))
                    .foregroundStyle(Color.accent)
                    .padding(14).contentShape(Rectangle()).padding(-14)
            }
            .buttonStyle(.plain)
        }
        .padding(DS.Spacing.md)
        .background(Color.surfaceElevated, in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Early deload active this week. Loads cut to about 60 percent.")
    }

    /// Lets you set the day a session was done — e.g. logging a workout you did earlier, or
    /// re-creating one. Defaults to today; this only changes the calendar date (which day it
    /// shows on the Last 7 Days strip / in DATA), never the block/week/session it counts toward.
    private func workoutDateRow(_ workout: LoggedWorkout) -> some View {
        HStack(spacing: DS.Spacing.sm) {
            Image(systemName: "calendar")
                .font(.system(.footnote, weight: .semibold))
                .foregroundStyle(Color.textTertiary)
            Text("Workout date").dsLabel()
            Spacer()
            DatePicker("", selection: Binding(get: { workout.date },
                                              set: { workout.date = $0; store.save() }),
                       in: ...Date.now, displayedComponents: [.date])
                .labelsHidden()
                .datePickerStyle(.compact)
                .tint(.accent)
        }
        .padding(.horizontal, DS.Spacing.md)
        .padding(.vertical, DS.Spacing.sm)
        .background(Color.surfaceElevated, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
    }

    /// Adds an extra lift/accessory to THIS week's session (e.g. calisthenics on Upper A).
    /// Quick-add picks or manual entry; reverts next week like any per-week edit.
    private var addExerciseButton: some View {
        Button {
            Haptics.selection()
            showAddExercise = true
        } label: {
            Label("Add exercise", systemImage: "plus.circle.fill")
                .font(.system(.subheadline, weight: .semibold)).foregroundStyle(Color.accent)
                .frame(maxWidth: .infinity).padding(.vertical, DS.Spacing.md)
                .background(Color.accent.opacity(0.10), in: Capsule())
                .overlay(Capsule()
                    .strokeBorder(Color.accent.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
        }
        .buttonStyle(.plain)
        .accessibilityHint("Add another lift or calisthenics to this session")
    }

    private var planNextBlockButton: some View {
        Button { showPlanBlock = true } label: {
            Label("Plan block \(String(format: "%02d", currentBlock + 1)) with Coach", systemImage: "brain.head.profile")
                .font(.system(.subheadline, weight: .bold)).foregroundStyle(Color.accent)
                .frame(maxWidth: .infinity).padding(.vertical, DS.Spacing.md)
                .background(Color.accent.opacity(0.12), in: Capsule())
                .overlay(Capsule()
                    .strokeBorder(Color.accent.opacity(0.4), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    // MARK: Header (large title scrolls; compact bar pins + fades in)

    private var largeHeader: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.md) {
            TodayGreeting { blockMenu }
            WeekDayStrip(workouts: allWorkouts) { detailDay = DayRef(date: $0) }
            WeekSelector(week: $week, deloaded: deloadActive)
            DayTypeToggle(dayType: $dayType)
        }
        .padding(.top, DS.Spacing.sm)
    }

    private var contextLine: String {
        let s = session?.name ?? ""
        return "Block \(String(format: "%02d", selectedBlock)) · W\(week)" + (s.isEmpty ? "" : " · \(s)")
    }

    private var compactBar: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Tonnage")
                .font(.system(.headline, weight: .semibold))
                .foregroundStyle(Color.textPrimary)
            Spacer()
            Text(contextLine)
                .font(DSFont.mono)
                .foregroundStyle(Color.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .padding(.horizontal, DS.Spacing.screen)
        .padding(.vertical, DS.Spacing.sm)
        .frame(maxWidth: .infinity)
        .background(.ultraThinMaterial)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.hairline).frame(height: DS.Stroke.hairline)
        }
        .opacity(collapse)
        .allowsHitTesting(false)
    }

    private var blockMenu: some View {
        Menu {
            ForEach(Array(1...currentBlock), id: \.self) { b in
                Button { selectedBlock = b } label: {
                    Label("Block \(String(format: "%02d", b))", systemImage: selectedBlock == b ? "checkmark" : "")
                }
            }
            Divider()
            if dayType == .lift && week < 5 {
                if deloadActive {
                    Button { setDeload(false) } label: {
                        Label("End deload early", systemImage: "arrow.uturn.backward.circle")
                    }
                } else {
                    Button { setDeload(true) } label: {
                        Label("Deload this week", systemImage: "arrow.down.circle")
                    }
                }
            }
            Button { showPlanBlock = true } label: {
                Label("Plan block \(String(format: "%02d", currentBlock + 1)) with Coach",
                      systemImage: "brain.head.profile")
            }
            Button { showReplanBlock = true } label: {
                Label("Re-plan this block with Coach", systemImage: "arrow.triangle.2.circlepath")
            }
            Button(role: .destructive) { confirmNewBlock = true } label: {
                Label("Start empty block", systemImage: "plus.circle")
            }
        } label: {
            HStack(spacing: 3) {
                Text("Block \(String(format: "%02d", selectedBlock))")
                    .font(.system(.caption, weight: .bold))
                    .foregroundStyle(Color.accent)
                Image(systemName: "chevron.down")
                    .font(.system(.caption2, weight: .bold))
                    .foregroundStyle(Color.textTertiary)
            }
            .padding(12).contentShape(Rectangle()).padding(-12)
        }
    }

    private func saveSessionButton(_ workout: LoggedWorkout) -> some View {
        VStack(spacing: DS.Spacing.xs) {
            Button {
                Task {
                    if !health.hasRequested { await health.requestAuthorization() }
                    // Backdated sessions: keep the Health workout on the workout's own day —
                    // start→.now would span the backdate gap, and HealthKit hard-rejects
                    // multi-day energy samples (uncatchable NSException).
                    // Start at the session's own date and end after its last set, so a session
                    // that runs past midnight keeps its day and gets its real length.
                    let interval = workout.sessionInterval()
                    let start = interval.start
                    let end = interval.end
                    let meta = LiftSessionMeta(workout: workout, isDeload: week >= 5 || deloadActive)
                    let ok = await health.saveLiftingSession(start: start, end: end, meta: meta)
                    // Tell Fuel the session is done either way — the log is real even if
                    // Health refused the write.
                    FuelBridge.markSessionCompleted(sessionName: workout.sessionName, at: end)
                    if ok {
                        lastHealthSaveKey = healthSaveKey(workout)
                        withAnimation(DS.spring) { sessionSaved = true; saveFailed = false }
                        Haptics.success()
                    } else {
                        withAnimation(DS.spring) { saveFailed = true }
                        Haptics.warning()
                    }
                }
            } label: {
                Label(sessionSaved ? "Saved to Apple Health" : "Save session to Apple Health",
                      systemImage: sessionSaved ? "checkmark.circle.fill" : "heart.fill")
                    .font(.system(.subheadline, weight: .bold))
                    .foregroundStyle(sessionSaved ? Color.success : Color.onAccent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, DS.Spacing.md)
                    .background(
                        RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous)
                            .fill(sessionSaved ? Color.surfaceElevated : Color.accent)
                    )
            }
            .buttonStyle(.plain)
            .disabled(sessionSaved)
            if saveFailed {
                Button {
                    if let url = URL(string: "x-apple-health://") { openURL(url) }
                } label: {
                    Text("Couldn't save. Allow Workouts in the Health app (your picture › Apps › Tonnage). Tap to open Health.")
                        .font(.system(.caption2)).foregroundStyle(Color.accent)
                        .multilineTextAlignment(.center)
                }
                .buttonStyle(.plain)
            }
            if canOpenFuel { fuelMealButton }
        }
    }

    /// Hand-off to the companion nutrition app, right where the session ends. Hidden
    /// entirely when Tonnage Fuel isn't installed, so it never dead-ends.
    private var fuelMealButton: some View {
        Button {
            openURL(Self.fuelLogURL)
            Haptics.impact(.light)
        } label: {
            Label("Log your post-lift meal in Tonnage Fuel", systemImage: "fork.knife")
                .font(.system(.subheadline, weight: .bold))
                .foregroundStyle(Color.accent)
                .frame(maxWidth: .infinity)
                .padding(.vertical, DS.Spacing.md)
                .background(
                    RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous)
                        .fill(Color.surfaceElevated)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous)
                        .strokeBorder(Color.accent.opacity(0.35), lineWidth: DS.Stroke.hairline)
                )
        }
        .buttonStyle(.plain)
    }

    /// Deep link into Tonnage Fuel's post-workout meal log (declared in
    /// `LSApplicationQueriesSchemes` so `canOpenURL` can answer honestly).
    private static let fuelLogURL = URL(string: "tonnagefuel://log?slot=postWorkout")!
    private var canOpenFuel: Bool { UIApplication.shared.canOpenURL(Self.fuelLogURL) }

    private var heroWeekLabel: String { deloadActive ? "Week \(week) · Deload" : "Week \(week) of 5" }

    private var deloadActive: Bool { deloadOverrideKey == "\(selectedBlock):\(week)" }

    private func setDeload(_ on: Bool) {
        deloadOverrideKey = on ? "\(selectedBlock):\(week)" : ""
        // onChange(of: deloadOverrideKey) reloads + re-prefills untouched sets.
        if on { Haptics.success() } else { Haptics.impact(.rigid) }
    }

    /// "Log a workout" from a past day: the next session in the plan, dated to that day.
    private func logWorkout(on day: Date) {
        if dayType != .lift { dayType = .lift }   // onChange reloads the lift session
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            guard let w = store.workout, w.dayType == .lift else { return }
            let sameDay = Calendar.current.isDate(w.date, inSameDayAs: day)
            if w.completedSetCount > 0 && !sameDay { backdateBlocked = true; return }
            if !sameDay { w.date = day; store.save() }
            player = .play
        }
    }

    private func reload() {
        guard let session else { return }
        // Restore the Health-save confirmation for whatever session is now on screen.
        sessionSaved = lastHealthSaveKey == "\(selectedBlock)-\(week)-\(session.name)"
        saveFailed = false
        store.deloadOverridden = deloadActive
        publishFocus(session)
        switch dayType {
        case .lift:
            store.loadLift(block: selectedBlock, week: week, session: session)
            if let workout = store.workout {
                expandedID = workout.orderedExercises.first(where: { !$0.isFullyLogged })?.persistentModelID
                    ?? workout.orderedExercises.first?.persistentModelID
            }
        case .activeRest, .fullRest:
            store.loadRest(block: selectedBlock, week: week, date: restDate)
        }
        refreshWidget()
    }

    /// Mirror the current TRAIN selection to shared storage so COACH can answer about
    /// the exact session and day type the athlete is looking at.
    private func publishFocus(_ session: SessionTemplate) {
        focusWeek = week
        focusSession = session.subtitle.isEmpty ? session.name : "\(session.name) — \(session.subtitle)"
        focusDayType = dayType.rawValue
    }

    /// Push the current block/week/session + week totals to the home-screen widget, and
    /// mirror the same plan to Tonnage Fuel (`shared.v1.todaySession`) so it can size the
    /// day's macros. Rest days publish `isLift: false` with an empty session name.
    private func refreshWidget() {
        guard let session else { return }
        WidgetSync.refresh(context: context, block: selectedBlock, week: week,
                           sessionName: session.name, sessionFocus: session.subtitle)
        FuelBridge.writeTodaySession(
            sessionName: session.name,
            focus: session.subtitle,
            isLift: dayType == .lift,
            isDeload: week >= 5 || deloadActive,
            block: selectedBlock,
            week: week
        )
    }
}

/// How the workout player opens.
private enum PlayerRoute: String, Identifiable {
    case play, summary
    var id: String { rawValue }
}

// MARK: - PR toast

/// In-the-moment lifetime-PR celebration — slides in from the top when a logged set
/// beats the exercise's best e1RM, auto-dismisses, tap to dismiss early.
struct PRToast: View {
    let pr: PRCelebration
    let onDismiss: () -> Void

    var body: some View {
        Button(action: onDismiss) {
            HStack(spacing: DS.Spacing.sm) {
                Image(systemName: "trophy.fill")
                    .font(.system(.title2, weight: .bold))
                    .foregroundStyle(Color.onAccent)
                    .symbolEffect(.bounce, options: .nonRepeating)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Lifetime PR")
                        .font(.system(.caption2, weight: .semibold))
                        .foregroundStyle(Color.onAccent.opacity(0.85))
                    Text("\(pr.exerciseName) — \(CoachEngine.fmt(pr.weight)) × \(pr.reps)")
                        .font(.system(.subheadline, weight: .bold))
                        .foregroundStyle(Color.onAccent)
                        .lineLimit(1)
                    Text("est. 1RM \(CoachEngine.fmt(pr.estimatedOneRM)) lb")
                        .font(DSFont.numberSm)
                        .foregroundStyle(Color.onAccent.opacity(0.85))
                }
                Spacer(minLength: 0)
            }
            .padding(DS.Spacing.md)
            .background(Color.accent, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Lifetime personal record: \(pr.exerciseName), \(CoachEngine.fmt(pr.weight)) pounds for \(pr.reps) reps")
        .accessibilityHint("Tap to dismiss")
    }
}

// MARK: - Rest day

private struct RestDayView: View {
    let dayType: DayType
    let isLogged: Bool
    @Binding var date: Date
    let onLog: () -> Void
    let onUndo: () -> Void
    let onBackToWorkout: () -> Void

    private var isToday: Bool { Calendar.current.isDateInToday(date) }
    private var dayLabel: String {
        isToday ? "today"
                : date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
    }

    var body: some View {
        VStack(spacing: DS.Spacing.lg) {
            Image(systemName: dayType == .activeRest ? "figure.walk.motion" : "bed.double.fill")
                .font(.system(size: 46, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(Color.accent)

            VStack(spacing: DS.Spacing.xs) {
                Text(dayType == .activeRest ? "Active recovery" : "Full rest")
                    .font(DSFont.title)
                    .foregroundStyle(Color.textPrimary)
                // "today" is wrong once the date picker is backdated — the button label
                // already names the real day, so the body should agree.
                Text(dayType == .activeRest
                     ? (isToday
                        ? "Easy conditioning today — log walks or stairs in Move. It counts toward fatigue, not load."
                        : "Easy conditioning — log walks or stairs in Move. It counts toward fatigue, not load.")
                     : "Recovery is training. Eat, sleep, hydrate — let the work catch up.")
                    .font(DSFont.callout)
                    .foregroundStyle(Color.textSecondary)
                    .multilineTextAlignment(.center)
            }

            // Pick the day this rest is for — defaults to today, or backdate a missed rest.
            HStack {
                Text("Rest day").dsLabel()
                Spacer()
                DatePicker("", selection: $date, in: ...Date.now, displayedComponents: [.date])
                    .labelsHidden()
                    .datePickerStyle(.compact)
                    .tint(Color.accent)
            }
            .padding(.horizontal, DS.Spacing.sm)

            Button(action: onLog) {
                Label(isLogged ? "Rest logged for \(dayLabel)" : "Log rest for \(dayLabel)",
                      systemImage: isLogged ? "checkmark.circle.fill" : "square.and.pencil")
                    .font(.system(.subheadline, weight: .bold))
                    .foregroundStyle(isLogged ? Color.success : Color.onAccent)
                    .padding(.horizontal, DS.Spacing.lg)
                    .padding(.vertical, DS.Spacing.md)
                    .background(
                        RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous)
                            .fill(isLogged ? Color.surfaceElevated : Color.accent)
                    )
            }
            .buttonStyle(.plain)
            .disabled(isLogged)

            if isLogged {
                Button("Undo", action: onUndo)
                    .font(.system(.footnote, weight: .semibold))
                    .foregroundStyle(Color.textSecondary)
                    .accessibilityLabel("Undo rest day")
            }

            // Clear way back to logging lifts — subtle before you log, the obvious next
            // step (accent) once the rest is logged, so it's never a dead-end.
            Button(action: onBackToWorkout) {
                Label("Back to workout", systemImage: "arrow.uturn.backward")
                    .font(.system(.subheadline, weight: .bold))
                    .foregroundStyle(isLogged ? Color.onAccent : Color.textSecondary)
                    .frame(maxWidth: isLogged ? .infinity : nil)
                    .padding(.horizontal, DS.Spacing.lg)
                    .padding(.vertical, DS.Spacing.md)
                    .background(
                        RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous)
                            .fill(isLogged ? Color.accent : Color.clear)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, minHeight: 380)
        .padding(DS.Spacing.lg)
    }
}

// MARK: - Notes

private struct SessionNotesField: View {
    @Bindable var workout: LoggedWorkout
    @Environment(\.modelContext) private var context
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.sm) {
            Text("Session notes").dsLabel()
            TextField("How did it feel? Sleep, energy, pumps, niggles…",
                      text: $workout.notes, axis: .vertical)
                .font(DSFont.body)
                .foregroundStyle(Color.textPrimary)
                .lineLimit(2...6)
                .focused($focused)
                .padding(DS.Spacing.md)
                .background(Color.surfaceElevated, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous)
                        .strokeBorder(focused ? Color.accent : Color.hairline, lineWidth: focused ? 1.5 : DS.Stroke.hairline)
                )
                .toolbar {
                    if focused {
                        ToolbarItemGroup(placement: .keyboard) {
                            Spacer()
                            Button("Done") { focused = false }.fontWeight(.bold)
                        }
                    }
                }
        }
        .onChange(of: focused) { _, isFocused in
            if !isFocused { context.saveOrReport() }   // persist (+ visible exit) when editing ends
        }
    }
}

#Preview("Train") {
    TrainView()
        .modelContainer(TonnageStore.makeContainer(inMemory: true))
        .environment(RestTimer())
        .environment(HealthKitManager())
        .preferredColorScheme(.dark)
}
