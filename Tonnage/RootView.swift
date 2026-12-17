import SwiftUI
import SwiftData
import UIKit
import TonnageCore

/// App shell: five-area tab bar (TRAIN / COACH / MOVE / DATA / SETTINGS), plus the
/// floating rest-timer bar and the shared RestTimer / HealthKit environment objects.
struct RootView: View {
    private enum AppTab: Hashable { case train, coach, move, data, settings }
    @State private var selection: AppTab = .train
    @State private var restTimer = RestTimer()
    @State private var health = HealthKitManager()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.modelContext) private var modelContext

    @AppStorage("hasCompletedOnboarding") private var hasOnboarded = false
    @AppStorage("hasChosenSplit") private var hasChosenSplit = false
    @AppStorage("hasAnsweredCoachingIntake") private var hasAnsweredIntake = false
    /// Set when a user goes through the NEW onboarding. Lets us resume an interrupted
    /// first-run (finish profile/split) without dragging existing users — who predate the
    /// split feature and never set this — into the split picker.
    @AppStorage("didEnterFirstRunSetup") private var didEnterSetup = false
    /// One-time merge of logged exercise-name variants ("Dumbbell Incline Press" →
    /// "Incline DB Press") so PRs/ghosts/charts share one history per movement.
    @AppStorage("migration.canonicalNames.v1") private var canonicalNamesMigrated = false
    @AppStorage("currentBlock") private var currentBlock = 1
    @State private var showOnboarding = false
    @State private var showProfile = false
    @State private var showSplitPicker = false
    @State private var showCoachingUpdate = false
    @State private var showBuildPlan = false
    @State private var lastHealthImport = Date.distantPast
    @State private var showPlanReveal = false   // first-run payoff after the plan is built
    /// True only during the genuine first-run sequence, so the split picker is offered to
    /// new users but never auto-shown to people who onboarded before this feature.
    @State private var firstRunFlow = false
    /// Hide the floating rest-timer bar while a keyboard is up — otherwise the bar, the keyboard,
    /// and the field being edited stack up at the bottom and clutter the screen. The timer keeps
    /// running; it just gets out of the way and reappears when the keyboard dismisses.
    @State private var keyboardVisible = false

    var body: some View {
        ZStack(alignment: .bottom) {
            tabs
            // Hidden on Coach, where it would sit on the message box (the timer keeps running).
            if restTimer.isVisible && !keyboardVisible && selection != .coach {
                RestTimerBar()
                    .padding(.bottom, 64)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .environment(restTimer)
        .environment(health)
        .animation(DS.spring, value: restTimer.isVisible)
        .animation(DS.spring, value: keyboardVisible)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            keyboardVisible = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboardVisible = false
        }
        .onOpenURL { url in
            // tonnage://today — Tonnage Fuel's way back to the session on screen.
            guard url.scheme?.lowercased() == "tonnage" else { return }
            if (url.host()?.lowercased() ?? "today") == "today" { selection = .train }
        }
        .onChange(of: scenePhase) { _, phase in
            restTimer.handleScenePhase(phase)
            // Re-read recovery on foreground so readiness reflects last night's data once a ring/
            // watch has synced it to Health — not just the cold-launch read. (Skips the demo feed.)
            if phase == .active, health.hasRequested || OuraService.shared.isStale {
#if DEBUG
                if health.isDemoRecovery { return }
#endif
                Task {
                    await health.refresh()
                    // Also pick up a walk or ride recorded while the app sat in the background,
                    // not only on a cold launch.
                    if health.hasRequested { await importHealthWorkouts() }
                }
            }
        }
        .task {
            SharedProfile.syncFromProfile()   // mirror starting point to Tonnage Fuel
            // Heal any session template that lost its exercises (older build / partial sync) so a
            // session never shows up empty. No-op when every session is populated.
            repairEmptySessions(modelContext, split: ProfileStore.split)
#if DEBUG
            // UI-test hook: launch with `-uitesting` to bypass the first-run gates and seed
            // demo data, so XCUITest smoke flows land on a populated TRAIN deterministically.
            if ProcessInfo.processInfo.arguments.contains("-uitesting") {
                hasOnboarded = true; hasChosenSplit = true; hasAnsweredIntake = true; didEnterSetup = true
                // A named profile, or the profile cover opens over TRAIN and blocks every tap.
                if !ProfileStore.isComplete { UserDefaults.standard.set("UI Test", forKey: ProfileStore.Key.name) }
                DemoData.seedTrainingData(in: modelContext)
                // Start every test run on the same screen: the first unlogged week (demo data
                // seeds weeks 1–3), the first session, no deload. Otherwise whatever was left
                // on screen by hand carries into the next run.
                let defaults = UserDefaults.standard
                defaults.set(4, forKey: "train.week")
                defaults.set(0, forKey: "train.sessionIndex")
                defaults.removeObject(forKey: "train.deloadOverride")
                if ProcessInfo.processInfo.arguments.contains("-playerFixture") {
                    DemoData.applyPlayerFixture(in: modelContext)
                }
                await health.setDemoRecovery(true)
            }
#endif
            // Legacy users predate the split feature (didEnterSetup was never set). Their
            // current program IS their split — record it as chosen so the first-run gating
            // never dangles; Settings → Training Split remains the way to change it.
            if hasOnboarded && !didEnterSetup && !hasChosenSplit {
                hasChosenSplit = true
            }
            if !canonicalNamesMigrated {
                canonicalNamesMigrated = true
                migrateCanonicalExerciseNames()
            }
            if !hasOnboarded {
                showOnboarding = true
            } else if !ProfileStore.isComplete {
                // Resume the chain for a new user whose first-run was interrupted; existing
                // users (didEnterSetup == false) just fill the profile, no chaining.
                firstRunFlow = didEnterSetup
                showProfile = true
            } else if didEnterSetup && !hasChosenSplit {
                // New user got through onboarding/profile but never picked a split (app was
                // killed in the hand-off) — resume setup instead of stranding them.
                firstRunFlow = true
                showSplitPicker = true
            } else if !hasAnsweredIntake {
                showCoachingUpdate = true   // existing user → one-time "what's new" intake
            }
            if health.hasRequested {
                await health.upgradeAuthorizationIfNeeded()   // prompt once for newly-added read types (temp, respiratory)
                await health.refresh()
                await importHealthWorkouts()
            } else if OuraService.shared.isConnected {
                await health.refresh()   // Oura-only users still get today's readiness
            }
#if DEBUG
            health.applyDemoRecoveryIfEnabled()
#endif
        }
        .fullScreenCover(isPresented: $showOnboarding) {
            OnboardingView(onFinish: {
                hasOnboarded = true
                didEnterSetup = true   // mark this as a new-onboarding user so setup can resume
                showOnboarding = false
                firstRunFlow = true
                if !ProfileStore.isComplete {
                    // Present the profile step just after onboarding dismisses.
                    presentAfterDismiss { showProfile = true }
                } else if !hasChosenSplit {
                    presentAfterDismiss { showSplitPicker = true }
                }
            }, firstRun: true)
            .environment(health)   // covers don't reliably inherit @Observable env
        }
        .fullScreenCover(isPresented: $showProfile) {
            ProfileSetupView {
                showProfile = false
                hasAnsweredIntake = true   // the profile form already includes the coaching intake
                seedBodyweightToHealth()   // the weight they just typed starts the recomp trend
                // First-run only: chain into the split picker after the profile step.
                if firstRunFlow && !hasChosenSplit {
                    presentAfterDismiss { showSplitPicker = true }
                }
            }
        }
        .fullScreenCover(isPresented: $showSplitPicker) {
            SplitPickerSheet {
                // First-run: offer Coach to build a personalized starting plan.
                if firstRunFlow { presentAfterDismiss { showBuildPlan = true } }
            }
        }
        .fullScreenCover(isPresented: $showBuildPlan, onDismiss: {
            // Whether they built a custom plan or skipped, end first-run on the personalized
            // reveal — the "here's YOUR plan" payoff — then into TRAIN.
            if firstRunFlow {
                firstRunFlow = false
                presentAfterDismiss { showPlanReveal = true }
            }
        }) {
            PlanBlockSheet(currentBlockNumber: currentBlock, mode: .buildInitial) { }
        }
        .fullScreenCover(isPresented: $showPlanReveal) {
            PlanRevealView { showPlanReveal = false }
        }
        .fullScreenCover(isPresented: $showCoachingUpdate) {
            CoachingUpdateView {
                hasAnsweredIntake = true
                showCoachingUpdate = false
            }
        }
    }

    /// Rewrite logged + template exercise names to their library-canonical form so
    /// past name variants merge into one history. Conservative: unknown names untouched.
    private func migrateCanonicalExerciseNames() {
        var changed = false
        for ex in (try? modelContext.fetch(FetchDescriptor<LoggedExercise>())) ?? [] {
            let canonical = ExerciseLibrary.canonicalDisplayName(for: ex.name)
            if canonical != ex.name { ex.name = canonical; changed = true }
        }
        for t in (try? modelContext.fetch(FetchDescriptor<ExerciseTemplate>())) ?? [] {
            let canonical = ExerciseLibrary.canonicalDisplayName(for: t.name)
            if canonical != t.name { t.name = canonical; changed = true }
        }
        if changed { modelContext.saveOrReport() }
    }

    /// Re-present a sheet shortly after another dismisses (a single live fullScreenCover
    /// at a time needs the gap, or the next one silently no-ops).
    /// Pulls new cardio from Apple Health into Move. Launch and foreground both call this,
    /// so it's spaced out: two imports racing each other could add the same workout twice.
    private func importHealthWorkouts() async {
        guard Date.now.timeIntervalSince(lastHealthImport) > 60 else { return }
        lastHealthImport = .now
        await health.importExternalWorkouts(into: modelContext)
    }

    private func presentAfterDismiss(_ action: @escaping () -> Void) {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            action()
        }
    }

    /// Onboarding already asks for bodyweight and uses it for the strength-standard BW
    /// ratios — write it to Health once so the recomp trend starts on day one instead of
    /// showing an empty card that asks for a number the app was already given. Never
    /// overwrites: skipped when Health already has a weight on file.
    private func seedBodyweightToHealth() {
        let pounds = Double(UserDefaults.standard.integer(forKey: ProfileStore.Key.weight))
        guard pounds > 0, health.bodyweight.isEmpty else { return }
        Task { await health.saveBodyMass(pounds: pounds) }
    }

    private var tabs: some View {
        TabView(selection: $selection) {
            Tab(value: .train) {
                TrainView()
            } label: {
                Label { Text("Today") } icon: { Image.tabIcon("house") }
            }
            Tab(value: .coach) {
                CoachView()
            } label: {
                Label { Text("Coach") } icon: { Image.tabIcon("bubble.left") }
            }
            Tab(value: .move) {
                MoveView()
            } label: {
                Label { Text("Move") } icon: { Image.tabIcon("figure.walk") }
            }
            Tab(value: .data) {
                DataView()
            } label: {
                Label { Text("Progress") } icon: { Image.tabIcon("chart.bar") }
            }
            Tab(value: .settings) {
                SettingsView()
            } label: {
                Label { Text("You") } icon: { Image.tabIcon("person") }
            }
        }
        // Selected tab reads white on the bar's highlight; lime is kept for actions.
        .tint(Color.textPrimary)
    }
}

private extension Image {
    /// Tab-bar glyph at a fixed, smaller size. The iOS 26 tab bar re-sizes SF Symbols to its
    /// own (large) default and ignores font/scale modifiers, so render the symbol into a
    /// template bitmap it displays as-is — the tab tint still applies.
    static func tabIcon(_ name: String, pointSize: CGFloat = 16) -> Image {
        // Thin outline glyphs, as in the reference design.
        let config = UIImage.SymbolConfiguration(pointSize: pointSize, weight: .regular)
        guard let symbol = UIImage(systemName: name, withConfiguration: config) else {
            return Image(systemName: name)
        }
        let bitmap = UIGraphicsImageRenderer(size: symbol.size).image { _ in symbol.draw(at: .zero) }
        return Image(uiImage: bitmap.withRenderingMode(.alwaysTemplate))
    }
}

#Preview("Root – Dark") {
    RootView()
        .modelContainer(TonnageStore.makeContainer(inMemory: true))
        .preferredColorScheme(.dark)
}
