import XCTest

private let filePickerTimeout: TimeInterval = 45

final class SettingsConfidenceUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
        super.setUp()
    }

    @MainActor
    func testDeniedUserIsShownRecovery() {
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
        keepScreenshot(of: app, named: "通知权限拒绝")
    }

    @MainActor
    func testNotDeterminedShowsEnableButtonThatAsksForPermission() {
        let app = launchSettings(arguments: ["-ui-notifications-not-determined"])
        let entry = app.buttons["settings.defaultReminder"]
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        XCTAssertTrue(waitForLabel(of: entry, containing: "未开启"), entry.label)
        openNotificationPage(in: app)

        XCTAssertTrue(waitForLabel(of: app.staticTexts["settings.notification.status"], containing: "未开启"))
        XCTAssertFalse(app.buttons["notification.settings.missingDue"].exists)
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
    func testProvisionalPermissionShowsTemporaryStatus() {
        let app = launchSettings(arguments: ["-ui-notifications-provisional"])
        openNotificationPage(in: app)
        let status = app.staticTexts["settings.notification.status"]
        XCTAssertTrue(waitForLabel(of: status, containing: "通知已获临时授权"), status.label)
    }

    @MainActor
    func testSchedulingFailureShowsRetryOnNotificationPage() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-ui-testing", "-ui-seed-dashboard", "-ui-notifications-authorized", "-ui-notifications-add-fails"
        ]
        app.launch()
        let start = app.buttons["onboarding.start"]
        if start.waitForExistence(timeout: 5) { start.tap() }
        let prompt = alertText(app, containing: "部分提醒未能安排")
        XCTAssertTrue(prompt.waitForExistence(timeout: 10))
        app.alerts.buttons["确定"].tap()
        app.tabBars.buttons["我的"].tap()
        openNotificationPage(in: app)

        XCTAssertTrue(app.staticTexts["notification.settings.reconcileFailed"].waitForExistence(timeout: 10))
        // 排不下时才出现「重新安排提醒」；点一次后应重新可用，且不弹窗。
        let retry = app.buttons["notification.settings.reconcile"]
        XCTAssertTrue(retry.exists)
        retry.tap()
        XCTAssertTrue(waitForLabel(of: retry, containing: "重新安排提醒"), retry.label)
        XCTAssertFalse(app.alerts.firstMatch.exists)
        keepScreenshot(of: app, named: "提醒安排失败")
    }

    @MainActor
    func testNotificationPageShowsOnlyNextReminderWhenCovered() {
        let app = launchSettings(arguments: ["-ui-notifications-authorized", "-ui-seed-dashboard"])
        openNotificationPage(in: app)

        let summary = app.staticTexts["notification.settings.nextSummary"]
        XCTAssertTrue(waitForLabel(of: summary, containing: "下一条提醒："), summary.label)
        assertNoReminderAttention(in: app)
        XCTAssertFalse(app.buttons["查看全部待发提醒"].exists)
        keepScreenshot(of: app, named: "通知页下一条提醒")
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
        XCTAssertFalse(capacity.label.contains("60 条"), capacity.label)
        XCTAssertTrue(capacity.label.contains("笔账单暂未安排提醒"))
        XCTAssertFalse(app.alerts.firstMatch.exists, "自动同步不应因容量已满打断用户")

        XCTAssertTrue(app.buttons["notification.settings.missingDue"].exists)
        XCTAssertFalse(app.buttons["notification.settings.reconcile"].exists)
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
        let summary = app.staticTexts["notification.settings.nextSummary"]
        XCTAssertTrue(waitForLabel(of: summary, containing: "下一条提醒："), summary.label)
        assertNoReminderAttention(in: app)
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
    func testMonthlyDetailListsBillsAndBudgetIncludesOverdue() {
        let app = launchSettings(arguments: [
            "-ui-notifications-authorized", "-ui-seed-dashboard", "-ui-seed-multiple-occurrences"
        ])
        app.tabBars.buttons["待办"].tap()
        let entry = app.buttons["home.statistics"]
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        entry.tap()

        let budget = app.textFields["settings.budget"]
        scrollUntilHittable(budget, in: app)
        budget.tap()
        budget.typeText("20000")
        app.buttons["settings.budget.done"].tap()
        let result = app.descendants(matching: .any)["statistics.budget"].firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        XCTAssertTrue(result.label.contains("本月应还（含逾期） ¥31,700"), "预算要算上以前逾期未还的：\(result.label)")
        XCTAssertTrue(result.label.contains("超出预算 ¥11,700"), result.label)

        let calendar = beijingCalendar
        let earlierCount = [-90, -60, -30].filter {
            !calendar.isDate(calendar.date(byAdding: .day, value: $0, to: Date())!, equalTo: Date(), toGranularity: .month)
        }.count
        scrollUntilExists(app.staticTexts["以前月份未还清 · \(earlierCount) 笔"], in: app)
        let rows = app.buttons.matching(identifier: "statistics.bill")
        let oldest = rows.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "房租", "已逾期")).firstMatch
        scrollUntilHittable(oldest, in: app)
        oldest.tap()
        XCTAssertTrue(app.descendants(matching: .any)["bill.occurrence.summary"].firstMatch.waitForExistence(timeout: 5))
        app.navigationBars.buttons.firstMatch.tap()
        scrollUntilExists(app.staticTexts["本月到期 · \(8 - earlierCount) 笔"], in: app)
        scrollUntilExists(rows.matching(NSPredicate(format: "label CONTAINS %@", "金额待填")).firstMatch, in: app)
        scrollUntilExists(rows.matching(NSPredicate(format: "label CONTAINS %@", "已还清")).firstMatch, in: app)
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
    func testSettingsShowsFilingNumberAndSingleRestoreEntry() {
        let app = launchSettings(arguments: ["-ui-notifications-authorized"])

        let filing = app.staticTexts["settings.filing"]
        scrollUntilExists(filing, in: app)
        XCTAssertTrue(filing.exists)
        XCTAssertTrue(filing.label.contains("陕ICP备2025060958号-13A"))

        app.swipeDown()
        openBackupPage(in: app)
        scrollUntilExists(app.buttons["settings.import"], in: app)
        XCTAssertFalse(app.buttons["检查备份文件"].exists, "恢复前会先显示预览，不再单独提供检查入口")
    }

    @MainActor
    func testEveryBackupFileEntryOpensSystemPickerAndCanBeCancelled() {
        for arguments in [[], ["-autoBackup.bookmark", "<00>", "-autoBackup.folderName", "测试文件夹"]] {
            let app = launchSettings(arguments: ["-ui-notifications-authorized"] + arguments)
            openBackupPage(in: app)
            let folderEntry = app.buttons[arguments.isEmpty ? "settings.autoBackup.enable" : "settings.autoBackup.changeFolder"]
            let restoreEntry = app.buttons["settings.import"]

            for entry in [restoreEntry, folderEntry, restoreEntry] {
                scrollUntilHittable(entry, in: app)
                let name = entry.label
                entry.tap()
                XCTAssertTrue(filePicker(in: app).waitForExistence(timeout: filePickerTimeout), "「\(name)」应打开系统文件选择器")
                let open = filePicker(in: app).documentPickerButton("打开", "Open")
                XCTAssertEqual(
                    open.waitForExistence(timeout: entry == folderEntry ? 10 : 3), entry == folderEntry,
                    "只有选文件夹时才能打开整个文件夹"
                )
                keepScreenshot(of: app, named: "\(name)打开文件选择器")
                cancelPicker(in: app)
                XCTAssertTrue(entry.waitForExistence(timeout: 5), "取消文件选择后应返回备份页")
                XCTAssertFalse(app.alerts.firstMatch.exists, "取消选择文件不提示、不恢复")
            }
        }
    }

    @MainActor
    func testChoosingFolderTurnsOnAutoBackupAndWritesFile() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("该验收会写入测试备份文件，只允许在模拟器运行。")
        #endif
        let app = launchSettings(arguments: ["-ui-notifications-authorized", "-ui-seed-dashboard"])
        openBackupPage(in: app)
        let enable = app.buttons["settings.autoBackup.enable"]
        scrollUntilHittable(enable, in: app)
        enable.tap()
        let picker = browsingPicker(in: app)
        openLocalFolder(in: app)
        let open = picker.documentPickerButton("打开", "Open")
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        open.tap()
        if !picker.waitForNonExistence(timeout: 5) { open.tap() }

        XCTAssertTrue(alertText(app, containing: "已备份至").waitForExistence(timeout: 10), "选完文件夹应开启并立即备份一次")
        keepScreenshot(of: app, named: "选择文件夹后已备份")
        app.alerts.buttons["确定"].tap()
        XCTAssertTrue(waitForLabel(of: app.staticTexts["settings.autoBackup.lastSuccess"], containing: "上次自动备份："))
        XCTAssertFalse(app.staticTexts["settings.autoBackup.failure"].exists)
    }

    @MainActor
    func testAutoBackupFailureShowsOnHomeOpensBackupPageAndClears() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-ui-testing", "-ui-seed-dashboard", "-ui-notifications-authorized",
            "-autoBackup.bookmark", "<00>", "-autoBackup.folderName", "测试文件夹"
        ]
        app.launch()
        let start = app.buttons["onboarding.start"]
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        start.tap()
        XCTAssertTrue(app.staticTexts["dashboard.outstanding"].waitForExistence(timeout: 5))
        let open = app.buttons["home.autoBackupFailure.open"]
        XCTAssertFalse(open.exists)

        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(open.waitForExistence(timeout: 8), "自动备份失败要在待办页直接看到")
        XCTAssertTrue(app.staticTexts["自动备份失败"].exists)
        XCTAssertTrue(app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "请重新选择文件夹")
        ).firstMatch.exists)
        XCTAssertFalse(app.alerts.firstMatch.exists, "自动备份失败不弹窗")
        keepScreenshot(of: app, named: "待办页自动备份失败提示")

        open.tap()
        let page = app.navigationBars["备份与恢复"]
        XCTAssertTrue(page.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["settings.autoBackup.failure"].waitForExistence(timeout: 5))
        let disable = app.buttons["settings.autoBackup.disable"]
        scrollUntilHittable(disable, in: app)
        disable.tap()
        XCTAssertTrue(app.staticTexts["settings.autoBackup.failure"].waitForNonExistence(timeout: 5))
        XCTAssertFalse(page.waitForNonExistence(timeout: 3), "处理好后应留在备份页，不能自己退回去")
        page.buttons.firstMatch.tap()
        XCTAssertTrue(app.staticTexts["dashboard.outstanding"].waitForExistence(timeout: 5))
        XCTAssertFalse(open.exists, "处理好后待办页的提示应消失")
    }

    @MainActor
    func testAutoBackupFailureRemainsVisibleWhenNotificationsAreDenied() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-ui-testing", "-ui-seed-dashboard", "-ui-notifications-denied",
            "-autoBackup.bookmark", "<00>", "-autoBackup.folderName", "测试文件夹"
        ]
        app.launch()
        let start = app.buttons["onboarding.start"]
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        start.tap()
        let denied = app.staticTexts["home.notification.denied"]
        let open = app.buttons["home.autoBackupFailure.open"]
        XCTAssertTrue(denied.waitForExistence(timeout: 5))
        XCTAssertFalse(open.exists)

        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(open.waitForExistence(timeout: 8))
        XCTAssertTrue(denied.exists)
        XCTAssertTrue(app.buttons["home.notification.openSystemSettings"].exists)
        XCTAssertFalse(app.alerts.firstMatch.exists)
        scrollUntilHittable(open, in: app)
        open.tap()
        XCTAssertTrue(app.staticTexts["settings.autoBackup.failure"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testClearDataConfirmationCanExportFirst() {
        let app = launchSettings(arguments: ["-ui-notifications-authorized"])
        openBackupPage(in: app)

        let clear = app.buttons["settings.clearData"]
        scrollUntilExists(clear, in: app)
        let filenameField = openBackupExport(in: app) {
            clear.tap()
            let exportFirst = app.alerts.buttons["先导出备份"]
            XCTAssertTrue(exportFirst.waitForExistence(timeout: 5), "从没备份过时，清空前先给导出备份的机会")
            exportFirst.tap()
        }

        // 确认框收起后要能接着打开系统「存储到文件」，不能被弹窗切换吞掉。
        XCTAssertTrue(filenameField.waitForExistence(timeout: 20), "先导出备份应打开系统文件选择器")
        cancelPicker(in: app)
        XCTAssertTrue(filenameField.waitForNonExistence(timeout: 5), "取消后系统文件选择器必须关闭")
        XCTAssertFalse(app.alerts.firstMatch.exists, "取消导出不提示、不清空")
        XCTAssertEqual(app.staticTexts["settings.backup.lastSuccess"].label, "尚未备份")
    }

    @MainActor
    func testClearAllDataForgetsBackupTimeWithoutBackupReminder() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("该验收会写入测试备份文件，只允许在模拟器运行。")
        #endif
        let app = launchSettings(arguments: ["-ui-notifications-authorized", "-ui-seed-dashboard"])
        openBackupPage(in: app)
        exportBackup(named: "CCM-UI-\(UUID().uuidString)", in: app)
        let history = app.staticTexts["settings.backup.lastSuccess"]
        XCTAssertTrue(history.label.hasPrefix("上次备份："), history.label)

        let clear = app.buttons["settings.clearData"]
        scrollUntilHittable(clear, in: app)
        clear.tap()
        let confirm = app.alerts.buttons["清空全部数据"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        keepScreenshot(of: app, named: "清空全部数据确认")
        confirm.tap()
        XCTAssertTrue(alertText(app, containing: "全部数据已清空").waitForExistence(timeout: 5))
        app.alerts.buttons["确定"].tap()
        app.swipeDown()
        XCTAssertTrue(waitForLabel(of: history, containing: "尚未备份"), "清空后不能还显示旧的备份时间：\(history.label)")

        app.tabBars.buttons["待办"].tap()
        XCTAssertTrue(app.staticTexts["home.empty"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["home.backupReminder"].exists, "没有账单时不提醒备份")
        keepScreenshot(of: app, named: "清空后待办页")
    }

    @MainActor
    func testRestorePreviewsRecordsAndWritesOnlyAfterConfirmation() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("该验收会写入测试备份文件，只允许在模拟器运行。")
        #endif
        let filename = "CCM-UI-\(UUID().uuidString)"
        let source = launchSettings(arguments: ["-ui-notifications-authorized", "-ui-seed-dashboard"])
        openBackupPage(in: source)
        exportBackup(named: filename, in: source)
        XCTAssertTrue(source.staticTexts["settings.backup.lastSuccess"].label.hasPrefix("上次备份："))

        let app = launchSettings(arguments: ["-ui-notifications-authorized"])
        openBackupPage(in: app)
        let preview = app.alerts["从备份恢复"]
        let previewText = alertText(app, containing: "备份包含 4 笔账单")

        pickBackup(named: filename, from: app.buttons["settings.import"], in: app)
        XCTAssertTrue(preview.waitForExistence(timeout: 10), "选文件后应先显示预览并要求确认")
        XCTAssertTrue(previewText.label.contains("预计新增 4 条记录"), previewText.label)
        keepScreenshot(of: app, named: "恢复前预览")
        preview.buttons["取消"].tap()
        app.tabBars.buttons["待办"].tap()
        XCTAssertTrue(app.staticTexts["home.empty"].waitForExistence(timeout: 5), "取消后不得写入任何账单")

        app.tabBars.buttons["我的"].tap()
        pickBackup(named: filename, from: app.buttons["settings.import"], in: app)
        XCTAssertTrue(preview.waitForExistence(timeout: 10))
        preview.buttons["恢复"].tap()
        XCTAssertTrue(alertText(app, containing: "已恢复 4 条记录").waitForExistence(timeout: 10))
        app.alerts.buttons["确定"].tap()

        pickBackup(named: filename, from: app.buttons["settings.import"], in: app)
        let repeated = alertText(app, containing: "没有可恢复的新记录")
        XCTAssertTrue(repeated.waitForExistence(timeout: 10))
        XCTAssertTrue(repeated.label.contains("跳过本机已有的 4 条记录"), repeated.label)
        app.alerts.buttons["确定"].tap()
        app.tabBars.buttons["待办"].tap()
        XCTAssertTrue(app.staticTexts["dashboard.outstanding"].waitForExistence(timeout: 5), "确认恢复后账单应出现在待办")
    }

    @MainActor
    func testOnboardingRestoreEntersHomeOnlyAfterConfirmedRestore() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("该验收会写入测试备份文件，只允许在模拟器运行。")
        #endif
        let filename = "CCM-UI-\(UUID().uuidString)"
        let source = launchSettings(arguments: ["-ui-notifications-authorized", "-ui-seed-dashboard"])
        openBackupPage(in: source)
        exportBackup(named: filename, in: source)

        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-notifications-authorized"]
        app.launch()
        let restore = app.buttons["onboarding.restore"]
        XCTAssertTrue(restore.waitForExistence(timeout: 5), "换手机后在欢迎页就能恢复")
        keepScreenshot(of: app, named: "欢迎页恢复入口")
        scrollUntilHittable(restore, in: app)
        restore.tap()
        _ = localBackup(named: filename, in: app)
        keepScreenshot(of: app, named: "欢迎页打开文件选择器")
        cancelPicker(in: app)
        assertStaysOnWelcomePage(app)

        let preview = app.alerts["从备份恢复"]
        pickBackup(named: filename, from: restore, in: app)
        XCTAssertTrue(preview.waitForExistence(timeout: 10), "欢迎页恢复也要先看预览再确认")
        XCTAssertTrue(alertText(app, containing: "预计新增 4 条记录").exists)
        keepScreenshot(of: app, named: "欢迎页恢复预览")
        preview.buttons["取消"].tap()
        assertStaysOnWelcomePage(app)

        pickBackup(named: filename, from: restore, in: app)
        XCTAssertTrue(preview.waitForExistence(timeout: 10))
        preview.buttons["恢复"].tap()
        XCTAssertTrue(app.staticTexts["dashboard.outstanding"].waitForExistence(timeout: 10), "恢复成功后直接进入待办")
        XCTAssertFalse(app.alerts.firstMatch.exists)
        let reminder = app.descendants(matching: .any)["home.nextReminder"].firstMatch
        XCTAssertTrue(waitForLabel(of: reminder, containing: "已安排提醒"), "恢复的账单要排好提醒：\(reminder.label)")
        keepScreenshot(of: app, named: "欢迎页恢复后进入待办")

        app.launchArguments.append("-ui-notifications-add-fails")
        app.launch()
        pickBackup(named: filename, from: restore, in: app)
        XCTAssertTrue(preview.waitForExistence(timeout: 10))
        preview.buttons["恢复"].tap()
        XCTAssertTrue(alertText(app, containing: "部分提醒未能安排").waitForExistence(timeout: 10), "提醒没排上要说明")
        app.alerts.buttons["确定"].tap()
        XCTAssertTrue(app.staticTexts["dashboard.outstanding"].waitForExistence(timeout: 5), "账单已恢复，看完说明仍要进入待办")
    }

    @MainActor
    func testOnboardingRestoreWithoutUsableRecordsExplainsAndStays() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("该验收会写入测试备份文件，只允许在模拟器运行。")
        #endif
        let filename = "CCM-UI-\(UUID().uuidString)"
        let source = launchSettings(arguments: ["-ui-notifications-authorized"])
        openBackupPage(in: source)
        exportBackup(named: filename, in: source)

        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-notifications-authorized"]
        app.launch()
        let restore = app.buttons["onboarding.restore"]
        XCTAssertTrue(restore.waitForExistence(timeout: 5))
        pickBackup(named: filename, from: restore, in: app)
        XCTAssertTrue(alertText(app, containing: "没有可恢复的新记录").waitForExistence(timeout: 10), "没恢复成要说明原因")
        keepScreenshot(of: app, named: "欢迎页恢复失败说明")
        app.alerts.buttons["确定"].tap()
        assertStaysOnWelcomePage(app)
    }

    @MainActor
    func testOnboardingRestoreEntryFitsLargeText() {
        for (name, arguments) in [
            ("大字模式", ["-elderModeEnabled", "YES"]),
            ("最大字号", ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        ] {
            let app = XCUIApplication()
            app.launchArguments = ["-ui-testing"] + arguments
            app.launch()
            let restore = app.buttons["onboarding.restore"]
            XCTAssertTrue(restore.waitForExistence(timeout: 5))
            for _ in 0..<4 { app.swipeUp() }
            XCTAssertTrue(restore.isHittable, "\(name)下应能滚动到恢复入口")
            XCTAssertTrue(app.windows.firstMatch.frame.contains(restore.frame), "\(name)下按钮不能超出屏幕：\(restore.frame)")
            keepScreenshot(of: app, named: "欢迎页\(name)")
        }
    }

    @MainActor
    private func assertStaysOnWelcomePage(_ app: XCUIApplication) {
        XCTAssertTrue(app.buttons["onboarding.restore"].waitForExistence(timeout: 5), "没有恢复成功就留在欢迎页")
        XCTAssertFalse(app.alerts.firstMatch.exists)
        XCTAssertFalse(app.tabBars.buttons["待办"].exists, "没有恢复成功不能算完成引导")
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
        exportBackup(named: filename, in: app)
        // iOS 27 文件选择器偶尔只聚焦网格项；再次双击才将文件交回 App。
        pickBackup(named: filename, from: app.buttons["settings.import"], in: app)

        let failure = alertText(app, containing: "无法区分的记录，本机数据未更改")
        XCTAssertTrue(failure.waitForExistence(timeout: 10))
        XCTAssertTrue(failure.label.contains("本机数据未更改"))
        XCTAssertFalse(app.alerts["从备份恢复"].exists, "有冲突的备份不能进入确认恢复")
        keepScreenshot(of: app, named: "旧备份同日账期冲突被拒绝")
        app.alerts.buttons["确定"].tap()
        XCTAssertEqual(count.label, "测试账单数 1", "冲突导入不得新增账单")
    }

    @MainActor
    func testNotificationPageWithoutBillsStaysCleanAndReturnsToSettings() {
        let app = launchSettings(arguments: ["-ui-notifications-authorized"])
        openNotificationPage(in: app)

        let summary = app.staticTexts["notification.settings.nextSummary"]
        XCTAssertTrue(waitForLabel(of: summary, containing: "添加账单后"), summary.label)
        XCTAssertFalse(app.buttons["发送测试通知"].exists)
        assertNoReminderAttention(in: app)
        XCTAssertFalse(app.alerts.firstMatch.exists)
        keepScreenshot(of: app, named: "通知页无账单")

        let actionsHelp = app.buttons["通知快捷操作"]
        scrollUntilHittable(actionsHelp, in: app)
        actionsHelp.tap()
        scrollUntilHittable(app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "「1 小时后提醒」和「明天再提醒」可延后提醒")
        ).firstMatch, in: app)
        keepScreenshot(of: app, named: "通知快捷操作说明")

        app.navigationBars["通知"].buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["我的"].waitForExistence(timeout: 5), "返回后应回到设置页")
    }

    @MainActor
    private func assertNoReminderAttention(in app: XCUIApplication) {
        XCTAssertFalse(app.buttons["notification.settings.missingDue"].exists)
        XCTAssertFalse(app.staticTexts["notification.settings.capacity"].exists)
        XCTAssertFalse(app.staticTexts["notification.settings.reconcileFailed"].exists)
        XCTAssertFalse(app.buttons["notification.settings.reconcile"].exists)
    }

    @MainActor
    private func scrollUntilExists(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<6 {
            if element.waitForExistence(timeout: 1) { break }
            app.swipeUp()
        }
        XCTAssertTrue(element.exists)
    }

    @MainActor
    private func scrollUntilHittable(_ element: XCUIElement, in app: XCUIApplication) {
        // 表单是懒加载的：屏幕外的行还没生成，要边滚边找。
        for _ in 0..<6 {
            if element.exists && element.isHittable { break }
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
    private func exportBackup(named filename: String, in app: XCUIApplication) {
        scrollUntilHittable(app.buttons["settings.export"], in: app)
        let picker = filePicker(in: app)
        let filenameField = openBackupExport(in: app)
        let previousName = filenameField.value as? String ?? ""
        XCTAssertTrue(previousName.hasPrefix("云鑫账单备份-20"), "默认文件名要带日期：\(previousName)")
        filenameField.tap()
        filenameField.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: previousName.count))
        filenameField.typeText(filename)
        XCTAssertEqual(filenameField.value as? String, filename)
        let save = picker.documentPickerButton("保存", "Save")
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        save.tap()

        let exported = alertText(app, containing: "备份已导出")
        XCTAssertTrue(exported.waitForExistence(timeout: 10))
        XCTAssertTrue(exported.label.contains(filename), "导出后要告诉用户文件名：\(exported.label)")
        let confirm = app.alerts.buttons["确定"]
        confirm.tap()
        if !confirm.waitForNonExistence(timeout: 3) { confirm.tap() }
    }

    @MainActor
    private func pickBackup(named filename: String, from entry: XCUIElement, in app: XCUIApplication) {
        scrollUntilHittable(entry, in: app)
        entry.tap()
        let picker = filePicker(in: app)
        let backup = localBackup(named: filename, in: app)
        backup.tap()
        // iOS 27 文件选择器偶尔只聚焦网格项；再次双击才将文件交回 App。
        if #available(iOS 27, *) {
            if !picker.waitForNonExistence(timeout: 2), backup.exists, backup.isHittable {
                backup.doubleTap()
            }
        } else if !picker.waitForNonExistence(timeout: 20), picker.exists,
                  backup.exists, backup.isHittable, !app.alerts.firstMatch.exists {
            keepScreenshot(of: app, named: "系统未交回选中的备份文件")
            cancelPicker(in: app)
            XCTAssertFalse(app.alerts.firstMatch.exists)
            XCTAssertTrue(entry.waitForExistence(timeout: 5))
            scrollUntilHittable(entry, in: app)
            entry.tap()
            localBackup(named: filename, in: app).tap()
        }
        XCTAssertTrue(picker.waitForNonExistence(timeout: 20), "选中文件后系统选择器必须关闭")
    }

    @MainActor
    private func localBackup(named filename: String, in app: XCUIApplication) -> XCUIElement {
        _ = browsingPicker(in: app)
        let matches = app.cells.matching(
            NSPredicate(format: "identifier CONTAINS %@", filename)
        )
        let backup = matches.firstMatch
        // 系统文件选择器会记住上次位置，有时停在子目录里，侧边栏要多退几层才出现。
        openLocalFolder(in: app)
        // 多次运行后「我的 iPhone」里测试文件很多，新文件可能在网格下方，要往下翻。
        // 与 testBackupCheck 同一套导航：选择器可能停在子目录，或新文件在网格下方。
        for _ in 0..<15 {
            if backup.waitForExistence(timeout: 2), backup.isHittable { break }
            app.swipeUp()
        }
        XCTAssertEqual(matches.count, 1, "应能选回刚导出的唯一测试备份：\(filename)")
        XCTAssertTrue(backup.isHittable)
        return backup
    }
}

