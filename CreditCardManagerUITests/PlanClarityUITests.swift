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
        chooseDueDay(in: app)
        capture("credit-card-first-amount", in: app)
        savePlanForm(in: app)
        app.tabBars.buttons["账单"].tap()
        waitForNotificationBanner()

        let planRow = app.buttons["bills.plan.row"].firstMatch
        XCTAssertTrue(planRow.waitForExistence(timeout: 5))
        XCTAssertTrue(planRow.label.contains("3,000"), "账单行显示的下一笔应是首期的 3,000：\(planRow.label)")
        planRow.tap()

        let instances = app.buttons.matching(identifier: "plan.detail.instance")
        XCTAssertTrue(instances.firstMatch.waitForExistence(timeout: 5))
        // List 懒加载屏幕外的行，不能数行；分组标题写明预排了几期。
        XCTAssertTrue(app.staticTexts["以后的 12 期"].exists, "应提前生成当前期和 12 个未来那期")
        XCTAssertTrue(instances.firstMatch.label.contains("3,000"), "首期应排在最前：\(instances.firstMatch.label)")
        XCTAssertFalse(instances.firstMatch.label.contains("金额待填"), "首项不能是未来金额待填的那期")
        XCTAssertTrue(instances.element(boundBy: 1).label.contains("金额待填"), "首期后应紧接最近的未来那期")
        capture("credit-card-independent-periods", in: app)
    }

    @MainActor
    func testExplicitFixedCreditCardModeSurvivesPlanEditing() {
        let app = launchApp()
        app.buttons["bill.add"].tap()
        app.buttons["bill.category.creditCard"].tap()
        app.textFields["plan.form.title"].tap()
        app.textFields["plan.form.title"].typeText("固定金额卡")
        let amount = app.textFields["plan.form.amount"]
        revealInForm(amount, in: app)
        amount.tap()
        amount.typeText("3000")
        chooseDueDay(in: app)
        openMoreSettings(in: app)
        let mode = app.switches["plan.form.amountMode"]
        revealInForm(mode, in: app)
        mode.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertEqual(mode.value as? String, "1", "打开「每月金额都一样」")
        savePlanForm(in: app)
        openFirstPlan(in: app)
        tapPlanAction("plan.detail.edit", in: app)
        XCTAssertTrue(amount.waitForExistence(timeout: 3))
        XCTAssertEqual(amount.value as? String, "3000")
        // 改老计划时「更多设置」里有非默认值，自动展开。
        XCTAssertEqual(app.buttons["plan.form.more"].value as? String, "已展开")
        revealInForm(mode, in: app)
        XCTAssertEqual(mode.value as? String, "1")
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
        chooseDueDay(in: app)
        savePlanForm(in: app)
        openFirstPlan(in: app)
        assertPlanRetainsMultipleInstances(in: app)
        tapPlanAction("plan.detail.stop", in: app)
        let confirmation = app.alerts["不再继续这笔账单？"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 3))
        XCTAssertTrue(confirmation.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "移除尚未到期且未处理的以后各期及其提醒")
        ).firstMatch.exists)
        capture("stop-plan-confirmation", in: app)
        confirmation.buttons["取消"].tap()
        app.swipeDown()
        app.swipeDown()
        assertPlanRetainsMultipleInstances(in: app)
        tapPlanAction("plan.detail.stop", in: app)
        app.alerts.buttons["不再继续"].tap()
        app.swipeDown()
        app.swipeDown()
        XCTAssertTrue(app.staticTexts["plan.detail.stopped"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons.matching(identifier: "plan.detail.instance").count, 1)
        XCTAssertFalse(app.buttons["plan.detail.stop"].exists, "已不再继续后不再显示这个按钮")
        let repay = app.buttons["plan.detail.repay"]
        XCTAssertTrue(repay.exists && repay.isHittable, "不再继续不代表欠款已还清")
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
        chooseDueDay(in: app)
        let limit = app.textFields["plan.form.occurrenceLimit"]
        XCTAssertTrue(limit.waitForExistence(timeout: 3))
        setOccurrenceLimit("2", in: app)
        capture("installment-total-periods", in: app)
        savePlanForm(in: app)

        app.tabBars.buttons["账单"].tap()
        waitForNotificationBanner()
        let row = app.buttons["bills.plan.row"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        XCTAssertTrue(app.staticTexts["plan.detail.occurrenceLimit"].waitForExistence(timeout: 5))
        let progress = app.staticTexts["plan.detail.installmentProgress"]
        XCTAssertTrue(progress.exists)
        XCTAssertTrue(progress.label.contains("第 1/2 期 · 进行中"), "预生成下一期不应被误称为已经结束：\(progress.label)")
    }

    @MainActor
    func testShorteningInstallmentsRequiresConfirmationAndCancelKeepsPlan() {
        let app = launchApp()
        app.buttons["bill.add"].tap()
        app.buttons["bill.category.carLoan"].tap()
        app.textFields["plan.form.amount"].tap()
        app.textFields["plan.form.amount"].typeText("3000")
        chooseDueDay(in: app)
        let limit = app.textFields["plan.form.occurrenceLimit"]
        XCTAssertTrue(limit.waitForExistence(timeout: 3))
        setOccurrenceLimit("2", in: app)
        savePlanForm(in: app)

        openFirstPlan(in: app)
        XCTAssertEqual(app.buttons.matching(identifier: "plan.detail.instance").count, 2)
        tapPlanAction("plan.detail.edit", in: app)
        XCTAssertTrue(limit.waitForExistence(timeout: 5))
        setOccurrenceLimit("1", in: app)
        app.buttons["plan.form.save"].tap()

        let confirmation = app.alerts["确认调整总期数？"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        XCTAssertTrue(confirmation.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "已还、已改的不受影响")
        ).firstMatch.exists)
        capture("shorten-installments-confirmation", in: app)
        confirmation.buttons["取消"].tap()
        XCTAssertTrue(limit.waitForExistence(timeout: 5), "取消确认后应留在编辑页，不能保存")
        app.navigationBars.buttons["BackButton"].tap()
        XCTAssertTrue(app.buttons.matching(identifier: "plan.detail.instance").firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons.matching(identifier: "plan.detail.instance").count, 2,
                       "取消缩期不能删除未来账期")

        tapPlanAction("plan.detail.edit", in: app)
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
        let firstPlan = app.buttons["bills.plan.row"].firstMatch
        XCTAssertTrue(firstPlan.waitForExistence(timeout: 5))
        firstPlan.tap()
    }

    /// 「修改设置 / 不再继续 / 删除」在账单详情最下面，期数多时要先滑下去。
    @MainActor
    private func tapPlanAction(_ identifier: String, in app: XCUIApplication) {
        waitForNotificationBanner()
        let button = app.buttons[identifier]
        for _ in 0..<8 where !(button.exists && button.isHittable) {
            app.swipeUp()
        }
        XCTAssertTrue(button.exists && button.isHittable, "账单详情底部应有 \(identifier)")
        button.tap()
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
    private func assertPlanRetainsMultipleInstances(in app: XCUIApplication) {
        let instances = app.buttons.matching(identifier: "plan.detail.instance")
        XCTAssertTrue(instances.firstMatch.waitForExistence(timeout: 5))
        // 详情页是懒加载 List；这里只验证取消停止后仍可进入多期账单，总期数由「以后的 12 期」标题覆盖。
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

/// 账单表单的共用步骤：CreditCardManagerUITests、PlanClarityUITests、BillEntryUITests 都用。
extension XCTestCase {
    /// 点「每月几号」选一天；默认选今天的号，新账单今天到期，首页马上能看到。
    @MainActor
    func chooseDueDay(_ day: Int = Calendar.current.component(.day, from: Date()), in app: XCUIApplication) {
        let picker = app.buttons["plan.form.dueDay"]
        revealInForm(picker, in: app)
        pickDay(day, from: picker, in: app)
    }

    /// 「每月几号」是推入的整页列表：点开、滑到那一号、点一下自动返回。
    @MainActor
    func pickDay(_ day: Int, from picker: XCUIElement, in app: XCUIApplication) {
        picker.tap()
        XCTAssertTrue(app.buttons["1 号"].firstMatch.waitForExistence(timeout: 3), "应打开 1–31 号列表")
        let option = app.buttons["\(day) 号"].firstMatch
        for _ in 0..<6 where !(option.exists && option.isHittable) { app.swipeUp() }
        XCTAssertTrue(option.isHittable, "列表里应有 \(day) 号")
        option.tap()
        XCTAssertTrue(picker.waitForExistence(timeout: 3))
        let shown = picker.label + " " + ((picker.value as? String) ?? "")
        XCTAssertTrue(shown.contains("\(day) 号"), "应已选 \(day) 号：\(shown)")
    }

    /// 展开「更多设置（一般不用填）」。
    @MainActor
    func openMoreSettings(in app: XCUIApplication) {
        let more = app.buttons["plan.form.more"]
        revealInForm(more, in: app)
        let expanded = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "已展开"), object: more)
        // 刚滑动完列表还在减速时，第一下可能只是停住滚动；没展开就再点一次。
        for _ in 0..<2 where more.value as? String != "已展开" {
            more.tap()
            _ = XCTWaiter.wait(for: [expanded], timeout: 2)
        }
        XCTAssertEqual(more.value as? String, "已展开")
    }

    /// 保存新账单并等表单关掉（成功后会先显示约 1.5 秒「已添加，第一次提醒 …」）。
    @MainActor
    func savePlanForm(in app: XCUIApplication) {
        dismissKeyboardIfNeeded(in: app)
        app.buttons["plan.form.save"].tap()
        XCTAssertTrue(app.buttons["plan.form.more"].waitForNonExistence(timeout: 8), "保存后表单应关闭")
    }

    /// 表单是懒加载 List，底部还压着保存栏：先往下找，找不到再往回找，直到能点。
    @MainActor
    func revealInForm(_ element: XCUIElement, in app: XCUIApplication) {
        // 底部固定的保存栏约 100pt 高：贴着它的行点下去会点到「保存」。
        func reachable() -> Bool {
            element.exists && element.isHittable && element.frame.maxY < app.frame.maxY - 110
        }
        // 键盘弹出时列表还会跟着滚，先收起再判断。
        dismissKeyboardIfNeeded(in: app)
        for _ in 0..<6 where !reachable() { app.swipeUp() }
        for _ in 0..<8 where !reachable() { app.swipeDown() }
        XCTAssertTrue(reachable(), "表单里找不到 \(element.identifier)")
    }

    @MainActor
    func dismissKeyboardIfNeeded(in app: XCUIApplication) {
        guard app.keyboards.firstMatch.exists else { return }
        app.buttons["完成"].firstMatch.tap()
        _ = app.keyboards.firstMatch.waitForNonExistence(timeout: 3)
    }
}
