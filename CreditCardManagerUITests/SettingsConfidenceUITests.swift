import XCTest

final class SettingsConfidenceUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
        super.setUp()
    }

    @MainActor
    func testAuthorizedUserCanScheduleTestReminderWithLimitedClaim() {
        let app = launchSettings(arguments: ["-ui-notifications-authorized"])

        let testReminder = app.buttons["settings.notification.test"]
        XCTAssertTrue(testReminder.waitForExistence(timeout: 5))
        testReminder.tap()

        let success = alertText(app, containing: "5 秒后检查")
        XCTAssertTrue(success.waitForExistence(timeout: 5))
        XCTAssertFalse(success.label.contains("已收到"))
        keepScreenshot(of: app, named: "测试提醒安排成功")
    }

    @MainActor
    func testDeniedUserIsShownRecoveryAndIsNotToldReminderWasScheduled() {
        let app = launchSettings(arguments: ["-ui-notifications-denied"])

        XCTAssertTrue(app.staticTexts["settings.notification.denied"].exists)
        XCTAssertTrue(app.buttons["settings.notification.openSystemSettings"].exists)
        app.buttons["settings.notification.test"].tap()
        let denied = alertText(app, containing: "通知权限未开启，未安排测试提醒")
        XCTAssertTrue(denied.waitForExistence(timeout: 5))
        keepScreenshot(of: app, named: "通知权限拒绝")
        app.alerts.buttons["好"].tap()
        XCTAssertTrue(app.buttons["settings.notification.openSystemSettings"].exists)
    }

    @MainActor
    func testNotDeterminedPermissionIsRequestedBeforeScheduling() {
        let app = launchSettings(arguments: ["-ui-notifications-not-determined"])
        app.buttons["settings.notification.test"].tap()

        let message = alertText(app, containing: "未获得通知权限，未安排测试提醒")
        XCTAssertTrue(message.waitForExistence(timeout: 5))
    }

    @MainActor
    func testProvisionalPermissionCanScheduleTestReminder() {
        let app = launchSettings(arguments: ["-ui-notifications-provisional"])
        app.buttons["settings.notification.test"].tap()

        let message = alertText(app, containing: "5 秒后检查")
        XCTAssertTrue(message.waitForExistence(timeout: 5))
        XCTAssertTrue(message.label.contains("5 秒后检查"))
        XCTAssertTrue(message.label.contains("静默"))
        XCTAssertFalse(message.label.contains("已收到"))
    }

    @MainActor
    func testSchedulingFailureIsNotReportedAsSuccess() {
        let app = launchSettings(arguments: [
            "-ui-notifications-authorized",
            "-ui-notifications-add-fails"
        ])
        app.buttons["settings.notification.test"].tap()

        let failure = alertText(app, containing: "测试提醒未能安排")
        XCTAssertTrue(failure.waitForExistence(timeout: 5))
        keepScreenshot(of: app, named: "测试提醒安排失败")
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

        let warning = alertText(app, containing: "未安排任何近期提醒")
        XCTAssertTrue(warning.waitForExistence(timeout: 10), "首次容量超限应明确告知用户")
        app.alerts.buttons["好"].tap()
        XCTAssertTrue(app.tabBars.buttons["待办"].waitForExistence(timeout: 5))

        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(app.tabBars.buttons["待办"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.alerts.firstMatch.exists, "同一容量状态回到前台不能重复打断用户")

        app.tabBars.buttons["我的"].tap()
        app.buttons["settings.defaultReminder"].tap()
        let capacity = app.staticTexts["notification.settings.capacity"]
        XCTAssertTrue(capacity.waitForExistence(timeout: 10), "容量状态应在提醒设置中完成异步对账后显示")
        XCTAssertTrue(capacity.label.contains("近 7 天内有"))
        XCTAssertTrue(capacity.label.contains("笔账单未安排任何近期提醒"))
        XCTAssertFalse(app.alerts.firstMatch.exists, "自动同步不应因容量已满打断用户")
        keepScreenshot(of: app, named: "提醒容量说明")

        app.navigationBars["提醒设置"].buttons.firstMatch.tap()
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
        app.buttons["settings.defaultReminder"].tap()
        let capacity = app.staticTexts["notification.settings.capacity"]
        XCTAssertTrue(capacity.waitForExistence(timeout: 10))
        XCTAssertTrue(capacity.label.contains("近期每笔账单至少已安排一条"))
        XCTAssertTrue(capacity.label.contains("会尝试补排"))
        XCTAssertFalse(app.alerts.firstMatch.exists)
        keepScreenshot(of: app, named: "重复提醒暂未排入说明")

        app.navigationBars["提醒设置"].buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["我的"].waitForExistence(timeout: 5))
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(app.tabBars.buttons["我的"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.alerts.firstMatch.exists, "回到 App 也不能因重复提醒未排入而弹窗")
    }

    @MainActor
    func testStatisticsKeepsCentsInMonthlyBudget() {
        let app = launchSettings(arguments: ["-ui-notifications-authorized", "-ui-seed-dashboard"])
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
        app.tabBars.buttons["统计"].tap()

        let target = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "目标 ¥")).firstMatch
        XCTAssertTrue(target.waitForExistence(timeout: 5))
        XCTAssertTrue(target.label.contains("100.5"), "统计页不能把包含分的还款目标取整")
        keepScreenshot(of: app, named: "还款目标保留分")
        app.tabBars.buttons["我的"].tap()
        scrollUntilHittable(budget, in: app)
        XCTAssertTrue((budget.value as? String ?? "").contains("100.5"))
    }

    @MainActor
    func testSettingsExplainsBackupTimeIsLocalSuccessHistoryOnly() {
        let app = launchSettings(arguments: ["-ui-notifications-authorized"])

        // 小屏/CI 模拟器上备份区在首屏之外，List 未滚到前不会生成该元素。
        let history = app.staticTexts["settings.backup.lastSuccess"]
        scrollUntilExists(history, in: app)
        XCTAssertTrue(history.label.contains("从未备份"))
        let note = app.staticTexts["settings.backup.history.note"]
        scrollUntilExists(note, in: app)
    }

    @MainActor
    func testSettingsProvidesReadOnlyBackupCheckAndFilingLink() {
        let app = launchSettings(arguments: ["-ui-notifications-authorized"])

        let backupCheck = app.buttons["settings.backup.verify"]
        scrollUntilExists(backupCheck, in: app)
        XCTAssertTrue(backupCheck.exists)

        let filing = app.links["settings.filing"]
        scrollUntilExists(filing, in: app)
        XCTAssertTrue(filing.exists)
        XCTAssertTrue(filing.label.contains("陕ICP备2025060958号-13A"))
    }

    @MainActor
    func testBackupCheckPickerCanBeCancelledWithoutChangingSettings() {
        let app = launchSettings(arguments: ["-ui-notifications-authorized"])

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
    func testExportedBackupCanBeCheckedWithoutImporting() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("该验收会写入测试备份文件，只允许在模拟器运行。")
        #endif
        let app = launchSettings(arguments: ["-ui-notifications-authorized"])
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
        app.alerts.buttons["好"].tap()

        let backupCheck = app.buttons["settings.backup.verify"]
        scrollUntilExists(backupCheck, in: app)
        backupCheck.tap()

        let picker = app.otherElements["Browse View (Picker)"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5), "检查备份应打开系统文件选择器")
        let backup = app.cells.matching(
            NSPredicate(format: "identifier CONTAINS %@", filename)
        ).firstMatch
        let importNavigation = app.navigationBars["FullDocumentManagerViewControllerNavigationBar"]
        if !backup.waitForExistence(timeout: 2) {
            if importNavigation.buttons["BackButton"].exists {
                importNavigation.buttons["BackButton"].tap()
            }
            guard localLocation.waitForExistence(timeout: 5), localLocation.isHittable else {
                XCTFail("找不到刚导出的备份，且无法导航到测试模拟器的“我的 iPhone”")
                return
            }
            localLocation.tap()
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

        let checked = alertText(app, containing: "备份文件格式和内容检查通过")
        XCTAssertTrue(checked.waitForExistence(timeout: 10))
        XCTAssertTrue(checked.label.contains("未写入任何数据"))
        XCTAssertTrue(checked.label.contains("旧版备份"))
        keepScreenshot(of: app, named: "备份文件只读检查通过")
        app.alerts.buttons["好"].tap()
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
        app.alerts.buttons["好"].tap()

        let importButton = app.buttons["settings.import"]
        scrollUntilExists(importButton, in: app)
        importButton.tap()
        let picker = app.otherElements["Browse View (Picker)"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5), "导入应打开系统文件选择器")
        let backup = app.cells.matching(
            NSPredicate(format: "identifier CONTAINS %@", filename)
        ).firstMatch
        let importNavigation = app.navigationBars["FullDocumentManagerViewControllerNavigationBar"]
        if !backup.waitForExistence(timeout: 2) {
            if importNavigation.buttons["BackButton"].exists {
                importNavigation.buttons["BackButton"].tap()
            }
            XCTAssertTrue(localLocation.waitForExistence(timeout: 5))
            localLocation.tap()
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
        app.alerts.buttons["好"].tap()
        XCTAssertEqual(count.label, "测试账单数 1", "冲突导入不得新增账单")
    }

    @MainActor
    func testReminderSettingsShowsReconcileControlAndReturnsToSettings() {
        let app = launchSettings(arguments: ["-ui-notifications-authorized"])
        app.buttons["settings.defaultReminder"].tap()

        XCTAssertTrue(app.navigationBars["提醒设置"].waitForExistence(timeout: 5))

        let reconcile = app.buttons["notification.settings.reconcile"]
        scrollUntilHittable(reconcile, in: app)
        // 页面初次同步结束后实际点一次；测试替身没有调用计数，因此不把结果文案当作第二次调用的证据。
        XCTAssertTrue(reconcile.isEnabled)
        reconcile.tap()
        let reenabled = expectation(
            for: NSPredicate(format: "enabled == true"),
            evaluatedWith: reconcile
        )
        wait(for: [reenabled], timeout: 5)
        XCTAssertTrue(reconcile.isEnabled)
        XCTAssertFalse(app.alerts.firstMatch.exists)
        let learnMore = app.descendants(matching: .any)["notification.settings.learnMore"]
        scrollUntilHittable(learnMore, in: app)
        learnMore.tap()
        let explanation = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "周期计划最多提前生成 12 个未来账期")
        ).firstMatch
        scrollUntilHittable(explanation, in: app)
        keepScreenshot(of: app, named: "提醒设置同步后返回")

        app.navigationBars["提醒设置"].buttons.firstMatch.tap()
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
        for _ in 0..<6 where !element.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(element.isHittable, "操作项存在但未滚动到可点击位置：\(element.identifier)")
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