extension XCTestCase {
    @MainActor
    func openBackupExport(in app: XCUIApplication, start: (@MainActor () -> Void)? = nil) -> XCUIElement {
        let picker = filePicker(in: app)
        let filename = app.textFields["DOCPicker.filenameTextField"]
        for attempt in 0...1 {
            if let start {
                start()
            } else {
                let export = app.buttons["settings.export"]
                XCTAssertTrue(export.waitForExistence(timeout: 5))
                export.tap()
            }
            XCTAssertTrue(picker.waitForExistence(timeout: filePickerTimeout), "导出应打开系统文件选择器")
            openLocalFolder(in: app)
            if filename.waitForExistence(timeout: 5), filename.isHittable { return filename }
            let browser = app.otherElements["Browse View (Picker)"].firstMatch
            if browser.exists { browser.swipeUp(velocity: .slow) }
            if filename.waitForExistence(timeout: 5), filename.isHittable { return filename }
            if attempt == 0 {
                cancelPicker(in: app)
                XCTAssertFalse(app.alerts.firstMatch.exists, "取消导出时不应提示已保存")
            }
        }
        XCTAssertTrue(filename.waitForExistence(timeout: 20), "选择本机位置后应显示文件名输入框")
        XCTAssertTrue(filename.isHittable, "本机文件名输入框必须可编辑")
        return filename
    }

