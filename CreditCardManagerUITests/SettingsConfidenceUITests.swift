import XCTest

final class SettingsConfidenceUITests: XCTestCase {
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
    private func scrollUntilExists(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<6 where !element.waitForExistence(timeout: 1) {
            app.swipeUp()
        }
        XCTAssertTrue(element.exists)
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
