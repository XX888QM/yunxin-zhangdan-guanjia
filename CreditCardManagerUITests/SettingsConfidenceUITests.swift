import XCTest

final class SettingsConfidenceUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
        super.setUp()
    }

    @MainActor
    func testAuthorizedUserCanScheduleTestReminderWithLimitedClaim() {
        let app = launchSettings(arguments: ["-ui-notifications-authorized"])
        openNotificationPage(in: app)

        let testReminder = app.buttons["settings.notification.test"]
        XCTAssertTrue(testReminder.waitForExistence(timeout: 5))
        testReminder.tap()

        let success = testResult(in: app)
        XCTAssertTrue(success.waitForExistence(timeout: 5))
        XCTAssertTrue(success.label.contains("5 秒后"), success.label)
        XCTAssertFalse(success.label.contains("已收到"))
        XCTAssertFalse(app.alerts.firstMatch.exists, "测试结果写在按钮下方，不弹窗")
        keepScreenshot(of: app, named: "测试提醒安排成功")
    }

    @MainActor
    func testDeniedUserIsShownRecoveryAndIsNotToldReminderWasScheduled() {
        let app = launchSettings(arguments: ["-ui-notifications-denied"])
        let entry = app.buttons["settings.defaultReminder"]
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        XCTAssertTrue(waitForLabel(of: entry, containing: "已关闭"), "被拒在「我的」行右侧显示已关闭：\(entry.label)")
        openNotificationPage(in: app)

        let denied = app.staticTexts["settings.notification.denied"]
        XCTAssertTrue(denied.waitForExistence(timeout: 5))
        XCTAssertTrue(denied.label.contains("已关闭"))
        XCTAssertTrue(app.buttons["settings.notification.openSystemSettings"].exists)
        XCTAssertFalse(app.buttons["settings.notification.enable"].exists)
        app.buttons["settings.notification.test"].tap()
        let result = testResult(in: app)
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        XCTAssertTrue(result.label.contains("通知已关闭，未安排测试通知"), result.label)
        keepScreenshot(of: app, named: "通知权限拒绝")
        XCTAssertTrue(app.buttons["settings.notification.openSystemSettings"].exists)
    }

    @MainActor
    func testNotDeterminedPermissionIsRequestedBeforeScheduling() {
        let app = launchSettings(arguments: ["-ui-notifications-not-determined"])
        openNotificationPage(in: app)
        app.buttons["settings.notification.test"].tap()

        let message = testResult(in: app)
        XCTAssertTrue(message.waitForExistence(timeout: 5))
        XCTAssertTrue(message.label.contains("通知未开启，未安排测试通知"), message.label)
    }

    @MainActor
    func testNotDeterminedShowsEnableButtonThatAsksForPermission() {
        let app = launchSettings(arguments: ["-ui-notifications-not-determined"])
        let entry = app.buttons["settings.defaultReminder"]
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        XCTAssertTrue(waitForLabel(of: entry, containing: "未开启"), entry.label)
        openNotificationPage(in: app)

        XCTAssertTrue(app.staticTexts["settings.notification.status"].label.contains("未开启"))
        XCTAssertTrue(app.staticTexts["notification.settings.next.off"].exists, "通知未开启时整组只提示开启后显示")
        let enable = app.buttons["settings.notification.enable"]
        XCTAssertTrue(enable.exists)
        XCTAssertFalse(app.buttons["settings.notification.openSystemSettings"].exists)
        enable.tap()
        // 测试替身固定不授权：点完后仍停在本页、仍可再次开启，不弹任何提示。
        XCTAssertTrue(enable.waitForExistence(timeout: 5))
        XCTAssertFalse(app.alerts.firstMatch.exists)
        XCTAssertTrue(app.navigationBars["通知"].exists)
        keepScreenshot(of: app, named: "通知未开启")
    }

    @MainActor
    func testProvisionalPermissionCanScheduleTestReminder() {
        let app = launchSettings(arguments: ["-ui-notifications-provisional"])
        openNotificationPage(in: app)
        app.buttons["settings.notification.test"].tap()

        let message = testResult(in: app)
        XCTAssertTrue(message.waitForExistence(timeout: 5))
        XCTAssertTrue(message.label.contains("5 秒后"))
        XCTAssertTrue(message.label.contains("静默"))
        XCTAssertFalse(message.label.contains("已收到"))
    }

    @MainActor
    func testSchedulingFailureIsNotReportedAsSuccess() {
        let app = launchSettings(arguments: [
            "-ui-notifications-authorized",
            "-ui-notifications-add-fails"
        ])
        openNotificationPage(in: app)
        app.buttons["settings.notification.test"].tap()

        let failure = testResult(in: app)
        XCTAssertTrue(failure.waitForExistence(timeout: 5))
        XCTAssertTrue(failure.label.contains("未能安排测试通知"), failure.label)
        XCTAssertFalse(failure.label.contains("已安排"))
        keepScreenshot(of: app, named: "测试提醒安排失败")
    }

    @MainActor
    func testNotificationPageListsUpcomingRemindersWithType() {
        let app = launchSettings(arguments: ["-ui-notifications-authorized", "-ui-seed-dashboard"])
        openNotificationPage(in: app)

        let rows = app.descendants(matching: .any).matching(identifier: "notification.settings.next")
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 10), "已排好的提醒应在通知页列出")
        XCTAssertLessThanOrEqual(rows.count, 3)
        let kinds = ["提前提醒", "到期提醒", "填写金额提醒", "逾期提醒", "稍后提醒"]
        XCTAssertTrue(kinds.contains { rows.firstMatch.label.contains($0) }, rows.firstMatch.label)
        let summary = app.staticTexts["notification.settings.nextSummary"]
        XCTAssertTrue(summary.label.hasPrefix("下一条提醒："), summary.label)
        XCTAssertTrue(app.staticTexts["notification.settings.scheduledCount"].label.contains("本应用上限 60 条"))
        keepScreenshot(of: app, named: "通知页待发送的提醒")

        let showAll = app.buttons["notification.settings.showAll"]
        scrollUntilHittable(showAll, in: app)
        showAll.tap()
        let all = app.navigationBars["全部待发提醒"]
        XCTAssertTrue(all.waitForExistence(timeout: 5))
        let fourth = app.buttons.matching(identifier: "notification.settings.allRow").element(boundBy: 3)
        scrollUntilHittable(fourth, in: app)
        XCTAssertTrue(kinds.contains { fourth.label.contains($0) }, fourth.label)
        fourth.tap()
        XCTAssertTrue(app.descendants(matching: .any)["bill.occurrence.summary"].waitForExistence(timeout: 5),
                      "完整列表应能打开对应账期")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(all.waitForExistence(timeout: 5))
        all.buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["通知"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["notification.settings.showAll"].exists, "返回后保留完整列表入口")
    }

    @MainActor
    func testDefaultReminderCanBeAppliedToExistingPlans() {
        let app = launchSettings(arguments: ["-ui-notifications-authorized", "-ui-seed-sensitive-plan"])
        openNotificationPage(in: app)
        let apply = app.buttons["defaultReminder.applyToExisting"]
        XCTAssertFalse(apply.exists, "没改默认值前不出现")

        let offset = app.descendants(matching: .any)["defaultReminder.offset"]
        scrollUntilHittable(offset, in: app)
        offset.tap()
        let option = app.buttons["提前1天"]
        XCTAssertTrue(option.waitForExistence(timeout: 5))
        option.tap()

        scrollUntilHittable(apply, in: app)
        XCTAssertTrue(apply.label.contains("同步至现有 2 笔账单"), apply.label)
        XCTAssertTrue(apply.label.contains("提前1天"), apply.label)
        apply.tap()
        let confirm = app.alerts.buttons["同步"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "改已有账单前要二次确认")
        confirm.tap()
        let done = alertText(app, containing: "已将 2 笔账单的提醒同步为提前1天")
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        app.alerts.buttons["确定"].tap()
        XCTAssertTrue(apply.waitForNonExistence(timeout: 5), "改完后按钮消失")
    }

    @MainActor
    func testReminderCapacityWarningIsShownOnceAndThenStaysInSettings() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-ui-testing",
            "-ui-notifications-authorized",
            "-ui-seed-reminder-capacity"
        ]
        app.launch()

        let warning = alertText(app, containing: "笔账单暂未安排提醒")
        XCTAssertTrue(warning.waitForExistence(timeout: 10), "首次容量超限应明确告知用户")
        XCTAssertTrue(warning.label.contains("「我的」→「通知」"))
        app.alerts.buttons["确定"].tap()
        XCTAssertTrue(app.tabBars.buttons["待办"].waitForExistence(timeout: 5))

        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(app.tabBars.buttons["待办"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.alerts.firstMatch.exists, "同一容量状态回到前台不能重复打断用户")

        let dueDayRisk = app.buttons["home.notification.missingDueDays"]
        scrollUntilHittable(dueDayRisk, in: app)
        XCTAssertTrue(dueDayRisk.label.contains("未安排到期当天的提醒"), dueDayRisk.label)
        dueDayRisk.tap()
        let notificationPage = app.navigationBars["通知"]
        XCTAssertTrue(notificationPage.waitForExistence(timeout: 5), "待办的风险提示可直接打开通知设置")
        notificationPage.buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["待办"].waitForExistence(timeout: 5))

        app.tabBars.buttons["我的"].tap()
        openNotificationPage(in: app)
        let capacity = app.staticTexts["notification.settings.capacity"]
        XCTAssertTrue(capacity.waitForExistence(timeout: 10), "容量状态应在通知页完成异步对账后显示")
        XCTAssertTrue(capacity.label.contains("受本应用 60 条上限限制"))
        XCTAssertTrue(capacity.label.contains("笔账单暂未安排提醒"))
        XCTAssertFalse(app.alerts.firstMatch.exists, "自动同步不应因容量已满打断用户")

        // 排不下时才出现「重新安排提醒」；点一次后应重新可用，且不弹窗。
        let reconcile = app.buttons["notification.settings.reconcile"]
        scrollUntilHittable(reconcile, in: app)
        reconcile.tap()
        let reenabled = expectation(
            for: NSPredicate(format: "enabled == true"),
            evaluatedWith: reconcile
        )
        wait(for: [reenabled], timeout: 10)
        XCTAssertFalse(app.alerts.firstMatch.exists)
        keepScreenshot(of: app, named: "提醒容量说明")

        app.navigationBars["通知"].buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["我的"].waitForExistence(timeout: 5), "返回后应回到设置页")
    }

    @MainActor
    func testReminderCapacityDropsRepeatsWithoutInterruptingCoveredBills() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-ui-testing",
            "-ui-notifications-authorized",
            "-ui-seed-reminder-coverage"
        ]
        app.launch()

        XCTAssertTrue(app.tabBars.buttons["待办"].waitForExistence(timeout: 5))
        XCTAssertFalse(
            app.alerts.firstMatch.waitForExistence(timeout: 2),
            "每笔账单已有提醒时，少排重复提醒不应打断用户"
        )

        app.tabBars.buttons["我的"].tap()
        openNotificationPage(in: app)
        let capacity = app.staticTexts["notification.settings.capacity"]
        XCTAssertTrue(capacity.waitForExistence(timeout: 10))
        XCTAssertTrue(capacity.label.contains("每笔近期账单均已安排至少一条提醒"))
        XCTAssertTrue(capacity.label.contains("尝试补排"))
        XCTAssertFalse(app.buttons["notification.settings.reconcile"].exists, "只少排重复提醒时不需要手动刷新")
        XCTAssertFalse(app.alerts.firstMatch.exists)
        keepScreenshot(of: app, named: "重复提醒暂未排入说明")

        app.navigationBars["通知"].buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["我的"].waitForExistence(timeout: 5))
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(app.tabBars.buttons["我的"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.alerts.firstMatch.exists, "回到 App 也不能因重复提醒未排入而弹窗")
    }

    @MainActor
    func testStatisticsKeepsCentsInMonthlyBudget() {
        let app = launchSettings(arguments: ["-ui-notifications-authorized", "-ui-seed-dashboard"])
        // 「本月准备还款」（原「我的」页还款目标）搬进了 待办 → 本月明细。
        app.tabBars.buttons["待办"].tap()
        let entry = app.buttons["home.statistics"]
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        entry.tap()

        let budget = app.textFields["settings.budget"]
        scrollUntilHittable(budget, in: app)
        budget.tap()
        let existing = budget.value as? String ?? ""
        budget.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: existing.count))
        budget.typeText("100.5")
        let done = app.buttons["settings.budget.done"]
        XCTAssertTrue(done.waitForExistence(timeout: 3))
        done.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3))

        let result = app.descendants(matching: .any)["statistics.budget"].firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        XCTAssertTrue(result.label.contains("100.5"), "本月明细不能把包含分的准备还款取整：\(result.label)")
        keepScreenshot(of: app, named: "本月准备还款保留分")

        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        entry.tap()
        scrollUntilHittable(budget, in: app)
        XCTAssertTrue((budget.value as? String ?? "").contains("100.5"))
    }

    @MainActor
    func testSettingsExplainsBackupTimeIsLocalSuccessHistoryOnly() {
        let app = launchSettings(arguments: ["-ui-notifications-authorized"])
        let entry = app.buttons["settings.backup"]
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        XCTAssertTrue(entry.label.contains("尚未备份"), entry.label)
        openBackupPage(in: app)

        let history = app.staticTexts["settings.backup.lastSuccess"]
        scrollUntilExists(history, in: app)
        XCTAssertTrue(history.label.contains("尚未备份"))
        let note = app.staticTexts["settings.backup.history.note"]
        scrollUntilExists(note, in: app)
    }

    @MainActor
    func testSettingsProvidesReadOnlyBackupCheckAndFilingLink() {
        let app = launchSettings(arguments: ["-ui-notifications-authorized"])

        let filing = app.staticTexts["settings.filing"]
        scrollUntilExists(filing, in: app)
        XCTAssertTrue(filing.exists)
        XCTAssertTrue(filing.label.contains("陕ICP备2025060958号-13A"))

        app.swipeDown()
        openBackupPage(in: app)
        let backupCheck = app.buttons["settings.backup.verify"]
        scrollUntilExists(backupCheck, in: app)
        XCTAssertTrue(backupCheck.exists)
    }

    @MainActor
    func testBackupCheckPickerCanBeCancelledWithoutChangingSettings() {
        let app = launchSettings(arguments: ["-ui-notifications-authorized"])
        openBackupPage(in: app)

        let backupCheck = app.buttons["settings.backup.verify"]
        scrollUntilExists(backupCheck, in: app)
        backupCheck.tap()

        let picker = app.otherElements["Browse View (Picker)"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5), "检查备份应先打开系统文件选择器")
        let cancel = picker.buttons["取消"]
        if cancel.waitForExistence(timeout: 2) {
            cancel.tap()
        } else {
            // iOS 26+ 的文件选择器可能不暴露“取消”按钮；下拉系统 Sheet 等同取消。
            picker.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.005))
                .press(forDuration: 0.1, thenDragTo: picker.coordinate(
                    withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)
                ))
        }

        XCTAssertTrue(picker.waitForNonExistence(timeout: 5), "取消后系统文件选择器必须关闭")
        XCTAssertTrue(backupCheck.waitForExistence(timeout: 5), "取消文件选择后应返回设置页")
        XCTAssertFalse(app.alerts.firstMatch.exists, "取消检查不能导入数据或显示检查结果")
        keepScreenshot(of: app, named: "取消备份检查后返回设置")
    }

    @MainActor
    func testClearDataConfirmationCanExportFirst() {
        let app = launchSettings(arguments: ["-ui-notifications-authorized"])
        openBackupPage(in: app)

        let clear = app.buttons["settings.clearData"]
        scrollUntilExists(clear, in: app)
        clear.tap()
        let exportFirst = app.alerts.buttons["先导出备份"]
        XCTAssertTrue(exportFirst.waitForExistence(timeout: 5), "从没备份过时，清空前先给导出备份的机会")
        exportFirst.tap()

        // 确认框收起后要能接着打开系统「存储到文件」，不能被弹窗切换吞掉。
        let filenameField = app.textFields["DOCPicker.filenameTextField"]
        XCTAssertTrue(filenameField.waitForExistence(timeout: 10), "先导出备份应打开系统文件选择器")
        let navigation = app.navigationBars["FullDocumentManagerViewControllerNavigationBar"]
        let cancel = navigation.buttons["取消"]
        if cancel.exists {
            cancel.tap()
        } else {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12))
                .press(forDuration: 0.1, thenDragTo: app.coordinate(
                    withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)
                ))
        }
        XCTAssertTrue(filenameField.waitForNonExistence(timeout: 5), "取消后系统文件选择器必须关闭")
        XCTAssertFalse(app.alerts.firstMatch.exists, "取消导出不提示、不清空")
        XCTAssertEqual(app.staticTexts["settings.backup.lastSuccess"].label, "尚未备份")
    }

    @MainActor
    func testExportedBackupCanBeCheckedWithoutImporting() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("该验收会写入测试备份文件，只允许在模拟器运行。")
        #endif
        let app = launchSettings(arguments: ["-ui-notifications-authorized"])
        openBackupPage(in: app)
        let filename = "CCM-UI-\(UUID().uuidString)"

        let export = app.buttons["settings.export"]
        scrollUntilExists(export, in: app)
        export.tap()

        let filenameField = app.textFields["DOCPicker.filenameTextField"]
        XCTAssertTrue(filenameField.waitForExistence(timeout: 10), "导出应打开系统文件选择器")
        let navigation = app.navigationBars["FullDocumentManagerViewControllerNavigationBar"]
        if navigation.buttons["BackButton"].exists {
            navigation.buttons["BackButton"].tap()
        }
        let localLocation = app.cells.matching(identifier: "DOC.sidebar.item.我的iPhone").firstMatch
        XCTAssertTrue(localLocation.waitForExistence(timeout: 5), "必须能选择测试模拟器的“我的 iPhone”")
        localLocation.tap()

        let previousName = filenameField.value as? String ?? ""
        filenameField.tap()
        filenameField.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: previousName.count))
        filenameField.typeText(filename)
        XCTAssertEqual(filenameField.value as? String, filename)
        navigation.buttons["保存"].tap()

        let exported = alertText(app, containing: "备份已导出")
        XCTAssertTrue(exported.waitForExistence(timeout: 10))
        XCTAssertTrue(exported.label.contains(filename), "导出后要告诉用户文件名：\(exported.label)")
        app.alerts.buttons["确定"].tap()
        XCTAssertTrue(app.staticTexts["settings.backup.lastSuccess"].label.hasPrefix("上次备份："))

        let backupCheck = app.buttons["settings.backup.verify"]
        scrollUntilExists(backupCheck, in: app)
        backupCheck.tap()

        let picker = app.otherElements["Browse View (Picker)"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5), "检查备份应打开系统文件选择器")
        let backup = app.cells.matching(
            NSPredicate(format: "identifier CONTAINS %@", filename)
        ).firstMatch
        let importNavigation = app.navigationBars["FullDocumentManagerViewControllerNavigationBar"]
        // 系统文件选择器会记住上次位置，有时停在子目录里，侧边栏要多退几层才出现。
        // 多次运行后「我的 iPhone」里测试文件很多，新文件可能在网格下方，要往下翻。
        var attempts = 0
        while !backup.waitForExistence(timeout: 2), attempts < 8 {
            attempts += 1
            if localLocation.exists, localLocation.isHittable {
                localLocation.tap()
            } else if importNavigation.buttons["BackButton"].exists {
                importNavigation.buttons["BackButton"].tap()
            } else {
                picker.swipeUp()
            }
        }
        guard backup.exists else {
            XCTFail("找不到刚导出的备份，且无法导航到测试模拟器的“我的 iPhone”")
            return
        }
        guard backup.waitForExistence(timeout: 5) else {
            XCTFail("应能选回刚导出的唯一测试备份：\(filename)")
            return
        }
        backup.tap()
        // iOS 27 文件选择器偶尔只聚焦网格项；再次双击才将文件交回 App。
        if !picker.waitForNonExistence(timeout: 2) {
            backup.doubleTap()
        }
        XCTAssertTrue(picker.waitForNonExistence(timeout: 5), "选中文件后系统选择器必须关闭")

        let checked = alertText(app, containing: "备份文件检查通过")
        XCTAssertTrue(checked.waitForExistence(timeout: 10))
        XCTAssertTrue(checked.label.contains("未写入任何数据"))
        XCTAssertTrue(checked.label.contains("旧版备份"))
        keepScreenshot(of: app, named: "备份文件只读检查通过")
        app.alerts.buttons["确定"].tap()
        XCTAssertTrue(backupCheck.waitForExistence(timeout: 5), "检查后应留在设置页，未进入导入确认")
    }

    @MainActor
    func testLegacyBackupConflictIsRejectedAfterRealExportAndImport() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("该验收会写入测试备份文件，只允许在模拟器运行。")
        #endif
        let app = launchSettings(arguments: [
            "-ui-notifications-authorized",
            "-ui-seed-legacy-backup-conflict"
        ])
        openBackupPage(in: app)
        let count = app.staticTexts["settings.test.backupConflictBillCount"]
        scrollUntilExists(count, in: app)
        XCTAssertEqual(count.label, "测试账单数 1")

        let filename = "CCM-Conflict-\(UUID().uuidString)"
        let export = app.buttons["settings.export"]
        scrollUntilExists(export, in: app)
        export.tap()

        let filenameField = app.textFields["DOCPicker.filenameTextField"]
        XCTAssertTrue(filenameField.waitForExistence(timeout: 10), "导出应打开系统文件选择器")
        let navigation = app.navigationBars["FullDocumentManagerViewControllerNavigationBar"]
        if navigation.buttons["BackButton"].exists {
            navigation.buttons["BackButton"].tap()
        }
        let localLocation = app.cells.matching(identifier: "DOC.sidebar.item.我的iPhone").firstMatch
        XCTAssertTrue(localLocation.waitForExistence(timeout: 5), "必须能选择测试模拟器的“我的 iPhone”")
        localLocation.tap()
        let previousName = filenameField.value as? String ?? ""
        filenameField.tap()
        filenameField.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: previousName.count))
        filenameField.typeText(filename)
        navigation.buttons["保存"].tap()

        XCTAssertTrue(alertText(app, containing: "备份已导出").waitForExistence(timeout: 10))
        app.alerts.buttons["确定"].tap()

        let importButton = app.buttons["settings.import"]
        scrollUntilExists(importButton, in: app)
        importButton.tap()
        let picker = app.otherElements["Browse View (Picker)"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5), "导入应打开系统文件选择器")
        let backup = app.cells.matching(
            NSPredicate(format: "identifier CONTAINS %@", filename)
        ).firstMatch
        let importNavigation = app.navigationBars["FullDocumentManagerViewControllerNavigationBar"]
        // 与 testBackupCheck 同一套导航：选择器可能停在子目录，或新文件在网格下方。
        var attempts = 0
        while !backup.waitForExistence(timeout: 2), attempts < 8 {
            attempts += 1
            if localLocation.exists, localLocation.isHittable {
                localLocation.tap()
            } else if importNavigation.buttons["BackButton"].exists {
                importNavigation.buttons["BackButton"].tap()
            } else {
                picker.swipeUp()
            }
        }
        XCTAssertTrue(backup.waitForExistence(timeout: 5), "应能选回刚导出的冲突备份")
        backup.tap()
        // iOS 27 文件选择器偶尔只聚焦网格项；再次双击才将文件交回 App。
        if !picker.waitForNonExistence(timeout: 2) {
            backup.doubleTap()
        }
        XCTAssertTrue(picker.waitForNonExistence(timeout: 5))

        XCTAssertTrue(app.alerts["导入备份"].waitForExistence(timeout: 10), "选文件后应要求确认导入")
        XCTAssertTrue(alertText(app, containing: "旧版备份").exists)
        app.alerts["导入备份"].buttons["导入"].tap()
        let failure = alertText(app, containing: "旧备份与本机计划存在同日账期冲突")
        XCTAssertTrue(failure.waitForExistence(timeout: 10))
        XCTAssertTrue(failure.label.contains("未导入任何数据"))
        keepScreenshot(of: app, named: "旧备份同日账期冲突被拒绝")
        app.alerts.buttons["确定"].tap()
        XCTAssertEqual(count.label, "测试账单数 1", "冲突导入不得新增账单")
    }

    @MainActor
    func testNotificationPageShowsAllScheduledAndReturnsToSettings() {
        let app = launchSettings(arguments: ["-ui-notifications-authorized"])
        openNotificationPage(in: app)

        let result = app.staticTexts["notification.settings.reconcileResult"]
        XCTAssertTrue(result.waitForExistence(timeout: 10), "进入页面会自动对账")
        XCTAssertEqual(result.label, "可在下方设置新账单的默认提醒。")
        XCTAssertFalse(app.buttons["notification.settings.reconcile"].exists, "都排好时不显示「重新安排提醒」")
        XCTAssertTrue(app.staticTexts["notification.settings.next.empty"].exists)
        XCTAssertFalse(app.alerts.firstMatch.exists)
        let learnMore = app.descendants(matching: .any)["notification.settings.learnMore"]
        scrollUntilHittable(learnMore, in: app)
        learnMore.tap()
        let explanation = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "建议每月打开应用核对")
        ).firstMatch
        scrollUntilHittable(explanation, in: app)
        keepScreenshot(of: app, named: "通知页都已排好")

        app.navigationBars["通知"].buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["我的"].waitForExistence(timeout: 5), "返回后应回到设置页")
    }

    @MainActor
    private func scrollUntilExists(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<6 where !element.waitForExistence(timeout: 1) {
            app.swipeUp()
        }
        XCTAssertTrue(element.exists)
    }

    @MainActor
    private func scrollUntilHittable(_ element: XCUIElement, in app: XCUIApplication) {
        // 表单是懒加载的：屏幕外的行还没生成，要边滚边找。
        for _ in 0..<6 where !(element.exists && element.isHittable) {
            app.swipeUp()
        }
        XCTAssertTrue(element.isHittable, "操作项存在但未滚动到可点击位置：\(element.identifier)")
    }

    @MainActor
    private func openNotificationPage(in app: XCUIApplication) {
        let entry = app.buttons["settings.defaultReminder"]
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        entry.tap()
        XCTAssertTrue(app.navigationBars["通知"].waitForExistence(timeout: 5))
    }

    @MainActor
    private func openBackupPage(in app: XCUIApplication) {
        let entry = app.buttons["settings.backup"]
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        entry.tap()
        XCTAssertTrue(app.navigationBars["备份与恢复"].waitForExistence(timeout: 5))
    }

    @MainActor
    private func testResult(in app: XCUIApplication) -> XCUIElement {
        app.staticTexts["settings.notification.testResult"]
    }

    @MainActor
    private func waitForLabel(of element: XCUIElement, containing text: String) -> Bool {
        let predicate = NSPredicate(format: "label CONTAINS %@", text)
        return XCTWaiter.wait(
            for: [XCTNSPredicateExpectation(predicate: predicate, object: element)],
            timeout: 5
        ) == .completed
    }

    @MainActor
    private func launchSettings(arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing"] + arguments
        app.launch()
        let start = app.buttons["onboarding.start"]
        if start.waitForExistence(timeout: 5) { start.tap() }
        app.tabBars.buttons["我的"].tap()
        return app
    }

    @MainActor
    private func alertText(_ app: XCUIApplication, containing phrase: String) -> XCUIElement {
        app.alerts.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", phrase)
        ).firstMatch
    }

    @MainActor
    private func keepScreenshot(of app: XCUIApplication, named name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
