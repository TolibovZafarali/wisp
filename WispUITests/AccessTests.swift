import XCTest

final class AccessTests: XCTestCase {
    @MainActor private func open(_ mode: String) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-WispFixtures", mode]
        app.launch()
        return app
    }

    @MainActor private func capture(_ app: XCUIApplication, name: String) {
        #if os(macOS)
        let screenshot = app.windows.firstMatch.screenshot()
        #else
        let screenshot = app.screenshot()
        #endif
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor func testNewLibraryWelcomeAndRestorePath() {
        let app = open("-WispWelcome")
        let create = app.buttons["Create vault"]
        XCTAssertTrue(create.waitForExistence(timeout: 12))
        XCTAssertFalse(app.buttons["libraryMenu"].exists)
        capture(app, name: "Setup")
        let restore = app.buttons["Restore encrypted backup"]
        #if os(macOS)
        restore.click()
        #else
        restore.tap()
        #endif
        XCTAssertTrue(app.buttons["Select a Wisp backup"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Recover"].isEnabled)
        capture(app, name: "Restore")
        #if os(macOS)
        app.buttons["Back"].click()
        #else
        app.buttons["Back"].tap()
        #endif
        XCTAssertTrue(create.waitForExistence(timeout: 4))
    }

    @MainActor func testEmptyLibraryAndLock() {
        let app = open("-WispEmpty")
        XCTAssertTrue(app.staticTexts["No documents yet"].waitForExistence(timeout: 12))
        XCTAssertFalse(app.buttons["document.insurance"].exists)
        XCTAssertFalse(app.buttons["Needs Review"].exists)
        capture(app, name: "Empty library")
        #if os(macOS)
        app.typeKey("l", modifierFlags: .command)
        #else
        app.buttons["libraryMenu"].tap()
        app.buttons["Lock vault"].tap()
        #endif
        XCTAssertTrue(app.buttons["Unlock Wisp"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["libraryMenu"].exists)
        capture(app, name: "Locked vault")
        #if os(macOS)
        app.buttons["Unlock Wisp"].click()
        #else
        app.buttons["Unlock Wisp"].tap()
        #endif
        XCTAssertTrue(app.staticTexts["No documents yet"].waitForExistence(timeout: 6))
    }
}
