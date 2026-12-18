#if os(macOS)
import XCTest

final class MacTests: XCTestCase {
    @MainActor
    private func launchFixtures() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-WispFixtures"]
        app.launch()
        XCTAssertTrue(app.buttons["navigation.home"].waitForExistence(timeout: 12))
        XCTAssertTrue(app.buttons["document.insurance"].waitForExistence(timeout: 6))
        return app
    }

    @MainActor
    private func record(_ name: String, window: XCUIElement, after element: XCUIElement,
                        file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 6), file: file, line: line)
        XCTAssertTrue(element.wait(for: \.isHittable, toEqual: true, timeout: 5), file: file, line: line)
        let screenshot = XCTAttachment(screenshot: window.screenshot())
        screenshot.name = "Mac " + name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    @MainActor
    func testSidebarPreviewFavoritesAndSettings() {
        let app = launchFixtures()
        let window = app.windows.firstMatch
        record("Home", window: window, after: app.buttons["navigation.home"])
        app.buttons["document.insurance"].click()
        record("Preview", window: window, after: app.buttons["Find in document"])
        app.buttons["navigation.folders"].click()
        record("Folders", window: window, after: app.buttons["folder.Banking"])
        app.buttons["navigation.favorites"].click()
        record("Favorites", window: window, after: app.buttons["document.insurance"])
        XCTAssertFalse(app.buttons["document.lease"].exists)
        app.typeKey("1", modifierFlags: .command)
        XCTAssertTrue(app.buttons["document.lease"].waitForExistence(timeout: 5))
        app.typeKey(",", modifierFlags: .command)
        record("Settings", window: window, after: app.buttons["Security & privacy"])
        app.buttons["Close"].firstMatch.click()
        XCTAssertTrue(app.buttons["Security & privacy"].waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testReaderAtTwoWindowWidths() throws {
        let app = launchFixtures()
        let window = app.windows.firstMatch
        let find = app.buttons["Find in document"]
        app.buttons["document.insurance"].click()
        record("Reader default width", window: window, after: find)
        let original = window.frame.width

        func resize(to width: CGFloat) {
            let edge = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.55))
                .withOffset(CGVector(dx: -1, dy: 0))
            let target = edge.withOffset(CGVector(dx: width - window.frame.width, dy: 0))
            edge.click(forDuration: 0.2, thenDragTo: target)
        }

        resize(to: original > 990 ? 890 : 1120)
        defer { resize(to: original) }
        try XCTSkipUnless(abs(original - window.frame.width) > 60, "The window server did not allow a second width.")
        record("Reader resized", window: window, after: find)
        XCTAssertTrue(app.buttons["navigation.home"].isHittable)
        XCTAssertTrue(app.buttons["document.insurance"].isHittable)
        XCTAssertTrue(app.buttons["Edit details"].isHittable)
    }
}
#endif
