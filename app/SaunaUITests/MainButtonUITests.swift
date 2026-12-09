import XCTest

/// The floating start/stop button must take the tap itself, never the tiles scrolled beneath it.
final class MainButtonUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    func testStopWhileOfflineReachesTheButton() {
        stopReachesTheButton(extraArguments: [])
    }

    /// Offline only Stop works: the tiles are dimmed, ignore taps and sit above the floating button.
    func testOfflineTilesAreAboveTheButtonAndIgnoreTaps() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo-offline"]
        app.launch()
        let stop = app.buttons["Stoppen"]
        XCTAssertTrue(stop.waitForExistence(timeout: 10))
        let light = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Licht'")).firstMatch
        XCTAssertTrue(light.exists)
        print("LIGHT frame:", light.frame, "STOP frame:", stop.frame, "RING:", app.descendants(matching: .any)["Temperatur"].frame)
        XCTAssertLessThanOrEqual(light.frame.maxY, stop.frame.minY, "the tiles slid beneath the floating button")
        light.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertEqual(light.label, "Licht, Aus", "an offline light tile took the tap")

        // The rejection banner must shrink the ring, not push the tiles beneath the button.
        stop.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'nicht mit Klafs verbunden'")).firstMatch
            .waitForExistence(timeout: 5))
        sleep(1)
        print("AFTER BANNER LIGHT frame:", light.frame, "STOP frame:", stop.frame,
              "RING:", app.descendants(matching: .any)["Temperatur"].frame, "WINDOW:", app.windows.firstMatch.frame)
        XCTAssertLessThanOrEqual(light.frame.maxY, stop.frame.minY, "the banner pushed the tiles beneath the floating button")
        if let dir = ProcessInfo.processInfo.environment["UITEST_SHOTS"] {
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir + "/offline-after-stop.png"))
        }
    }

    /// The cabin-check hint floats above the start button; the layout beneath must not move.
    func testCabinCheckHintKeepsTheTilesAboveTheButton() {
        cabinCheckFits(extraArguments: [])
    }

    func testCabinCheckHintKeepsTheTilesAboveTheButtonWithLargeText() {
        cabinCheckFits(extraArguments: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryXXL"])
    }

    private func cabinCheckFits(extraArguments: [String]) {
        let app = XCUIApplication()
        app.launchArguments = ["-demo-cabin-check"] + extraArguments
        app.launch()
        let start = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Starten'")).firstMatch
        XCTAssertTrue(start.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Kabinenkontrolle'")).firstMatch.exists)
        let light = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Licht'")).firstMatch
        XCTAssertLessThanOrEqual(light.frame.maxY, start.frame.minY, "the hint pushed the tiles beneath the floating button")
    }

    /// Large text pushes the tiles beneath the floating button: the tap must still be the button's.
    func testStopReachesTheButtonWhenTilesAreBeneathIt() {
        stopReachesTheButton(extraArguments: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"])
    }

    private func stopReachesTheButton(extraArguments: [String]) {
        let app = XCUIApplication()
        app.launchArguments = ["-demo-offline"] + extraArguments
        app.launch()

        let stop = app.buttons["Stoppen"]
        XCTAssertTrue(stop.waitForExistence(timeout: 10))
        print("STOP frame:", stop.frame)
        for label in ["Badezeit", "Licht", "Sunset"] {
            let tile = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
            if tile.exists { print("TILE \(label) frame:", tile.frame, "hittable:", tile.isHittable) }
        }
        stop.tap()

        // Like Klafs, the demo bridge rejects a stop for an offline cabin: the reason shows up and no tile reacts.
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'nicht mit Klafs verbunden'")).firstMatch
            .waitForExistence(timeout: 5), "Stoppen did not reach the bridge")
        XCTAssertFalse(app.navigationBars["Badezeit"].exists, "the tap opened the bathing time sheet behind the button")
        let light = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Licht'")).firstMatch
        print("LIGHT after stop:", light.label)
        XCTAssertFalse(light.label.contains("An"), "the tap also switched the light tile behind the button")
    }
}
