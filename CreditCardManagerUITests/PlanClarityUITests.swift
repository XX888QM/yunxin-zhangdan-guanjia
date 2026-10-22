import XCTest

final class PlanClarityUITests: XCTestCase {
    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    @MainActor
    func testCreditCardFirstAmountDoesNotBecomeFutureFixedAmount() {
        let app = launchApp()
        app.buttons["bill.add"].tap()
        app.buttons["bill.category.creditCard"].tap()
        app.textFields["plan.form.title"].tap()
        app.textFields["plan.form.title"].typeText("本期三千")
        app.textFields["plan.form.amount"].tap()
        app.textFields["plan.form.amount"].typeText("3000")
        capture("credit-card-first-amount", in: app)
        app.buttons["plan.form.save"].tap()
        XCTAssertTrue(app.textFields["plan.form.title"].waitForNonExistence(timeout: 5))
        app.tabBars.buttons["账单"].tap()

        let rows = app.buttons.matching(identifier: "bills.row")
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows.matching(NSPredicate(format: "label CONTAINS %@", "待补金额")).count, 1,
                       "首期录入3000，不应让以后每期都固定3000")
        XCTAssertEqual(rows.matching(NSPredicate(format: "label CONTAINS %@", "3,000")).count, 1)
        capture("credit-card-independent-periods", in: app)
    }

    @MainActor
    func testExplicitFixedCreditCardModeSurvivesPlanEditing() {
        let app = launchApp()
        app.buttons["bill.add"].tap()
        app.buttons["bill.category.creditCard"].tap()
        app.textFields["plan.form.title"].tap()
        app.textFields["plan.form.title"].typeText("固定金额卡")
        let mode = app.buttons["plan.form.amountMode"]
        XCTAssertTrue(mode.waitForExistence(timeout: 3))
        mode.tap()
        app.buttons["每期固定金额"].tap()
        app.textFields["plan.form.amount"].tap()
        app.textFields["plan.form.amount"].typeText("3000")
        app.buttons["plan.form.save"].tap()
        XCTAssertTrue(app.textFields["plan.form.title"].waitForNonExistence(timeout: 5))
        openFirstPlan(in: app)
        openPlanMenu(in: app)
        app.buttons["编辑计划规则"].tap()
        XCTAssertTrue(app.buttons["plan.form.amountMode"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["plan.form.amountMode"].label.contains("每期固定金额"))
        XCTAssertEqual(app.textFields["plan.form.amount"].value as? String, "3000")
        app.buttons["plan.form.save"].tap()
        XCTAssertTrue(app.buttons["plan.detail.menu"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testStopPlanCancelThenConfirmPreservesCurrentDebt() {
        let app = launchApp()
        app.buttons["bill.add"].tap()
        app.buttons["bill.category.rent"].tap()
        app.textFields["plan.form.amount"].tap()
        app.textFields["plan.form.amount"].typeText("6500")
        app.buttons["plan.form.save"].tap()
        openFirstPlan(in: app)
        XCTAssertEqual(app.buttons.matching(identifier: "plan.detail.instance").count, 2)
        openPlanMenu(in: app)
        XCTAssertTrue(app.buttons["停止计划"].waitForExistence(timeout: 3))
        app.buttons["停止计划"].tap()
        capture("stop-plan-confirmation", in: app)
        app.alerts.buttons["取消"].tap()
        XCTAssertEqual(app.buttons.matching(identifier: "plan.detail.instance").count, 2)
        openPlanMenu(in: app)
        app.buttons["停止计划"].tap()
        app.alerts.buttons["停止计划"].tap()
        XCTAssertTrue(app.staticTexts["plan.detail.stopped"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons.matching(identifier: "plan.detail.instance").count, 1)
        XCTAssertTrue(app.buttons["记录还款"].isEnabled, "停止不代表欠款已还清")
        capture("stopped-plan-retained-debt", in: app)
    }

    @MainActor
    func testLegacyBillRetainsCardAndMonthEditingWithCancelAndSave() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-seed-dashboard", "-ui-notifications-authorized"]
        app.launch()
        XCTAssertTrue(app.buttons["onboarding.start"].waitForExistence(timeout: 5))
        app.buttons["onboarding.start"].tap()
        app.tabBars.buttons["账单"].tap()
        app.buttons.matching(identifier: "bills.row").firstMatch.tap()

        let legacyEdit = app.buttons["bill.occurrence.editLegacy"]
        XCTAssertTrue(legacyEdit.waitForExistence(timeout: 5), "旧独立账单必须保留卡片和账单月份的编辑入口")
        legacyEdit.tap()
        let card = app.buttons["bill.form.card"]
        let month = app.buttons["bill.form.billingMonth"]
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["bill.form.billingYear"].exists)
        let originalMonth = month.label
        let changedMonth = Calendar.current.component(.month, from: Date()) == 1 ? "2 月" : "1 月"
        month.tap()
        app.buttons[changedMonth].tap()
        app.buttons["bill.form.cancel"].tap()
        XCTAssertTrue(legacyEdit.waitForExistence(timeout: 5))
        legacyEdit.tap()
        XCTAssertEqual(month.label, originalMonth)
        month.tap()
        app.buttons[changedMonth].tap()
        app.buttons["bill.form.save"].tap()
        XCTAssertTrue(legacyEdit.waitForExistence(timeout: 5))
        legacyEdit.tap()
        capture("legacy-card-and-month-editor", in: app)
        XCTAssertTrue(month.label.contains(changedMonth), "保存后月份应更新，实际：\(month.label)")
        app.buttons["bill.form.cancel"].tap()
    }

    @MainActor
    func testInstallmentPlanStopsAtTotalPeriods() {
        let app = launchApp()
        app.buttons["bill.add"].tap()
        app.buttons["bill.category.carLoan"].tap()
        app.textFields["plan.form.amount"].tap()
        app.textFields["plan.form.amount"].typeText("3000")
        let limit = app.textFields["plan.form.occurrenceLimit"]
        XCTAssertTrue(limit.waitForExistence(timeout: 3))
        limit.tap()
        limit.typeText("2")
        capture("installment-total-periods", in: app)
        app.buttons["plan.form.save"].tap()
        XCTAssertTrue(app.textFields["plan.form.title"].waitForNonExistence(timeout: 5))

        app.tabBars.buttons["账单"].tap()
        waitForNotificationBanner()
        app.buttons["bills.plans"].tap()
        let row = app.buttons["plan.list.row"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.label.contains("已到最后一期"), "共 2 期：本期 + 下一期生成后不再继续")
        row.tap()
        XCTAssertTrue(app.staticTexts["plan.detail.occurrenceLimit"].waitForExistence(timeout: 5))
    }

    @MainActor
    private func launchApp() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-notifications-authorized"]
        app.launch()
        XCTAssertTrue(app.buttons["onboarding.start"].waitForExistence(timeout: 5))
        app.buttons["onboarding.start"].tap()
        return app
    }

    @MainActor
    private func openFirstPlan(in app: XCUIApplication) {
        app.tabBars.buttons["账单"].tap()
        waitForNotificationBanner()
        app.buttons["bills.plans"].tap()
        let firstPlan = app.buttons["plan.list.row"].firstMatch
        XCTAssertTrue(firstPlan.waitForExistence(timeout: 5))
        firstPlan.tap()
    }

    @MainActor
    private func openPlanMenu(in app: XCUIApplication) {
        waitForNotificationBanner()
        app.buttons["plan.detail.menu"].tap()
    }

    @MainActor
    private func waitForNotificationBanner() {
        XCTAssertTrue(XCUIApplication(bundleIdentifier: "com.apple.springboard")
            .descendants(matching: .any).matching(identifier: "NotificationShortLookView").firstMatch
            .waitForNonExistence(timeout: 10), "系统通知横幅仍遮挡顶部计划入口，停止本次验收。")
    }

    @MainActor
    private func capture(_ name: String, in app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
