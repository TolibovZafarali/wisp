#if os(iOS)
import XCTest

final class HomeTests: XCTestCase {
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
    private func tap(_ button: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(button.exists || button.waitForExistence(timeout: 6), "Missing \(button)", file: file, line: line)
        button.tap()
    }

    @MainActor
    private func dismissPanel(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        // The document's back button is also named Close, underneath the presented sheet.
        let controls = app.buttons.matching(NSPredicate(format: "label == 'Close'")).allElementsBoundByIndex
        guard let visible = controls.first(where: { $0.isHittable }) else {
            return XCTFail("Missing close control on the presented sheet", file: file, line: line)
        }
        visible.tap()
    }

    @MainActor
    private func recordScreen(_ name: String, after element: XCUIElement,
                              file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 8), "Missing \(element)", file: file, line: line)
        XCTAssertTrue(element.wait(for: \.isHittable, toEqual: true, timeout: 5),
                      "Screen did not become interactive", file: file, line: line)
        // The application snapshot can retain a portrait crop immediately after rotation.
        #if targetEnvironment(simulator)
        let screenshot = XCUIDevice.shared.orientation.isLandscape ? XCUIScreen.main.screenshot() : XCUIApplication().screenshot()
        #else
        let screenshot = XCUIApplication().screenshot()
        #endif
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    func testSearchByFolderAndClear() {
        let app = launchFixtures()
        let search = app.textFields["documentSearch"]
        tap(search)
        let query = "home"
        search.typeText(query)

        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'document.'"))
        XCTAssertTrue(app.buttons["document.insurance"].waitForNonExistence(timeout: 4))
        XCTAssertTrue(app.buttons["document.lease"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["document.utilityBill"].waitForExistence(timeout: 5))
        XCTAssertEqual(Set(rows.allElementsBoundByIndex.map(\.identifier)), ["document.lease", "document.utilityBill"])
        XCTAssertLessThanOrEqual(search.frame.maxY, app.buttons["scan"].frame.minY)
        recordScreen("Search", after: app.buttons["document.lease"])

        search.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: query.count))
        search.typeText("\n")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 4))
        XCTAssertTrue(app.buttons["document.insurance"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["document.payStub"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Recent"].exists)
    }

    @MainActor
    func testLandscapeSearchStaysAccessible() {
        let app = launchFixtures()
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }

        let search = app.textFields["documentSearch"]
        tap(search)
        search.typeText("tax")
        XCTAssertTrue(app.buttons["document.insurance"].waitForNonExistence(timeout: 4))
        XCTAssertTrue(app.buttons["document.taxReturn"].waitForExistence(timeout: 5))
        recordScreen("Landscape search", after: search)
        search.typeText("\n")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 4))
        XCTAssertTrue(app.buttons["scan"].isHittable)
    }

    @MainActor
    func testLastDocumentIsReachableWithFixedNavigation() {
        let app = launchFixtures()
        let home = app.buttons["navigation.home"]
        let scan = app.buttons["scan"]
        recordScreen("Home", after: home)
        XCTAssertTrue(scan.isHittable)
        let homeFrame = home.frame
        let scanFrame = scan.frame
        XCTAssertTrue(home.isSelected)
        XCTAssertEqual(scanFrame.width, scanFrame.height, accuracy: 1)
        XCTAssertEqual(homeFrame.minY, scanFrame.minY, accuracy: 1)
        XCTAssertEqual(homeFrame.maxY, scanFrame.maxY, accuracy: 1)
        let navigationTop = min(homeFrame.minY, scanFrame.minY)

        let last = app.buttons["document.utilityBill"]
        let list = app.scrollViews.firstMatch
        for _ in 0..<5 {
            if last.exists && last.isHittable && last.frame.maxY <= navigationTop { break }
            list.swipeUp()
        }

        XCTAssertTrue(last.isHittable)
        XCTAssertLessThanOrEqual(last.frame.maxY, navigationTop)
        XCTAssertEqual(home.frame, homeFrame)
        XCTAssertEqual(scan.frame, scanFrame)
        XCTAssertTrue(home.isHittable)
        XCTAssertTrue(scan.isHittable)
    }

    @MainActor
    func testFoldersFavoritesAndScan() {
        let app = launchFixtures()
        tap(app.buttons["navigation.folders"])
        recordScreen("Folders", after: app.buttons["folder.Banking"])
        XCTAssertTrue(app.buttons["navigation.folders"].isSelected)
        tap(app.buttons["New folder"])
        let name = app.textFields["Folder name"]
        recordScreen("New folder", after: name)
        tap(name)
        name.typeText("Archive\n")
        tap(app.buttons["Save folder"])
        tap(app.buttons["folder.Archive"])
        XCTAssertTrue(app.staticTexts["No documents yet"].waitForExistence(timeout: 5))
        tap(app.buttons["Back"])
        tap(app.buttons["navigation.favorites"])
        recordScreen("Favorites", after: app.buttons["document.insurance"])
        XCTAssertTrue(app.buttons["navigation.favorites"].isSelected)
        XCTAssertFalse(app.buttons["document.lease"].exists)
        tap(app.buttons["navigation.home"])
        tap(app.buttons["scan"])
        recordScreen("Scan", after: app.buttons["Add from Files"])
        tap(app.buttons["Close"])
        XCTAssertTrue(app.buttons["navigation.home"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testLibraryMenuSettingsAndDeleted() {
        let app = launchFixtures()
        let menu = app.buttons["libraryMenu"]
        tap(menu)
        recordScreen("Library menu", after: app.buttons["Import files"])
        tap(app.buttons["Settings"])
        recordScreen("Settings", after: app.buttons["Security & privacy"])
        tap(app.buttons["Close"])
        tap(menu)
        tap(app.buttons["Filters"])
        recordScreen("Filters", after: app.buttons["Show results"])
        tap(app.buttons["Show results"])
        tap(menu)
        tap(app.buttons["Recently Deleted"])
        recordScreen("Recently Deleted", after: app.staticTexts["No deleted documents"])
        tap(app.buttons["Back"])
        XCTAssertTrue(app.staticTexts["Recent"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testPreviewAndEditDocument() {
        let app = launchFixtures()
        tap(app.buttons["document.insurance"])
        recordScreen("Preview", after: app.buttons["Find in document"])
        tap(app.buttons["Edit details"])
        let owner = app.textFields["Owner"]
        recordScreen("Details", after: owner)
        tap(owner)
        owner.typeText("Taylor\n")
        let save = app.buttons["Save details"]
        for _ in 0..<6 {
            if save.exists && save.isHittable { break }
            app.scrollViews.firstMatch.swipeUp()
        }
        tap(save)
        XCTAssertTrue(owner.waitForNonExistence(timeout: 5))
        tap(app.buttons["Edit details"])
        XCTAssertTrue(owner.waitForExistence(timeout: 5))
        XCTAssertEqual(owner.value as? String, "Taylor")
        dismissPanel(in: app)
        XCTAssertTrue(owner.waitForNonExistence(timeout: 5))
        tap(app.buttons["Close"])
        XCTAssertTrue(app.buttons["navigation.home"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testVersionHistoryTextAndExportDestination() {
        let app = launchFixtures()
        tap(app.buttons["document.insurance"])
        let menu = app.buttons["Document actions"]
        tap(menu)
        tap(app.buttons["Version history"])
        recordScreen("Version history", after: app.staticTexts["Original"])
        dismissPanel(in: app)
        tap(menu)
        tap(app.buttons["Recognized text"])
        recordScreen("Recognized text", after: app.buttons["Copy text"])
        dismissPanel(in: app)
        tap(menu)
        tap(app.buttons["Export original"])
        recordScreen("Save a copy", after: app.buttons["Save a copy"])
        dismissPanel(in: app)
        XCTAssertTrue(app.buttons["Find in document"].isHittable)
    }

    @MainActor
    func testMultiSelectionAndMove() {
        let app = launchFixtures()
        tap(app.buttons["libraryMenu"])
        tap(app.buttons["Select documents"])
        tap(app.buttons["document.insurance"])
        tap(app.buttons["document.lease"])
        recordScreen("Selection", after: app.staticTexts["2 selected"])
        tap(app.buttons["Move"])
        recordScreen("Move documents", after: app.buttons["Move here"])
        tap(app.buttons["Move here"])
        XCTAssertTrue(app.buttons["Move here"].waitForNonExistence(timeout: 5))
        tap(app.buttons["navigation.folders"])
        // A compact screen may reveal only the first moved row after a swipe.
        let navigationTop = app.buttons["scan"].frame.minY
        for identifier in ["document.insurance", "document.lease"] {
            let moved = app.buttons[identifier]
            for _ in 0..<4 {
                if moved.exists && moved.isHittable && moved.frame.maxY <= navigationTop { break }
                app.scrollViews.firstMatch.swipeUp()
            }
            XCTAssertTrue(moved.waitForExistence(timeout: 4))
            XCTAssertTrue(moved.isHittable)
            XCTAssertLessThanOrEqual(moved.frame.maxY, navigationTop)
        }
        recordScreen("Moved documents", after: app.buttons["document.lease"])
    }

    @MainActor
    func testViewerPageToolsAndExportReview() {
        let app = launchFixtures()
        tap(app.buttons["document.insurance"])
        let tools = app.buttons["Page and export tools"]
        tap(tools)
        tap(app.buttons["Edit or add pages"])
        recordScreen("Edit pages", after: app.buttons["Rotate page clockwise"])
        dismissPanel(in: app)
        tap(tools)
        tap(app.buttons["Export or split"])
        recordScreen("Export", after: app.buttons["Review copy"])
        tap(app.buttons["Review copy"])
        recordScreen("Review copy", after: app.buttons["Options"])
        tap(app.buttons["Options"])
        tap(app.buttons["Redact sensitive areas"])
        recordScreen("Redact", after: app.buttons["Done"])
        let canvas = app.descendants(matching: .any)["redactionCanvas"]
        XCTAssertTrue(canvas.waitForExistence(timeout: 6))
        let start = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.03))
        let end = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.10))
        start.press(forDuration: 0.15, thenDragTo: end)
        XCTAssertTrue(app.buttons["Undo mark"].isEnabled)
        tap(app.buttons["Done"])
        XCTAssertTrue(app.buttons["Review redactions (1)"].waitForExistence(timeout: 5))
        tap(app.buttons["Review copy"])
        recordScreen("Redacted copy", after: app.staticTexts["Check the covered area before sharing."])
    }
}
#endif
