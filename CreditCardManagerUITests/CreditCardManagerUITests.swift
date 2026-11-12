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

        app.tabBars.buttons["待办"].tap()
        app.buttons["bill.add"].tap()
        XCTAssertTrue(app.buttons["bill.category.mortgage"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["bill.category.carLoan"].exists)
        app.buttons["bill.category.rent"].tap()
        type("1000", into: app.textFields["plan.form.amount"])
        app.buttons["plan.form.recurrence"].tap()
        app.buttons["仅一次"].tap()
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

        // 部分还款后，详情页的一步还清按钮显示剩余金额。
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
        app.buttons["plan.form.save"].tap()

        XCTAssertTrue(app.staticTexts["房租"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testNewPlanRejectsFractionalCentAmount() {
        let app = launchCompletedApp(arguments: ["-ui-testing"])
        app.buttons["bill.add"].tap()
        app.buttons["bill.category.rent"].tap()
        type("1.005", into: app.textFields["plan.form.amount"])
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

        XCTAssertEqual(app.tabBars.buttons.count, 4)
        XCTAssertTrue(app.tabBars.buttons["待办"].exists)
        XCTAssertTrue(app.tabBars.buttons["账单"].exists)
        XCTAssertTrue(app.tabBars.buttons["统计"].exists)
        XCTAssertTrue(app.tabBars.buttons["我的"].exists)

        let outstanding = app.staticTexts["dashboard.outstanding"]
        XCTAssertTrue(outstanding.waitForExistence(timeout: 5))
        XCTAssertTrue(outstanding.label.contains("人民币 7,500 元"))
        XCTAssertTrue(app.descendants(matching: .any)["dashboard.nextSevenDays"].waitForExistence(timeout: 2))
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
        XCTAssertEqual(app.staticTexts["home.notification.denied"].label, "通知未开启")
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
        XCTAssertTrue(app.navigationBars["提醒设置"].waitForExistence(timeout: 5))

        // 新启动 suite 清空后默认每天一次 + 隐藏金额（accessibilityValue + 预览）
        let overdue = app.descendants(matching: .any)["notification.settings.overdueFrequency"]
        XCTAssertTrue(overdue.waitForExistence(timeout: 5))
        let overdueValue = overdue.value as? String ?? ""
        XCTAssertTrue(
            overdueValue.contains("每天一次") || overdue.label.contains("每天一次"),
            "默认逾期频率应为每天一次，value=\(overdueValue) label=\(overdue.label)"
        )
        let privacy = app.descendants(matching: .any)["notification.settings.privacyMode"]
        XCTAssertTrue(privacy.waitForExistence(timeout: 5))
        let privacyValue = privacy.value as? String ?? ""
        XCTAssertTrue(
            privacyValue.contains("隐藏金额") || privacy.label.contains("隐藏金额"),
            "默认隐私应为隐藏金额，value=\(privacyValue) label=\(privacy.label)"
        )
        let preview = app.descendants(matching: .any)["notification.settings.preview"]
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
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

        XCTAssertTrue(app.navigationBars["提醒设置"].waitForExistence(timeout: 5))

        // navigationLink Picker：点入列表选一项
        selectNavigationPickerOption(
            identifier: "notification.settings.overdueFrequency",
            option: "每天一次",
            in: app
        )
        selectNavigationPickerOption(
            identifier: "notification.settings.privacyMode",
            option: "隐藏名称和金额",
            in: app
        )

        let preview = app.descendants(matching: .any)["notification.settings.preview"]
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        assertFullyPrivatePreview(preview.label)

        let countLabel = app.descendants(matching: .any)["notification.settings.scheduledCount"]
        XCTAssertTrue(countLabel.waitForExistence(timeout: 5))
        XCTAssertTrue(countLabel.label.contains("最多 60 条"))

        // 快速连续切换隐私模式，最终以最后一次为准
        selectNavigationPickerOption(
            identifier: "notification.settings.privacyMode",
            option: "显示名称和金额",
            in: app
        )
        selectNavigationPickerOption(
            identifier: "notification.settings.privacyMode",
            option: "显示名称，隐藏金额",
            in: app
        )
        selectNavigationPickerOption(
            identifier: "notification.settings.privacyMode",
            option: "隐藏名称和金额",
            in: app
        )
        assertFullyPrivatePreview(
            app.descendants(matching: .any)["notification.settings.preview"].label
        )

        // 返回再进入，UserDefaults 保留
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(reminderEntry.waitForExistence(timeout: 5))
        reminderEntry.tap()
        XCTAssertTrue(app.navigationBars["提醒设置"].waitForExistence(timeout: 5))
        let previewAgain = app.descendants(matching: .any)["notification.settings.preview"]
        XCTAssertTrue(previewAgain.waitForExistence(timeout: 5))
        assertFullyPrivatePreview(previewAgain.label)

        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.staticTexts["settings.notification.status"].waitForExistence(timeout: 5))
    }

    @MainActor
    private func selectNavigationPickerOption(
        identifier: String,
        option: String,
        in app: XCUIApplication
    ) {
        let picker = app.descendants(matching: .any)[identifier]
        XCTAssertTrue(picker.waitForExistence(timeout: 5), "找不到 \(identifier)")
        // 可能需要滚动才能看到下方 Picker
        if !picker.isHittable {
            app.swipeUp()
        }
        picker.tap()
        let choice = app.buttons[option].firstMatch.exists
            ? app.buttons[option].firstMatch
            : app.staticTexts[option].firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 5), "找不到选项 \(option)")
        choice.tap()
        // navigationLink Picker 选中后有时仍停在选项页，手动返回
        if !app.navigationBars["提醒设置"].waitForExistence(timeout: 2) {
            let back = app.navigationBars.buttons.firstMatch
            if back.waitForExistence(timeout: 2) {
                back.tap()
            }
        }
        XCTAssertTrue(
            app.navigationBars["提醒设置"].waitForExistence(timeout: 5),
            "选择 \(option) 后应回到提醒设置"
        )
    }

    private func assertFullyPrivatePreview(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(
            label.contains("你有一笔账单即将到期") || label.contains("请打开 App 查看"),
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

        let clearButton = app.buttons["settings.clearData"]
        scrollToExistence(of: clearButton, in: app)
        clearButton.tap()
        XCTAssertTrue(app.staticTexts["确定清空全部本地数据？"].waitForExistence(timeout: 2))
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

        let fill = app.buttons["dashboard.bill.completeAmount"].firstMatch
        XCTAssertTrue(fill.waitForExistence(timeout: 5))
        fill.tap()
        XCTAssertTrue(app.descendants(matching: .any)["amount.fill.sheet"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.textFields["bill.fill.amount"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.textFields["bill.edit.dueDate"].exists)
        XCTAssertFalse(app.datePickers["bill.edit.dueDate"].exists)
    }

    @MainActor
    func testLongBillNoteKeepsValidationVisibleAndCancelPreservesBill() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-seed-multiple-occurrences", "-ui-notifications-authorized"]
        app.launch()
        completeOnboarding(in: app)
        app.tabBars.buttons["账单"].tap()
        app.buttons.matching(identifier: "bills.row").firstMatch.tap()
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
        let plansEntry = app.descendants(matching: .any)["bills.plans"].firstMatch
        XCTAssertTrue(plansEntry.waitForExistence(timeout: 5))
        plansEntry.tap()

        // 手机计划详情
        let phone = app.staticTexts["手机话费"].firstMatch
        XCTAssertTrue(phone.waitForExistence(timeout: 8))
        phone.tap()

        let phoneRef = app.descendants(matching: .any)["plan.detail.reference"].firstMatch
        XCTAssertTrue(phoneRef.waitForExistence(timeout: 5))
        let phoneLabel = phoneRef.label
        XCTAssertEqual(phoneLabel, "手机号 138****8000", "phone=\(phoneLabel)")
        XCTAssertFalse(phoneLabel.contains("13812348000"))
        XCTAssertFalse(app.staticTexts["13812348000"].exists)

        app.navigationBars.buttons.firstMatch.tap()

        // 保险计划详情
        let policy = app.staticTexts["保险费"].firstMatch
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
    func testFourTabsHistorySearchAndStatisticsConclusion() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-seed-dashboard"]
        app.launch()
        completeOnboarding(in: app)

        XCTAssertEqual(app.tabBars.buttons.count, 4)
        XCTAssertTrue(app.tabBars.buttons["待办"].exists)
        XCTAssertTrue(app.buttons["dashboard.bill.fillAndPay"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["home.section.today"].firstMatch.exists)

        app.tabBars.buttons["统计"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["statistics.conclusion"].waitForExistence(timeout: 5))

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
            NSPredicate(format: "label CONTAINS %@", "待还")
        ).firstMatch
        XCTAssertTrue(currentRow.waitForExistence(timeout: 5))
        currentRow.tap()

        let skip = app.buttons["bill.occurrence.skip"]
        XCTAssertTrue(skip.waitForExistence(timeout: 5))
        skip.tap()
        XCTAssertTrue(app.buttons["bill.occurrence.restore"].waitForExistence(timeout: 5))
        let confirmationAlert = app.alerts["提示"]
        XCTAssertTrue(confirmationAlert.waitForExistence(timeout: 5))
        confirmationAlert.buttons["好"].tap()
        XCTAssertTrue(confirmationAlert.waitForNonExistence(timeout: 5))

        let restore = app.buttons["bill.occurrence.restore"]
        XCTAssertTrue(restore.waitForExistence(timeout: 5))
        restore.tap()
        XCTAssertTrue(app.buttons["bill.occurrence.skip"].waitForExistence(timeout: 5))
        XCTAssertTrue(confirmationAlert.waitForExistence(timeout: 5))
        confirmationAlert.buttons["好"].tap()
        XCTAssertTrue(confirmationAlert.waitForNonExistence(timeout: 5))

        let editOccurrence = app.buttons["bill.occurrence.edit"]
        XCTAssertTrue(editOccurrence.waitForExistence(timeout: 5))
        editOccurrence.tap()
        XCTAssertTrue(app.descendants(matching: .any)["bill.edit.dueDate"].waitForExistence(timeout: 5))
        app.buttons["取消"].tap()

        app.navigationBars.buttons.firstMatch.tap()
        // 种子的第 2 期是逾期但有还款流水；逾期在列表中优先显示为“已逾期”。
        let paidRow = rows.element(boundBy: 1)
        scrollToExistence(of: paidRow, in: app)
        paidRow.tap()
        let payment = app.descendants(matching: .any)["payment.row"].firstMatch
        scrollToExistence(of: payment, in: app)
        payment.swipeLeft()
        let editPayment = app.buttons["编辑"]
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
        app.buttons["编辑"].tap()
        XCTAssertEqual(paymentAmount.value as? String, originalAmount, "无效金额及取消不能修改还款")
        paymentAmount.tap()
        paymentAmount.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: originalAmount.count) + "2100.25")
        app.buttons["payment.edit.save"].tap()
        XCTAssertTrue(paymentAmount.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "已还、¥2,100.25")).firstMatch.exists)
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
    func testEmptyStatisticsOffersAddBill() {
        let app = launchCompletedApp(arguments: ["-ui-testing"])
        app.tabBars.buttons["统计"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["statistics.empty"].waitForExistence(timeout: 5))
        let add = app.buttons["添加账单"]
        XCTAssertTrue(add.exists)
        add.tap()
        XCTAssertTrue(app.buttons["bill.category.creditCard"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testCopyPlanOnlyCreatesAfterSaving() {
        let app = launchCompletedApp(arguments: ["-ui-testing", "-ui-seed-multiple-occurrences"])
        app.tabBars.buttons["账单"].tap()
        app.buttons["bills.plans"].tap()
        XCTAssertEqual(app.buttons.matching(identifier: "plan.list.row").count, 1)
        app.buttons.matching(identifier: "plan.list.row").firstMatch.tap()

        app.buttons["plan.detail.menu"].tap()
        app.buttons["复制计划"].tap()
        let title = app.textFields["plan.form.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertTrue((title.value as? String)?.contains("副本") == true)

        app.navigationBars.buttons.firstMatch.tap()
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertEqual(app.buttons.matching(identifier: "plan.list.row").count, 1, "取消复制不得新增计划")

        app.buttons.matching(identifier: "plan.list.row").firstMatch.tap()
        app.buttons["plan.detail.menu"].tap()
        app.buttons["复制计划"].tap()
        XCTAssertTrue(app.buttons["plan.form.save"].waitForExistence(timeout: 5))
        app.buttons["plan.form.save"].tap()
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons.matching(identifier: "plan.list.row").element(boundBy: 1).waitForExistence(timeout: 8))
    }

    @MainActor
    func testEmptyPlanListCanStartAddingPlan() {
        let app = launchCompletedApp(arguments: ["-ui-testing"])
        app.tabBars.buttons["账单"].tap()
        app.buttons["bills.plans"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["plan.list.empty"].waitForExistence(timeout: 5))
        app.buttons["添加计划"].tap()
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
