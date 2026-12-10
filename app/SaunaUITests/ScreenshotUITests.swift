import XCTest

/// Takes the README screenshots from the demo data (no bridge, no Klafs).
/// Runs only when README_SHOTS names an output folder, e.g.
/// `TEST_RUNNER_README_SHOTS=/path xcodebuild test -only-testing:SaunaUITests/ScreenshotUITests …`
final class ScreenshotUITests: XCTestCase {
    private var folder: String!

    override func setUpWithError() throws {
        continueAfterFailure = false
        folder = ProcessInfo.processInfo.environment["README_SHOTS"]
        try XCTSkipIf(folder == nil, "README_SHOTS not set")
    }

    func testHeating() {
        let app = launch("-demo-heating")
        XCTAssertTrue(app.tabBars.buttons["Sauna"].waitForExistence(timeout: 10))
        shoot("sauna-heizt")
    }

    func testOff() {
        let app = launch("-demo-off")
        XCTAssertTrue(app.tabBars.buttons["Sauna"].waitForExistence(timeout: 10))
        shoot("sauna-aus")
    }

    func testHistoryAndSession() {
        let app = launch("-demo-off")
        let tab = app.tabBars.buttons["Verlauf"]
        XCTAssertTrue(tab.waitForExistence(timeout: 10))
        tab.tap()
        let first = app.cells.firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        shoot("verlauf")
        first.tap()
        sleep(2)
        shoot("saunagang")
    }

    func testPrograms() {
        let app = launch("-demo-off")
        let tab = app.tabBars.buttons["Programme"]
        XCTAssertTrue(tab.waitForExistence(timeout: 10))
        tab.tap()
        shoot("programme")
    }

    func testNotificationSettings() {
        let app = launch("-demo-off")
        let tab = app.tabBars.buttons["Mehr"]
        XCTAssertTrue(tab.waitForExistence(timeout: 10))
        tab.tap()
        let row = app.buttons["Mitteilungen"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        shoot("mitteilungen")
    }

    private func launch(_ argument: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [argument]
        app.launch()
        return app
    }

    private func shoot(_ name: String) {
        sleep(2)   // let animations and loading settle
        let data = XCUIScreen.main.screenshot().pngRepresentation
        try? data.write(to: URL(fileURLWithPath: folder + "/\(name).png"))
    }
}