    @MainActor
    fileprivate func openLocalFolder(in app: XCUIApplication) {
        let back = filePicker(in: app).buttons["BackButton"]
        let locations = app.localIPhoneLocations
        let localLocation = locations.firstMatch
        let roots = app.otherElements.matching(NSPredicate(
            format: "identifier MATCHES %@",
            #"DOC\.browsingRoot Source: com\.apple\.FileProvider\.LocalStorage, Title: (我的\s*iPhone|On\s*My\s*iPhone)"#
        ))
        for _ in 0..<6 {
            if localLocation.waitForExistence(timeout: 2) { break }
            if roots.firstMatch.exists, !back.exists || ["浏览", "Browse"].contains(back.label) {
                XCTAssertEqual(roots.count, 1, "系统本机根目录必须唯一")
                return
            }
            if back.exists, back.isHittable { back.tap() }
        }
        XCTAssertTrue(localLocation.waitForExistence(timeout: 5), "必须能选择测试模拟器的“我的 iPhone”")
        XCTAssertEqual(locations.count, 1)
        XCTAssertTrue(localLocation.isHittable)
        localLocation.tap()
    }

    @MainActor
    fileprivate func browsingPicker(in app: XCUIApplication) -> XCUIElement {
        let picker = filePicker(in: app)
        XCTAssertTrue(picker.waitForExistence(timeout: filePickerTimeout), "应打开系统文件选择器")
        let browse = app.tabBars["DOC.browsingModeTabBar"].documentPickerButton("浏览", "Browse")
        if browse.waitForExistence(timeout: 3) { browse.tap() }
        return picker
    }

