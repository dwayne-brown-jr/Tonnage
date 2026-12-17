import SwiftUI
import SwiftData
import TonnageCore

@main
struct TonnageApp: App {
    /// Shared SwiftData container (schema + Block 01 seed live in TonnageCore).
    let container: ModelContainer

    init() {
        // SwiftUI's `App` is @MainActor-isolated, so building the seeded container
        // (which touches `mainContext`) is safe here.
        // Under XCTest, use a throwaway in-memory store: the test host runs on a fresh
        // simulator clone with no iCloud, where CloudKit mirroring setup would trap.
        var underTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
#if DEBUG
        // UI-test hook: `-freshInstall` behaves like a first launch after install — no saved
        // settings and an empty throwaway store — so the onboarding flow can be tested end to end.
        if ProcessInfo.processInfo.arguments.contains("-freshInstall") {
            if let domain = Bundle.main.bundleIdentifier {
                UserDefaults.standard.removePersistentDomain(forName: domain)
            }
            underTests = true
        }
#endif
        container = TonnageStore.makeContainer(inMemory: underTests, cloudKit: !underTests)
        if !underTests {
            PhoneConnectivity.shared.activate(container: container)   // receive watch syncs
            WidgetAutoRefresh.shared.start(container: container)      // widget follows every save
#if canImport(MetricKit)
            MetricKitReporter.shared.start()                         // Apple-native crash/hang telemetry
#endif
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .saveFailureAlert()
                .preferredColorScheme(.dark)
        }
        .modelContainer(container)
    }
}
