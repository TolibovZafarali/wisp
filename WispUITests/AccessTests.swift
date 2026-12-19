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

    @MainActor private func press(_ element: XCUIElement) {
        #if os(macOS)
        element.click()
        #else
        element.tap()
        #endif
    }

    @MainActor private func lock(_ app: XCUIApplication) {
        #if os(macOS)
        app.typeKey("l", modifierFlags: .command)
        #else
        app.buttons["libraryMenu"].tap()
        app.buttons["Lock vault"].tap()
        #endif
    }

    @MainActor private func chooseOptions(_ app: XCUIApplication) {
        let next = app.buttons["Next"]
        XCTAssertTrue(next.waitForExistence(timeout: 12))
        XCTAssertTrue(next.isEnabled)
        #if os(macOS)
        let options = app.checkBoxes
        #else
        let options = app.switches
        #endif
        let biometrics = options["Use biometrics when available"]
        let model = options["Organize with the on-device model"]
        XCTAssertFalse(biometrics.exists)
        XCTAssertFalse(model.exists)
        press(next)
        XCTAssertTrue(biometrics.waitForExistence(timeout: 5))
        XCTAssertFalse(next.isEnabled)
        #if os(iOS)
        capture(app, name: "Vault options")
        #endif
        press(biometrics)
        XCTAssertFalse(next.isEnabled)
        press(model)
        XCTAssertTrue(next.isEnabled)
        press(biometrics)
        XCTAssertFalse(next.isEnabled)
        press(biometrics)
        XCTAssertTrue(next.isEnabled)
        press(model)
        XCTAssertFalse(next.isEnabled)
        press(model)
        XCTAssertTrue(next.isEnabled)
        press(next)
    }

    @MainActor private func enterDigits(_ digits: String, in app: XCUIApplication) {
        for digit in digits { press(app.buttons[String(digit)]) }
    }

    @MainActor private func setPIN(_ pin: String, in app: XCUIApplication, resetting: Bool = false) {
        XCTAssertTrue(app.staticTexts["Create a PIN"].waitForExistence(timeout: 6))
        let next = app.buttons["Next"]
        XCTAssertFalse(next.isEnabled)
        #if os(iOS)
        if !resetting { capture(app, name: "Create a PIN") }
        #endif
        enterDigits(String(pin.prefix(3)), in: app)
        XCTAssertFalse(next.isEnabled)
        if !resetting {
            enterDigits("9", in: app)
            XCTAssertTrue(next.isEnabled)
            press(app.buttons["Backspace"])
            XCTAssertFalse(next.isEnabled)
        }
        enterDigits(String(pin.suffix(1)), in: app)
        XCTAssertTrue(next.isEnabled)
        press(next)
        XCTAssertTrue(app.staticTexts["Confirm your PIN"].waitForExistence(timeout: 5))
        let finish = app.buttons[resetting ? "Reset PIN" : "Create vault"]
        XCTAssertFalse(finish.isEnabled)
        if !resetting {
            enterDigits("8296", in: app)
            XCTAssertTrue(finish.isEnabled)
            press(finish)
            XCTAssertTrue(app.staticTexts["PINs don’t match. Try again."].waitForExistence(timeout: 5))
            XCTAssertFalse(finish.isEnabled)
        }
        enterDigits(pin, in: app)
        XCTAssertTrue(finish.isEnabled)
        press(finish)
        XCTAssertTrue(app.staticTexts["No documents yet"].waitForExistence(timeout: 8))
    }

    @MainActor private func unlock(_ app: XCUIApplication, rejecting wrong: String, accepting pin: String) {
        let unlock = app.buttons["Unlock Wisp"]
        XCTAssertTrue(unlock.waitForExistence(timeout: 6))
        XCTAssertFalse(unlock.isEnabled)
        enterDigits(wrong, in: app)
        XCTAssertTrue(unlock.isEnabled)
        press(unlock)
        let ok = app.buttons["OK"]
        XCTAssertTrue(ok.waitForExistence(timeout: 6))
        press(ok)
        XCTAssertFalse(app.staticTexts["No documents yet"].exists)
        XCTAssertFalse(unlock.isEnabled)
        enterDigits(pin, in: app)
        XCTAssertTrue(unlock.isEnabled)
        press(unlock)
        XCTAssertTrue(app.staticTexts["No documents yet"].waitForExistence(timeout: 8))
    }

    @MainActor func testSignupKeepsKeyAcrossAppSwitchAndNeedsNoReentry() {
        let app = open("-WispWelcome")
        chooseOptions(app)
        let key = app.staticTexts["setupRecoveryKey"]
        XCTAssertTrue(key.waitForExistence(timeout: 5))
        func displayedKey() -> String {
            #if os(macOS)
            key.value as? String ?? ""
            #else
            key.label
            #endif
        }
        let original = displayedKey()
        XCTAssertEqual(original.filter(\.isHexDigit).count, 64)
        XCTAssertFalse(app.secureTextFields.firstMatch.exists)
        XCTAssertTrue(app.buttons["Copy recovery key"].exists)
        #if targetEnvironment(simulator)
        app.buttons["Copy recovery key"].tap()
        XCTAssertTrue(app.buttons["Copied for 2 minutes"].waitForExistence(timeout: 2))
        #endif

        #if os(macOS)
        app.typeKey("h", modifierFlags: .command)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5))
        #else
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5) || app.state == .runningBackgroundSuspended)
        #endif
        app.activate()
        XCTAssertTrue(key.waitForExistence(timeout: 5))
        XCTAssertTrue(displayedKey() == original)
        press(app.buttons["I’ve saved my key"])
        XCTAssertTrue(key.waitForNonExistence(timeout: 5))
        let pin = "0374"
        setPIN(pin, in: app)
        lock(app)
        unlock(app, rejecting: "0375", accepting: pin)

        lock(app)
        press(app.buttons["Use recovery key"])
        let input = app.secureTextFields.firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        press(input)
        input.typeText(original.filter(\.isHexDigit))
        let recover = app.buttons["Recover"]
        XCTAssertTrue(recover.wait(for: \.isEnabled, toEqual: true, timeout: 4))
        press(recover)
        let replacement = "5168"
        setPIN(replacement, in: app, resetting: true)
        lock(app)
        unlock(app, rejecting: pin, accepting: replacement)
    }

    @MainActor func testBackThroughSetupClearsPINAndPreservesOptions() {
        let app = open("-WispWelcome")
        chooseOptions(app)
        let key = app.staticTexts["setupRecoveryKey"]
        let next = app.buttons["Next"]
        let back = app.buttons["Back"]
        XCTAssertTrue(key.waitForExistence(timeout: 5))
        press(app.buttons["I’ve saved my key"])
        XCTAssertTrue(key.waitForNonExistence(timeout: 5))
        enterDigits("0374", in: app)
        press(next)
        XCTAssertTrue(app.staticTexts["Confirm your PIN"].waitForExistence(timeout: 5))
        enterDigits("03", in: app)
        press(back)
        XCTAssertTrue(app.staticTexts["Create a PIN"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Backspace"].isEnabled)
        XCTAssertFalse(next.isEnabled)
        XCTAssertFalse(app.buttons["Create vault"].exists)
        press(back)
        XCTAssertTrue(key.waitForExistence(timeout: 5))
        press(back)
        XCTAssertTrue(key.waitForNonExistence(timeout: 5))
        XCTAssertTrue(next.isEnabled)
    }

    @MainActor func testNewLibraryWelcomeAndRestorePath() {
        let app = open("-WispWelcome")
        let next = app.buttons["Next"]
        XCTAssertTrue(next.waitForExistence(timeout: 12))
        XCTAssertTrue(next.isEnabled)
        XCTAssertTrue(app.buttons["Restore encrypted backup"].isEnabled)
        XCTAssertFalse(app.buttons["libraryMenu"].exists)
        capture(app, name: "Welcome")
        press(app.buttons["Restore encrypted backup"])
        XCTAssertTrue(app.buttons["Select a Wisp backup"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Recover"].isEnabled)
        capture(app, name: "Restore")
        press(app.buttons["Back"])
        XCTAssertTrue(next.waitForExistence(timeout: 4))
    }

    @MainActor func testEmptyLibraryAndLock() {
        let app = open("-WispEmpty")
        XCTAssertTrue(app.staticTexts["No documents yet"].waitForExistence(timeout: 12))
        XCTAssertFalse(app.buttons["document.insurance"].exists)
        XCTAssertFalse(app.buttons["Needs Review"].exists)
        capture(app, name: "Empty library")
        lock(app)
        XCTAssertTrue(app.buttons["Unlock Wisp"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["libraryMenu"].exists)
        capture(app, name: "Locked vault")
        press(app.buttons["Unlock Wisp"])
        XCTAssertTrue(app.staticTexts["No documents yet"].waitForExistence(timeout: 6))
    }
}
