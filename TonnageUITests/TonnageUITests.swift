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

    private func launchedApp(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-uitesting"] + extra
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
        for (tab, header) in [("Coach", "Coach"), ("Move", "Move"), ("Progress", "Progress")] {
            tabs.buttons[tab].tap()
            XCTAssertTrue(app.staticTexts[header].firstMatch.waitForExistence(timeout: 5),
                          "\(header) header should appear after tapping \(tab)")
        }
        // Train opens on the greeting, so its landmark is the session hero's action.
        tabs.buttons["Today"].tap()
        XCTAssertTrue(app.buttons["train.hero.start"].waitForExistence(timeout: 5),
                      "Train should show the session hero after tapping Train")
    }

    /// The day-type toggle sits just above the session card. The card's photo once
    /// overflowed its frame and swallowed taps on the toggle, so this walks the rest flow:
    /// switch, log, undo, and back to the workout.
    @MainActor
    func testRestDayToggleLogAndUndo() throws {
        let app = launchedApp()
        XCTAssertTrue(app.buttons["train.hero.start"].waitForExistence(timeout: 10))
        for type in ["Full rest", "Active rest"] {
            app.buttons[type].firstMatch.tap()
            let log = app.buttons["Log rest for today"]
            XCTAssertTrue(log.waitForExistence(timeout: 5), "\(type) should show the log button")
        }
        app.buttons["Log rest for today"].tap()
        XCTAssertTrue(app.buttons["Rest logged for today"].waitForExistence(timeout: 5))
        app.buttons["Undo rest day"].tap()
        XCTAssertTrue(app.buttons["Log rest for today"].waitForExistence(timeout: 5),
                      "Undo should clear the logged rest day")
        app.buttons["Back to workout"].tap()
        XCTAssertTrue(app.buttons["train.hero.start"].waitForExistence(timeout: 5))
    }

    /// Tapping a day in the week strip offers to log a workout, an activity or a rest day
    /// for it — the route for something you forgot to log at the time.
    @MainActor
    func testDaySheetLogsRestAndActivity() throws {
        let app = launchedApp()
        XCTAssertTrue(app.buttons["train.hero.start"].waitForExistence(timeout: 10))
        app.buttons["train.day.today"].firstMatch.tap()
        XCTAssertTrue(app.buttons["day.log.workout"].waitForExistence(timeout: 5),
                      "The day sheet should offer to log a workout")

        app.buttons["day.log.rest"].tap()
        app.buttons["Full rest"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Full rest"].waitForExistence(timeout: 5),
                      "The logged rest day should appear on the day")
        XCTAssertFalse(app.buttons["day.log.rest"].exists, "One rest day per day")

        app.buttons["day.log.activity"].tap()
        app.buttons["Walk"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Log activity"].waitForExistence(timeout: 5),
                      "Picking an activity should open the entry sheet")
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

    /// `-playerFixture` gives today's session a drop set after the first working set, a
    /// superset pair, a timed hold and cardio. Logging the first set must land on the drop
    /// set straight away (no rest), labelled as one.
    @MainActor
    func testPlayerHandlesDropSetAndSuperset() throws {
        let app = launchedApp(["-playerFixture"])
        let start = app.buttons["train.hero.start"]
        XCTAssertTrue(start.waitForExistence(timeout: 10))
        start.tap()
        let log = app.buttons["player.logSet"]
        XCTAssertTrue(log.waitForExistence(timeout: 5))
        log.tap()
        XCTAssertTrue(app.staticTexts["DROP SET"].waitForExistence(timeout: 5),
                      "The drop set should follow the first working set, tagged as a drop set")
        XCTAssertFalse(app.buttons["rest.skip"].exists, "No rest before a drop set")

        // Move to the superset pair and check the tag.
        app.buttons["Next exercise"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["SUPERSET"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testDataShowsSeededContent() throws {
        let app = launchedApp()
        app.tabBars.firstMatch.buttons["Progress"].tap()
        // Seeded demo data → DATA shows real cards, not the empty state.
        // Card labels render uppercased (`dsLabel`), and that's what accessibility reports.
        XCTAssertTrue(app.staticTexts["This week"].waitForExistence(timeout: 5),
                      "DATA should show the This week card with seeded data")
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
