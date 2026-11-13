import XCTest

final class BillEntryUITests: XCTestCase {
    @MainActor
    func testEmptyFilteredHistoryKeepsFilterAndOffersReturnToAll() {
        let app = launchCompletedApp(arguments: ["-ui-testing", "-ui-seed-dashboard"])
        app.tabBars.buttons["账单"].tap()

        let filterMenu = app.buttons["bills.filterMenu"]
        XCTAssertTrue(filterMenu.waitForExistence(timeout: 5))
        chooseFilter("状态", option: "已逾期", in: app)

        XCTAssertTrue(app.staticTexts["没有符合条件的账单"].waitForExistence(timeout: 5))
        XCTAssertTrue(filterMenu.exists, "无匹配账单时仍应可调整筛选")
        let clear = app.descendants(matching: .any).matching(identifier: "bills.clearFilters").firstMatch
        XCTAssertTrue(clear.exists, "无匹配账单时应有恢复全部账单的入口")
        clear.tap()

        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "bills.row").firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(filterMenu.exists)

        let searchField = app.searchFields.firstMatch
        XCTAssertTrue(searchField.waitForExistence(timeout: 3), "搜索框应常驻在账单页顶部")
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

        XCTAssertTrue(app.buttons["bills.filterMenu"].waitForExistence(timeout: 5))
        chooseFilter("分类", option: "房租", in: app)

