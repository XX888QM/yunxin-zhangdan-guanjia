import XCTest

final class CreditCardManagerUITests: XCTestCase {
    @MainActor
    func testAppDisplaysTitle() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing"]
        app.launch()

        XCTAssertTrue(app.staticTexts["云鑫账单管家"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testFailedDataStoreShowsBlockingRecoveryAndRetryEntersApp() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-fail-store-once"]
        app.launch()

        XCTAssertTrue(app.staticTexts["store.failure.title"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["store.failure.message"].exists)
        XCTAssertFalse(app.buttons["onboarding.start"].exists)

        app.buttons["store.failure.retry"].tap()

        XCTAssertTrue(app.buttons["onboarding.start"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["store.failure.title"].exists)
    }

    @MainActor
    func testCanAddPlanAndRecordPartialThenFullRepayment() {
        executionTimeAllowance = 120
        let app = launchCompletedApp(arguments: ["-ui-testing"])

        app.tabBars.buttons["账单"].tap()
        app.buttons["bill.add"].tap()
        app.buttons["bill.category.rent"].tap()
        type("1000", into: app.textFields["plan.form.amount"])
        app.buttons["plan.form.recurrence"].tap()
        app.buttons["仅一次"].tap()
        app.buttons["plan.form.save"].tap()

        let firstRepay = app.buttons["dashboard.bill.repay"].firstMatch
        XCTAssertTrue(firstRepay.waitForExistence(timeout: 5))
        firstRepay.tap()
        app.alerts["记录还款"].buttons["部分还清"].tap()
        XCTAssertTrue(app.buttons["bill.repayment.cancel"].waitForExistence(timeout: 5))
        type("400", into: app.textFields["bill.repayment.amount"])
        app.buttons["bill.repayment.save"].tap()

        let status = app.staticTexts["home.status.partial"].firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 5))

        app.buttons["dashboard.bill.repay"].firstMatch.tap()
        app.alerts["记录还款"].buttons["部分还清"].tap()
        type("700", into: app.textFields["bill.repayment.amount"])
        app.buttons["bill.repayment.save"].tap()
        XCTAssertTrue(app.staticTexts["bill.repayment.error"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["bill.repayment.error"].label.contains("不能超过"))
        app.buttons["bill.repayment.cancel"].tap()

        app.buttons["dashboard.bill.repay"].firstMatch.tap()
        app.alerts["记录还款"].buttons["部分还清"].tap()
        type("600", into: app.textFields["bill.repayment.amount"])
        app.buttons["bill.repayment.save"].tap()

        XCTAssertTrue(app.staticTexts["home.empty"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testCanAddMonthlyFixedRentPlan() {
        let app = launchCompletedApp(arguments: ["-ui-testing"])

        app.tabBars.buttons["账单"].tap()
        app.buttons["bill.add"].tap()
        app.buttons["bill.category.rent"].tap()
        type("6500", into: app.textFields["plan.form.amount"])
        app.buttons["plan.form.save"].tap()

        XCTAssertTrue(app.staticTexts["房租"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testCreditCardPerOccurrencePlanShowsPendingAmount() {
        let app = launchCompletedApp(arguments: ["-ui-testing"])

        app.tabBars.buttons["账单"].tap()
        app.buttons["bill.add"].tap()
        app.buttons["bill.category.creditCard"].tap()
        type("招行信用卡", into: app.textFields["plan.form.title"])
        app.buttons["plan.form.save"].tap()

        XCTAssertTrue(app.staticTexts["招行信用卡"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["待补金额"].firstMatch.waitForExistence(timeout: 5))
    }

    @MainActor
    func testDashboardShowsTotalsAndPendingAmountWithoutCategoryFilters() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-seed-dashboard"]
        app.launch()
        completeOnboarding(in: app)

        XCTAssertEqual(app.tabBars.buttons.count, 3)
        XCTAssertTrue(app.tabBars.buttons["账单"].exists)
        XCTAssertTrue(app.tabBars.buttons["统计"].exists)
        XCTAssertTrue(app.tabBars.buttons["我的"].exists)

        let outstanding = app.staticTexts["dashboard.outstanding"]
        let current = app.staticTexts["dashboard.current"]
        XCTAssertTrue(outstanding.waitForExistence(timeout: 5))
        XCTAssertTrue(outstanding.label.contains("人民币 7,500 元"))
        XCTAssertTrue(current.label.contains("人民币 7,500 元"))
        XCTAssertTrue(app.staticTexts["dashboard.nextDue"].exists)
        XCTAssertTrue(app.staticTexts["待补金额"].firstMatch.exists)
        XCTAssertTrue(app.staticTexts["房租"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["招行信用卡"].waitForExistence(timeout: 5))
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

        let skipFaceID = app.buttons["onboarding.start"]
        XCTAssertTrue(skipFaceID.waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(skipFaceID.frame.height, 44)
        skipFaceID.tap()

        let outstanding = app.staticTexts["dashboard.outstanding"]
        let current = app.staticTexts["dashboard.current"]
        XCTAssertTrue(outstanding.waitForExistence(timeout: 5))
        XCTAssertTrue(outstanding.label.contains("人民币 7,500 元"))
        XCTAssertTrue(current.label.contains("人民币 7,500 元"))
    }

    @MainActor
    func testDashboardShowsMultipleOccurrencesOfSamePlan() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-seed-multiple-occurrences"]
        app.launch()
        completeOnboarding(in: app)

        let overdue = app.staticTexts["dashboard.overdue"]
        XCTAssertTrue(overdue.waitForExistence(timeout: 5))
        // 已逾期 = 各逾期期剩余金额之和：6500 + 4500 + 6500 = 17500
        XCTAssertTrue(overdue.label.contains("17,500"), "已逾期应为各期剩余金额总和，实际 \(overdue.label)")
        // 全部待还 = 逾期 + 当前未还：17500 + 6500 = 24000
        let outstanding = app.staticTexts["dashboard.outstanding"]
        XCTAssertTrue(outstanding.label.contains("24,000"), "全部待还金额应正确，实际 \(outstanding.label)")

        // 首页同时反映同一计划的多个账期
        let rentCards = app.staticTexts.matching(NSPredicate(format: "label == %@", "房租"))
        XCTAssertTrue(rentCards.element(boundBy: 0).waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(rentCards.count, 2, "首页应同时显示同一计划的多个账期")

        // 进入计划详情看到多个账期
        rentCards.element(boundBy: 0).tap()
        let instances = app.buttons.matching(identifier: "plan.detail.instance")
        XCTAssertTrue(instances.element(boundBy: 0).waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(instances.count, 4, "计划详情应展示多个账期")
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

        XCTAssertTrue(
            app.staticTexts["测试通知已安排，将在 5 秒后显示。"].waitForExistence(timeout: 5)
        )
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

        let privacyButton = app.buttons["settings.privacy"]
        scrollToExistence(of: privacyButton, in: app)
        privacyButton.tap()
        XCTAssertTrue(app.staticTexts["不需要注册账号"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["不连接服务器，也不会上传、分享或销售数据"].exists)
        app.navigationBars.buttons.firstMatch.tap()

        let clearButton = app.buttons["settings.clearData"]
        scrollToExistence(of: clearButton, in: app)
        clearButton.tap()
        XCTAssertTrue(app.staticTexts["确定清空全部本地数据？"].waitForExistence(timeout: 2))
        app.buttons["取消"].tap()

        app.tabBars.buttons["账单"].tap()
        XCTAssertTrue(
            app.staticTexts["dashboard.outstanding"].label.contains("人民币 7,500 元")
        )

        app.tabBars.buttons["我的"].tap()
        scrollToExistence(of: clearButton, in: app)
        clearButton.tap()
        app.alerts.buttons["清空全部数据"].tap()
        XCTAssertTrue(app.staticTexts["全部本地数据已清空。"].waitForExistence(timeout: 5))
        app.alerts["提示"].buttons["好"].tap()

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
        let skipFaceID = app.buttons["onboarding.start"]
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
    private func scrollToExistence(of element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<6 where !element.exists {
            app.swipeUp()
        }
        XCTAssertTrue(element.waitForExistence(timeout: 2))
    }

    @MainActor
    private func type(_ text: String, into field: XCUIElement) {
        XCTAssertTrue(field.waitForExistence(timeout: 2))
        field.tap()
        field.typeText(text)
    }

}
