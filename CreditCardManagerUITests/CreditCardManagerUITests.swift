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

        app.buttons["招商银行"].tap()
        XCTAssertEqual(app.textFields["onboarding.quick.bank"].value as? String, "招商银行")
        pickDay(Calendar.current.component(.day, from: Date()), from: app.buttons["onboarding.quick.dueDay"], in: app)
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
    func testCanAddPlanAndRecordPartialThenFullRepayment() {
        executionTimeAllowance = 120
        let app = launchCompletedApp(arguments: ["-ui-testing"])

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
        app.buttons["plan.form.save"].tap()

        // 首页卡片进详情记部分还款；「我已还清」一步还清并可撤销。
        let card = app.buttons["home.bill.open"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        card.tap()
        let partialRepay = app.buttons["bill.occurrence.repay"]
        XCTAssertTrue(partialRepay.waitForExistence(timeout: 5))
        partialRepay.tap()
        XCTAssertTrue(app.buttons["bill.repayment.cancel"].waitForExistence(timeout: 5))
        app.segmentedControls.buttons["部分还款"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["bill.repayment.date"].exists)
        XCTAssertTrue(app.textFields["bill.repayment.note"].exists)
        type("400", into: app.textFields["bill.repayment.amount"])
        type("首笔", into: app.textFields["bill.repayment.note"])
        app.buttons["bill.repayment.save"].tap()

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

        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["home.empty"].waitForExistence(timeout: 5))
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
        XCTAssertTrue(app.buttons["dashboard.bill.fillAndPay"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "招行信用卡")).firstMatch.waitForExistence(timeout: 5))
        // 8 天后的房租在默认收起的「本月稍后」里。
        let later = app.buttons["home.section.later"]
        XCTAssertTrue(later.waitForExistence(timeout: 2))
        later.tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "房租")).firstMatch.waitForExistence(timeout: 5))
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

        let outstanding = app.staticTexts["dashboard.outstanding"]
        XCTAssertTrue(outstanding.waitForExistence(timeout: 5))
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

        // 上面的 24,000 金额断言同时证明下月 6,500 没有提前进入待办。
        // SwiftUI List 只暴露已渲染卡片，这里只确认同一计划仍能展示多个账期。
        let rentCards = app.staticTexts.matching(NSPredicate(format: "label == %@", "房租"))
        XCTAssertTrue(rentCards.element(boundBy: 0).waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(rentCards.count, 2, "首页应同时显示逾期和本月账期")

        // 先进入本期详情，再从管理计划查看全部账期。
        rentCards.element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons["bill.occurrence.managePlan"].waitForExistence(timeout: 5))
        app.buttons["bill.occurrence.managePlan"].tap()
        let instances = app.buttons.matching(identifier: "plan.detail.instance")
        XCTAssertTrue(instances.element(boundBy: 0).waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(instances.count, 5, "计划详情应保留下月账期")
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
        app.launchArguments = ["-ui-testing", "-ui-notifications-denied"]
        app.launch()
        completeOnboarding(in: app)

        XCTAssertTrue(app.staticTexts["home.notification.denied"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["home.notification.denied"].label, "通知已关闭")
        XCTAssertTrue(app.buttons["home.notification.openSystemSettings"].exists)
        XCTAssertTrue(app.tabBars.buttons["tab.bills"].isEnabled)
        XCTAssertTrue(app.tabBars.buttons["tab.profile"].isEnabled)
    }

    @MainActor
    func testSettingsOffersUserTestNotification() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-notifications-authorized"]
        app.launch()
        completeOnboarding(in: app)

        app.tabBars.buttons["我的"].tap()
        let entry = app.buttons["settings.defaultReminder"]
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        entry.tap()
        XCTAssertTrue(app.staticTexts["settings.notification.status"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["settings.notification.test"].exists)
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

        let countLabel = app.descendants(matching: .any)["notification.settings.scheduledCount"]
        scrollUntilVisible(countLabel, in: app)
        XCTAssertTrue(countLabel.label.contains("系统上限 60 条"))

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
            label.contains("您有一笔账单即将到期") || label.contains("请打开 App 查看"),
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
        XCTAssertTrue(app.staticTexts["不需要注册账号，无服务器。"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "设备本地")).firstMatch.exists)
        app.navigationBars.buttons.firstMatch.tap()

        let backupEntry = app.buttons["settings.backup"]
        app.swipeDown()
        scrollToExistence(of: backupEntry, in: app)
        backupEntry.tap()
        let clearButton = app.buttons["settings.clearData"]
        scrollToExistence(of: clearButton, in: app)
        clearButton.tap()
        XCTAssertTrue(app.staticTexts["确定清空全部本地数据？"].waitForExistence(timeout: 2))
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
        XCTAssertTrue(app.staticTexts["全部本地数据已清空。"].waitForExistence(timeout: 5))
        app.alerts["提示"].buttons["好"].tap()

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
        XCTAssertTrue(app.staticTexts["使用设备身份验证解锁后查看账单"].waitForExistence(timeout: 5))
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
        app.buttons["保存"].tap()
        let error = app.alerts["提示"].staticTexts["备注不能超过 1000 个字"]
        XCTAssertTrue(error.waitForExistence(timeout: 3))
        XCTAssertTrue(error.isHittable, "长备注不能把保存失败提示挤出屏幕")
        XCTAssertTrue(error.label.contains("1000"))
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.lifetime = .keepAlways
        add(screenshot)
        app.alerts["提示"].buttons["好"].tap()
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
        XCTAssertTrue(trigger.waitForExistence(timeout: 5))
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
            NSPredicate(format: "label CONTAINS %@", "今天到期")
        ).firstMatch
        XCTAssertTrue(currentRow.waitForExistence(timeout: 5))
        currentRow.tap()

        // 「跳过本期」先确认；做完只给一条结果提示，不再弹「好」。
        let skip = app.buttons["bill.occurrence.skip"]
        XCTAssertTrue(skip.waitForExistence(timeout: 5))
        skip.tap()
        let skipConfirm = app.alerts["跳过本期？"]
        XCTAssertTrue(skipConfirm.waitForExistence(timeout: 5))
        XCTAssertTrue(skipConfirm.staticTexts["跳过后本期不再提醒，可在账单详情中恢复。"].exists)
        skipConfirm.buttons["跳过本期"].tap()
        let restore = app.buttons["bill.occurrence.restore"]
        XCTAssertTrue(restore.waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["toast"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.alerts.firstMatch.exists)

        restore.tap()
        XCTAssertTrue(app.buttons["bill.occurrence.skip"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.alerts.firstMatch.exists, "恢复本期不用再点「好」")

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
        let editPayment = app.buttons["修改这笔"]
        XCTAssertTrue(editPayment.waitForExistence(timeout: 5))
        editPayment.tap()
        let paymentAmount = app.textFields["payment.edit.amount"]
        XCTAssertTrue(paymentAmount.waitForExistence(timeout: 5))
        let originalAmount = paymentAmount.value as? String ?? ""
        paymentAmount.tap()
        paymentAmount.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: originalAmount.count) + "100abc")
        app.buttons["payment.edit.save"].tap()
        let error = app.staticTexts["payment.edit.error"]
        XCTAssertTrue(error.waitForExistence(timeout: 3))
        XCTAssertTrue(error.isHittable)
        XCTAssertEqual(error.label, "请输入大于 0 的还款金额，最多保留两位小数")
        let errorScreenshot = XCTAttachment(screenshot: app.screenshot())
        errorScreenshot.lifetime = .keepAlways
        add(errorScreenshot)
        app.buttons["取消"].tap()
        payment.swipeLeft()
        app.buttons["修改"].tap()
        XCTAssertEqual(paymentAmount.value as? String, originalAmount, "无效金额及取消不能修改还款")
        paymentAmount.tap()
        paymentAmount.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: originalAmount.count) + "2100.25")
        app.buttons["payment.edit.save"].tap()
        XCTAssertTrue(paymentAmount.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "已还 ¥2,100.25")).firstMatch.exists)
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
        let later = app.buttons["home.section.later"]
        // 「本月稍后」是最后一行，贴着标签栏，不能用要求离底部 140pt 的 scrollUntilVisible。
        for _ in 0..<6 where !(later.exists && later.isHittable) { app.swipeUp() }
        XCTAssertTrue(later.isHittable)
        XCTAssertEqual(later.value as? String, "已收起")
        later.tap()
        XCTAssertEqual(later.value as? String, "已展开")
    }

    @MainActor
    func testCopyPlanOnlyCreatesAfterSaving() {
        let app = launchCompletedApp(arguments: ["-ui-testing", "-ui-seed-multiple-occurrences"])
        app.tabBars.buttons["账单"].tap()
        let planRows = app.buttons.matching(identifier: "bills.plan.row")
        XCTAssertTrue(planRows.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(planRows.count, 1)
        planRows.firstMatch.tap()

        app.buttons["plan.detail.menu"].tap()
        app.buttons["复制"].tap()
        let title = app.textFields["plan.form.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertTrue((title.value as? String)?.contains("副本") == true)

        app.navigationBars.buttons.firstMatch.tap()
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(planRows.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(planRows.count, 1, "取消复制不得新增账单")

        planRows.firstMatch.tap()
        app.buttons["plan.detail.menu"].tap()
        app.buttons["复制"].tap()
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
