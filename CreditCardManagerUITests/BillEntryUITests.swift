import XCTest

final class BillEntryUITests: XCTestCase {
    @MainActor
    func testEmptyFilteredHistoryKeepsFilterAndOffersReturnToAll() {
        let app = launchCompletedApp(arguments: ["-ui-testing", "-ui-seed-dashboard"])
        app.tabBars.buttons["账单"].tap()

        let filter = app.descendants(matching: .any).matching(identifier: "bills.filter").firstMatch
        XCTAssertTrue(filter.waitForExistence(timeout: 5))
        filter.tap()
        app.buttons["已逾期"].tap()

        XCTAssertTrue(app.staticTexts["没有符合条件的账单"].waitForExistence(timeout: 5))
        XCTAssertTrue(filter.exists, "无匹配账单时仍应可调整状态筛选")
        let clear = app.descendants(matching: .any).matching(identifier: "bills.clearFilters").firstMatch
        XCTAssertTrue(clear.exists, "无匹配账单时应有恢复全部账单的入口")
        clear.tap()

        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "bills.row").firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(filter.exists)

        app.collectionViews["bills.history"].swipeDown()
        let nativeSearchField = app.searchFields.firstMatch
        let textSearchField = app.textFields.firstMatch
        let searchField: XCUIElement
        if nativeSearchField.waitForExistence(timeout: 3) {
            searchField = nativeSearchField
        } else if textSearchField.waitForExistence(timeout: 3) {
            searchField = textSearchField
        } else {
            XCTFail("下拉列表后应显示搜索输入框：\n\(app.debugDescription)")
            return
        }
        searchField.tap()
        searchField.typeText("没有这笔账单")
        XCTAssertTrue(app.staticTexts["没有符合条件的账单"].waitForExistence(timeout: 5))
        let clearSearch = app.descendants(matching: .any).matching(identifier: "bills.clearFilters").firstMatch
        XCTAssertTrue(clearSearch.exists, "无搜索结果时应能一键回到全部账单")
        clearSearch.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "bills.row").firstMatch.waitForExistence(timeout: 5))
    }

    @MainActor
    func testHistoryCanFilterByCategory() {
        let app = launchCompletedApp(arguments: ["-ui-testing", "-ui-seed-dashboard"])
        app.tabBars.buttons["账单"].tap()

        let categoryFilter = app.descendants(matching: .any)
            .matching(identifier: "bills.categoryFilter")
            .firstMatch
        XCTAssertTrue(categoryFilter.waitForExistence(timeout: 5))
        categoryFilter.tap()
        app.buttons["房租"].tap()

        let rows = app.descendants(matching: .any).matching(identifier: "bills.row")
        XCTAssertEqual(rows.count, 1)
        XCTAssertTrue(app.staticTexts["房租"].exists)
        XCTAssertFalse(app.staticTexts["日常卡"].exists)
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "账单分类筛选结果"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    @MainActor
    func testNextSevenDaysSummaryOpensMatchingBillDetails() {
        let app = launchCompletedApp(arguments: ["-ui-testing", "-ui-seed-dashboard"])

        let summary = app.buttons["dashboard.nextSevenDays.open"]
        XCTAssertTrue(summary.waitForExistence(timeout: 5))
        summary.tap()

        XCTAssertTrue(app.navigationBars["7天内待还"].waitForExistence(timeout: 5))
        let rows = app.descendants(matching: .any)
            .matching(identifier: "home.nextSevenDays.row")
        XCTAssertEqual(rows.count, 1)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "7天内待还明细"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        rows.firstMatch.tap()

        XCTAssertTrue(app.staticTexts["本期概览"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["7天内待还"].waitForExistence(timeout: 5))
        app.buttons["home.nextSevenDays.close"].tap()
        XCTAssertTrue(app.tabBars.buttons["待办"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testHomeOccurrenceOpensSinglePeriodAndCanManageItsPlan() {
        let app = launchCompletedApp(arguments: ["-ui-testing", "-ui-seed-multiple-occurrences"])
        app.tabBars.buttons["待办"].tap()

        let rentCard = app.descendants(matching: .any).matching(identifier: "home.bill.card").firstMatch
        XCTAssertTrue(rentCard.waitForExistence(timeout: 5))
        rentCard.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: rentCard.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)))
        let editAction = app.buttons["编辑"].firstMatch
        XCTAssertTrue(editAction.waitForExistence(timeout: 5))
        editAction.tap()
        XCTAssertTrue(app.navigationBars["修改本期账单"].waitForExistence(timeout: 5), "首页编辑计划账期应打开本期金额编辑")
        app.buttons["取消"].tap()
        XCTAssertTrue(rentCard.waitForExistence(timeout: 5))
        let rentCardTitle = app.staticTexts.matching(NSPredicate(format: "label == %@", "房租")).firstMatch
        rentCardTitle.tap()

        XCTAssertTrue(app.staticTexts["本期概览"].waitForExistence(timeout: 5))
        let edit = app.descendants(matching: .any).matching(identifier: "bill.occurrence.edit").firstMatch
        XCTAssertTrue(edit.exists)
        edit.tap()
        XCTAssertTrue(app.navigationBars["修改本期账单"].waitForExistence(timeout: 5))
        app.buttons["取消"].tap()
        XCTAssertTrue(app.staticTexts["本期概览"].waitForExistence(timeout: 5), "取消编辑应回到同一期账单详情")

        let managePlan = app.descendants(matching: .any).matching(identifier: "bill.occurrence.managePlan").firstMatch
        XCTAssertTrue(managePlan.exists)
        managePlan.tap()

        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "plan.detail.menu").firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "plan.detail.instance").firstMatch.exists)
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.staticTexts["本期概览"].waitForExistence(timeout: 5), "返回计划详情应回到原账期")
    }

    @MainActor
    func testFutureOccurrenceStopReturnsSafely() {
        let app = launchCompletedApp(arguments: ["-ui-testing"])
        app.buttons["bill.add"].tap()
        app.buttons["bill.category.rent"].tap()
        type("6500", into: app.textFields["plan.form.amount"])
        app.buttons["plan.form.save"].tap()

        app.tabBars.buttons["账单"].tap()
        app.buttons["bills.plans"].tap()
        app.buttons.matching(identifier: "plan.list.row").firstMatch.tap()
        let occurrences = app.descendants(matching: .any).matching(identifier: "plan.detail.instance")
        XCTAssertGreaterThanOrEqual(occurrences.count, 2, "重复计划需包含下一个未来账期")
        let futureOccurrence = occurrences.element(boundBy: 1)
        XCTAssertTrue(futureOccurrence.waitForExistence(timeout: 5))
        futureOccurrence.tap()
        XCTAssertTrue(app.staticTexts["本期概览"].waitForExistence(timeout: 5), "点开计划未来账期应进入单期详情")

        let managePlan = app.descendants(matching: .any).matching(identifier: "bill.occurrence.managePlan").firstMatch
        XCTAssertTrue(managePlan.waitForExistence(timeout: 5))
        managePlan.tap()
        app.buttons["plan.detail.menu"].tap()
        app.buttons["停止计划"].tap()
        app.alerts.buttons["停止计划"].tap()
        XCTAssertTrue(app.staticTexts["plan.detail.stopped"].waitForExistence(timeout: 8))

        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.staticTexts["plan.detail.stopped"].waitForExistence(timeout: 5), "已删除的未来账期应自动退出，回到仍有效的计划页")
        XCTAssertFalse(app.staticTexts["本期概览"].exists)
    }

    @MainActor
    func testDeletingPlanReturnsToBillsWithoutDeletedOccurrence() {
        let app = launchCompletedApp(arguments: ["-ui-testing", "-ui-seed-multiple-occurrences"])
        app.tabBars.buttons["账单"].tap()
        app.descendants(matching: .any).matching(identifier: "bills.row").firstMatch.tap()
        app.descendants(matching: .any).matching(identifier: "bill.occurrence.managePlan").firstMatch.tap()
        app.buttons["plan.detail.menu"].tap()
        app.buttons["删除"].tap()
        app.alerts.buttons["删除"].tap()

        XCTAssertTrue(app.buttons["bills.plans"].waitForExistence(timeout: 8), "已删除账期和计划后应退回账单列表")
        XCTAssertFalse(app.staticTexts["本期概览"].exists)
    }

    @MainActor
    func testNestedPlanDeletionReturnsToPlanList() {
        let app = launchCompletedApp(arguments: ["-ui-testing", "-ui-seed-multiple-occurrences"])
        app.tabBars.buttons["账单"].tap()
        app.buttons["bills.plans"].tap()
        app.buttons.matching(identifier: "plan.list.row").firstMatch.tap()
        let occurrence = app.buttons.matching(identifier: "plan.detail.instance").element(boundBy: 1)
        XCTAssertTrue(occurrence.waitForExistence(timeout: 5))
        occurrence.tap()
        XCTAssertTrue(app.staticTexts["本期概览"].waitForExistence(timeout: 5), "计划 A 的账期应先进入单期详情")

        let managePlan = app.descendants(matching: .any).matching(identifier: "bill.occurrence.managePlan").firstMatch
        XCTAssertTrue(managePlan.waitForExistence(timeout: 5))
        managePlan.tap()
        app.buttons["plan.detail.menu"].tap()
        app.buttons["删除"].tap()
        app.alerts.buttons["删除"].tap()

        XCTAssertTrue(app.descendants(matching: .any)["plan.list.empty"].waitForExistence(timeout: 8), "删除计划 B 后应退出已删除的账期和计划 A，回到计划列表")
        XCTAssertFalse(app.staticTexts["本期概览"].exists)
    }

    @MainActor
    private func launchCompletedApp(arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments
        app.launch()
        let start = app.buttons["onboarding.start"]
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        start.tap()
        return app
    }

    @MainActor
    private func type(_ text: String, into field: XCUIElement) {
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(text)
    }
}
