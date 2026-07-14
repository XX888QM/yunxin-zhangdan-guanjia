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

        let cardsTab = app.tabBars.buttons["卡片"]
        XCTAssertTrue(cardsTab.waitForExistence(timeout: 5))
        cardsTab.tap()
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

    @MainActor
    func testCanAddBillAndRecordPartialThenFullRepayment() {
        executionTimeAllowance = 120
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing"]
        app.launch()

        let skipFaceID = app.buttons["onboarding.faceID.skip"]
        XCTAssertTrue(skipFaceID.waitForExistence(timeout: 5))
        skipFaceID.tap()

        let cardsTab = app.tabBars.buttons["卡片"]
        XCTAssertTrue(cardsTab.waitForExistence(timeout: 5))
        cardsTab.tap()
        XCTAssertTrue(app.buttons["card.add"].waitForExistence(timeout: 5))
        app.buttons["card.add"].tap()
        type("招商银行", into: app.textFields["card.form.bankName"])
        type("日常卡", into: app.textFields["card.form.nickname"])
        type("10", into: app.textFields["card.form.statementDay"])
        type("20", into: app.textFields["card.form.dueDay"])
        app.buttons["card.form.save"].tap()

        app.buttons["账单"].tap()
        XCTAssertTrue(app.staticTexts["bill.empty"].waitForExistence(timeout: 5))
        app.buttons["bill.add"].tap()
        XCTAssertTrue(app.buttons["bill.form.billingYear"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.buttons["bill.form.billingMonth"].exists)
        XCTAssertTrue(app.buttons["bill.form.cancel"].isEnabled)
        type("1000", into: app.textFields["bill.form.amount"])
        app.buttons["bill.form.save"].tap()

        XCTAssertTrue(app.descendants(matching: .any)["bill.row"].waitForExistence(timeout: 5))
        app.buttons["bill.repayment.open"].tap()
        XCTAssertTrue(app.buttons["bill.repayment.cancel"].isEnabled)
        type("400", into: app.textFields["bill.repayment.amount"])
        app.buttons["bill.repayment.save"].tap()

        let status = app.staticTexts["bill.status"]
        let remaining = app.staticTexts["bill.remaining"]
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        XCTAssertEqual(status.label, "部分已还")
        XCTAssertTrue(remaining.label.contains("剩余¥600"))

        app.buttons["bill.repayment.open"].tap()
        type("700", into: app.textFields["bill.repayment.amount"])
        app.buttons["bill.repayment.save"].tap()
        XCTAssertTrue(app.staticTexts["bill.repayment.error"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["bill.repayment.error"].label.contains("不能超过"))
        app.buttons["取消"].tap()

        app.buttons["bill.repayment.open"].tap()
        type("600", into: app.textFields["bill.repayment.amount"])
        app.buttons["bill.repayment.save"].tap()

        XCTAssertTrue(status.waitForExistence(timeout: 5))
        XCTAssertEqual(status.label, "已还清")
        XCTAssertTrue(remaining.label.contains("剩余¥0"))
    }

    @MainActor
    func testDashboardShowsOutstandingPaidAndOverdueBills() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-seed-dashboard"]
        app.launch()

        let skipFaceID = app.buttons["onboarding.faceID.skip"]
        XCTAssertTrue(skipFaceID.waitForExistence(timeout: 5))
        skipFaceID.tap()

        let outstanding = app.staticTexts["home.total.outstanding"]
        let paid = app.staticTexts["home.total.paid"]
        XCTAssertTrue(outstanding.waitForExistence(timeout: 5))
        XCTAssertEqual(outstanding.label, "¥1,300")
        XCTAssertEqual(paid.label, "¥200")
        XCTAssertTrue(app.descendants(matching: .any)["home.status.overdue"].exists)
        XCTAssertTrue(
            app.staticTexts.matching(identifier: "home.bill.remaining")
                .firstMatch.label.contains("¥300")
        )
        XCTAssertTrue(app.staticTexts["home.nextDue"].label.contains("还有 5 天还款"))
        XCTAssertTrue(app.tabBars.buttons["tab.home"].exists)
        XCTAssertTrue(app.tabBars.buttons["tab.bills"].exists)
        XCTAssertTrue(app.tabBars.buttons["tab.cards"].exists)
        XCTAssertTrue(app.tabBars.buttons["tab.settings"].exists)
    }

    @MainActor
    private func type(_ text: String, into field: XCUIElement) {
        XCTAssertTrue(field.waitForExistence(timeout: 2))
        field.tap()
        field.typeText(text)
    }
}