        let rows = app.descendants(matching: .any).matching(identifier: "bills.row")
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(rows.count, 1)
        XCTAssertTrue(rows.firstMatch.label.contains("房租"), rows.firstMatch.label)
        XCTAssertTrue(app.staticTexts["找到 1 笔"].exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "已筛选：房租")).firstMatch.exists)
        XCTAssertFalse(app.staticTexts["日常卡"].exists)
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "账单分类筛选结果"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    @MainActor
    func testWeekSectionOpensMatchingBillDetails() {
        let app = launchCompletedApp(arguments: ["-ui-testing", "-ui-seed-dashboard"])

        // 原「7 天内要还」弹层已并入首页「7 天内 · N 笔」区块，卡片直接点开单期详情。
        let week = app.descendants(matching: .any)["home.section.week"].firstMatch
        XCTAssertTrue(week.waitForExistence(timeout: 5))
        XCTAssertTrue(week.label.contains("1 笔"), week.label)
        let card = app.buttons.matching(identifier: "home.bill.open")
            .matching(NSPredicate(format: "label CONTAINS %@", "日常卡")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        card.tap()

        XCTAssertTrue(app.descendants(matching: .any)["bill.occurrence.summary"].firstMatch.waitForExistence(timeout: 5))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(week.waitForExistence(timeout: 5))
        XCTAssertTrue(app.tabBars.buttons["待办"].isSelected)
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

        let summary = app.descendants(matching: .any)["bill.occurrence.summary"].firstMatch
        XCTAssertTrue(summary.waitForExistence(timeout: 5))
        let edit = app.buttons["bill.occurrence.edit"]
        XCTAssertTrue(edit.exists)
        edit.tap()
        XCTAssertTrue(app.navigationBars["修改本期账单"].waitForExistence(timeout: 5))
        app.buttons["取消"].tap()
        XCTAssertTrue(summary.waitForExistence(timeout: 5), "取消编辑应回到同一期账单详情")

        let managePlan = app.buttons["bill.occurrence.managePlan"]
        scrollToHittable(managePlan, in: app)
        managePlan.tap()

        XCTAssertTrue(app.buttons["plan.detail.menu"].waitForExistence(timeout: 5))
        let instance = app.buttons.matching(identifier: "plan.detail.instance").firstMatch
        XCTAssertTrue(instance.exists)
        // 从账单详情再点进单期，不再显示回到账单详情的链接，避免一层套一层。
        instance.tap()
        XCTAssertTrue(summary.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["bill.occurrence.managePlan"].exists)
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["plan.detail.menu"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(summary.waitForExistence(timeout: 5), "返回账单详情应回到原来那一期")
    }

    @MainActor
    func testFutureOccurrenceStopReturnsSafely() {
        let app = launchCompletedApp(arguments: ["-ui-testing", "-ui-notifications-authorized"])
        app.buttons["bill.add"].tap()
        app.buttons["bill.category.rent"].tap()
        type("6500", into: app.textFields["plan.form.amount"])
        chooseDueDay(in: app)
        savePlanForm(in: app)

        app.tabBars.buttons["账单"].tap()
        type("房租", into: app.searchFields.firstMatch)
        let rows = app.buttons.matching(identifier: "bills.row")
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(rows.count, 2, "重复账单需包含下一个未来那期")
        let futureOccurrence = rows.element(boundBy: 1)
        XCTAssertTrue(futureOccurrence.label.contains("待还"), futureOccurrence.label)
        futureOccurrence.tap()
        let summary = app.descendants(matching: .any)["bill.occurrence.summary"].firstMatch
        XCTAssertTrue(summary.waitForExistence(timeout: 5), "点开未来那期应进入单期详情")

        let managePlan = app.buttons["bill.occurrence.managePlan"]
        scrollToHittable(managePlan, in: app)
        managePlan.tap()
        let stop = app.buttons["plan.detail.stop"]
        scrollToHittable(stop, in: app)
        stop.tap()
        app.alerts.buttons["不再继续"].tap()

        // 未来那期被移除，它的单期详情会自己退出；还停在账单详情就返回一层。
        for _ in 0..<3 where !rows.firstMatch.waitForExistence(timeout: 4) {
            if app.staticTexts["plan.detail.stopped"].exists { app.navigationBars.buttons.firstMatch.tap() }
        }
        XCTAssertTrue(rows.firstMatch.exists, "已删除的未来那期应自动退出，回到账单列表")
        XCTAssertFalse(summary.exists)
        XCTAssertEqual(rows.count, 1, "不再继续只移除没动过的未来期，当前这期保留")
    }

    @MainActor
    func testDeletingPlanReturnsToBillsWithoutDeletedOccurrence() {
        let app = launchCompletedApp(arguments: ["-ui-testing", "-ui-seed-multiple-occurrences"])
        app.tabBars.buttons["账单"].tap()
        type("房租", into: app.searchFields.firstMatch)
        app.buttons.matching(identifier: "bills.row").firstMatch.tap()
        let summary = app.descendants(matching: .any)["bill.occurrence.summary"].firstMatch
        XCTAssertTrue(summary.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["bill.occurrence.delete"].exists, "多期账单不能在单期里删掉全部期数")
        let managePlan = app.buttons["bill.occurrence.managePlan"]
        scrollToHittable(managePlan, in: app)
        managePlan.tap()
        let delete = app.buttons["plan.detail.delete"]
        scrollToHittable(delete, in: app)
        XCTAssertTrue(delete.label.contains("共 4 期"), delete.label)
        delete.tap()
        let confirmation = app.alerts["删除「房租」？"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        confirmation.buttons["删除"].tap()

        XCTAssertTrue(app.descendants(matching: .any)["bills.empty"].firstMatch.waitForExistence(timeout: 8),
                      "已删除那期和账单后应退回账单列表")
        XCTAssertFalse(summary.exists)
    }

    @MainActor
    func testNestedPlanDeletionReturnsToPlanList() {
        let app = launchCompletedApp(arguments: ["-ui-testing", "-ui-seed-multiple-occurrences"])
        app.tabBars.buttons["账单"].tap()
        app.buttons.matching(identifier: "bills.plan.row").firstMatch.tap()
        let occurrence = app.buttons.matching(identifier: "plan.detail.instance").element(boundBy: 1)
        XCTAssertTrue(occurrence.waitForExistence(timeout: 5))
        occurrence.tap()
        let summary = app.descendants(matching: .any)["bill.occurrence.summary"].firstMatch
        XCTAssertTrue(summary.waitForExistence(timeout: 5), "账单详情里的那期应先进入单期详情")
        app.navigationBars.buttons.firstMatch.tap()

        let delete = app.buttons["plan.detail.delete"]
        scrollToHittable(delete, in: app)
        delete.tap()
        app.alerts.buttons["删除"].tap()

        XCTAssertTrue(app.descendants(matching: .any)["bills.empty"].firstMatch.waitForExistence(timeout: 8), "删除后应回到账单列表")
        XCTAssertFalse(app.buttons["bills.plan.row"].exists)
        XCTAssertFalse(summary.exists)
    }

    @MainActor
    func testPlanDetailOneTapRepayShowsUndo() {
        let app = launchCompletedApp(arguments: ["-ui-testing", "-ui-notifications-authorized", "-ui-seed-multiple-occurrences"])
        app.tabBars.buttons["账单"].tap()
        let planRow = app.buttons.matching(identifier: "bills.plan.row").firstMatch
        XCTAssertTrue(planRow.waitForExistence(timeout: 5))
        XCTAssertTrue(planRow.label.contains("已逾期 3 期"), planRow.label)
        planRow.tap()

        let repay = app.buttons["plan.detail.repay"]
        XCTAssertTrue(repay.waitForExistence(timeout: 5))
        // 好几期没还时写明只还最早那一期。
        XCTAssertTrue(repay.label.contains("一期 ¥6,500"), repay.label)
        repay.tap()
        XCTAssertTrue(app.descendants(matching: .any)["toast"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(repay.label.contains("¥4,500"), "还清最早一期后轮到下一期，实际：\(repay.label)")
        capture("plan-detail-repay-toast", in: app)

        app.buttons["toast.undo"].tap()
        let restored = NSPredicate(format: "label CONTAINS %@", "¥6,500")
        expectation(for: restored, evaluatedWith: repay)
        waitForExpectations(timeout: 5)
    }

    @MainActor
    func testLegacyBillCanBeDeletedFromDetail() {
        let app = launchCompletedApp(arguments: ["-ui-testing", "-ui-notifications-authorized", "-ui-seed-dashboard"])
        app.tabBars.buttons["账单"].tap()
        let rentRow = app.buttons.matching(identifier: "bills.row")
            .matching(NSPredicate(format: "label BEGINSWITH %@", "房租")).firstMatch
        XCTAssertTrue(rentRow.waitForExistence(timeout: 5))
        rentRow.tap()

        let delete = app.buttons["bill.occurrence.delete"]
        scrollToHittable(delete, in: app)
        delete.tap()
        let confirmation = app.alerts["删除这笔账单？"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        confirmation.buttons["取消"].tap()
        XCTAssertTrue(delete.waitForExistence(timeout: 5), "取消删除应留在详情")
        delete.tap()
        app.alerts["删除这笔账单？"].buttons["删除"].tap()

        XCTAssertTrue(app.buttons["bills.filterMenu"].waitForExistence(timeout: 8), "删除后应退回账单列表")
        XCTAssertTrue(app.buttons.matching(identifier: "bills.row").firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(rentRow.exists, "删掉的旧账单不能还在列表里")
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

    /// 「筛选」菜单里每项是一个子菜单（状态 / 分类 / 帮谁记）。
    @MainActor
    private func chooseFilter(_ group: String, option: String, in app: XCUIApplication) {
        app.buttons["bills.filterMenu"].tap()
        let submenu = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", group)).firstMatch
        XCTAssertTrue(submenu.waitForExistence(timeout: 3), "筛选菜单里应有「\(group)」：\n\(app.debugDescription)")
        submenu.tap()
        let item = app.buttons[option].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 3), "「\(group)」里应有「\(option)」")
        item.tap()
    }

    /// 列表懒加载：屏幕外的行还没生成，往上滑直到能点。
    @MainActor
    private func scrollToHittable(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<8 where !(element.exists && element.isHittable) {
            app.swipeUp()
        }
        XCTAssertTrue(element.exists && element.isHittable, "滚动后仍找不到 \(element.identifier)")
    }

    @MainActor
    private func type(_ text: String, into field: XCUIElement) {
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(text)
    }

    @MainActor
    private func capture(_ name: String, in app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
