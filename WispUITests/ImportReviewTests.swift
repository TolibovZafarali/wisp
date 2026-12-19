#if os(macOS) || targetEnvironment(simulator)
import XCTest

@MainActor
final class ImportReviewTests: XCTestCase {
    private func activate(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 12), file: file, line: line)
        #if os(macOS)
        element.click()
        #else
        element.tap()
        #endif
    }

    private func capture(_ name: String, in app: XCUIApplication) {
        #if os(macOS)
        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        shot.name = "Mac " + name
        #else
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        #endif
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testBatchAndPerDocumentInstructions() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-WispFixtures", "-WispImportReview"]
        app.launch()
        let confirm = app.buttons["import.confirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 12))
        XCTAssertTrue(confirm.isEnabled)
        capture("Import review", in: app)
        let batch = app.descendants(matching: .any)["instructions.batch"]
        activate(batch)
        batch.typeText("Name this Monthly Statement.")
        #if os(macOS)
        batch.typeKey(.return, modifierFlags: [.option])
        #else
        batch.typeText("\n")
        #endif
        batch.typeText("Add this to Favorites.")
        activate(app.buttons["import.item.1"])
        let custom = app.descendants(matching: .any)["instructions.1"]
        activate(custom)
        custom.typeText("Name this December Pay Stub.")
        capture("Individual instructions", in: app)
        activate(confirm)
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 8))
        for title in ["Monthly Statement", "December Pay Stub"] {
            let row = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", title)).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 35), "Did not find \(title)")
        }
        activate(app.buttons["navigation.favorites"])
        let statement = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Monthly Statement'")).firstMatch
        let stub = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'December Pay Stub'")).firstMatch
        XCTAssertTrue(stub.waitForNonExistence(timeout: 5))
        XCTAssertTrue(statement.exists)
    }

    #if os(iOS)
    func testCardRetainsInstructionsWhenCombiningSides() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-WispFixtures", "-WispScanPages"]
        app.launch()
        activate(app.buttons["scan"])
        XCTAssertTrue(app.buttons["Save 2 pages"].waitForExistence(timeout: 15))
        let field = app.descendants(matching: .any)["instructions.scan"]
        activate(field)
        field.typeText("Name this Sample Card.")
        activate(app.buttons["Mode"])
        activate(app.buttons["ID card"])
        let save = app.buttons["Save 1 page"]
        XCTAssertTrue(save.waitForExistence(timeout: 8))
        capture("Card instructions", in: app)
        activate(save)
        XCTAssertTrue(save.waitForNonExistence(timeout: 20))
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Sample Card'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 45))
    }
    #endif

    func testScanInstructions() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-WispFixtures", "-WispScanPages"]
        app.launch()
        activate(app.buttons["scan"])
        let save = app.buttons["Save 2 pages"]
        XCTAssertTrue(save.waitForExistence(timeout: 15))
        let field = app.descendants(matching: .any)["instructions.scan"]
        activate(field)
        field.typeText("Name this Office Supplies.")
        capture("Scan instructions", in: app)
        activate(save)
        XCTAssertTrue(save.waitForNonExistence(timeout: 20))
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Office Supplies")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 45))
    }
}
#endif