    @MainActor
    fileprivate func filePicker(in app: XCUIApplication) -> XCUIElement {
        app.navigationBars["FullDocumentManagerViewControllerNavigationBar"].firstMatch
    }

    @MainActor
    fileprivate func cancelPicker(in app: XCUIApplication) {
        let picker = filePicker(in: app)
        let cancel = picker.documentPickerButton("取消", "Cancel")
        if cancel.waitForExistence(timeout: 2) {
            cancel.tap()
        } else {
            // iOS 26+ 的文件选择器可能不暴露“取消”按钮；下拉系统 Sheet 等同取消。
            picker.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.005))
                .press(forDuration: 0.1, thenDragTo: app.coordinate(
                    withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)
                ))
        }
        XCTAssertTrue(picker.waitForNonExistence(timeout: 5), "取消后系统文件选择器必须关闭")
    }
}

extension SettingsConfidenceUITests {
    @MainActor
    private func waitForLabel(of element: XCUIElement, containing text: String) -> Bool {
        let predicate = NSPredicate(format: "label CONTAINS %@", text)
        return XCTWaiter.wait(
            for: [XCTNSPredicateExpectation(predicate: predicate, object: element)],
            timeout: 15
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

@MainActor
extension XCUIElement {
    var localIPhoneLocations: XCUIElementQuery {
        cells.matching(NSPredicate(format: "identifier MATCHES %@", #"DOC\.sidebar\.item\.(我的\s*iPhone|On\s*My\s*iPhone)"#))
    }

    func documentPickerButton(_ chinese: String, _ english: String) -> XCUIElement {
        let names = [chinese, english] as NSArray
        return buttons.matching(NSPredicate(format: "label IN %@ OR identifier IN %@", names, names)).firstMatch
    }
}
