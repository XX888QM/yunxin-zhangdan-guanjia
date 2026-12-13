import XCTest

/// Opt-in real-device checks. They schedule one local notification and, in the
/// backup test, create one uniquely named JSON file under On My iPhone.
/// Run manually with CCM_REAL_DEVICE_QA=1 on a physical device. No app test
/// arguments are used, so the normal app and the user's existing local store run.
final class DeviceSystemIntegrationUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
        super.setUp()
    }

    @MainActor
    func testSchedulesRealNotificationFromSettings() throws {
        try requireOptedInPhysicalDevice()

        let app = launchNormalAppOnSettings()
        app.buttons["settings.defaultReminder"].tap()
        XCTAssertTrue(app.navigationBars["通知"].waitForExistence(timeout: 5))
        let status = app.staticTexts["settings.notification.status"]
        let deniedStatus = app.staticTexts["settings.notification.denied"]
        if !status.waitForExistence(timeout: 5) {
            XCTAssertTrue(deniedStatus.waitForExistence(timeout: 2))
            throw XCTSkip("系统通知权限未开启；测试不会修改系统权限。当前状态：\(deniedStatus.label)")
        }
        guard status.label.contains("已开启") || status.label.contains("临时授权") else {
            throw XCTSkip("系统通知权限不是已授权状态；测试不会修改系统权限。当前状态：\(status.label)")
        }

        app.buttons["settings.notification.test"].tap()
        let success = app.staticTexts["settings.notification.testResult"]
        XCTAssertTrue(success.waitForExistence(timeout: 5))
        XCTAssertTrue(success.label.contains("测试通知已安排"), success.label)
        // 真实送达由宿主测试 testRealDeviceReceivesRecentlyScheduledReminder
        // 读取本 App 的系统投递记录验证，不依赖用户是否启用了横幅。
        XCUIDevice.shared.press(.home)
    }

    @MainActor
    func testBackupPickerCancellationAndLocalExportPersistSuccessTime() throws {
        try requireOptedInPhysicalDevice()

        let app = launchNormalAppOnSettings()
        openBackupPage(in: app)
        let history = app.staticTexts["settings.backup.lastSuccess"]
        XCTAssertTrue(history.waitForExistence(timeout: 5))
        let before = history.label

        XCTAssertEqual(app.state, .runningForeground, "真机前台被其它流程占用，应停止本次验收。")
        app.buttons["settings.export"].tap()
        let picker = app
        let filenameField = picker.textFields["DOCPicker.filenameTextField"]
        XCTAssertTrue(filenameField.waitForExistence(timeout: 10), "文件导出窗口必须打开。")
        // iOS 26 的 fileExporter 取消 AX 元素与“更多”重叠；使用系统 Sheet 下拉关闭。
        let browser = picker.otherElements["Browse View (Picker)"]
        browser.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.005))
            .press(forDuration: 0.1, thenDragTo: browser.coordinate(
                withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)
            ))
        XCTAssertTrue(filenameField.waitForNonExistence(timeout: 5), "取消后必须关闭文件导出窗口。")
        XCTAssertEqual(history.label, before, "取消文件选择不能记录成功导出时间")

        app.buttons["settings.export"].tap()
        XCTAssertTrue(filenameField.waitForExistence(timeout: 10), "文件导出窗口未打开。")
        let navigation = picker.navigationBars["FullDocumentManagerViewControllerNavigationBar"]
        XCTAssertTrue(XCUIApplication(bundleIdentifier: "com.apple.springboard")
            .descendants(matching: .any).matching(identifier: "NotificationShortLookView").firstMatch
            .waitForNonExistence(timeout: 10), "系统通知横幅仍遮挡文件导航，停止本次验收。")
        if navigation.buttons["BackButton"].exists {
            navigation.buttons["BackButton"].tap()
        }
        let localTitle = NSPredicate(format: "label MATCHES %@", "我的\\s*iPhone")
        // 已在真机 AX 验证的系统“位置”列表标识，不能用同名文件夹或导航标题代替。
        let localLocations = picker.cells.matching(identifier: "DOC.sidebar.item.我的iPhone")
        let localLocation = localLocations.firstMatch
        guard localLocation.waitForExistence(timeout: 5),
              localLocations.count == 1, localLocation.isHittable else {
            XCTFail("未进入系统位置列表，或本地位置不唯一/不可点击；停止保存。")
            return
        }
        localLocation.tap()
        XCTAssertTrue(navigation.staticTexts.matching(localTitle).firstMatch.waitForExistence(timeout: 5),
                      "必须确认当前位于本地“我的 iPhone”，否则不保存。")

        let nameField = picker.textFields["DOCPicker.filenameTextField"]
        guard nameField.waitForExistence(timeout: 5) else {
            XCTFail("未找到文件名输入框；停止保存。")
            return
        }
        let filename = "CCM-真机验收-\(UUID().uuidString)"
        let oldName = try XCTUnwrap(nameField.value as? String)
        nameField.tap()
        nameField.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: oldName.count))
        nameField.typeText(filename)
        XCTAssertEqual(nameField.value as? String, filename, "保存前必须读回唯一文件名。")

        let save = navigation.buttons["保存"]
        guard save.waitForExistence(timeout: 5) else {
            XCTFail("未找到系统“保存”按钮；停止保存。")
            return
        }
        XCTAssertTrue(XCUIApplication(bundleIdentifier: "com.apple.springboard")
            .descendants(matching: .any).matching(identifier: "NotificationShortLookView").firstMatch
            .waitForNonExistence(timeout: 10), "系统通知横幅仍遮挡保存按钮，停止本次验收。")
        let saveStartedAt = Date()
        save.tap()

        let exported = app.alerts.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "备份已导出")
        ).firstMatch
        XCTAssertTrue(exported.waitForExistence(timeout: 10))
        XCTAssertTrue(exported.label.contains("备份已导出"), exported.label)
        app.alerts.buttons["确定"].tap()
        XCTAssertTrue(history.waitForExistence(timeout: 5))
        let after = history.label
        let expectedTimes = [saveStartedAt, Date()].map(monthDayTime)
        XCTAssertTrue(expectedTimes.contains(where: { after.contains($0) }),
                      "成功时间应是本次导出时间：\(after)")

        app.terminate()
        app.launch()
        app.tabBars.buttons["我的"].tap()
        openBackupPage(in: app)
        let relaunchedHistory = app.staticTexts["settings.backup.lastSuccess"]
        XCTAssertTrue(relaunchedHistory.waitForExistence(timeout: 5))
        XCTAssertEqual(relaunchedHistory.label, after, "重启后应保留本机上次成功导出时间")
        app.swipeUp()
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "真机备份成功时间重启保留"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    @MainActor
    private func requireOptedInPhysicalDevice() throws {
        guard ProcessInfo.processInfo.environment["CCM_REAL_DEVICE_QA"] == "1" else {
            throw XCTSkip("设置 runner 环境变量 CCM_REAL_DEVICE_QA=1 才运行真机系统服务验收。")
        }
        #if targetEnvironment(simulator)
        throw XCTSkip("该验收只在真机运行。")
        #endif
    }

    @MainActor
    private func launchNormalAppOnSettings() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = []
        app.launch()
        app.tabBars.buttons["我的"].tap()
        return app
    }

    @MainActor
    private func openBackupPage(in app: XCUIApplication) {
        let entry = app.buttons["settings.backup"]
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        entry.tap()
        XCTAssertTrue(app.navigationBars["备份与恢复"].waitForExistence(timeout: 5))
    }

    /// 与 App 内「上次备份：11月10日 21:30」同一写法。
    private func monthDayTime(_ date: Date) -> String {
        let parts = Calendar.current.dateComponents([.month, .day, .hour, .minute], from: date)
        return String(format: "%d月%d日 %02d:%02d", parts.month ?? 0, parts.day ?? 0, parts.hour ?? 0, parts.minute ?? 0)
    }

}
