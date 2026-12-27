import XCTest

final class CreditCardManagerUITests: XCTestCase {
    @MainActor
    func testAppDisplaysTitle() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing"]
        app.launch()

        XCTAssertTrue(app.staticTexts["云鑫账单管家"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["onboarding.quickCard"].label, "添加信用卡")
        XCTAssertEqual(app.buttons["onboarding.start"].label, "进入应用")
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
    func testOnboardingElderModeToggle() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing"]
        app.launch()
        let elder = app.switches["onboarding.elderMode"]
        XCTAssertTrue(elder.waitForExistence(timeout: 5))
        XCTAssertEqual(elder.value as? String, "0")
        elder.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        wait(for: elder, value: "1")
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "引导页大字模式"
        screenshot.lifetime = .keepAlways
        add(screenshot)

        let start = app.buttons["onboarding.start"]
        for _ in 0..<4 where !start.isHittable { app.swipeUp() }
        start.tap()
        app.tabBars.buttons["我的"].tap()
        let settingsElder = app.switches["settings.elderMode"]
        scrollUntilVisible(settingsElder, in: app)
        XCTAssertEqual(settingsElder.value as? String, "1", "引导页打开的大字模式到「我的」里也是开着的")
    }

    @MainActor
    func testOnboardingQuickCardSavesAndShowsFirstReminder() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-notifications-authorized"]
        app.launch()
        let quickCard = app.buttons["onboarding.quickCard"]
        XCTAssertTrue(quickCard.waitForExistence(timeout: 5))
        quickCard.tap()

        let save = app.buttons["onboarding.quick.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        save.tap()
        XCTAssertTrue(app.staticTexts["onboarding.quick.error"].waitForExistence(timeout: 3), "没选银行不能保存")

        type("1234", into: app.textFields["onboarding.quick.lastFour"])
        app.buttons["招商银行"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3), "点选银行后应收起键盘")
        XCTAssertEqual(app.textFields["onboarding.quick.bank"].value as? String, "招商银行")
        pickDay(beijingCalendar.component(.day, from: Date()), from: app.buttons["onboarding.quick.dueDay"], in: app)
        save.tap()

