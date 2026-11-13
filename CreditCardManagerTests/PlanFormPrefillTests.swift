import SwiftData
import XCTest
@testable import CreditCardManager

/// 新建账单表单：「每月几号」推算首次日期、短信识别预填、编辑老计划不让账期漂移。
final class PlanFormPrefillTests: XCTestCase {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }()

    private func date(_ y: Int, _ m: Int, _ d: Int, hour: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: hour))!
    }

    // MARK: 每月几号

    func testNextDateUsesTodayOrLaterInSameMonth() {
        let now = date(2026, 11, 12, hour: 15)
        XCTAssertEqual(DayOfMonth.nextDate(day: 12, onOrAfter: now, calendar: calendar), date(2026, 11, 12), "选今天的号就是今天")
        XCTAssertEqual(DayOfMonth.nextDate(day: 20, onOrAfter: now, calendar: calendar), date(2026, 11, 20))
        XCTAssertEqual(DayOfMonth.nextDate(day: 5, onOrAfter: now, calendar: calendar), date(2026, 12, 5), "这个月已过就到下个月")
    }

    /// 本月没有 29–31 号时首期是本月最后一天，不能整月跳过（跳过了这个月就没账单、没提醒）。
    func testNextDateClampsToMonthEndInsteadOfSkippingTheMonth() {
        XCTAssertEqual(DayOfMonth.nextDate(day: 31, onOrAfter: date(2026, 11, 12), calendar: calendar), date(2026, 11, 30))
        XCTAssertEqual(DayOfMonth.nextDate(day: 31, onOrAfter: date(2026, 11, 30, hour: 20), calendar: calendar), date(2026, 11, 30), "月底当天就是今天")
        XCTAssertEqual(DayOfMonth.nextDate(day: 30, onOrAfter: date(2027, 2, 10), calendar: calendar), date(2027, 2, 28))
        XCTAssertEqual(DayOfMonth.nextDate(day: 29, onOrAfter: date(2028, 2, 1), calendar: calendar), date(2028, 2, 29), "闰年 2 月有 29 号")
        XCTAssertEqual(DayOfMonth.nextDate(day: 31, onOrAfter: date(2026, 12, 1), calendar: calendar), date(2026, 12, 31))
    }

    func testRuleAnchorGoesBackToAMonthThatHasTheDay() {
        let anchor = DayOfMonth.ruleAnchor(day: 31, firstDue: date(2026, 11, 30), intervalMonths: 1, calendar: calendar)
        XCTAssertEqual(anchor?.date, date(2026, 10, 31))
        XCTAssertEqual(anchor?.skipped, 1)
        let everyTwo = DayOfMonth.ruleAnchor(day: 31, firstDue: date(2026, 11, 30), intervalMonths: 2, calendar: calendar)
        XCTAssertEqual(everyTwo?.date, date(2026, 7, 31), "每 2 个月：9 月也没有 31 号，再往前一个周期")
        XCTAssertEqual(everyTwo?.skipped, 2)
        XCTAssertNil(DayOfMonth.ruleAnchor(day: 30, firstDue: date(2026, 11, 30), intervalMonths: 1, calendar: calendar), "首期本来就是这一天")
    }

    /// 11月12日新建「每月 31 号」：首期 11月30日，以后仍是 12月31日、1月31日、2月28日；分期「还剩 3 期」就是 3 期。
    @MainActor
    func testNewPlanOnThe31stStartsThisMonthAtMonthEnd() throws {
        let container = try ModelContainer(
            for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let today = date(2026, 11, 12, hour: 10)
        let firstDue = DayOfMonth.nextDate(day: 31, onOrAfter: today, calendar: calendar)
        let anchor = try XCTUnwrap(DayOfMonth.ruleAnchor(day: 31, firstDue: firstDue, intervalMonths: 1, calendar: calendar))
        let plan = BillPlan(
            title: "车贷",
            kind: .life,
            category: .carLoan,
            amountMode: .fixed,
            fixedAmount: 2_000,
            startDate: anchor.date,
            recurrenceUnit: .month,
            recurrenceInterval: 1,
            occurrenceLimit: 3 + anchor.skipped
        )
        context.insert(plan)
        try BillPlanCoordinator(modelContext: context, calendar: calendar, now: { today })
            .installNewPlan(plan, asOf: today, skipPastPeriods: true)

        let dues = plan.bills.sorted { $0.occurrenceIndex < $1.occurrenceIndex }.map(\.dueDate)
        XCTAssertEqual(dues, [date(2026, 11, 30), date(2026, 12, 31), date(2027, 1, 31)])
        XCTAssertFalse(plan.bills.contains { $0.dueDate < calendar.startOfDay(for: today) }, "锚点那一期不能补成逾期")

        // 用户填的是「还剩 3 期」：进度和总期数不能把从未生成的锚点期算进去，还完要能显示已全部还清。
        XCTAssertEqual(plan.displayedOccurrenceLimit, 3)
        XCTAssertEqual(installmentProgressText(plan, now: today, calendar: calendar), "第 1/3 期 · 进行中")
        let payments = PaymentRecordCoordinator(modelContext: context, calendar: calendar, now: { today })
        for bill in plan.bills {
            try payments.add(to: bill, amount: bill.amount, paidAt: today)
        }
        XCTAssertEqual(installmentProgressText(plan, now: today, calendar: calendar), "共 3 期 · 已全部还清")
    }

    func testResolvedStartDateOnlyRecomputesForNewDueDayEntry() {
        let today = date(2026, 11, 12, hour: 9)
        let picked = date(2026, 12, 3)
        XCTAssertEqual(
            DayOfMonth.resolvedStartDate(usesDueDay: true, dueDay: 31, isExact: false, startDate: picked, today: today, calendar: calendar),
            date(2026, 11, 30)
        )
        XCTAssertNil(
            DayOfMonth.resolvedStartDate(usesDueDay: true, dueDay: 0, isExact: false, startDate: picked, today: today, calendar: calendar),
            "没选几号不能默认今天"
        )
        XCTAssertEqual(
            DayOfMonth.resolvedStartDate(usesDueDay: true, dueDay: 3, isExact: true, startDate: picked, today: today, calendar: calendar),
            picked,
            "填了精确日期就用精确日期"
        )
        XCTAssertEqual(
            DayOfMonth.resolvedStartDate(usesDueDay: false, dueDay: 0, isExact: false, startDate: picked, today: today, calendar: calendar),
            picked,
            "编辑老计划原样用表单里的日期"
        )
    }

    // MARK: 第一次提醒

    /// 最早一期已逾期且逾期提醒设为「关闭」：第一次提醒是下一期的提前提醒，不能显示一个已经过去的时间。
    @MainActor
    func testFirstReminderIsNeverInThePast() throws {
        let container = try ModelContainer(
            for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let today = date(2026, 11, 12, hour: 17)
        let plan = BillPlan(
            title: "房租",
            kind: .life,
            category: .rent,
            amountMode: .fixed,
            fixedAmount: 1_000,
            startDate: date(2026, 10, 23),
            recurrenceUnit: .month,
            recurrenceInterval: 1,
            reminderOffsets: [3],
            reminderHour: 9,
            reminderMinute: 0
        )
        context.insert(plan)
        try BillPlanCoordinator(modelContext: context, calendar: calendar, now: { today })
            .installNewPlan(plan, asOf: today)
        let scheduler = NotificationScheduler(
            calendar: calendar,
            now: { today },
            preferencesProvider: { NotificationPreferences(overdueFrequency: .off, privacyMode: .hideAmount) }
        )
        XCTAssertEqual(scheduler.firstReminderDate(for: plan, after: today), date(2026, 11, 20, hour: 9))
    }

    @MainActor
    func testFirstReminderTextExplainsWhenTodayIsTheDueDate() {
        let calendar = Calendar.current
        let due = calendar.startOfDay(for: Date())
        let tomorrowNine = calendar.date(byAdding: .hour, value: 33, to: due)!
        XCTAssertTrue(NotificationScheduler.firstReminderText(tomorrowNine, due: due).hasPrefix("还款日为今天"))
        let laterToday = calendar.date(byAdding: .hour, value: 23, to: due)!
        XCTAssertTrue(NotificationScheduler.firstReminderText(laterToday, due: due).hasPrefix("首次提醒 "))
        let nextWeek = calendar.date(byAdding: .day, value: 7, to: due)!
        XCTAssertTrue(NotificationScheduler.firstReminderText(due, due: nextWeek).hasPrefix("首次提醒 "))
    }

    // MARK: 短信识别预填

    func testFutureDueDateFillsAmountAndExactStart() {
        let parsed = ParsedBillText(
            bankName: "招商银行",
            cardLastFour: "1234",
            statementAmount: Decimal(string: "3200.5")!,
            minimumPayment: 320,
            dueDate: date(2026, 11, 25),
            statementDate: date(2026, 11, 7)
        )
        let prefill = CardPrefill.make(from: parsed, currentTitle: "", today: date(2026, 11, 12, hour: 10), calendar: calendar)
        XCTAssertEqual(prefill.title, "招商银行信用卡")
        XCTAssertEqual(prefill.bankCardNumber, "1234")
        XCTAssertEqual(prefill.amountText, "3200.5")
        XCTAssertEqual(prefill.exactStartDate, date(2026, 11, 25))
        XCTAssertEqual(prefill.dueDay, 25)
        XCTAssertEqual(prefill.statementDay, 7)
        XCTAssertFalse(prefill.skippedAmount)
    }

    func testDueTodayStillCountsAsNotPast() {
        let parsed = ParsedBillText(statementAmount: 100, dueDate: date(2026, 11, 12))
        let prefill = CardPrefill.make(from: parsed, currentTitle: "", today: date(2026, 11, 12, hour: 20), calendar: calendar)
        XCTAssertEqual(prefill.amountText, "100")
        XCTAssertEqual(prefill.exactStartDate, date(2026, 11, 12))
    }

    /// 过期短信：只取「几号」，金额不填，否则会把旧金额记到下一期、出账那天也不再提醒填。
    func testPastDueDateOnlyTakesDayAndSkipsAmount() {
        let parsed = ParsedBillText(bankName: "工商银行", statementAmount: 800, dueDate: date(2026, 10, 20))
        let prefill = CardPrefill.make(from: parsed, currentTitle: "", today: date(2026, 11, 12), calendar: calendar)
        XCTAssertEqual(prefill.dueDay, 20)
        XCTAssertNil(prefill.exactStartDate)
        XCTAssertNil(prefill.amountText)
        XCTAssertTrue(prefill.skippedAmount)
    }

    func testMissingDueDateSkipsAmount() {
        let parsed = ParsedBillText(statementAmount: 800)
        let prefill = CardPrefill.make(from: parsed, currentTitle: "", today: date(2026, 11, 12), calendar: calendar)
        XCTAssertNil(prefill.dueDay)
        XCTAssertNil(prefill.amountText)
        XCTAssertTrue(prefill.skippedAmount)
    }

    func testExistingTitleIsNotOverwritten() {
        let parsed = ParsedBillText(bankName: "招商银行", dueDate: date(2026, 11, 25))
        let prefill = CardPrefill.make(from: parsed, currentTitle: "我的白金卡", today: date(2026, 11, 12), calendar: calendar)
        XCTAssertNil(prefill.title)
        XCTAssertFalse(prefill.skippedAmount, "没识别出金额时不算「金额没填」")
    }

    // MARK: 编辑老计划

    /// 编辑老计划保存时日期原样带回，已有账期的 occurrenceKey 一个都不变。
    @MainActor
    func testEditingOldPlanKeepsOccurrenceKeys() throws {
        let container = try ModelContainer(
            for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let plan = BillPlan(
            title: "老房贷",
            kind: .life,
            category: .mortgage,
            amountMode: .fixed,
            fixedAmount: 3_000,
            startDate: date(2025, 1, 31),
            recurrenceUnit: .month,
            recurrenceInterval: 1,
            occurrenceLimit: 120
        )
        context.insert(plan)
        let today = date(2026, 11, 12, hour: 10)
        let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { today })
        try coordinator.installNewPlan(plan, asOf: today)
        let keysBefore = Set(plan.bills.map(\.occurrenceKey))
        XCTAssertGreaterThan(keysBefore.count, 20)

        let formStart = try XCTUnwrap(DayOfMonth.resolvedStartDate(
            usesDueDay: false,
            dueDay: 0,
            isExact: false,
            startDate: plan.startDate,
            today: today,
            calendar: calendar
        ))
        try coordinator.replaceFutureInstances(for: plan, from: today) { plan in
            plan.title = "老房贷（改名）"
            plan.startDate = formStart
        }

        XCTAssertEqual(plan.startDate, date(2025, 1, 31))
        XCTAssertEqual(Set(plan.bills.map(\.occurrenceKey)), keysBefore)
    }
}
