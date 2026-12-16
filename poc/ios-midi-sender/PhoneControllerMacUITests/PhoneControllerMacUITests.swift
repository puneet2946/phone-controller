import XCTest

final class PhoneControllerMacUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testMainWindowDisplaysCoreStatusElementsAndCapturesStates() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--no-auto-start", "--show-main-window"]
        app.launch()

        let window = app.windows["PhoneController"]
        XCTAssertTrue(window.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["PhoneController"].exists)
        XCTAssertTrue(app.staticTexts["USB-C ONLY"].exists)
        XCTAssertTrue(app.staticTexts["Controller Engine"].exists)
        XCTAssertTrue(app.staticTexts["MIDI Output"].exists)
        XCTAssertTrue(app.staticTexts["Keyboard Output"].exists)

        attachScreenshot(of: window, named: "01_Disconnected")

        // Transition to Connecting via native menu bar command
        selectPreviewState("Connecting", in: app)
        XCTAssertTrue(app.staticTexts["CONNECTING"].waitForExistence(timeout: 3))
        attachScreenshot(of: window, named: "02_Connecting")

        // Transition to Connected
        selectPreviewState("Connected", in: app)
        XCTAssertTrue(app.staticTexts["CONNECTED"].waitForExistence(timeout: 3))
        attachScreenshot(of: window, named: "03_Connected")

        // Transition to Error
        selectPreviewState("Error", in: app)
        XCTAssertTrue(app.staticTexts["ERROR"].waitForExistence(timeout: 3))
        attachScreenshot(of: window, named: "04_Error")

        // Open Diagnostics sheet (firstMatch handles both header and error card buttons)
        app.buttons["Diagnostics"].firstMatch.click()
        XCTAssertTrue(app.staticTexts["Diagnostics & Transport Inspector"].waitForExistence(timeout: 3))
        attachScreenshot(of: window, named: "05_Diagnostics")
        app.buttons["Done"].click()

        // Open Settings window via Cmd+,
        app.typeKey(",", modifierFlags: .command)
        let settingsWindow = app.windows.matching(NSPredicate(format: "identifier != 'main'")).firstMatch
        if settingsWindow.waitForExistence(timeout: 3) {
            attachScreenshot(of: settingsWindow, named: "06_Settings")
            settingsWindow.buttons[XCUIIdentifierCloseWindow].click()
        }
    }

    @MainActor
    private func selectPreviewState(_ stateName: String, in app: XCUIApplication) {
        let menuBar = app.menuBars
        menuBar.menuBarItems["Companion"].click()
        let previewMenu = menuBar.menuItems["Preview Connection State"]
        XCTAssertTrue(previewMenu.waitForExistence(timeout: 2))
        previewMenu.hover()
        let targetItem = menuBar.menuItems[stateName]
        XCTAssertTrue(targetItem.waitForExistence(timeout: 2))
        targetItem.click()
    }

    @MainActor
    private func attachScreenshot(of element: XCUIElement, named name: String) {
        guard ProcessInfo.processInfo.environment["CAPTURE_UI_SCREENSHOTS"] == "1" else {
            return
        }
        let attachment = XCTAttachment(screenshot: element.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