        XCTAssertTrue(app.staticTexts["onboarding.quick.firstReminder"].waitForExistence(timeout: 5))
        let done = app.buttons["onboarding.quick.done"]
        // 加完卡后下滑不能关掉弹层：否则回到引导页再点加卡会重复建一张。
        app.navigationBars["添加完成"].swipeDown(velocity: .fast)
        XCTAssertTrue(done.waitForExistence(timeout: 2))
        XCTAssertTrue(done.isHittable)
        done.tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "招商银行信用卡"))
            .firstMatch.waitForExistence(timeout: 5), "今天到期的卡应出现在待办")
    }

    @MainActor
    func testOnboardingQuickCardShowsMissingFieldAboveSaveButton() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-ui-testing", "-ui-notifications-authorized",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"
        ]
        app.launch()
        let quickCard = app.buttons["onboarding.quickCard"]
        XCTAssertTrue(quickCard.waitForExistence(timeout: 5))
        scrollToExistence(of: quickCard, in: app)
        quickCard.tap()

        let save = app.buttons["onboarding.quick.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        save.tap()
        let error = app.staticTexts["onboarding.quick.error"]
        XCTAssertTrue(error.waitForExistence(timeout: 3), "漏填时应马上看到原因")
        XCTAssertEqual(error.label, "请选择或填写发卡银行")
        XCTAssertTrue(error.isHittable)
        XCTAssertLessThanOrEqual(error.frame.maxY, save.frame.minY, "提示不能被保存按钮挡住")

        app.buttons["招商银行"].tap()
        XCTAssertTrue(error.waitForNonExistence(timeout: 3), "补填后不应再留着旧提示")
        let lastFour = app.textFields["onboarding.quick.lastFour"]
        let bottomBar = app.staticTexts["保存后可授权发送通知，以接收还款提醒。"]
        for _ in 0..<8 where !lastFour.exists || lastFour.frame.maxY > bottomBar.frame.minY {
            app.swipeUp(velocity: .slow)
        }
        type("1234", into: lastFour)
        wait(for: lastFour, value: "1234")
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 3))
        XCTAssertTrue(bottomBar.waitForNonExistence(timeout: 3))
        let keyboardSave = app.buttons["onboarding.quick.save"]
        XCTAssertTrue(keyboardSave.isHittable)
        XCTAssertLessThanOrEqual(keyboardSave.frame.maxY, keyboard.frame.minY)
        keyboardSave.tap()
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 3))
        XCTAssertTrue(error.waitForExistence(timeout: 3), "打字时保存也应看到原因")
        XCTAssertEqual(error.label, "请选择还款日")
        XCTAssertTrue(error.isHittable)
        XCTAssertLessThanOrEqual(error.frame.maxY, save.frame.minY)
    }

    @MainActor
    func testCanAddPlanAndRecordPartialThenFullRepayment() {
        let app = launchCompletedApp(arguments: ["-ui-testing", "-ui-notifications-authorized"])

        app.tabBars.buttons["待办"].tap()
        app.buttons["bill.add"].tap()
        XCTAssertTrue(app.buttons["bill.category.mortgage"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["bill.category.carLoan"].exists)
        app.buttons["bill.category.rent"].tap()
        type("1000", into: app.textFields["plan.form.amount"])
        chooseDueDay(in: app)
        openMoreSettings(in: app)
        let recurrence = app.buttons["plan.form.recurrence"]
        revealInForm(recurrence, in: app)
        recurrence.tap()
        app.buttons["仅一次"].tap()
        XCTAssertTrue(recurrence.label.contains("仅一次"))
        savePlanForm(in: app)

        // 等添加页返回，再从待办进入详情记录部分还款。
        let card = app.buttons["home.bill.open"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        XCTAssertTrue(card.isHittable)
        card.tap()
        let partialRepay = app.buttons["bill.occurrence.repay"]
        XCTAssertTrue(partialRepay.waitForExistence(timeout: 5))
        partialRepay.tap()
        XCTAssertTrue(app.buttons["bill.repayment.cancel"].waitForExistence(timeout: 5))
        app.segmentedControls.buttons["部分还款"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["bill.repayment.date"].exists)
        XCTAssertTrue(app.textFields["bill.repayment.note"].exists)
        type("400", into: app.textFields["bill.repayment.amount"])
        let note = app.descendants(matching: .any)["bill.repayment.note"].firstMatch
        let save = app.buttons["bill.repayment.save"]
        XCTAssertFalse(note.frame.intersects(save.frame), "备注输入区域不能与保存按钮重叠")
        let keyboard = app.keyboards.firstMatch
        if keyboard.exists, note.frame.maxY >= keyboard.frame.minY { app.swipeUp() }
        XCTAssertTrue(note.isHittable)
        note.tap()
        XCTAssertTrue(save.exists, "点备注不能触发保存")
        app.typeText("首笔")
        XCTAssertEqual(note.value as? String, "首笔")
        attachRepaymentScreenshot("键盘展开时填写还款备注", in: app)
        save.tap()

        // 记了一部分后，详情页的一步还清按钮显示剩下的金额。
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "600")).firstMatch.waitForExistence(timeout: 5))

        partialRepay.tap()
        app.segmentedControls.buttons["部分还款"].tap()
        type("700", into: app.textFields["bill.repayment.amount"])
        app.buttons["bill.repayment.save"].tap()
        XCTAssertTrue(app.staticTexts["bill.repayment.error"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["bill.repayment.error"].label.contains("不能超过"))
        app.buttons["bill.repayment.cancel"].tap()

        let quickPay = app.buttons["bill.occurrence.quickPay"]
        XCTAssertTrue(quickPay.waitForExistence(timeout: 5))
        XCTAssertTrue(quickPay.label.contains("600"))
        quickPay.tap()
        XCTAssertTrue(app.descendants(matching: .any)["toast"].waitForExistence(timeout: 5))
        XCTAssertTrue(quickPay.waitForNonExistence(timeout: 5), "还清后不再显示还款按钮")
        let firstPayment = app.buttons.matching(identifier: "payment.row")
            .matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "首笔", "400")).firstMatch
        scrollToExistence(of: firstPayment, in: app)
        XCTAssertTrue(firstPayment.exists, "首笔的金额和备注必须保留在同一条流水上")

        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["home.empty"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testHomeFullRepaymentCanBeCorrectedFromRecentPayments() {
        let app = launchCompletedApp(arguments: [
            "-ui-testing", "-ui-seed-dashboard", "-ui-notifications-authorized"
        ])
        let repay = app.buttons.matching(identifier: "dashboard.bill.repay")
            .matching(NSPredicate(format: "label CONTAINS %@", "日常卡")).firstMatch
        scrollToExistence(of: repay, in: app)
        XCTAssertTrue(repay.label.contains("全额还款"), repay.label)
        XCTAssertTrue(repay.label.contains("1,000"), repay.label)
        attachRepaymentScreenshot("待办记录全额还款前", in: app)
        repay.tap()

        let viewBill = app.buttons["toast.viewBill"]
        XCTAssertTrue(viewBill.waitForExistence(timeout: 5), "还清回执应允许查看本期")
        attachRepaymentScreenshot("全额还款成功与查看本期", in: app)
        viewBill.tap()
        let summary = app.descendants(matching: .any)["bill.occurrence.summary"].firstMatch
        XCTAssertTrue(summary.waitForExistence(timeout: 5))
        XCTAssertTrue(summary.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "已还清 ¥1,000"))
            .firstMatch.exists, "回执应打开刚还清的 1,000 元账期")
        app.navigationBars.buttons.firstMatch.tap()

        let outstanding = app.staticTexts["dashboard.outstanding"]
        scrollUntilVisible(outstanding, in: app)
        XCTAssertTrue(outstanding.label.contains("人民币 6,500 元"), outstanding.label)
        XCTAssertFalse(repay.exists, "已还清的账期应从待办移除")
        let recent = app.buttons.matching(identifier: "home.recentPayment")
            .matching(NSPredicate(format: "label CONTAINS %@", "日常卡")).firstMatch
        scrollToExistence(of: recent, in: app)
        XCTAssertTrue(recent.label.contains("1,000"), recent.label)
        XCTAssertTrue(recent.label.contains("本期已还清"), recent.label)
        attachRepaymentScreenshot("最近还款流水", in: app)
        recent.tap()
        XCTAssertTrue(summary.waitForExistence(timeout: 5), "最近还款应打开对应账期")
        let editPayment = app.buttons["payment.edit"].firstMatch
        scrollToExistence(of: editPayment, in: app)
        editPayment.tap()
        let amount = app.textFields["payment.edit.amount"]
        XCTAssertTrue(amount.waitForExistence(timeout: 5), "单期详情应能直接修改还款")
        let original = amount.value as? String ?? ""
        XCTAssertEqual(original, "1000")
        amount.tap()
        amount.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: original.count) + "400.25")
        XCTAssertEqual(amount.value as? String, "400.25")
        app.buttons["payment.edit.save"].tap()
        XCTAssertTrue(amount.waitForNonExistence(timeout: 5))

        let quickPay = app.buttons["bill.occurrence.quickPay"]
        XCTAssertTrue(quickPay.waitForExistence(timeout: 5))
        XCTAssertTrue(quickPay.label.contains("599.75"), quickPay.label)
        app.navigationBars.buttons.firstMatch.tap()
        scrollToExistence(of: recent, in: app)
        XCTAssertTrue(recent.label.contains("400.25"), recent.label)
        XCTAssertTrue(recent.label.contains("本期待还"), recent.label)
        XCTAssertTrue(recent.label.contains("599.75"), recent.label)

        let partial = app.buttons.matching(identifier: "home.bill.partial")
            .matching(NSPredicate(format: "label CONTAINS %@", "日常卡")).firstMatch
        scrollUntilVisible(outstanding, in: app)
        XCTAssertTrue(outstanding.label.contains("人民币 7,099.75 元"), outstanding.label)
        scrollToExistence(of: partial, in: app)
        partial.tap()
        let partialMode = app.segmentedControls.buttons["部分还款"]
        XCTAssertTrue(partialMode.waitForExistence(timeout: 5))
        XCTAssertTrue(partialMode.isSelected, "待办的部分还款入口应直接选中部分还款")
        app.buttons["bill.repayment.cancel"].tap()
        XCTAssertTrue(partial.waitForExistence(timeout: 5), "取消追加还款应保留剩余的待办")
    }

    @MainActor
    func testCanAddMonthlyFixedRentPlan() {
        let app = launchCompletedApp(arguments: ["-ui-testing"])

        app.tabBars.buttons["待办"].tap()
        app.buttons["bill.add"].tap()
        app.buttons["bill.category.rent"].tap()
        type("6500", into: app.textFields["plan.form.amount"])
        chooseDueDay(in: app)
        app.buttons["plan.form.save"].tap()

        XCTAssertTrue(app.staticTexts["房租"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testNewPlanRejectsFractionalCentAmount() {
        let app = launchCompletedApp(arguments: ["-ui-testing"])
        app.buttons["bill.add"].tap()
        app.buttons["bill.category.rent"].tap()
        type("1.005", into: app.textFields["plan.form.amount"])
        chooseDueDay(in: app)
        app.buttons["plan.form.save"].tap()
        let error = app.staticTexts["plan.form.error"]
        XCTAssertTrue(error.waitForExistence(timeout: 5))
        XCTAssertTrue(error.label.contains("最多保留两位小数"))
    }

    @MainActor
    func testNewPlanRejectsExplicitZeroAmount() {
        let app = launchCompletedApp(arguments: ["-ui-testing"])
        app.buttons["bill.add"].tap()
        app.buttons["bill.category.rent"].tap()
        type("0", into: app.textFields["plan.form.amount"])
        chooseDueDay(in: app)
        app.buttons["plan.form.save"].tap()
        let error = app.staticTexts["plan.form.error"]
        XCTAssertTrue(error.waitForExistence(timeout: 5))
        XCTAssertTrue(error.label.contains("金额必须大于 0"), error.label)
    }

    @MainActor
    func testCreditCardPerOccurrencePlanShowsPendingAmount() {
        let app = launchCompletedApp(arguments: ["-ui-testing"])

        app.tabBars.buttons["待办"].tap()
        app.buttons["bill.add"].tap()
        app.buttons["bill.category.creditCard"].tap()
        type("招行信用卡", into: app.textFields["plan.form.title"])
        chooseDueDay(in: app)
        app.buttons["plan.form.save"].tap()

        let card = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "招行信用卡")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["dashboard.bill.fillAndPay"].firstMatch.waitForExistence(timeout: 5),
                      "金额未填的信用卡应能一步记已还")
    }

    @MainActor
    func testDashboardShowsTotalsAndPendingAmountWithoutCategoryFilters() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-seed-dashboard"]
        app.launch()
        completeOnboarding(in: app)

        XCTAssertEqual(app.tabBars.buttons.count, 3)
        XCTAssertTrue(app.tabBars.buttons["待办"].exists)
        XCTAssertTrue(app.tabBars.buttons["账单"].exists)
        XCTAssertTrue(app.tabBars.buttons["我的"].exists)

        let outstanding = app.staticTexts["dashboard.outstanding"]
        XCTAssertTrue(outstanding.waitForExistence(timeout: 5))
        XCTAssertTrue(outstanding.label.contains("人民币 7,500 元"))
        let fill = app.buttons["dashboard.bill.fillAndPay"].firstMatch
        scrollToExistence(of: fill, in: app)
        XCTAssertTrue(fill.label.contains("招行信用卡"), fill.label)
        assertSeededRentSection(in: app)
    }

    @MainActor
    func testHomeShowsNearestDueBillAndItsReminderOnFirstScreen() {
        let app = launchCompletedApp(arguments: [
            "-ui-testing", "-ui-seed-dashboard", "-ui-notifications-authorized"
        ])
        let calendar = beijingCalendar
        let today = Date()
        let daysLeft = seededDashboardDaysUntilMonthEnd
        let nearestDate = calendar.date(byAdding: .day, value: min(3, daysLeft), to: today)!
        let expectedName = daysLeft > 3 ? "招行信用卡" : ["日常卡", "房租"].sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        }[0]
        let nextBill = app.buttons["home.nextBill"]
        XCTAssertTrue(nextBill.waitForExistence(timeout: 5))
        XCTAssertTrue(nextBill.isHittable, "首屏应可直接打开最近到期账单")
        XCTAssertTrue(nextBill.label.hasPrefix("最近还款日"), nextBill.label)
        XCTAssertTrue(nextBill.label.contains(monthDayLabel(for: nearestDate)), nextBill.label)
        XCTAssertTrue(nextBill.label.contains(expectedName), nextBill.label)
        let expectedAmount = daysLeft > 3 ? "金额待填" : (expectedName == "房租" ? "6,500" : "1,000")
        XCTAssertTrue(nextBill.label.contains(expectedAmount), nextBill.label)

        let reminder = app.buttons["home.nextReminder"]
        XCTAssertTrue(reminder.waitForExistence(timeout: 5))
        XCTAssertTrue(reminder.isHittable, "首屏应可查看本期提醒安排")
        let fireDate = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: nearestDate)!
        let expectedReminder = fireDate <= today ? "当天提醒时间已过" : "到期当天 09:00 已安排提醒"
        let expectedState = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS %@", expectedReminder),
            object: reminder
        )
        XCTAssertEqual(XCTWaiter.wait(for: [expectedState], timeout: 10), .completed, reminder.label)
        XCTAssertLessThan(nextBill.frame.minY, reminder.frame.minY)
        reminder.tap()
        let settings = app.navigationBars["通知"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.buttons.firstMatch.tap()
        XCTAssertTrue(nextBill.waitForExistence(timeout: 5))
        nextBill.tap()

        XCTAssertTrue(app.navigationBars[expectedName].waitForExistence(timeout: 5))
        let summary = app.descendants(matching: .any)["bill.occurrence.summary"].firstMatch
        XCTAssertTrue(summary.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", expectedAmount))
            .firstMatch.waitForExistence(timeout: 5), "首卡应进入对应金额状态的单期详情")
    }

    @MainActor
    func testHomeSectionTitleScrollsAwayWithItsCards() throws {
        let app = launchCompletedApp(arguments: [
            "-ui-testing", "-ui-seed-dashboard", "-ui-seed-multiple-occurrences", "-ui-seed-sensitive-plan",
            "-ui-notifications-authorized"
        ])
        let title = app.staticTexts["home.section.today"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.7))
        let end = start.withOffset(CGVector(dx: 0, dy: -app.frame.height * 0.1))
        var checkedFrames = 0
        for _ in 0..<12 {
            var nodes = [try app.snapshot()]
            var titleFrame: CGRect?
            var cardFrame: CGRect?
            while let node = nodes.popLast() {
                if node.identifier == "home.section.today", node.elementType == .staticText {
                    titleFrame = node.frame
                } else if node.identifier == "home.bill.open", node.elementType == .button, node.label.contains("逾期3期") {
                    cardFrame = node.frame
                }
                nodes.append(contentsOf: node.children)
            }
            if let titleFrame, let cardFrame {
                XCTAssertLessThanOrEqual(titleFrame.maxY, cardFrame.minY, "分组标题不能压在账单上")
                checkedFrames += 1
            }
            if checkedFrames > 0 && titleFrame == nil { break }
            start.press(forDuration: 0.05, thenDragTo: end,
                        withVelocity: .slow, thenHoldForDuration: 0.3)
        }
        XCTAssertGreaterThan(checkedFrames, 1, "滚动前后均应检查分组标题和首张账单的位置")
        XCTAssertFalse(title.exists && title.isHittable, "分组标题应随账单一起滚走")
    }

    @MainActor
    func testHomeSummaryDoesNotRepeatTheSameNumbers() {
        let app = launchCompletedApp(arguments: [
            "-ui-testing", "-ui-seed-multiple-occurrences", "-ui-notifications-authorized"
        ])
        let next = app.buttons["home.nextBill"]
        XCTAssertTrue(next.waitForExistence(timeout: 5))
        XCTAssertTrue(next.label.contains("6,500") && next.label.contains("今日到期"), next.label)
        let today = NSPredicate(format: "label BEGINSWITH %@ OR label CONTAINS %@", "今日应还", "笔，共")
        XCTAssertFalse(app.staticTexts.matching(today).firstMatch.exists, "今天只有一笔时，金额已在最近还款日里显示")
        XCTAssertEqual(app.staticTexts["dashboard.overdue"].label, "含逾期 ¥17,500")
    }

    @MainActor
    func testDashboardSupportsAccessibilityXXXLText() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-ui-testing",
            "-ui-seed-dashboard",
            // 通知被拒时每次回前台都会弹「部分提醒没排上」，会挡住下面的可点判断。
            "-ui-notifications-authorized",
            "-UIPreferredContentSizeCategoryName",
            "UICTContentSizeCategoryAccessibilityXXXL"
        ]
        app.launch()

        let skipFaceID = app.buttons["onboarding.start"]
        XCTAssertTrue(skipFaceID.waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(skipFaceID.frame.height, 44)
        skipFaceID.tap()

        let nextBill = app.buttons["home.nextBill"]
        XCTAssertTrue(nextBill.waitForExistence(timeout: 5))
        XCTAssertTrue(nextBill.isHittable, "最大字号下首屏应能打开最近到期账单")
        let outstanding = app.staticTexts["dashboard.outstanding"]
        scrollUntilVisible(outstanding, in: app)
        XCTAssertTrue(outstanding.label.contains("人民币 7,500 元"))
        XCTAssertTrue(outstanding.isHittable, "最大字号下本月还要还仍要看得到")
        // 最大字号时卡片竖排，按钮占满一行，仍能滚到并点到。
        let fill = app.buttons["dashboard.bill.fillAndPay"].firstMatch
        scrollUntilVisible(fill, in: app)
        XCTAssertGreaterThanOrEqual(fill.frame.height, 44)
        XCTAssertGreaterThan(fill.frame.width, app.frame.width * 0.6, "竖排时按钮应占满一行")
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "首页最大字号"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    @MainActor
    func testDashboardShowsMultipleOccurrencesOfSamePlan() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-ui-testing",
            "-ui-seed-multiple-occurrences",
            "-ui-seed-future-occurrence"
        ]
        app.launch()
        completeOnboarding(in: app)

        let overdue = app.staticTexts["dashboard.overdue"]
        XCTAssertTrue(overdue.waitForExistence(timeout: 5))
        // 已逾期 = 各逾期期剩余金额之和：6500 + 4500 + 6500 = 17500
        XCTAssertTrue(overdue.label.contains("17,500"), "已逾期应为各期剩余金额总和，实际 \(overdue.label)")
        // 全部待还 = 逾期 + 当前未还：17500 + 6500 = 24000
        let outstanding = app.staticTexts["dashboard.outstanding"]
        XCTAssertTrue(outstanding.label.contains("24,000"), "全部待还金额应正确，实际 \(outstanding.label)")

        // 分别定位列表里的本期和合并逾期卡，首屏的最近还款日卡不参与这两个断言。
        let rentCards = app.buttons.matching(identifier: "home.bill.open")
            .matching(NSPredicate(format: "label CONTAINS %@", "房租"))
        let current = rentCards.matching(
            NSPredicate(format: "label CONTAINS %@", monthDayLabel(for: Date()) + "还款")
        ).firstMatch
        scrollToExistence(of: current, in: app)
        let overdueCard = rentCards.matching(NSPredicate(format: "label CONTAINS %@", "逾期3期")).firstMatch
        scrollUntilVisible(overdueCard, in: app)
        overdueCard.tap()
        let managePlan = app.buttons["bill.occurrence.managePlan"]
        scrollToExistence(of: managePlan, in: app)
        managePlan.tap()
        let instances = app.buttons.matching(identifier: "plan.detail.instance")
        XCTAssertTrue(instances.element(boundBy: 0).waitForExistence(timeout: 5))
        let later = app.buttons["plan.detail.later"]
        scrollToExistence(of: later, in: app)
        XCTAssertTrue(later.label.contains("1 期"), later.label)
        let futureDueDate = beijingCalendar.date(byAdding: .day, value: 31, to: Date())!
        // 跨年时「1月12日」也会匹配「11月12日」，从完整日期起始处匹配。
        let year = beijingCalendar.component(.year, from: futureDueDate)
        let prefix = year == beijingCalendar.component(.year, from: Date()) ? "" : "\(year)年"
        let future = instances.matching(NSPredicate(format: "label BEGINSWITH %@", prefix + monthDayLabel(for: futureDueDate))).firstMatch
        XCTAssertEqual(later.value as? String, "已收起")
        XCTAssertFalse(future.exists, "未来账期应默认收起")
        openFuturePeriods(in: app)
        scrollToExistence(of: future, in: app)
    }

    @MainActor
    func testDeniedNotificationsShowSettingsRecovery() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-notifications-denied"]
        app.launch()
        completeOnboarding(in: app)

        app.tabBars.buttons["我的"].tap()
        let entry = app.buttons["settings.defaultReminder"]
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        entry.tap()

        XCTAssertTrue(app.staticTexts["settings.notification.denied"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["settings.notification.openSystemSettings"].exists)
    }

    @MainActor
    func testDeniedNotificationsShowRecoveryOnHomeWithoutBlockingManualFeatures() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-seed-dashboard", "-ui-notifications-denied"]
        app.launch()
        completeOnboarding(in: app)

        XCTAssertTrue(app.staticTexts["home.notification.denied"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["home.notification.denied"].label, "通知已关闭")
        XCTAssertTrue(app.buttons["home.nextBill"].exists)
        XCTAssertTrue(app.buttons["home.nextReminder"].waitForNonExistence(timeout: 5), "同一屏只提示一次通知已关闭")
        XCTAssertTrue(app.buttons["home.notification.openSystemSettings"].exists)
        XCTAssertTrue(app.tabBars.buttons["tab.bills"].isEnabled)
        XCTAssertTrue(app.tabBars.buttons["tab.profile"].isEnabled)
    }

    @MainActor
    func testReminderSettingsStartWithDefaultFrequencyAndPrivacy() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-notifications-authorized"]
        app.launch()
        completeOnboarding(in: app)

        app.tabBars.buttons["我的"].tap()
        let reminderEntry = app.descendants(matching: .any)["settings.defaultReminder"]
        XCTAssertTrue(reminderEntry.waitForExistence(timeout: 5))
        reminderEntry.tap()
        XCTAssertTrue(app.navigationBars["通知"].waitForExistence(timeout: 5))

        // 新启动 suite 清空后默认每天一次 + 仅显示名称（accessibilityValue + 预览）
        let overdue = app.descendants(matching: .any)["notification.settings.overdueFrequency"]
        scrollUntilVisible(overdue, in: app)
        let overdueValue = overdue.value as? String ?? ""
        XCTAssertTrue(
            overdueValue.contains("每天一次") || overdue.label.contains("每天一次"),
            "默认逾期频率应为每天一次，value=\(overdueValue) label=\(overdue.label)"
        )
        let privacy = app.descendants(matching: .any)["notification.settings.privacyMode"]
        scrollUntilVisible(privacy, in: app)
        let privacyValue = privacy.value as? String ?? ""
        XCTAssertTrue(
            privacyValue.contains("仅显示名称") || privacy.label.contains("仅显示名称"),
            "默认隐私应为仅显示名称，value=\(privacyValue) label=\(privacy.label)"
        )
        let preview = app.descendants(matching: .any)["notification.settings.preview"]
        scrollUntilVisible(preview, in: app)
        XCTAssertTrue(preview.label.contains("房租"), "默认隐藏金额预览应含账单名")
        XCTAssertFalse(preview.label.contains("¥"), "默认隐藏金额预览不应含金额符号")
        XCTAssertFalse(preview.label.contains("6500"))
    }

    @MainActor
    func testReminderSettingsOverdueFrequencyPrivacyPreviewAndPersistence() {
        executionTimeAllowance = 120
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-notifications-authorized"]
        app.launch()
        completeOnboarding(in: app)

        app.tabBars.buttons["我的"].tap()
        let reminderEntry = app.descendants(matching: .any)["settings.defaultReminder"]
        XCTAssertTrue(reminderEntry.waitForExistence(timeout: 5))
        reminderEntry.tap()

        XCTAssertTrue(app.navigationBars["通知"].waitForExistence(timeout: 5))

        // 菜单 Picker：点开菜单选一项，不进子页。
        selectNavigationPickerOption(
            identifier: "notification.settings.overdueFrequency",
            option: "关闭",
            in: app
        )
        let overdueOff = app.staticTexts["notification.settings.overdueOffWarning"]
        XCTAssertTrue(overdueOff.waitForExistence(timeout: 5), "关闭逾期提醒要显示警告")
        selectNavigationPickerOption(
            identifier: "notification.settings.overdueFrequency",
            option: "每天一次",
            in: app
        )
        XCTAssertTrue(overdueOff.waitForNonExistence(timeout: 5))
        selectNavigationPickerOption(
            identifier: "notification.settings.privacyMode",
            option: "不显示名称和金额",
            in: app
        )

        let preview = app.descendants(matching: .any)["notification.settings.preview"]
        scrollUntilVisible(preview, in: app)
        assertFullyPrivatePreview(preview.label)

        // 快速连续切换隐私模式，最终以最后一次为准
        selectNavigationPickerOption(
            identifier: "notification.settings.privacyMode",
            option: "显示名称和金额",
            in: app
        )
        selectNavigationPickerOption(
            identifier: "notification.settings.privacyMode",
            option: "仅显示名称",
            in: app
        )
        selectNavigationPickerOption(
            identifier: "notification.settings.privacyMode",
            option: "不显示名称和金额",
            in: app
        )
        assertFullyPrivatePreview(
            app.descendants(matching: .any)["notification.settings.preview"].label
        )

        // 返回再进入，UserDefaults 保留
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(reminderEntry.waitForExistence(timeout: 5))
        reminderEntry.tap()
        XCTAssertTrue(app.navigationBars["通知"].waitForExistence(timeout: 5))
        let previewAgain = app.descendants(matching: .any)["notification.settings.preview"]
        scrollUntilVisible(previewAgain, in: app)
        assertFullyPrivatePreview(previewAgain.label)

        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(reminderEntry.waitForExistence(timeout: 5))
    }

    @MainActor
    private func selectNavigationPickerOption(
        identifier: String,
        option: String,
        in app: XCUIApplication
    ) {
        let picker = app.descendants(matching: .any)[identifier]
        scrollUntilVisible(picker, in: app)
        picker.tap()
        let choice = app.buttons[option].firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 5), "菜单里找不到选项 \(option)")
        choice.tap()
        XCTAssertTrue(choice.waitForNonExistence(timeout: 5), "选完 \(option) 菜单应收起")
        XCTAssertTrue(app.navigationBars["通知"].exists, "菜单选择不应离开通知页")
    }

    private func assertFullyPrivatePreview(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(
            label.contains("您有一笔账单即将到期") || label.contains("请打开应用查看"),
            "完全隐藏模式预览应显示通用文案，实际=\(label)",
            file: file,
            line: line
        )
        XCTAssertFalse(label.contains("房租"), "完全隐藏不得出现账单名称", file: file, line: line)
        XCTAssertFalse(label.contains("¥"), "完全隐藏不得出现金额", file: file, line: line)
        XCTAssertFalse(label.contains("6500"), file: file, line: line)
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
        XCTAssertTrue(app.staticTexts["无需注册账号，本应用不设服务器。"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "保存在本机")).firstMatch.exists)
        app.navigationBars.buttons.firstMatch.tap()

        let backupEntry = app.buttons["settings.backup"]
        app.swipeDown()
        scrollToExistence(of: backupEntry, in: app)
        backupEntry.tap()
        let clearButton = app.buttons["settings.clearData"]
        scrollToExistence(of: clearButton, in: app)
        clearButton.tap()
        XCTAssertTrue(app.staticTexts["清空全部数据？"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.alerts.buttons["先导出备份"].exists, "从没备份过时，清空前先给导出备份的机会")
        app.buttons["取消"].tap()

        app.tabBars.buttons["待办"].tap()
        XCTAssertTrue(
            app.staticTexts["dashboard.outstanding"].label.contains("人民币 7,500 元")
        )

        app.tabBars.buttons["我的"].tap()
        scrollToExistence(of: clearButton, in: app)
        clearButton.tap()
        app.alerts.buttons["清空全部数据"].tap()
        XCTAssertTrue(app.staticTexts["全部数据已清空。"].waitForExistence(timeout: 5))
        app.alerts["备份与恢复"].buttons["确定"].tap()

        app.tabBars.buttons["待办"].tap()
        XCTAssertTrue(app.staticTexts["home.empty"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testLockScreenShowsDeviceAuthenticationCopy() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-app-lock"]
        app.launch()

        // active 锁屏：不得有窗口级/视图级遮罩盖住可点按钮
        XCTAssertFalse(app.descendants(matching: .any)["privacy.window.shield"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["privacy.view.shield"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["lock.screen"].waitForExistence(timeout: 5)
            || app.staticTexts["已锁定"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["验证身份后即可查看账单"].waitForExistence(timeout: 5))
        let unlock = app.buttons["lock.unlock"].firstMatch
        XCTAssertTrue(unlock.waitForExistence(timeout: 5))
        XCTAssertTrue(unlock.isHittable, "解锁按钮必须可点，不能被遮罩挡住")
        XCTAssertFalse(app.buttons["使用 Face ID 解锁"].exists)

        unlock.tap()
        let error = app.staticTexts["lock.error"].firstMatch
        XCTAssertTrue(error.waitForExistence(timeout: 5), "认证失败应显示 lock.error")
        XCTAssertTrue(unlock.waitForExistence(timeout: 2))
        XCTAssertTrue(unlock.isHittable)
        unlock.tap()
        XCTAssertTrue(error.waitForExistence(timeout: 5))
        XCTAssertTrue(unlock.isHittable)
    }

    @MainActor
    func testWindowPrivacyShieldCoversOpenRepaySheet() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-ui-testing",
            "-ui-seed-dashboard",
            "-ui-notifications-authorized",
            "-ui-auto-present-repay-sheet",
            "-ui-enable-window-shield-test-trigger"
        ]
        app.launch()

        let sheet = app.descendants(matching: .any)["repayment.sheet"].firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 8), "repayment.sheet 必须已打开")
        let remaining = app.descendants(matching: .any)["bill.repayment.remaining"].firstMatch
        XCTAssertTrue(remaining.waitForExistence(timeout: 5), "还款 Sheet 金额必须存在")

        let trigger = app.buttons["ui.trigger.windowShield"].firstMatch
        XCTAssertTrue(trigger.waitForExistence(timeout: 5), "测试触发按钮必须存在")
        trigger.tap()

        let windowShield = app.descendants(matching: .any)["privacy.window.shield"].firstMatch
        XCTAssertTrue(windowShield.waitForExistence(timeout: 5), "privacy.window.shield 必须存在")
        XCTAssertFalse(
            app.descendants(matching: .any)["privacy.view.shield"].exists,
            "窗口级遮罩显示时不得同时有 privacy.view.shield"
        )
    }

    @MainActor
    func testPendingAmountFillSheetOnlyAsksForAmount() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-seed-dashboard", "-ui-notifications-authorized"]
        app.launch()
        completeOnboarding(in: app)

        let fill = app.buttons["dashboard.bill.fillAndPay"].firstMatch
        XCTAssertTrue(fill.waitForExistence(timeout: 5))
        fill.tap()
        XCTAssertTrue(app.descendants(matching: .any)["amount.fill.sheet"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.textFields["bill.fill.amount"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["bill.fill.save"].exists)
        XCTAssertTrue(app.buttons["bill.fill.saveAndPay"].exists)
        XCTAssertFalse(app.buttons["bill.fill.sameAsLast"].exists, "信用卡不给「同上期」")
        XCTAssertFalse(app.textFields["bill.edit.dueDate"].exists)
        XCTAssertFalse(app.datePickers["bill.edit.dueDate"].exists)
    }

    @MainActor
    func testFillAndPayFromHomeIsUndoable() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-seed-dashboard", "-ui-notifications-authorized"]
        app.launch()
        completeOnboarding(in: app)

        let fill = app.buttons["dashboard.bill.fillAndPay"].firstMatch
        XCTAssertTrue(fill.waitForExistence(timeout: 5))
        fill.tap()
        let amount = app.textFields["bill.fill.amount"]
        XCTAssertTrue(amount.waitForExistence(timeout: 5))
        // 长辈常带「¥」和千分位输入，要能直接认。
        amount.typeText("¥3,280")
        app.buttons["bill.fill.saveAndPay"].tap()

        let toast = app.descendants(matching: .any)["toast"]
        XCTAssertTrue(toast.waitForExistence(timeout: 5))
        XCTAssertTrue(toast.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "3,280")).firstMatch.exists)
        XCTAssertTrue(fill.waitForNonExistence(timeout: 5), "填好并还清后不再是金额待填")
        app.buttons["toast.undo"].tap()

        // 撤销只撤还款、金额保留：卡片变回「我已还款」。
        let repay = app.buttons.matching(identifier: "dashboard.bill.repay")
            .matching(NSPredicate(format: "label CONTAINS %@", "招行信用卡")).firstMatch
        XCTAssertTrue(repay.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["dashboard.bill.fillAndPay"].exists)
    }

    @MainActor
    func testLongBillNoteKeepsValidationVisibleAndCancelPreservesBill() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-seed-multiple-occurrences", "-ui-notifications-authorized"]
        app.launch()
        completeOnboarding(in: app)
        app.tabBars.buttons["账单"].tap()
        app.buttons.matching(identifier: "bills.plan.row").firstMatch.tap()
        app.buttons.matching(identifier: "plan.detail.instance").firstMatch.tap()
        app.buttons["bill.occurrence.edit"].tap()
        let note = app.descendants(matching: .any)["bill.edit.note"].firstMatch
        type(String(repeating: "x", count: 1001), into: note)
        app.buttons["bill.edit.save"].tap()
        let error = app.alerts["提示"].staticTexts["备注不能超过 1000 个字"]
        XCTAssertTrue(error.waitForExistence(timeout: 3))
        XCTAssertTrue(error.isHittable, "长备注不能把保存失败提示挤出屏幕")
        XCTAssertTrue(error.label.contains("1000"))
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.lifetime = .keepAlways
        add(screenshot)
        app.alerts["提示"].buttons["确定"].tap()
        app.buttons["取消"].tap()
        app.buttons["bill.occurrence.edit"].tap()
        XCTAssertFalse((note.value as? String ?? "").contains("xxx"), "取消不能写入失败的备注")
        app.buttons["取消"].tap()
    }

    @MainActor
    func testAmountEditShowsReadOnlyPaidAmount() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-ui-testing",
            "-ui-seed-dashboard",
            "-ui-notifications-authorized",
            "-ui-auto-present-amount-sheet",
            "-ui-enable-window-shield-test-trigger"
        ]
        app.launch()

        XCTAssertTrue(app.descendants(matching: .any)["amount.edit.sheet"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertTrue(app.textFields["bill.edit.amount"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["bill.edit.paid"].exists, "已还金额必须可见")
        XCTAssertFalse(app.textFields["bill.edit.paid"].exists, "已还金额必须只读")
    }

    @MainActor
    func testWindowPrivacyShieldCoversOpenAmountEditSheet() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-ui-testing",
            "-ui-seed-dashboard",
            "-ui-notifications-authorized",
            "-ui-auto-present-amount-sheet",
            "-ui-enable-window-shield-test-trigger"
        ]
        app.launch()

        let sheet = app.descendants(matching: .any)["amount.edit.sheet"].firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 8), "amount.edit.sheet 必须已打开")
        let amountField = app.textFields["bill.edit.amount"].firstMatch
        XCTAssertTrue(amountField.waitForExistence(timeout: 5), "金额编辑字段必须存在")

        let trigger = app.buttons["ui.trigger.windowShield"].firstMatch
        scrollToExistence(of: trigger, in: app)
        XCTAssertFalse(trigger.frame.intersects(app.buttons["bill.edit.save"].frame))
        trigger.tap()

        let windowShield = app.descendants(matching: .any)["privacy.window.shield"].firstMatch
        XCTAssertTrue(windowShield.waitForExistence(timeout: 5), "privacy.window.shield 必须存在")
        XCTAssertFalse(
            app.descendants(matching: .any)["privacy.view.shield"].exists,
            "窗口级遮罩显示时不得同时有 privacy.view.shield"
        )
    }

    @MainActor
    func testCancelAuthenticationDoesNotAutoRepromptThenManualSucceeds() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-ui-testing",
            "-ui-auth-sequence-cancel-success"
        ]
        app.launch()

        let error = app.staticTexts["lock.error"].firstMatch
        XCTAssertTrue(error.waitForExistence(timeout: 8), "取消后应显示 lock.error")
        XCTAssertTrue(app.buttons["lock.unlock"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["lock.unlock"].isHittable)

        let billsTab = app.tabBars.buttons["待办"]
        XCTAssertFalse(billsTab.waitForExistence(timeout: 2), "取消后不得自动再弹认证并进入 App")

        app.buttons["lock.unlock"].tap()
        XCTAssertTrue(billsTab.waitForExistence(timeout: 8), "手动重试成功后应进入账单页")
    }

    @MainActor
    func testAppLockKeepsUnsavedFormAfterReturningToApp() {
        let app = launchCompletedApp(arguments: ["-ui-testing", "-ui-seed-dashboard", "-ui-notifications-authorized"])
        app.tabBars.buttons["我的"].tap()
        let appLock = app.switches["settings.faceID"]
        XCTAssertTrue(appLock.waitForExistence(timeout: 5))
        appLock.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        wait(for: appLock, value: "1")

        app.tabBars.buttons["待办"].tap()
        app.buttons["bill.add"].tap()
        app.buttons["bill.category.rent"].tap()
        let amount = app.textFields["plan.form.amount"]
        type("6543", into: amount)

        leaveAndReturn(to: app)

        XCTAssertTrue(amount.waitForExistence(timeout: 8), "解锁后应回到没填完的账单")
        XCTAssertEqual(amount.value as? String, "6543")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["bill.add.cancel"].waitForExistence(timeout: 5), "返回后仍在添加账单流程里")
    }

    @MainActor
    func testLockedAppHidesOpenSheetAndRestoresItAfterUnlock() {
        let app = launchUnlockedAfterCancelledPrompt()
        let fill = app.buttons["dashboard.bill.fillAndPay"].firstMatch
        XCTAssertTrue(fill.waitForExistence(timeout: 5))
        fill.tap()
        let amount = app.textFields["bill.fill.amount"]
        XCTAssertTrue(amount.waitForExistence(timeout: 5))
        amount.typeText("3280")
        let cancel = app.navigationBars["填写本期金额"].buttons["取消"]
        XCTAssertTrue(cancel.isHittable)
        let cancelPoint = CGVector(dx: cancel.frame.midX, dy: cancel.frame.midY)

        leaveAndReturn(to: app)

        let unlock = app.buttons["lock.unlock"]
        XCTAssertTrue(app.staticTexts["lock.error"].waitForExistence(timeout: 8), "回到应用只自动验证一次，取消后停在锁屏")
        XCTAssertTrue(unlock.isHittable)
        XCTAssertFalse(amount.exists, "锁定时弹层内容不能被看到或读到")
        XCTAssertFalse(cancel.exists)
        XCTAssertFalse(app.buttons["bill.fill.save"].exists)
        XCTAssertFalse(app.keyboards.firstMatch.exists, "锁定时键盘必须收起")
        attachRepaymentScreenshot("锁定时盖住没填完的弹层", in: app)
        app.coordinate(withNormalizedOffset: .zero).withOffset(cancelPoint).tap()

        unlock.tap()
        XCTAssertTrue(amount.waitForExistence(timeout: 8), "锁定时的点击不能关掉弹层")
        XCTAssertEqual(amount.value as? String, "3280")
        XCTAssertTrue(cancel.isHittable)
        XCTAssertFalse(unlock.exists)
        type("5", into: amount)
        XCTAssertEqual(amount.value as? String, "32805", "解锁后应能接着填写")
    }

    @MainActor
    func testLockScreenCoversAlertOverFullScreenForm() {
        let app = launchUnlockedAfterCancelledPrompt()
        app.buttons["bill.add"].tap()
        let category = app.buttons["bill.category.broadband"]
        XCTAssertTrue(category.waitForExistence(timeout: 5))
        scrollUntilVisible(category, in: app)
        category.tap()
        let save = app.buttons["plan.form.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        save.tap()
        let confirm = app.alerts["确认缴费日为今天？"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))

        leaveAndReturn(to: app)

        XCTAssertTrue(app.staticTexts["lock.error"].waitForExistence(timeout: 8))
        XCTAssertFalse(confirm.exists, "锁屏要盖住提示框")
        XCTAssertFalse(save.exists, "锁屏要盖住全屏表单")
        attachRepaymentScreenshot("锁定时盖住全屏表单和提示框", in: app)
        app.buttons["lock.unlock"].tap()

        XCTAssertTrue(confirm.waitForExistence(timeout: 8), "解锁后提示框原样还在")
        confirm.buttons["修改日期"].tap()
        XCTAssertTrue(save.waitForExistence(timeout: 5))
    }

    @MainActor
    func testLockScreenCoversSystemFilePicker() {
        let app = launchUnlockedAfterCancelledPrompt()
        app.tabBars.buttons["我的"].tap()
        let backup = app.buttons["settings.backup"]
        XCTAssertTrue(backup.waitForExistence(timeout: 5))
        backup.tap()
        let filename = openBackupExport(in: app)
        filename.tap()

        leaveAndReturn(to: app)

        let unlock = app.buttons["lock.unlock"]
        XCTAssertTrue(app.staticTexts["lock.error"].waitForExistence(timeout: 8))
        XCTAssertFalse(filename.exists, "锁屏要盖住系统文件选择器")
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        XCTAssertGreaterThan(unlock.frame.midY, app.frame.midY, "锁屏不能被底下的键盘挤上去")
        attachRepaymentScreenshot("锁定时盖住系统文件选择器", in: app)
        unlock.tap()
        XCTAssertTrue(filename.waitForExistence(timeout: 8), "解锁后文件选择器原样还在")
    }

    @MainActor
    func testLinkReceivedWhileLockedOpensAfterUnlock() {
        let app = launchUnlockedAfterCancelledPrompt()
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5))
        XCUIDevice.shared.system.open(URL(string: "ccm://bill/00000000-0000-0000-0000-000000000101")!)

        XCTAssertTrue(app.staticTexts["lock.error"].waitForExistence(timeout: 8), "链接不能绕过应用锁")
        let summary = app.descendants(matching: .any)["bill.occurrence.summary"].firstMatch
        XCTAssertFalse(summary.exists)
        app.buttons["lock.unlock"].tap()
        XCTAssertTrue(summary.waitForExistence(timeout: 8), "解锁后再打开链接指向的账单")
        XCTAssertTrue(app.navigationBars["日常卡"].exists)
    }

    @MainActor
    func testLinkToAnotherBillNeverReusesTheOpenForm() {
        let app = launchUnlockedAfterCancelledPrompt()
        func openAndUnlock(_ bill: String) {
            XCUIDevice.shared.press(.home)
            XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5))
            XCUIDevice.shared.system.open(URL(string: "ccm://bill/00000000-0000-0000-0000-000000000\(bill)")!)
            XCTAssertTrue(app.staticTexts["lock.error"].waitForExistence(timeout: 8))
            app.buttons["lock.unlock"].tap()
        }
        openAndUnlock("103")
        let fill = app.buttons["bill.occurrence.quickPay"]
        XCTAssertTrue(fill.waitForExistence(timeout: 8))
        fill.tap()
        let amount = app.textFields["bill.fill.amount"]
        XCTAssertTrue(amount.waitForExistence(timeout: 5))
        amount.typeText("3280")

        openAndUnlock("101")
        XCTAssertTrue(app.navigationBars["日常卡"].waitForExistence(timeout: 8), "解锁后直接看到链接指向的账单")
        XCTAssertFalse(amount.exists, "另一笔账单没填完的内容不能留在这笔账单上")
        XCTAssertTrue(app.buttons["bill.occurrence.quickPay"].isHittable)
        app.tabBars.buttons["待办"].tap()
        XCTAssertTrue(app.buttons["dashboard.bill.fillAndPay"].firstMatch.waitForExistence(timeout: 5), "原来那笔仍是金额待填")
    }

    @MainActor
    func testWindowPrivacyShieldCoversSheetAfterUnlock() {
        let app = launchUnlockedAfterCancelledPrompt(arguments: [
            "-ui-auto-present-amount-sheet", "-ui-enable-window-shield-test-trigger"
        ])
        XCTAssertTrue(app.textFields["bill.edit.amount"].firstMatch.waitForExistence(timeout: 8))
        let trigger = app.buttons["ui.trigger.windowShield"].firstMatch
        scrollToExistence(of: trigger, in: app)
        trigger.tap()

        XCTAssertTrue(
            app.descendants(matching: .any)["privacy.window.shield"].firstMatch.waitForExistence(timeout: 5),
            "从锁屏进入主界面后，遮罩仍要盖住弹层"
        )
    }

    @MainActor
    func testLargeTextReachesSheetsRightAfterOnboarding() {
        let app = launchCompletedApp(arguments: ["-ui-testing", "-ui-notifications-authorized"])
        app.buttons["bill.add"].tap()
        let category = app.buttons["bill.category.creditCard"]
        XCTAssertTrue(category.waitForExistence(timeout: 5))
        let normalHeight = category.frame.height
        app.buttons["bill.add.cancel"].tap()

        app.tabBars.buttons["我的"].tap()
        let elder = app.switches["settings.elderMode"]
        scrollUntilVisible(elder, in: app)
        elder.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        wait(for: elder, value: "1")
        app.tabBars.buttons["待办"].tap()
        app.buttons["bill.add"].tap()
        XCTAssertTrue(category.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(category.frame.height, normalHeight, "首次使用时打开大字模式，添加账单页也要放大")
        attachRepaymentScreenshot("首次使用大字模式的添加账单页", in: app)
    }

    @MainActor
    func testSensitivePlanDetailShowsMaskedValuesOnly() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-ui-testing",
            "-ui-seed-sensitive-plan",
            "-ui-notifications-authorized"
        ]
        app.launch()
        completeOnboarding(in: app)

        app.tabBars.buttons["账单"].tap()
        func planRow(_ title: String) -> XCUIElement {
            app.buttons.matching(identifier: "bills.plan.row")
                .matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
        }

        // 手机计划详情
        let phone = planRow("手机话费")
        XCTAssertTrue(phone.waitForExistence(timeout: 8))
        XCTAssertFalse(phone.label.contains("13812348000"), "账单行不能露出完整手机号")
        phone.tap()

        let phoneRef = app.descendants(matching: .any)["plan.detail.reference"].firstMatch
        XCTAssertTrue(phoneRef.waitForExistence(timeout: 5))
        let phoneLabel = phoneRef.label
        XCTAssertEqual(phoneLabel, "手机号 138****8000", "phone=\(phoneLabel)")
        XCTAssertFalse(phoneLabel.contains("13812348000"))
        XCTAssertFalse(app.staticTexts["13812348000"].exists)

        app.navigationBars.buttons.firstMatch.tap()

        // 保险计划详情
        let policy = planRow("保险费")
        XCTAssertTrue(policy.waitForExistence(timeout: 5))
        policy.tap()
        let policyRef = app.descendants(matching: .any)["plan.detail.reference"].firstMatch
        XCTAssertTrue(policyRef.waitForExistence(timeout: 5))
        let policyLabel = policyRef.label
        XCTAssertEqual(policyLabel, "保单号 ****6655", "policy=\(policyLabel)")
        XCTAssertFalse(policyLabel.contains("POL-9988776655"))
        XCTAssertFalse(app.staticTexts["POL-9988776655"].exists)
    }

    @MainActor
    func testThreeTabsHistorySearchAndMonthlyDetail() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-seed-dashboard"]
        app.launch()
        completeOnboarding(in: app)

        XCTAssertEqual(app.tabBars.buttons.count, 3)
        XCTAssertTrue(app.tabBars.buttons["待办"].exists)
        XCTAssertTrue(app.buttons["dashboard.bill.fillAndPay"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["home.section.today"].firstMatch.exists)

        app.buttons["home.statistics"].tap()
        XCTAssertTrue(app.navigationBars["本月明细"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["statistics.conclusion"].waitForExistence(timeout: 5))
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "本月明细"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.staticTexts["dashboard.outstanding"].waitForExistence(timeout: 5))

        app.tabBars.buttons["账单"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["bills.history"].waitForExistence(timeout: 5))
        let search = app.searchFields.firstMatch
        if !search.exists { app.collectionViews["bills.history"].swipeDown() }
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        type("房租", into: search)
        XCTAssertTrue(app.staticTexts["房租"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["招行信用卡"].exists)
    }

    @MainActor
    func testOccurrenceCanSkipRestoreEditDateAndOpenPaymentHistoryEditor() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-ui-testing",
            "-ui-notifications-authorized",
            "-ui-seed-multiple-occurrences"
        ]
        app.launch()
        completeOnboarding(in: app)

        app.tabBars.buttons["账单"].tap()
        let search = app.searchFields.firstMatch
        if !search.exists { app.collectionViews["bills.history"].swipeDown() }
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        type("房租", into: search)

        let rows = app.buttons.matching(identifier: "bills.row")
        let currentRow = rows.matching(
            NSPredicate(format: "label CONTAINS %@", "今日到期")
        ).firstMatch
        XCTAssertTrue(currentRow.waitForExistence(timeout: 5))
        currentRow.tap()

        // 「跳过本期」先确认；做完只给一条结果提示。
        let skip = app.buttons["bill.occurrence.skip"]
        XCTAssertTrue(skip.waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(skip.frame.height, 44)
        skip.tap()
        let skipConfirm = app.alerts["跳过本期？"]
        XCTAssertTrue(skipConfirm.waitForExistence(timeout: 5))
        XCTAssertTrue(skipConfirm.staticTexts["跳过后本期不再提醒，可在本期详情中恢复。"].exists)
        skipConfirm.buttons["跳过本期"].tap()
        let restore = app.buttons["bill.occurrence.restore"]
        XCTAssertTrue(restore.waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["toast"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.alerts.firstMatch.exists)

        restore.tap()
        XCTAssertTrue(app.buttons["bill.occurrence.skip"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.alerts.firstMatch.exists, "恢复本期无需再次确认")

        let editOccurrence = app.buttons["bill.occurrence.edit"]
        XCTAssertTrue(editOccurrence.waitForExistence(timeout: 5))
        editOccurrence.tap()
        XCTAssertTrue(app.descendants(matching: .any)["bill.edit.dueDate"].waitForExistence(timeout: 5))
        app.buttons["取消"].tap()

        app.navigationBars.buttons.firstMatch.tap()
        // 种子的第 2 期是逾期但有还款记录；逾期在列表中排在前面。
        let paidRow = rows.element(boundBy: 1)
        scrollToExistence(of: paidRow, in: app)
        paidRow.tap()
        let payment = app.descendants(matching: .any)["payment.row"].firstMatch
        scrollToExistence(of: payment, in: app)
        // 点一下还款记录就能改，左滑仍保留作快捷方式。
        payment.tap()
        let paymentAmount = app.textFields["payment.edit.amount"]
        XCTAssertTrue(paymentAmount.waitForExistence(timeout: 5))
        let originalAmount = paymentAmount.value as? String ?? ""
        paymentAmount.tap()
        paymentAmount.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: originalAmount.count) + "100abc")
        app.buttons["payment.edit.save"].tap()
        let error = app.staticTexts["payment.edit.error"]
        XCTAssertTrue(error.waitForExistence(timeout: 3))
        XCTAssertTrue(error.isHittable)
        XCTAssertEqual(error.label, "请输入大于 0 的金额，最多保留两位小数")
        let errorScreenshot = XCTAttachment(screenshot: app.screenshot())
        errorScreenshot.lifetime = .keepAlways
        add(errorScreenshot)
        app.buttons["取消"].tap()
        payment.swipeLeft()
        let swipeEdit = app.buttons["payment.swipeEdit"]
        XCTAssertTrue(swipeEdit.waitForExistence(timeout: 5))
        swipeEdit.tap()
        XCTAssertEqual(paymentAmount.value as? String, originalAmount, "无效金额及取消不能修改还款")
        paymentAmount.tap()
        paymentAmount.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: originalAmount.count) + "2100.25")
        app.buttons["payment.edit.save"].tap()
        XCTAssertTrue(paymentAmount.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["累计已还 ¥2,100.25"].exists)
        let savedScreenshot = XCTAttachment(screenshot: app.screenshot())
        savedScreenshot.lifetime = .keepAlways
        add(savedScreenshot)
    }

    @MainActor
    func testBillsCanSwitchToCalendar() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-seed-dashboard"]
        app.launch()
        completeOnboarding(in: app)
        app.tabBars.buttons["账单"].tap()
        XCTAssertTrue(app.segmentedControls.buttons["月历"].waitForExistence(timeout: 5))
        app.segmentedControls.buttons["月历"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["bills.calendar.month"].waitForExistence(timeout: 5))
        let day = app.buttons["bills.calendar.day"].firstMatch
        XCTAssertTrue(day.waitForExistence(timeout: 5))
        day.tap()
        XCTAssertTrue(app.buttons["bills.calendar.day.row"].firstMatch.waitForExistence(timeout: 5))
    }

    @MainActor
    func testSearchInCalendarListsResultsThenReturnsToCalendar() {
        let app = launchCompletedApp(arguments: ["-ui-testing", "-ui-seed-dashboard"])
        app.tabBars.buttons["账单"].tap()
        let calendarMode = app.segmentedControls.buttons["月历"]
        XCTAssertTrue(calendarMode.waitForExistence(timeout: 5))
        calendarMode.tap()
        let month = app.descendants(matching: .any)["bills.calendar.month"].firstMatch
        XCTAssertTrue(month.waitForExistence(timeout: 5))

        let search = app.searchFields.firstMatch
        type("房租", into: search)
        XCTAssertTrue(app.staticTexts["找到 1 笔"].waitForExistence(timeout: 5), "月历里搜索应直接列出结果")
        XCTAssertTrue(app.buttons["bills.row"].firstMatch.exists)
        XCTAssertFalse(month.exists)
        search.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 2))
        XCTAssertTrue(month.waitForExistence(timeout: 5), "清掉搜索后应回到月历")

        let paid = app.buttons["bills.paid"]
        app.buttons.matching(NSPredicate(format: "label IN {'关闭', '取消'}")).firstMatch.tap()
        XCTAssertTrue(paid.waitForExistence(timeout: 5))
        paid.tap()
        XCTAssertTrue(app.staticTexts["找到 1 笔"].waitForExistence(timeout: 5))
        XCTAssertFalse(month.exists)
        paid.tap()
        XCTAssertTrue(month.waitForExistence(timeout: 5), "清掉筛选后应回到月历")
    }

    @MainActor
    func testEmptyHomeAddStaysOnTodo() {
        let app = launchCompletedApp(arguments: ["-ui-testing"])
        XCTAssertTrue(app.descendants(matching: .any)["home.empty"].firstMatch.waitForExistence(timeout: 5))
        let add = app.buttons["添加第一笔账单"]
        XCTAssertTrue(add.exists)
        add.tap()
        XCTAssertTrue(app.buttons["bill.category.creditCard"].waitForExistence(timeout: 5))
        app.buttons["bill.add.cancel"].tap()
        XCTAssertTrue(app.buttons["添加第一笔账单"].waitForExistence(timeout: 5), "取消后仍留在待办")
        XCTAssertTrue(app.tabBars.buttons["待办"].isSelected)
    }

    @MainActor
    func testElderModeKeepsOverdueAndLaterSection() {
        let app = launchCompletedApp(arguments: [
            "-ui-testing",
            "-ui-notifications-authorized",
            "-ui-seed-dashboard",
            "-ui-seed-multiple-occurrences"
        ])
        app.tabBars.buttons["我的"].tap()
        let elder = app.switches["settings.elderMode"]
        scrollUntilVisible(elder, in: app)
        elder.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        wait(for: elder, value: "1")

        app.tabBars.buttons["待办"].tap()
        // 大字模式只放大不删内容：逾期、7 天内、本月稍后都还在。
        XCTAssertTrue(app.staticTexts["dashboard.overdue"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["dashboard.overdue"].label.contains("17,500"))
        let repay = app.buttons["dashboard.bill.repay"].firstMatch
        XCTAssertTrue(repay.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(repay.frame.width, app.frame.width * 0.6, "大字模式卡片按钮占满一行")
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "大字模式首页"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        assertSeededRentSection(in: app)
    }

    @MainActor
    func testCopyPlanOnlyCreatesAfterSaving() {
        let app = launchCompletedApp(arguments: ["-ui-testing", "-ui-seed-multiple-occurrences"])
        app.tabBars.buttons["账单"].tap()
        let planRows = app.buttons.matching(identifier: "bills.plan.row")
        XCTAssertTrue(planRows.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(planRows.count, 1)
        planRows.firstMatch.tap()

        planManagementAction("plan.detail.copy", in: app).tap()
        let title = app.textFields["plan.form.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertTrue((title.value as? String)?.contains("副本") == true)

        app.navigationBars.buttons.firstMatch.tap()
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(planRows.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(planRows.count, 1, "取消复制不得新增账单")

        planRows.firstMatch.tap()
        planManagementAction("plan.detail.copy", in: app).tap()
        XCTAssertTrue(app.buttons["plan.form.save"].waitForExistence(timeout: 5))
        app.buttons["plan.form.save"].tap()
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(planRows.element(boundBy: 1).waitForExistence(timeout: 8))
    }

    @MainActor
    func testEmptyPlanListCanStartAddingPlan() {
        let app = launchCompletedApp(arguments: ["-ui-testing"])
        app.tabBars.buttons["账单"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["bills.empty"].firstMatch.waitForExistence(timeout: 5))
        app.buttons["bills.empty.add"].tap()
        XCTAssertTrue(app.buttons["bill.category.creditCard"].waitForExistence(timeout: 5))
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
    private func leaveAndReturn(to app: XCUIApplication) {
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5))
        app.activate()
    }

    @MainActor
    private func launchUnlockedAfterCancelledPrompt(arguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "-ui-testing", "-ui-auth-sequence-cancel-success", "-ui-seed-dashboard", "-ui-notifications-authorized"
        ] + arguments
        app.launch()
        let unlock = app.buttons["lock.unlock"]
        XCTAssertTrue(app.staticTexts["lock.error"].waitForExistence(timeout: 8))
        unlock.tap()
        XCTAssertTrue(unlock.waitForNonExistence(timeout: 8))
        return app
    }

    @MainActor
    private func attachRepaymentScreenshot(_ name: String, in app: XCUIApplication) {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    @MainActor
    private func assertSeededRentSection(in app: XCUIApplication) {
        let rent = app.buttons.matching(identifier: "home.bill.open")
            .matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "房租", seededRentDueLabel))
            .firstMatch
        let later = app.buttons["home.section.later"]
        if seededDashboardDaysUntilMonthEnd >= 8 {
            scrollToExistence(of: later, in: app)
            XCTAssertTrue(later.label.contains("1 笔"), later.label)
            XCTAssertEqual(later.value as? String, "已收起")
            XCTAssertFalse(rent.exists, "房租应折叠在本月稍后")
            later.tap()
            wait(for: later, value: "已展开")
            scrollToExistence(of: rent, in: app)
        } else {
            scrollToExistence(of: rent, in: app)
            let sectionID = seededDashboardDaysUntilMonthEnd == 0 ? "home.section.today" : "home.section.week"
            XCTAssertTrue(app.staticTexts[sectionID].exists, "月底钳制后房租应进入相应的近期分区")
            XCTAssertFalse(later.exists, "距月底不足 8 天时，没有本月稍后的房租")
        }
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

    /// 表单懒加载：屏幕外的行还没生成。先往下找，找不到再往回找；贴着底部标签栏的行也要滚上来再点。
    @MainActor
    private func scrollUntilVisible(_ element: XCUIElement, in app: XCUIApplication) {
        func visible() -> Bool {
            element.exists && element.isHittable && element.frame.maxY < app.frame.maxY - 140
        }
        var swipes = 0
        while !visible(), swipes < 4 {
            app.swipeUp()
            swipes += 1
        }
        while !visible(), swipes < 10 {
            app.swipeDown()
            swipes += 1
        }
        XCTAssertTrue(element.exists && element.isHittable, "滚动后仍找不到 \(element.identifier)")
    }

    @MainActor
    private func scrollToExistence(of element: XCUIElement, in app: XCUIApplication) {
        if element.exists, element.frame.maxY > app.frame.maxY - 120 {
            app.swipeUp()
        }
        for _ in 0..<5 where !element.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(element.waitForExistence(timeout: 2))
        XCTAssertTrue(element.isHittable)
    }

    @MainActor
    private func type(_ text: String, into field: XCUIElement) {
        XCTAssertTrue(field.waitForExistence(timeout: 2))
        field.tap()
        field.typeText(text)
    }

}
