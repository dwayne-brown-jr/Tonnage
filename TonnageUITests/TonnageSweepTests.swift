import XCTest

/// Dead-control sweep. On each tab it taps every button it can see, one at a time, at the
/// button's centre, and records any tap that changes nothing on screen. That is the
/// signature of a control that is covered by something else or was never wired up — the
/// Active rest / Full rest toggle shipped dead that way.
///
/// One level deep: whatever a tap opens (sheet, menu, player) is closed again without being
/// explored. Controls that would delete data, leave the app or call the network are skipped.
final class TonnageSweepTests: XCTestCase {

    /// Never tapped: destructive, leaves the app, or makes a live network call.
    private static let skipWords = [
        "Delete", "Remove", "Reset", "Erase", "Clear", "Share", "Export", "Import", "Connect",
        "Disconnect", "Sign", "Open Health", "Send", "Restore", "Build my plan", "Regenerate",
        "Privacy", "Terms", "Support", "Rate", "Email", "Feedback",
        "demo",   // debug-only data loaders
    ]
    /// Taps that are meant to do nothing visible. Keep this short and explain each entry.
    private static let knownInert: Set<String> = [
        "Lift",   // Today opens in Lift mode, so tapping the selected segment changes nothing
    ]

    private var app: XCUIApplication!
    /// Controls seen but deliberately not tapped, printed so the gap is visible.
    private var skipped = Set<String>()

    override func setUpWithError() throws {
        continueAfterFailure = true
        addUIInterruptionMonitor(withDescription: "System alert") { alert in
            for label in ["Don’t Allow", "Cancel", "Not Now"] where alert.buttons[label].exists {
                alert.buttons[label].tap(); return true
            }
            return false
        }
    }

    @MainActor func testSweepToday() throws { try sweep(tab: "Today") }
    @MainActor func testSweepCoach() throws { try sweep(tab: "Coach") }
    @MainActor func testSweepMove() throws { try sweep(tab: "Move") }
    @MainActor func testSweepProgress() throws { try sweep(tab: "Progress") }
    @MainActor func testSweepYou() throws { try sweep(tab: "You") }

    // MARK: Engine

    private struct Target { let key: String; let name: String; let point: CGPoint }

    @MainActor
    private func sweep(tab: String) throws {
        open(tab: tab, scrolls: 0)
        var visited = Set<String>()
        var dead: [String] = []
        var scrolls = 0
        var tapped = 0

        while tapped < 150 {
            let targets = try visibleTargets(tab: tab).filter { !visited.contains($0.key) }
            guard let target = targets.first else {
                // Nothing new on screen: scroll on, and stop when the page stops moving.
                let before = signature()
                scrollOn()
                scrolls += 1
                if signature() == before || scrolls > 40 { break }
                continue
            }
            visited.insert(target.key)
            let keysBefore = Set(try visibleTargets(tab: tab).map(\.key))
            let before = signature()
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: target.point.x, dy: target.point.y)).tap()
            tapped += 1
            Thread.sleep(forTimeInterval: 0.7)

            if app.state != .runningForeground {          // a link left the app: it worked
                app.activate()
                recover(tab: tab, scrolls: scrolls, keysBefore: keysBefore)
                continue
            }
            if signature() == before {
                if !Self.knownInert.contains(target.name) { dead.append(target.name) }
            } else {
                recover(tab: tab, scrolls: scrolls, keysBefore: keysBefore)
            }
        }

        print("SWEEP \(tab): tapped \(tapped) controls, \(dead.count) did nothing: \(dead)")
        print("SWEEP \(tab): not tapped (unsafe to automate): \(skipped.sorted())")
        XCTAssertGreaterThan(tapped, 0, "\(tab): found no controls to tap")
        XCTAssertTrue(dead.isEmpty, "\(tab): these controls did nothing when tapped: \(dead.joined(separator: ", "))")
    }

    /// Buttons whose centre is on screen, outside the tab bar, and safe to tap.
    @MainActor
    private func visibleTargets(tab: String) throws -> [Target] {
        let root = try app.snapshot()
        let screen = root.frame
        var tabBar = CGRect.null
        var found: [Target] = []

        func walk(_ node: XCUIElementSnapshot, inTabBar: Bool) {
            let isBar = node.elementType == .tabBar
            if isBar { tabBar = node.frame }
            let tappable = node.elementType == .button || node.elementType == .switch || node.elementType == .link
            if tappable, !inTabBar, !isBar, node.isEnabled, !node.isSelected {
                let f = node.frame
                let centre = CGPoint(x: f.midX, y: f.midY)
                let name = node.label.isEmpty ? node.identifier : node.label
                let unsafe = Self.skipWords.contains(where: { name.localizedCaseInsensitiveContains($0) })
                    || (tab == "Coach" && name.hasSuffix("?"))          // starter prompts call the AI
                if unsafe { skipped.insert(name) }
                if f.width > 4, f.height > 4, !name.isEmpty,
                   centre.y > 60, centre.y < screen.maxY - 40, screen.contains(centre), !unsafe {
                    found.append(Target(key: "\(node.identifier)|\(node.label)", name: name, point: centre))
                }
            }
            for child in node.children { walk(child, inTabBar: inTabBar || isBar) }
        }
        walk(root, inTabBar: false)
        return found.filter { !tabBar.contains($0.point) }
    }

    /// Everything on screen as text, minus memory addresses, to compare before and after a tap.
    @MainActor
    private func signature() -> String {
        app.debugDescription.replacingOccurrences(of: "0x[0-9a-fA-F]+", with: "", options: .regularExpression)
    }

    /// Get back to the tab as it was: close whatever opened, or relaunch if that fails or the
    /// tap changed the tab's own mode (for example Today switching to a rest day).
    @MainActor
    private func recover(tab: String, scrolls: Int, keysBefore: Set<String>) {
        let bar = app.tabBars.firstMatch
        let closers = ["Done", "Cancel", "Close", "Close workout", "complete.done", "Back", "Not now", "OK"]
        for _ in 0..<4 where !(bar.exists && bar.isHittable) {
            if let closer = closers.map({ app.buttons[$0].firstMatch }).first(where: { $0.exists && $0.isHittable }) {
                closer.tap()
            } else {
                // A menu or popover: tap an empty corner, then try pulling a sheet down.
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.08)).tap()
                if !(bar.exists && bar.isHittable) { app.swipeDown(velocity: .fast) }
            }
            Thread.sleep(forTimeInterval: 0.5)
        }
        let keysNow = Set((try? visibleTargets(tab: tab).map(\.key)) ?? [])
        let kept = keysBefore.isEmpty ? 1 : Double(keysBefore.intersection(keysNow).count) / Double(keysBefore.count)
        if !(bar.exists && bar.isHittable) || kept < 0.6 {
            app.terminate()
            open(tab: tab, scrolls: scrolls)
        }
    }

    @MainActor
    private func open(tab: String, scrolls: Int) {
        if app == nil { app = XCUIApplication(); app.launchArguments += ["-uitesting"] }
        app.launch()
        let bar = app.tabBars.firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout: 15), "Tab bar should appear")
        bar.buttons[tab].tap()
        Thread.sleep(forTimeInterval: 1.0)
        for _ in 0..<scrolls { scrollOn() }
    }

    /// Scroll about a third of a screen, so no control is carried past without being seen.
    @MainActor
    private func scrollOn() {
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.68))
        let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.36))
        from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.2)
    }
}
