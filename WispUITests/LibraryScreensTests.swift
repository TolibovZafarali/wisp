#if os(iOS)
import XCTest

final class LibraryScreensTests: XCTestCase {
    @MainActor
    private func launchReviewLibrary() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-WispFixtures", "-WispReview"]
        app.launch()
        XCTAssertTrue(app.buttons["Needs Review"].waitForExistence(timeout: 12))
        return app
    }

    @MainActor
    private func tap(_ control: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(control.exists || control.waitForExistence(timeout: 6), file: file, line: line)
        control.tap()
    }

    @MainActor
    private func capture(_ name: String, in app: XCUIApplication, after element: XCUIElement,
                         file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 6), file: file, line: line)
        XCTAssertTrue(element.wait(for: \.isHittable, toEqual: true, timeout: 5), file: file, line: line)
        let image = XCTAttachment(screenshot: app.screenshot())
        image.lifetime = .keepAlways
        image.name = name
        add(image)
    }

    @MainActor
    private func closeSheet(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let buttons = app.buttons.matching(NSPredicate(format: "label == 'Close'")).allElementsBoundByIndex
        guard let close = buttons.first(where: { $0.isHittable }) else {
            return XCTFail("No visible sheet close button", file: file, line: line)
        }
        close.tap()
    }

    @MainActor
    func testGridAndDuplicateReview() {
        let app = launchReviewLibrary()
        let menu = app.buttons["libraryMenu"]
        tap(menu)
        tap(app.buttons["Grid view"])
        capture("Grid", in: app, after: app.buttons["Needs Review"])
        tap(menu)
        tap(app.buttons["List view"])
        tap(app.buttons["Needs Review"])
        let duplicate = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Insurance copy")).firstMatch
        capture("Needs Review", in: app, after: duplicate)
        tap(duplicate)
        tap(app.buttons["Review possible duplicate"])
        capture("Compare documents", in: app, after: app.buttons["Keep both"])
        tap(app.buttons["Keep both"])
        XCTAssertTrue(app.buttons["Keep both"].waitForNonExistence(timeout: 5))
        closeSheet(app)
        tap(app.buttons["Back"])
        XCTAssertTrue(app.staticTexts["Recent"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testRecentlyDeletedAndRestore() {
        let app = launchReviewLibrary()
        tap(app.buttons["libraryMenu"])
        tap(app.buttons["Recently Deleted"])
        let pay = app.buttons["document.payStub"]
        capture("Deleted document", in: app, after: pay)
        pay.press(forDuration: 0.75)
        tap(app.buttons["Restore"])
        XCTAssertTrue(pay.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["No deleted documents"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testSettingsSectionsAndLock() {
        let app = launchReviewLibrary()
        tap(app.buttons["libraryMenu"])
        tap(app.buttons["Settings"])
        let panels = [
            ("Security & privacy", app.staticTexts["Lock after inactivity"]),
            ("Storage & iCloud", app.buttons["Check vault integrity"]),
            ("Backup & recovery", app.buttons["Create encrypted backup"]),
            ("Organization", app.staticTexts["Family members"]),
            ("Scanning", app.staticTexts["PDF quality"]),
            ("Reminders", app.staticTexts["Alerts show a general message. Document names and details stay hidden."]),
            ("General & export", app.staticTexts["Export documents"])
        ]
        for (title, marker) in panels {
            tap(app.buttons[title])
            capture(title, in: app, after: marker)
            closeSheet(app)
        }
        tap(app.buttons["Lock Wisp"])
        capture("Locked", in: app, after: app.buttons["Unlock Wisp"])
        XCTAssertFalse(app.buttons["document.insurance"].exists)
        XCTAssertFalse(app.buttons["libraryMenu"].exists)
    }
}
#endif
