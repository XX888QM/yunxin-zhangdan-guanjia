import XCTest

final class CreditCardManagerUITests: XCTestCase {
    @MainActor
    func testAppDisplaysTitle() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing"]
        app.launch()

        XCTAssertTrue(app.staticTexts["信用卡管家"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testCanAddCardFromEmptyState() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing"]
        app.launch()

        let skipFaceID = app.buttons["onboarding.faceID.skip"]
        XCTAssertTrue(skipFaceID.waitForExistence(timeout: 5))
        skipFaceID.tap()

        XCTAssertTrue(app.staticTexts["card.empty"].waitForExistence(timeout: 5))
        app.buttons["card.add"].tap()

        type("招商银行", into: app.textFields["card.form.bankName"])
        type("日常卡", into: app.textFields["card.form.nickname"])
        type("10", into: app.textFields["card.form.statementDay"])
        type("20", into: app.textFields["card.form.dueDay"])
        app.buttons["card.form.save"].tap()

        XCTAssertTrue(
            app.descendants(matching: .any)["card.row"].waitForExistence(timeout: 5)
        )
        XCTAssertTrue(app.staticTexts["日常卡"].exists)
    }

    private func type(_ text: String, into field: XCUIElement) {
        XCTAssertTrue(field.waitForExistence(timeout: 2))
        field.tap()
        field.typeText(text)
    }
}
