import XCTest

final class LightUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    /// A tap on the light tile opens a sheet whose switch turns the light on; the tile follows.
    func testLightTileOpensASheetWithASwitch() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo-off"]
        app.launch()
        let light = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Licht'")).firstMatch
        XCTAssertTrue(light.waitForExistence(timeout: 10))
        let before = light.label
        light.tap()

        let toggle = app.switches.firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 5), "no switch in the light sheet")
        XCTAssertTrue(app.sliders["Helligkeit"].exists)
        let wasOn = (toggle.value as? String) == "1"
        toggle.switches.firstMatch.tap()
        let expected = wasOn ? "0" : "1"
        XCTAssertTrue(NSPredicate(format: "value == %@", expected).evaluate(with: toggle)
                      || waitFor(toggle, value: expected), "the switch did not follow the tap")
        if let dir = ProcessInfo.processInfo.environment["UITEST_SHOTS"] {
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir + "/light-sheet.png"))
        }
        app.buttons["Fertig"].tap()
        XCTAssertNotEqual(light.label, before, "the tile did not change")
    }

    private func waitFor(_ element: XCUIElement, value: String) -> Bool {
        let exp = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: element)
        return XCTWaiter().wait(for: [exp], timeout: 5) == .completed
    }
}
