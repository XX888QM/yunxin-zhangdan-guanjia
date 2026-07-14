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
    func testFailedDataStoreShowsBlockingRecoveryAndRetryEntersApp() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-fail-store-once"]
        app.launch()

        XCTAssertTrue(app.staticTexts["store.failure.title"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["store.failure.message"].exists)
        XCTAssertFalse(app.buttons["onboarding.faceID.skip"].exists)

        app.buttons["store.failure.retry"].tap()

        XCTAssertTrue(app.buttons["onboarding.faceID.skip"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["store.failure.title"].exists)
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
    func testCanAddPlanAndRecordPartialThenFullRepayment() {
        executionTimeAllowance = 120
        let app = launchCompletedApp(arguments: ["-ui-testing"])

        app.tabBars.buttons["账单"].tap()
        XCTAssertTrue(app.staticTexts["bill.empty"].waitForExistence(timeout: 5))
        app.buttons["bill.add"].tap()
        app.buttons["bill.type.life"].tap()
        app.buttons["bill.category.rent"].tap()
        type("办公室房租", into: app.textFields["plan.form.title"])
        app.buttons["plan.form.amountMode.fixed"].tap()
        type("1000", into: app.textFields["plan.form.amount"])
        app.buttons["plan.form.recurrence.none"].tap()
        app.buttons["plan.form.save"].tap()

        XCTAssertTrue(app.descendants(matching: .any)["bill.row"].waitForExistence(timeout: 5))
        app.buttons["bill.repayment.open"].firstMatch.tap()
        XCTAssertTrue(app.buttons["bill.repayment.cancel"].isEnabled)
        type("400", into: app.textFields["bill.repayment.amount"])
        app.buttons["bill.repayment.save"].tap()

        let status = app.staticTexts["bill.status"].firstMatch
        let remaining = app.staticTexts["bill.remaining"].firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        XCTAssertEqual(status.label, "账单状态，部分已还")
        XCTAssertTrue(remaining.label.contains("剩余金额，人民币 600 元"))

        app.buttons["bill.repayment.open"].firstMatch.tap()
        type("700", into: app.textFields["bill.repayment.amount"])
        app.buttons["bill.repayment.save"].tap()
        XCTAssertTrue(app.staticTexts["bill.repayment.error"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["bill.repayment.error"].label.contains("不能超过"))
        app.buttons["取消"].tap()

        app.buttons["bill.repayment.open"].firstMatch.tap()
        type("600", into: app.textFields["bill.repayment.amount"])
        app.buttons["bill.repayment.save"].tap()

        XCTAssertTrue(status.waitForExistence(timeout: 5))
        XCTAssertEqual(status.label, "账单状态，已还清")
        XCTAssertTrue(remaining.label.contains("剩余金额，人民币 0 元"))
    }

    @MainActor
    func testCanAddMonthlyFixedRentPlan() {
        let app = launchCompletedApp(arguments: ["-ui-testing"])

        app.tabBars.buttons["账单"].tap()
        app.buttons["bill.add"].tap()
        app.buttons["bill.type.life"].tap()
        app.buttons["bill.category.rent"].tap()
        type("办公室房租", into: app.textFields["plan.form.title"])
        app.buttons["plan.form.amountMode.fixed"].tap()
        type("6500", into: app.textFields["plan.form.amount"])
        app.buttons["plan.form.recurrence.month"].tap()
        app.buttons["plan.form.save"].tap()

        XCTAssertTrue(app.staticTexts["办公室房租"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testCreditCardPerOccurrencePlanShowsPendingAmount() {
        let app = launchCompletedApp(arguments: ["-ui-testing"])

        app.tabBars.buttons["账单"].tap()
        app.buttons["bill.add"].tap()
        app.buttons["bill.type.creditCard"].tap()
        type("招行信用卡", into: app.textFields["plan.form.title"])
        app.buttons["plan.form.recurrence.month"].tap()
        app.buttons["plan.form.save"].tap()

        XCTAssertTrue(app.staticTexts["招行信用卡"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["bill.status"].firstMatch.label, "账单状态，待补金额")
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
        XCTAssertEqual(outstanding.label, "本月待还，人民币 1,300 元")
        XCTAssertEqual(paid.label, "本月已还，人民币 200 元")
        XCTAssertTrue(app.descendants(matching: .any)["home.status.overdue"].exists)
        XCTAssertTrue(
            app.staticTexts.matching(identifier: "home.bill.remaining")
                .firstMatch.label.contains("人民币 300 元")
        )
        XCTAssertTrue(app.staticTexts["home.nextDue"].label.contains("还有 5 天还款"))
        XCTAssertTrue(app.tabBars.buttons["tab.home"].exists)
        XCTAssertTrue(app.tabBars.buttons["tab.bills"].exists)
        XCTAssertTrue(app.tabBars.buttons["tab.cards"].exists)
        XCTAssertTrue(app.tabBars.buttons["tab.settings"].exists)
    }

    @MainActor
    func testDashboardSupportsAccessibilityXXXLText() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-ui-testing",
            "-ui-seed-dashboard",
            "-UIPreferredContentSizeCategoryName",
            "UICTContentSizeCategoryAccessibilityXXXL"
        ]
        app.launch()

        let skipFaceID = app.buttons["onboarding.faceID.skip"]
        XCTAssertTrue(skipFaceID.waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(skipFaceID.frame.height, 44)
        skipFaceID.tap()

        let outstanding = app.staticTexts["home.total.outstanding"]
        let paid = app.staticTexts["home.total.paid"]
        XCTAssertTrue(outstanding.waitForExistence(timeout: 5))
        XCTAssertEqual(outstanding.label, "本月待还，人民币 1,300 元")
        XCTAssertEqual(paid.label, "本月已还，人民币 200 元")
        XCTAssertGreaterThan(paid.frame.minY, outstanding.frame.maxY)
    }

    @MainActor
    func testDeniedNotificationsShowSettingsRecoveryAndDisableTestNotification() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-notifications-denied"]
        app.launch()
        completeOnboarding(in: app)

        app.tabBars.buttons["设置"].tap()

        XCTAssertTrue(app.staticTexts["settings.notification.denied"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["settings.notification.openSystemSettings"].exists)
        XCTAssertFalse(app.buttons["settings.notification.test"].isEnabled)
    }

    @MainActor
    func testDeniedNotificationsShowRecoveryOnHomeWithoutBlockingManualFeatures() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-notifications-denied"]
        app.launch()
        completeOnboarding(in: app)

        XCTAssertTrue(app.staticTexts["home.notification.denied"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["home.notification.denied"].label, "通知未开启")
        XCTAssertTrue(app.buttons["home.notification.openSystemSettings"].exists)
        XCTAssertTrue(app.tabBars.buttons["tab.bills"].isEnabled)
        XCTAssertTrue(app.tabBars.buttons["tab.cards"].isEnabled)
    }

    @MainActor
    func testAuthorizedNotificationsCanScheduleTestNotification() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-notifications-authorized"]
        app.launch()
        completeOnboarding(in: app)

        app.tabBars.buttons["设置"].tap()
        let testButton = app.buttons["settings.notification.test"]
        XCTAssertTrue(testButton.waitForExistence(timeout: 5))
        XCTAssertTrue(testButton.isEnabled)
        testButton.tap()

        XCTAssertTrue(app.staticTexts["settings.message"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["settings.message"].label.contains("5 秒后"))
    }

    @MainActor
    func testPrivacyFaceIDAndConfirmedDeleteAllData() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-ui-testing",
            "-ui-notifications-authorized",
            "-ui-seed-dashboard"
        ]
        app.launch()
        completeOnboarding(in: app)
        app.tabBars.buttons["设置"].tap()

        let faceID = app.switches["settings.faceID"]
        XCTAssertTrue(faceID.waitForExistence(timeout: 5))
        faceID.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        wait(for: faceID, value: "1")
        faceID.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        wait(for: faceID, value: "0")

        app.buttons["settings.privacy"].tap()
        XCTAssertTrue(app.staticTexts["不需要注册账号"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["不连接服务器，也不会上传、分享或销售数据"].exists)
        XCTAssertTrue(app.staticTexts["仅保存您主动输入的卡号后四位，不保存完整卡号、CVV 或密码"].exists)
        app.navigationBars.buttons.firstMatch.tap()

        let clearButton = app.buttons["settings.clearData"]
        XCTAssertTrue(clearButton.waitForExistence(timeout: 5))
        clearButton.tap()
        XCTAssertTrue(app.staticTexts["确定清空全部本地数据？"].waitForExistence(timeout: 2))
        app.buttons["取消"].tap()
        app.tabBars.buttons["首页"].tap()
        XCTAssertEqual(
            app.staticTexts["home.total.outstanding"].label,
            "本月待还，人民币 1,300 元"
        )

        app.tabBars.buttons["设置"].tap()
        app.buttons["settings.clearData"].tap()
        app.alerts.buttons["清空全部数据"].tap()
        XCTAssertTrue(app.staticTexts["settings.message"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["settings.message"].label.contains("已清空"))

        app.tabBars.buttons["卡片"].tap()
        XCTAssertTrue(app.staticTexts["card.empty"].waitForExistence(timeout: 5))
        app.tabBars.buttons["账单"].tap()
        XCTAssertTrue(app.staticTexts["bill.empty"].waitForExistence(timeout: 5))
    }

    @MainActor
    private func launchCompletedApp(arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments
        app.launch()
        completeOnboarding(in: app)
        return app
    }

    @MainActor
    private func completeOnboarding(in app: XCUIApplication) {
        let skipFaceID = app.buttons["onboarding.faceID.skip"]
        XCTAssertTrue(skipFaceID.waitForExistence(timeout: 5))
        skipFaceID.tap()
    }

    @MainActor
    private func wait(for element: XCUIElement, value: String) {
        let predicate = NSPredicate(format: "value == %@", value)
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 5), .completed)
    }

    @MainActor
    private func type(_ text: String, into field: XCUIElement) {
        XCTAssertTrue(field.waitForExistence(timeout: 2))
        field.tap()
        field.typeText(text)
    }
}
