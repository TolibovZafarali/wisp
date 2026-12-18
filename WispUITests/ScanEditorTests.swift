#if os(iOS) && targetEnvironment(simulator)
import XCTest

final class ScanEditorTests: XCTestCase {
    @MainActor
    func testEditAndSaveSyntheticScan() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-WispFixtures", "-WispScanPages"]
        app.launch()
        let scan = app.buttons["scan"]
        XCTAssertTrue(scan.waitForExistence(timeout: 12))
        scan.tap()

        let rotate = app.buttons["Rotate clockwise"]
        XCTAssertTrue(rotate.waitForExistence(timeout: 10))
        rotate.tap()
        app.buttons["Move page later"].tap()
        XCTAssertTrue(app.buttons["Move page earlier"].isEnabled)
        app.buttons["Move page earlier"].tap()
        XCTAssertFalse(app.buttons["Move page earlier"].isEnabled)
        let save = app.buttons["Save 2 pages"]
        XCTAssertTrue(save.wait(for: \.isHittable, toEqual: true, timeout: 5))
        capture("Scan editor", app)

        let contrast = app.sliders["Contrast"]
        XCTAssertTrue(contrast.waitForExistence(timeout: 5))
        if !contrast.isHittable {
            app.scrollViews.containing(.slider, identifier: "Contrast").firstMatch.swipeUp()
        }
        let previous = contrast.normalizedSliderPosition
        contrast.adjust(toNormalizedSliderPosition: 0.48)
        XCTAssertGreaterThan(contrast.normalizedSliderPosition, previous)
        app.buttons["Apply tone to all"].tap()
        capture("Scan adjustments", app)
        save.tap()
        XCTAssertTrue(save.waitForNonExistence(timeout: 20))

        let added = app.buttons.matching(NSPredicate(format: "identifier MATCHES %@", "document[.][0-9A-Fa-f-]{36}")).firstMatch
        XCTAssertTrue(added.waitForExistence(timeout: 8))
        added.tap()
        XCTAssertTrue(app.buttons["Find in document"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["Next page"].wait(for: \.isEnabled, toEqual: true, timeout: 6))
        capture("Enhanced scan", app)
        app.buttons["Next page"].tap()
        XCTAssertTrue(app.buttons["Previous page"].wait(for: \.isEnabled, toEqual: true, timeout: 5))
    }

    @MainActor
    private func capture(_ name: String, _ app: XCUIApplication) {
        let image = XCTAttachment(screenshot: app.screenshot())
        image.lifetime = .keepAlways
        image.name = name
        add(image)
    }
}
#endif
