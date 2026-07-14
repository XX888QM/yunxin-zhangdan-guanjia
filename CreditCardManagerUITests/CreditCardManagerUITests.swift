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
    func testCanAddCardFromProfileEntry() {
        let app = launchCompletedApp(arguments: ["-ui-testing"])

        app.tabBars.buttons["我的"].tap()
        app.buttons["settings.cards"].tap()
        XCTAssertTrue(app.staticTexts["card.empty"].waitForExistence(timeout: 5))
        app.buttons["card.add"].tap()

        type("招商银行", into: app.textFields["card.form.bankName"])
        type("日常卡", into: app.textFields["card.form.nickname"])
        type("10", into: app.textFields["card.form.statementDay"])
        type("20", into: app.textFields["card.form.dueDay"])
        app.buttons["card.form.save"].tap()

        XCTAssertTrue(app.descendants(matching: .any)["card.row"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["日常卡"].exists)
    }

    @MainActor
    func testCanAddPlanAndRecordPartialThenFullRepayment() {
        executionTimeAllowance = 120
        let app = launchCompletedApp(arguments: ["-ui-testing"])

        app.tabBars.buttons["账单"].tap()
        app.buttons["bill.add"].tap()
        app.buttons["bill.type.life"].tap()
        app.buttons["bill.category.rent"].tap()
        type("办公室房租", into: app.textFields["plan.form.title"])
        app.buttons["plan.form.amountMode.fixed"].tap()
        type("1000", into: app.textFields["plan.form.amount"])
        app.buttons["plan.form.recurrence.none"].tap()
        app.buttons["plan.form.save"].tap()

        let firstRepay = app.buttons["dashboard.bill.repay"].firstMatch
        XCTAssertTrue(firstRepay.waitForExistence(timeout: 5))
        firstRepay.tap()
        XCTAssertTrue(app.buttons["bill.repayment.cancel"].waitForExistence(timeout: 5))
        type("400", into: app.textFields["bill.repayment.amount"])
        app.buttons["bill.repayment.save"].tap()

        let status = app.staticTexts["home.status.partial"].firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 5))

        app.buttons["dashboard.bill.repay"].firstMatch.tap()
        type("700", into: app.textFields["bill.repayment.amount"])
        app.buttons["bill.repayment.save"].tap()
        XCTAssertTrue(app.staticTexts["bill.repayment.error"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["bill.repayment.error"].label.contains("不能超过"))
        app.buttons["取消"].tap()

        app.buttons["dashboard.bill.repay"].firstMatch.tap()
        type("600", into: app.textFields["bill.repayment.amount"])
        app.buttons["bill.repayment.save"].tap()

        XCTAssertTrue(
            app.descendants(matching: .any)["dashboard.completed"].waitForExistence(timeout: 5)
        )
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
        XCTAssertTrue(app.staticTexts["待补金额"].firstMatch.waitForExistence(timeout: 5))
    }

    @MainActor
    func testDashboardShowsTotalsFiltersAndPendingAmount() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-seed-dashboard"]
        app.launch()
        completeOnboarding(in: app)

        XCTAssertEqual(app.tabBars.buttons.count, 3)
        XCTAssertTrue(app.tabBars.buttons["账单"].exists)
        XCTAssertTrue(app.tabBars.buttons["统计"].exists)
        XCTAssertTrue(app.tabBars.buttons["我的"].exists)

        let outstanding = app.staticTexts["dashboard.outstanding"]
        XCTAssertTrue(outstanding.waitForExistence(timeout: 5))
        XCTAssertTrue(outstanding.label.contains("人民币 7,500 元"))
        XCTAssertTrue(app.staticTexts["dashboard.nextDue"].exists)
        XCTAssertTrue(app.buttons["dashboard.filter.creditCard"].exists)
        XCTAssertTrue(app.buttons["dashboard.filter.life"].exists)
        XCTAssertTrue(app.staticTexts["待补金额"].firstMatch.exists)

        app.buttons["dashboard.filter.life"].tap()
        XCTAssertTrue(app.staticTexts["房租"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["招行信用卡"].exists)

        app.buttons["dashboard.filter.creditCard"].tap()
        XCTAssertTrue(app.staticTexts["招行信用卡"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["房租"].exists)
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

        let outstanding = app.staticTexts["dashboard.outstanding"]
        let paid = app.staticTexts["dashboard.paid"]
        XCTAssertTrue(outstanding.waitForExistence(timeout: 5))
        XCTAssertTrue(outstanding.label.contains("人民币 7,500 元"))
        XCTAssertTrue(paid.label.contains("人民币 200 元"))
    }

    @MainActor
    func testDeniedNotificationsShowSettingsRecoveryAndDisableTestNotification() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-notifications-denied"]
        app.launch()
        completeOnboarding(in: app)

        app.tabBars.buttons["我的"].tap()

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
        XCTAssertTrue(app.tabBars.buttons["tab.profile"].isEnabled)
    }

    @MainActor
    func testAuthorizedNotificationsCanScheduleTestNotification() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-notifications-authorized"]
        app.launch()
        completeOnboarding(in: app)

        app.tabBars.buttons["我的"].tap()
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
        app.tabBars.buttons["我的"].tap()

        let faceID = app.switches["settings.faceID"]
        XCTAssertTrue(faceID.waitForExistence(timeout: 5))
        faceID.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        wait(for: faceID, value: "1")
        faceID.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        wait(for: faceID, value: "0")

        app.buttons["settings.privacy"].tap()
        XCTAssertTrue(app.staticTexts["不需要注册账号"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["不连接服务器，也不会上传、分享或销售数据"].exists)
        app.navigationBars.buttons.firstMatch.tap()

        let clearButton = app.buttons["settings.clearData"]
        XCTAssertTrue(clearButton.waitForExistence(timeout: 5))
        clearButton.tap()
        XCTAssertTrue(app.staticTexts["确定清空全部本地数据？"].waitForExistence(timeout: 2))
        app.buttons["取消"].tap()

        app.tabBars.buttons["账单"].tap()
        XCTAssertTrue(
            app.staticTexts["dashboard.outstanding"].label.contains("人民币 7,500 元")
        )

        app.tabBars.buttons["我的"].tap()
        app.buttons["settings.clearData"].tap()
        app.alerts.buttons["清空全部数据"].tap()
        XCTAssertTrue(app.staticTexts["settings.message"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["settings.message"].label.contains("已清空"))

        app.tabBars.buttons["账单"].tap()
        XCTAssertTrue(app.staticTexts["home.empty"].waitForExistence(timeout: 5))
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
