import XCTest

/// Whole journeys a real person takes, start to finish. The smoke tests in `TonnageUITests`
/// check that screens open; these check that the thing someone came to do actually gets done.
final class TonnageFlowTests: XCTestCase {

    override func setUpWithError() throws { continueAfterFailure = false }

    private func launch(_ args: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += args
        app.launch()
        return app
    }

    /// First launch after install: intro, profile, split, plan, and onto Today as a named
    /// user with no data. `-freshInstall` wipes saved settings and uses an empty store.
    /// Takes the standard plan so the run never depends on the network.
    @MainActor
    func testFreshInstallOnboardingToToday() throws {
        let app = launch(["-freshInstall"])

        // Intro pages, without connecting Apple Health.
        let next = app.buttons["Next"]
        XCTAssertTrue(next.waitForExistence(timeout: 15), "Onboarding should open on first launch")
        for _ in 0..<10 where next.exists { next.tap() }
        let finish = app.buttons["Start training"]
        XCTAssertTrue(finish.waitForExistence(timeout: 5), "The last intro page should offer Start training")
        finish.tap()

        // Profile: the name is required, and must save in full with the keyboard still up.
        let name = app.textFields["First name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5), "The profile form should follow the intro")
        app.buttons["Start training"].tap()
        XCTAssertTrue(app.staticTexts["Enter your name to continue."].waitForExistence(timeout: 3),
                      "An empty name should be refused with a message")
        name.tap()
        name.typeText("Sam")
        app.buttons["Start training"].tap()

        // Split: a first-run picker has nothing to cancel back to and no "current" split.
        let useFullBody = app.buttons["Use Full Body"]
        XCTAssertTrue(app.staticTexts["Full Body"].waitForExistence(timeout: 5), "The split picker should follow")
        XCTAssertFalse(app.buttons["Cancel"].exists, "First-run split picker should not offer Cancel")
        XCTAssertFalse(app.staticTexts["Current"].exists, "Nothing is current on first run")
        app.staticTexts["Full Body"].tap()
        XCTAssertTrue(useFullBody.waitForExistence(timeout: 3))
        useFullBody.tap()

        // Starting plan: a real button for skipping the AI plan.
        let standard = app.buttons["Use the standard plan"]
        XCTAssertTrue(standard.waitForExistence(timeout: 8), "The starting-plan step should follow the split")
        standard.tap()

        // Reveal, with the whole name.
        let reveal = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Sam, your")).firstMatch
        if !reveal.waitForExistence(timeout: 8) {
            let seen = app.staticTexts.allElementsBoundByIndex.prefix(4).map(\.label)
            XCTFail("The plan-ready screen should greet Sam by full name. On screen: \(seen)")
        }
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Full Body")).firstMatch.exists,
                      "The plan-ready screen should name the chosen split")
        app.buttons["Start training"].tap()

        // Today, as a new user.
        XCTAssertTrue(app.buttons["train.hero.start"].waitForExistence(timeout: 8), "Onboarding should end on Today")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label ENDSWITH %@", ", Sam")).firstMatch.exists,
                      "Today should greet Sam")
        app.tabBars.firstMatch.buttons["Progress"].tap()
        XCTAssertTrue(app.staticTexts["No data yet"].waitForExistence(timeout: 5),
                      "Progress should show its empty state for a new user")
    }

    /// Start today's session and log every set through to the summary, then check the
    /// finished workout shows up on today.
    @MainActor
    func testFullWorkoutStartToFinish() throws {
        let app = launch(["-uitesting"])
        // The first logged set asks for notification permission (rest-timer alerts).
        addUIInterruptionMonitor(withDescription: "System alert") { alert in
            let deny = alert.buttons["Don’t Allow"]
            if deny.exists { deny.tap(); return true }
            return false
        }
        let start = app.buttons["train.hero.start"]
        XCTAssertTrue(start.waitForExistence(timeout: 10))
        start.tap()

        let log = app.buttons["player.logSet"]
        let skipRest = app.buttons["rest.skip"]
        let done = app.buttons["complete.done"]
        XCTAssertTrue(log.waitForExistence(timeout: 5), "The player should open on the first set")

        var taps = 0
        while !done.exists && taps < 120 {
            if skipRest.exists { skipRest.tap() }
            else if log.exists { log.tap() }
            else { _ = done.waitForExistence(timeout: 2) }
            taps += 1
        }
        XCTAssertTrue(done.waitForExistence(timeout: 5),
                      "Logging every set should reach the workout summary (gave up after \(taps) taps)")
        done.tap()

        XCTAssertTrue(start.waitForExistence(timeout: 8), "Finishing should return to Today")
        app.buttons["train.day.today"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Upper A"].waitForExistence(timeout: 5),
                      "Today's day sheet should show the finished workout")
        XCTAssertFalse(app.staticTexts["Nothing logged"].exists)
    }

    /// Forgot to log yesterday: tap the day, log a workout for it, and find it on that day.
    @MainActor
    func testBackdateWorkoutToEarlierDay() throws {
        let app = launch(["-uitesting"])
        XCTAssertTrue(app.buttons["train.hero.start"].waitForExistence(timeout: 10))

        // Earlier days of this week are buttons; on the first day of the week there are none.
        let pastDays = app.buttons.matching(identifier: "train.day")
        try XCTSkipIf(pastDays.count == 0, "No earlier day in this week to backdate to")
        let day = pastDays.element(boundBy: pastDays.count - 1)
        day.tap()

        let logWorkout = app.buttons["day.log.workout"]
        XCTAssertTrue(logWorkout.waitForExistence(timeout: 5), "A past day should offer to log a workout")
        logWorkout.tap()

        let log = app.buttons["player.logSet"]
        XCTAssertTrue(log.waitForExistence(timeout: 8), "Log a workout should open the player")
        log.tap()
        XCTAssertFalse(app.buttons["rest.skip"].waitForExistence(timeout: 2),
                       "A session entered after the fact should not start a rest timer")
        app.buttons["Close workout"].tap()

        XCTAssertTrue(app.buttons["train.hero.start"].waitForExistence(timeout: 8))
        day.tap()
        XCTAssertTrue(app.staticTexts["Upper A"].waitForExistence(timeout: 5),
                      "The backdated workout should appear on the day it was logged for")
    }
}
