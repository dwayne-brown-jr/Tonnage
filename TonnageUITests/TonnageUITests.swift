import XCTest

/// End-to-end smoke tests for the critical flows. They launch with `-uitesting`, which (in a
/// DEBUG build, handled in RootView) bypasses the first-run onboarding gates and seeds demo
/// data — so these run deterministically against a populated app.
///
/// Target `TonnageUITests` (UI testing bundle, tests the Tonnage app) runs from the Tonnage
/// scheme's Test action: `xcodebuild test -scheme Tonnage -only-testing:TonnageUITests
/// -destination 'platform=iOS Simulator,name=…'`.
final class TonnageUITests: XCTestCase {

    override func setUpWithError() throws { continueAfterFailure = false }

    private func launchedApp() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-uitesting"]
        app.launch()
        return app
    }

    @MainActor
    func testLaunchesToTrainWithoutCrashing() throws {
        let app = launchedApp()
        XCTAssertTrue(app.buttons["train.hero.start"].waitForExistence(timeout: 10),
                      "App should launch straight to TRAIN under -uitesting (no crash, no gate)")
    }

    @MainActor
    func testAllTabsNavigate() throws {
        let app = launchedApp()
        let tabs = app.tabBars.firstMatch
        XCTAssertTrue(tabs.waitForExistence(timeout: 10), "Tab bar should appear")
        for (tab, header) in [("Coach", "Coach"), ("Move", "Move"), ("Data", "Data")] {
            tabs.buttons[tab].tap()
            XCTAssertTrue(app.staticTexts[header].firstMatch.waitForExistence(timeout: 5),
                          "\(header) header should appear after tapping \(tab)")
        }
        // Train opens on the greeting, so its landmark is the session hero's action.
        tabs.buttons["Train"].tap()
        XCTAssertTrue(app.buttons["train.hero.start"].waitForExistence(timeout: 5),
                      "Train should show the session hero after tapping Train")
    }

    @MainActor
    func testWorkoutPlayerOpensFromHero() throws {
        let app = launchedApp()
        let start = app.buttons["train.hero.start"]
        XCTAssertTrue(start.waitForExistence(timeout: 10))
        start.tap()
        // Seeded sessions are fully logged, so the hero opens the summary; an unlogged one
        // opens the player. Either way the cover must present.
        let opened = app.buttons["complete.done"].waitForExistence(timeout: 5)
            || app.buttons["player.logSet"].waitForExistence(timeout: 5)
        XCTAssertTrue(opened, "The workout player (or its summary) should open from the hero")
    }

    @MainActor
    func testDataShowsSeededContent() throws {
        let app = launchedApp()
        app.tabBars.firstMatch.buttons["Data"].tap()
        // Seeded demo data → DATA shows real cards, not the empty state.
        // Card labels render uppercased (`dsLabel`), and that's what accessibility reports.
        XCTAssertTrue(app.staticTexts["This Week"].waitForExistence(timeout: 5),
                      "DATA should show the This Week card with seeded data")
        XCTAssertFalse(app.staticTexts["No Data Yet"].exists,
                       "DATA should not show the empty state when data is seeded")
    }

    @MainActor
    func testCoachComposerPresent() throws {
        let app = launchedApp()
        app.tabBars.firstMatch.buttons["Coach"].tap()
        XCTAssertTrue(app.staticTexts["Coach"].waitForExistence(timeout: 5))
        // Composer should be present. We don't send a message here — that's a live network
        // call against the proxy and shouldn't run in CI. Validate the entry point exists.
        let hasComposer = app.textFields.firstMatch.waitForExistence(timeout: 5)
            || app.textViews.firstMatch.exists
        XCTAssertTrue(hasComposer, "Coach composer should be present")
    }
}
