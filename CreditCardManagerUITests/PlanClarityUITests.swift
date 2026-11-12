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
        // List 会懒加载屏幕外的行，不能用当前 accessibility tree 的 row 数量判断全部账期。
        XCTAssertTrue(app.staticTexts["共 13 个账期"].waitForExistence(timeout: 5),
                      "应提前生成当前期和 12 个未来账期")
        XCTAssertTrue(rows.firstMatch.label.contains("3,000"), "当前首期应排在未来待补账期前")
        XCTAssertFalse(rows.firstMatch.label.contains("金额待填"), "列表首项不能是未来待补账期")
        XCTAssertTrue(rows.element(boundBy: 1).label.contains("金额待填"), "当前期后应紧接最近未来账期")
        assertFuturePendingAndInitialAmountAreReachable(in: app)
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
        assertPlanRetainsMultipleInstances(in: app)
        openPlanMenu(in: app)
        XCTAssertTrue(app.buttons["停止计划"].waitForExistence(timeout: 3))
        app.buttons["停止计划"].tap()
        capture("stop-plan-confirmation", in: app)
        app.alerts.buttons["取消"].tap()
        assertPlanRetainsMultipleInstances(in: app)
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
        setOccurrenceLimit("2", in: app)
        capture("installment-total-periods", in: app)
        app.buttons["plan.form.save"].tap()
        XCTAssertTrue(app.textFields["plan.form.title"].waitForNonExistence(timeout: 5))

        app.tabBars.buttons["账单"].tap()
        waitForNotificationBanner()
        app.buttons["bills.plans"].tap()
        let row = app.buttons["plan.list.row"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.label.contains("第 1/2 期 · 进行中"), "预生成下一期不应被误称为已经结束")
        row.tap()
        XCTAssertTrue(app.staticTexts["plan.detail.occurrenceLimit"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["plan.detail.installmentProgress"].exists)
    }

    @MainActor
    func testShorteningInstallmentsRequiresConfirmationAndCancelKeepsPlan() {
        let app = launchApp()
        app.buttons["bill.add"].tap()
        app.buttons["bill.category.carLoan"].tap()
        app.textFields["plan.form.amount"].tap()
        app.textFields["plan.form.amount"].typeText("3000")
        let limit = app.textFields["plan.form.occurrenceLimit"]
        XCTAssertTrue(limit.waitForExistence(timeout: 3))
        setOccurrenceLimit("2", in: app)
        app.buttons["plan.form.save"].tap()
        XCTAssertTrue(limit.waitForNonExistence(timeout: 5))

        openFirstPlan(in: app)
        XCTAssertEqual(app.buttons.matching(identifier: "plan.detail.instance").count, 2)
        openPlanMenu(in: app)
        app.buttons["编辑计划规则"].tap()
        XCTAssertTrue(limit.waitForExistence(timeout: 5))
        setOccurrenceLimit("1", in: app)
        app.buttons["plan.form.save"].tap()

        let confirmation = app.alerts["调整总期数？"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        XCTAssertTrue(confirmation.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "会保留")
        ).firstMatch.exists)
        capture("shorten-installments-confirmation", in: app)
        confirmation.buttons["取消"].tap()
        XCTAssertTrue(limit.waitForExistence(timeout: 5), "取消确认后应留在编辑页，不能保存")
        app.navigationBars.buttons["BackButton"].tap()
        XCTAssertTrue(app.buttons.matching(identifier: "plan.detail.instance").firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons.matching(identifier: "plan.detail.instance").count, 2,
                       "取消缩期不能删除未来账期")

        openPlanMenu(in: app)
        app.buttons["编辑计划规则"].tap()
        XCTAssertTrue(limit.waitForExistence(timeout: 5))
        setOccurrenceLimit("1", in: app)
        app.buttons["plan.form.save"].tap()
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        confirmation.buttons["继续保存"].tap()
        XCTAssertTrue(app.buttons["plan.detail.menu"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons.matching(identifier: "plan.detail.instance").count, 1)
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
    private func setOccurrenceLimit(_ value: String, in app: XCUIApplication) {
        let limit = app.textFields["plan.form.occurrenceLimit"]
        XCTAssertTrue(limit.waitForExistence(timeout: 3))
        limit.tap()
        // XCTest 在空 TextField 上返回 placeholder（“不限期”），它不是待删除的实际输入。
        let displayedValue = (limit.value as? String) ?? ""
        let oldValue = displayedValue == "不限期" ? "" : displayedValue
        if !oldValue.isEmpty {
            // 点击位置不会稳定移动 SwiftUI TextField 的插入点；长按后使用系统“全选”明确替换全部旧值。
            limit.press(forDuration: 1)
            let chineseSelectAll = app.menuItems["全选"]
            let englishSelectAll = app.menuItems["Select All"]
            if chineseSelectAll.waitForExistence(timeout: 2) {
                chineseSelectAll.tap()
            } else if englishSelectAll.waitForExistence(timeout: 2) {
                englishSelectAll.tap()
            } else {
                XCTFail("总期数字段长按后未出现全选操作")
                return
            }
        }
        limit.typeText(value)
        XCTAssertEqual(limit.value as? String, value, "总期数必须完整替换，避免把 2 改成 12")
        XCTAssertTrue(app.staticTexts["plan.form.expectedFinalDate"].waitForExistence(timeout: 3))

        // 通过该字段专用的键盘工具栏完成输入，避免保存按钮落到 numberPad 的 0 键。
        let done = app.buttons["完成"]
        XCTAssertTrue(done.waitForExistence(timeout: 3), "总期数字段应提供键盘完成按钮")
        done.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3), "键盘未收起，不能继续点击保存")
    }

    @MainActor
    private func waitForNotificationBanner() {
        XCTAssertTrue(XCUIApplication(bundleIdentifier: "com.apple.springboard")
            .descendants(matching: .any).matching(identifier: "NotificationShortLookView").firstMatch
            .waitForNonExistence(timeout: 10), "系统通知横幅仍遮挡顶部计划入口，停止本次验收。")
    }

    @MainActor
    private func assertFuturePendingAndInitialAmountAreReachable(in app: XCUIApplication) {
        let rows = app.buttons.matching(identifier: "bills.row")
        let list = app.tables.firstMatch
        var sawPendingFuture = false
        var sawInitialAmount = false

        for _ in 0..<8 {
            for row in rows.allElementsBoundByIndex {
                let label = row.label
                sawPendingFuture = sawPendingFuture || label.contains("金额待填")
                sawInitialAmount = sawInitialAmount || label.contains("3,000")
            }
            if sawPendingFuture && sawInitialAmount { break }
            list.swipeUp()
        }

        XCTAssertTrue(sawPendingFuture, "未来账期应显示为待补金额")
        XCTAssertTrue(sawInitialAmount, "首期录入的 3,000 应只存在于首期，且可从账单列表访问")
    }

    @MainActor
    private func assertPlanRetainsMultipleInstances(in app: XCUIApplication) {
        let instances = app.buttons.matching(identifier: "plan.detail.instance")
        XCTAssertTrue(instances.firstMatch.waitForExistence(timeout: 5))
        // 详情页同样使用 LazyVStack；这里只验证取消停止后仍可进入多期账单，而总期数已由账单列表测试覆盖。
        XCTAssertGreaterThan(instances.count, 1, "取消停止不能删除未来账期")
    }

    @MainActor
    private func capture(_ name: String, in app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
