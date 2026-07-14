import XCTest

final class CreditCardManagerUITests: XCTestCase {
    @MainActor
    func testAppDisplaysTitle() {
        let app = XCUIApplication()
        app.launch()

        XCTAssertTrue(app.staticTexts["信用卡管家"].waitForExistence(timeout: 5))
    }
}
