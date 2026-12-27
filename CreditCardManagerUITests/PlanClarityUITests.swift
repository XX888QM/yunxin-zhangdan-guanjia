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
        XCTAssertTrue(instances.firstMatch.label.contains("3,000"), "首期应排在最前：\(instances.firstMatch.label)")
        XCTAssertFalse(instances.firstMatch.label.contains("金额待填"), "首项不能是未来金额待填的那期")
        let later = app.buttons["plan.detail.later"]
        XCTAssertTrue(later.waitForExistence(timeout: 5))
        XCTAssertEqual(later.label, "以后各期（12 期）", "应提前生成当前期和 12 个未来账期")
        XCTAssertEqual(later.value as? String, "已收起")
        XCTAssertFalse(instances.element(boundBy: 1).exists)
        openFuturePeriods(in: app)
        XCTAssertTrue(instances.element(boundBy: 1).waitForExistence(timeout: 5))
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
        XCTAssertTrue(app.buttons["plan.detail.edit"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testClearingStatementDayDoesNotSilentlyReactivateOffset() {
        let app = launchApp()
        app.buttons["bill.add"].tap()
        app.buttons["bill.category.creditCard"].tap()
        chooseDueDay(20, in: app)
        let statement = app.buttons["plan.form.statementDay"]
        revealInForm(statement, in: app)
        pickDay(5, from: statement, in: app)
        openMoreSettings(in: app)
        let offset = app.switches["plan.form.dueRule"]
        revealInForm(offset, in: app)
        offset.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertEqual(offset.value as? String, "1")
        let days = app.textFields["plan.form.dueDaysAfterStatement"]
        revealInForm(days, in: app)
        days.tap()
        days.typeText("20")
        dismissKeyboardIfNeeded(in: app)
        revealInForm(statement, in: app)
        statement.tap()
        let none = app.buttons["未设置"].firstMatch
        XCTAssertTrue(none.waitForExistence(timeout: 4))
        none.tap()
        XCTAssertTrue(statement.waitForExistence(timeout: 4))
        pickDay(5, from: statement, in: app)
        XCTAssertTrue(app.buttons["plan.form.dueDay"].waitForExistence(timeout: 4))
        revealInForm(offset, in: app)
        XCTAssertEqual(offset.value as? String, "0", "重新填入账单日不能恢复上次未显示的推算规则")
        XCTAssertFalse(days.exists)
    }

    @MainActor
    func testSecondTapOnIdenticalInstallmentsOnlyOpensNextPeriod() {
        let app = launchApp()
        app.buttons["bill.add"].tap()
        app.buttons["bill.category.rent"].tap()
        let amount = app.textFields["plan.form.amount"]
        amount.tap()
        amount.typeText("6500")
        chooseDueDay(in: app)
        savePlanForm(in: app)
        openFirstPlan(in: app)
        let action = app.buttons["plan.detail.repay"]
        XCTAssertTrue(action.waitForExistence(timeout: 5))
        XCTAssertTrue(action.label.contains("¥6,500"))
        let originalTitle = action.label
        action.tap()
        XCTAssertTrue(app.buttons["toast.undo"].waitForExistence(timeout: 5))
        XCTAssertTrue(action.label.contains("查看下一期"), action.label)
        XCTAssertTrue(action.label.contains("¥6,500"), action.label)
        XCTAssertNotEqual(action.label, originalTitle)
        XCTAssertTrue(app.buttons["toast.undo"].waitForNonExistence(timeout: 12))
        XCTAssertTrue(action.label.contains("查看下一期"), "撤销条消失后不应自动切换到记录下一期还款")
        action.tap()
        let next = app.buttons["bill.occurrence.quickPay"]
        XCTAssertTrue(next.waitForExistence(timeout: 5), "再次点击只应打开下一期，不能把下一期记为已还清")
        XCTAssertTrue(next.label.contains("¥6,500"), next.label)

        app.navigationBars.buttons.firstMatch.tap()
        let paid = app.buttons.matching(identifier: "plan.detail.instance")
            .matching(NSPredicate(format: "label CONTAINS %@", "已还清")).firstMatch
        XCTAssertTrue(paid.waitForExistence(timeout: 5))
        paid.tap()
        let void = app.buttons["payment.void"].firstMatch
        XCTAssertTrue(void.waitForExistence(timeout: 5))
        void.tap()
        app.alerts["撤销还款？"].buttons["撤销还款"].tap()
        XCTAssertTrue(next.waitForExistence(timeout: 5))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(action.waitForExistence(timeout: 5))
        XCTAssertEqual(action.label, originalTitle, "原账期重新待还后，不能再把它标为下一期")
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
        let confirmation = app.alerts["停止账单？"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 3))
        XCTAssertTrue(confirmation.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "尚未到期且未处理的各期及其提醒将移除")
        ).firstMatch.exists)
        capture("stop-plan-confirmation", in: app)
        confirmation.buttons["取消"].tap()
        app.swipeDown()
        app.swipeDown()
        assertPlanRetainsMultipleInstances(in: app)
        tapPlanAction("plan.detail.stop", in: app)
        app.alerts.buttons["确认停止"].tap()
        app.swipeDown()
        app.swipeDown()
        XCTAssertTrue(app.staticTexts["plan.detail.stopped"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons.matching(identifier: "plan.detail.instance").count, 1)
        XCTAssertFalse(app.buttons["plan.detail.later"].exists, "未处理的未来期已经移除")
        let repay = app.buttons["plan.detail.repay"]
        XCTAssertTrue(repay.exists && repay.isHittable, "不再继续不代表欠款已还清")
        capture("stopped-plan-retained-debt", in: app)
        let edit = planManagementAction("plan.detail.edit", in: app)
        XCTAssertTrue(edit.exists)
        XCTAssertFalse(app.buttons["plan.detail.stop"].exists, "已停止时不再提供停止操作")
        XCTAssertEqual(planManagementAction("plan.detail.resume", in: app).label, "恢复账单")
        tapPlanAction("plan.detail.resume", in: app)
        let resume = app.alerts["恢复账单？"]
        XCTAssertTrue(resume.waitForExistence(timeout: 3))
        capture("resume-plan-confirmation", in: app)
        resume.buttons["取消"].tap()
        XCTAssertTrue(app.staticTexts["plan.detail.stopped"].exists, "取消后仍保持停止")
        tapPlanAction("plan.detail.resume", in: app)
        resume.buttons["恢复"].tap()
        XCTAssertTrue(app.buttons["plan.detail.stop"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["plan.detail.stopped"].exists)
        XCTAssertFalse(app.buttons["plan.detail.resume"].exists)
        assertPlanRetainsMultipleInstances(in: app)
        capture("resumed-plan", in: app)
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
        let changedMonth = beijingCalendar.component(.month, from: Date()) == 1 ? "2 月" : "1 月"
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
        openFuturePeriods(in: app)
        XCTAssertTrue(app.buttons.matching(identifier: "plan.detail.instance").element(boundBy: 1).waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons.matching(identifier: "plan.detail.instance").count, 2)
        tapPlanAction("plan.detail.edit", in: app)
        XCTAssertTrue(limit.waitForExistence(timeout: 5))
        setOccurrenceLimit("1", in: app)
        app.buttons["plan.form.save"].tap()

        let confirmation = app.alerts["确认调整总期数？"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        XCTAssertTrue(confirmation.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "已有记录或已修改的各期不受影响")
        ).firstMatch.exists)
        capture("shorten-installments-confirmation", in: app)
        confirmation.buttons["取消"].tap()
        XCTAssertTrue(limit.waitForExistence(timeout: 5), "取消确认后应留在编辑页，不能保存")
        app.navigationBars.buttons["BackButton"].tap()
        assertPlanRetainsMultipleInstances(in: app)
        XCTAssertEqual(app.buttons.matching(identifier: "plan.detail.instance").count, 2,
                       "取消缩期不能删除未来账期")

        tapPlanAction("plan.detail.edit", in: app)
        XCTAssertTrue(limit.waitForExistence(timeout: 5))
        setOccurrenceLimit("1", in: app)
        app.buttons["plan.form.save"].tap()
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        confirmation.buttons["继续保存"].tap()
        XCTAssertTrue(app.buttons["plan.detail.edit"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons.matching(identifier: "plan.detail.instance").count, 1)
        XCTAssertFalse(app.buttons["plan.detail.later"].exists)
    }

    @MainActor
    func testMonthlyThirtyFirstSurvivesSwitchingThroughOneTime() {
        let app = launchApp()
        app.buttons["bill.add"].tap()
        app.buttons["bill.category.rent"].tap()
        chooseDueDay(31, in: app)
        let preview = app.staticTexts["plan.form.firstDueHint"]
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        let firstDue = preview.label.components(separatedBy: " · ").first
        XCTAssertTrue(firstDue?.contains("首次缴费日") == true, preview.label)
        openMoreSettings(in: app)
        let recurrence = app.buttons["plan.form.recurrence"]
        revealInForm(recurrence, in: app)
        recurrence.tap()
        app.buttons["仅一次"].tap()
        let date = app.descendants(matching: .any).matching(identifier: "plan.form.startDate").firstMatch
        revealInForm(date, in: app)
        XCTAssertFalse(app.buttons["plan.form.dueDay"].exists)

        revealInForm(recurrence, in: app)
        recurrence.tap()
        app.buttons["每月"].tap()
        let dueDay = app.buttons["plan.form.dueDay"]
        revealInForm(dueDay, in: app)
        let selectedDay = dueDay.label + " " + (dueDay.value as? String ?? "")
        XCTAssertTrue(selectedDay.contains("31 号"), selectedDay)
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        XCTAssertEqual(preview.label.components(separatedBy: " · ").first, firstDue)
        if let length = beijingCalendar.range(of: .day, in: .month, for: Date())?.count, length < 31 {
            XCTAssertTrue(preview.label.contains("下一期") && preview.label.contains("31日"), preview.label)
        }
    }

    @MainActor
    func testInsuranceCanChangeFromYearlyToMonthlyInMainForm() {
        let app = launchApp()
        app.buttons["bill.add"].tap()
        let insurance = app.buttons["bill.category.insurance"]
        for _ in 0..<4 where !insurance.isHittable { app.swipeUp() }
        XCTAssertTrue(insurance.isHittable)
        insurance.tap()
        let recurrence = app.buttons.matching(identifier: "plan.form.recurrence")
        XCTAssertTrue(recurrence.firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(recurrence.firstMatch.label.contains("每年"))
        XCTAssertFalse(app.switches["plan.form.repeatYearly"].exists)
        openMoreSettings(in: app)
        XCTAssertEqual(recurrence.count, 1, "同一个表单只应有一个重复周期入口")
        let picker = recurrence.firstMatch
        revealInForm(picker, in: app)
        picker.tap()
        app.buttons["每月"].tap()
        XCTAssertTrue(picker.label.contains("每月"), picker.label)

        let more = app.buttons["plan.form.more"]
        revealInForm(more, in: app)
        more.tap()
        revealInForm(picker, in: app)
        XCTAssertTrue(picker.label.contains("每月"), picker.label)
        XCTAssertEqual(recurrence.count, 1)
    }

    @MainActor
    func testChoosingDayHidesKeyboardAndLeavesSaveTappable() {
        let app = launchApp()
        app.buttons["bill.add"].tap()
        app.buttons["bill.category.rent"].tap()
        let amount = app.textFields["plan.form.amount"]
        let keyboard = app.keyboards.firstMatch
        let save = app.buttons["plan.form.save"]
        let dueDay = app.buttons["plan.form.dueDay"]
        XCTAssertTrue(amount.waitForExistence(timeout: 5))
        amount.tap()
        amount.typeText("6500")
        XCTAssertTrue(keyboard.waitForExistence(timeout: 3))
        dueDay.tap()
        XCTAssertTrue(app.buttons["1 号"].firstMatch.waitForExistence(timeout: 3))
        app.navigationBars["缴费日"].buttons["取消"].tap()
        XCTAssertTrue(dueDay.waitForExistence(timeout: 3))
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 3), "没选就返回时键盘也不能挡住保存")

        amount.tap()
        XCTAssertTrue(keyboard.waitForExistence(timeout: 3))
        pickDay(beijingCalendar.component(.day, from: Date()), from: dueDay, in: app)
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 3), "选完日期应收起键盘")
        XCTAssertTrue(save.isHittable)
        save.tap()
        XCTAssertTrue(app.buttons["plan.form.more"].waitForNonExistence(timeout: 8), "选完日期应能直接保存")
    }

    @MainActor
    func testReminderNamesChooseRepeatUntilUserPicksOne() {
        let app = launchApp()
        app.buttons["bill.add"].tap()
        let reminder = app.buttons["bill.category.reminder"]
        for _ in 0..<4 where !reminder.isHittable { app.swipeUp() }
        reminder.tap()
        let title = app.textFields["plan.form.title"]
        let recurrence = app.buttons["plan.form.recurrence"]
        XCTAssertTrue(recurrence.waitForExistence(timeout: 5))

        func choose(_ name: String, repeats label: String) {
            app.buttons[name].tap()
            XCTAssertEqual(title.value as? String, name)
            XCTAssertTrue(recurrence.label.contains(label), "\(name)：\(recurrence.label)")
        }

        choose("车险", repeats: "每年")
        choose("身份证到期", repeats: "仅一次")
        choose("年检", repeats: "每年")
        choose("驾照换证", repeats: "仅一次")
        choose("信用卡年费", repeats: "每年")
        recurrence.tap()
        app.buttons["每半年"].tap()
        choose("身份证到期", repeats: "每半年")
        choose("车险", repeats: "每半年")
    }

    @MainActor
    func testChoosingNameRepeatOrDateHidesKeyboard() {
        let app = launchApp()
        app.buttons["bill.add"].tap()
        let reminder = app.buttons["bill.category.reminder"]
        for _ in 0..<4 where !reminder.isHittable { app.swipeUp() }
        reminder.tap()
        let title = app.textFields["plan.form.title"]
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 5))

        func startTyping() {
            title.tap()
            XCTAssertTrue(keyboard.waitForExistence(timeout: 3))
        }

        startTyping()
        app.buttons["车险"].tap()
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 3), "点选名称后应收起键盘")

        startTyping()
        let recurrence = app.buttons["plan.form.recurrence"]
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.5))
        for _ in 0..<4 where !recurrence.isHittable || recurrence.frame.maxY > app.buttons["plan.form.save"].frame.minY {
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -80)))
        }
        recurrence.tap()
        app.buttons["每半年"].tap()
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 3), "选完重复周期应收起键盘")

        startTyping()
        app.datePickers["plan.form.dueDate"].firstMatch.tap()
        let day = app.staticTexts[beijingCalendar.component(.day, from: Date()) == 15 ? "16" : "15"].firstMatch
        XCTAssertTrue(day.waitForExistence(timeout: 3))
        day.tap()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.78)).tap()
        XCTAssertTrue(day.waitForNonExistence(timeout: 3))
        XCTAssertFalse(keyboard.waitForExistence(timeout: 2), "选完日期应收起键盘")
        XCTAssertEqual(title.value as? String, "车险", "收起键盘不能丢掉已填的名称")
        XCTAssertTrue(app.buttons["plan.form.save"].isHittable)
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

    @MainActor
    private func tapPlanAction(_ identifier: String, in app: XCUIApplication) {
        waitForNotificationBanner()
        planManagementAction(identifier, in: app).tap()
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
        let later = app.buttons["plan.detail.later"]
        if later.value as? String != "已展开" { openFuturePeriods(in: app) }
        XCTAssertTrue(instances.element(boundBy: 1).waitForExistence(timeout: 5), "取消不能删除未来账期")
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
    /// 首页种子使用模拟器的本地时间，把所有日期限制在当前月份。
    var seededDashboardDaysUntilMonthEnd: Int {
        let calendar = beijingCalendar
        let today = Date()
        return (calendar.range(of: .day, in: .month, for: today)?.count ?? 0) - calendar.component(.day, from: today)
    }

    var seededRentDueLabel: String {
        let offset = min(8, seededDashboardDaysUntilMonthEnd)
        return monthDayLabel(for: beijingCalendar.date(byAdding: .day, value: offset, to: Date())!)
    }

    func monthDayLabel(for date: Date) -> String {
        let parts = beijingCalendar.dateComponents([.month, .day], from: date)
        return "\(parts.month ?? 0)月\(parts.day ?? 0)日"
    }

    @MainActor
    func planManagementAction(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        let action = app.buttons[identifier].firstMatch
        XCTAssertTrue(action.waitForExistence(timeout: 5), "账单详情应直接显示 \(identifier)")
        if !action.isHittable { app.swipeDown() }
        XCTAssertTrue(action.isHittable)
        return action
    }

    @MainActor
    func openFuturePeriods(in app: XCUIApplication) {
        let later = app.buttons["plan.detail.later"]
        for _ in 0..<6 where !later.isHittable { app.swipeUp() }
        XCTAssertTrue(later.isHittable, "计划详情应能展开未来账期")
        XCTAssertEqual(later.value as? String, "已收起")
        later.tap()
        let expanded = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", "已展开"),
            object: later
        )
        XCTAssertEqual(XCTWaiter.wait(for: [expanded], timeout: 5), .completed)
    }

    /// 点「每月几号」选一天；默认选今天的号，新账单今天到期，首页马上能看到。
    @MainActor
    func chooseDueDay(_ day: Int = beijingCalendar.component(.day, from: Date()), in app: XCUIApplication) {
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
        for _ in 0..<6 {
            if option.exists && option.isHittable { break }
            app.swipeUp()
        }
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
        for _ in 0..<6 {
            if reachable() { break }
            app.swipeUp()
        }
        for _ in 0..<8 {
            if reachable() { break }
            app.swipeDown()
        }
        XCTAssertTrue(reachable(), "表单里找不到 \(element.identifier)")
    }

    @MainActor
    func dismissKeyboardIfNeeded(in app: XCUIApplication) {
        guard app.keyboards.firstMatch.exists else { return }
        app.buttons["完成"].firstMatch.tap()
        _ = app.keyboards.firstMatch.waitForNonExistence(timeout: 3)
    }
}

let beijingCalendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
    return calendar
}()

extension PlanClarityUITests {
    @MainActor
    func testResumingLoanAfterChangingDueDayKeepsFirstInstallmentAndTotal() throws {
        let now = Date()
        let today = beijingCalendar.component(.day, from: now)
        let tomorrow = try XCTUnwrap(beijingCalendar.date(byAdding: .day, value: 1, to: now))
        try XCTSkipUnless(today > 1 && beijingCalendar.isDate(now, equalTo: tomorrow, toGranularity: .month),
                          "本月需要同时有已过去的还款日和即将到期的首期")
        let newDay = min(today - 1, 10)
        let app = launchApp()
        app.buttons["bill.add"].tap()
        app.buttons["bill.category.carLoan"].tap()
        let amount = app.textFields["plan.form.amount"]
        amount.tap()
        amount.typeText("100")
        chooseDueDay(today + 1, in: app)
        setOccurrenceLimit("2", in: app)
        savePlanForm(in: app)
        openFirstPlan(in: app)
        let action = app.buttons["plan.detail.repay"]
        XCTAssertTrue(action.waitForExistence(timeout: 5))
        let original = action.label
        XCTAssertTrue(original.contains(monthDayLabel(for: tomorrow)), original)
        tapPlanAction("plan.detail.edit", in: app)
        let picker = app.datePickers["plan.form.startDate"].firstMatch
        revealInForm(picker, in: app)
        picker.tap()
        let option = app.staticTexts[String(newDay)].firstMatch
        XCTAssertTrue(option.waitForExistence(timeout: 5))
        option.tap()
        if option.exists {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.9)).tap()
        }
        XCTAssertTrue(option.waitForNonExistence(timeout: 4))
        savePlanForm(in: app)
        XCTAssertTrue(app.buttons["plan.detail.edit"].waitForExistence(timeout: 6))
        let summary = app.staticTexts["plan.detail.summary"]
        XCTAssertTrue(summary.label.contains("每月\(newDay)日"), summary.label)
        XCTAssertEqual(action.label, original)
        let progress = app.staticTexts["plan.detail.installmentProgress"]
        XCTAssertTrue(progress.label.contains("第 1/2 期"), progress.label)
        tapPlanAction("plan.detail.stop", in: app)
        let stop = app.alerts.buttons["确认停止"]
        XCTAssertTrue(stop.waitForExistence(timeout: 5))
        stop.tap()
        XCTAssertTrue(app.staticTexts["plan.detail.stopped"].waitForExistence(timeout: 5))
        tapPlanAction("plan.detail.resume", in: app)
        let resume = app.alerts.buttons["恢复"]
        XCTAssertTrue(resume.waitForExistence(timeout: 5))
        resume.tap()
        XCTAssertTrue(app.buttons["plan.detail.stop"].waitForExistence(timeout: 5))
        XCTAssertTrue(action.waitForExistence(timeout: 5))
        XCTAssertEqual(action.label, original, "当天停止再恢复后，应保留本月首期的日期和金额")
        XCTAssertTrue(progress.label.contains("第 1/2 期"), progress.label)
        assertPlanRetainsMultipleInstances(in: app)
        XCTAssertEqual(app.buttons.matching(identifier: "plan.detail.instance").count, 2)
    }

    @MainActor
    func testRenamingCardAfterStatementDayChangeKeepsUpcomingPayment() throws {
        let now = Date()
        let today = beijingCalendar.component(.day, from: now)
        let lastDay = try XCTUnwrap(beijingCalendar.range(of: .day, in: .month, for: now)).count
        let dueDay = min(lastDay, max(30, today + 1))
        try XCTSkipUnless((19..<dueDay).contains(today), "新规则的上期应已过期，旧规则的本期仍须在本月到期")
        let expectedDate = try XCTUnwrap(beijingCalendar.date(byAdding: .day, value: dueDay - today, to: now))
        let daysAfterStatement = dueDay - 8
        let app = launchApp()
        app.buttons["bill.add"].tap()
        app.buttons["bill.category.creditCard"].tap()
        let title = app.textFields["plan.form.title"]
        title.tap()
        title.typeText("生活卡")
        chooseDueDay(dueDay, in: app)
        let statement = app.buttons["plan.form.statementDay"]
        revealInForm(statement, in: app)
        pickDay(8, from: statement, in: app)
        openMoreSettings(in: app)
        let offset = app.switches["plan.form.dueRule"]
        revealInForm(offset, in: app)
        offset.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        let days = app.textFields["plan.form.dueDaysAfterStatement"]
        revealInForm(days, in: app)
        days.tap()
        days.typeText(String(daysAfterStatement))
        savePlanForm(in: app)
        openFirstPlan(in: app)
        let action = app.buttons["plan.detail.repay"]
        XCTAssertTrue(action.waitForExistence(timeout: 5))
        let original = action.label
        XCTAssertTrue(original.contains(monthDayLabel(for: expectedDate)), original)
        tapPlanAction("plan.detail.edit", in: app)
        revealInForm(statement, in: app)
        pickDay(24, from: statement, in: app)
        savePlanForm(in: app)
        XCTAssertTrue(app.buttons["plan.detail.edit"].waitForExistence(timeout: 6))
        let summary = app.staticTexts["plan.detail.summary"]
        XCTAssertTrue(summary.label.contains("每月24日"), summary.label)
        XCTAssertEqual(action.label, original)
        let later = app.buttons["plan.detail.later"]
        XCTAssertTrue(later.waitForExistence(timeout: 5))
        let futureCount = later.label
        tapPlanAction("plan.detail.edit", in: app)
        revealInForm(title, in: app)
        title.tap()
        title.typeText("2")
        dismissKeyboardIfNeeded(in: app)
        let renamed = try XCTUnwrap(title.value as? String)
        XCTAssertTrue(renamed.contains("2"), renamed)
        savePlanForm(in: app)
        XCTAssertTrue(app.navigationBars[renamed].waitForExistence(timeout: 6))
        XCTAssertTrue(action.waitForExistence(timeout: 5))
        XCTAssertEqual(action.label, original, "仅修改信用卡名称不应移除本月尚未到期的账单")
        XCTAssertEqual(later.label, futureCount, "仅修改信用卡名称不应减少以后各期")
        XCTAssertTrue(summary.label.contains("每月24日"), summary.label)
    }
}
