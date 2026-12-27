import SwiftData
import UserNotifications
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

    func testStatementOffsetCanReachTodayAcrossShortMonths() {
        for (today, expected) in [
            (date(2027, 3, 1, hour: 17), date(2027, 3, 1)),
            (date(2027, 3, 2), date(2027, 4, 1)),
            (date(2028, 3, 1), date(2028, 3, 31)),
            (date(2027, 1, 1), date(2027, 1, 29)),
        ] {
            XCTAssertEqual(DayOfMonth.firstDueDate(statementDay: 31, daysAfter: 60, today: today, calendar: calendar), expected)
        }
        for day in 29...31 {
            XCTAssertEqual(DayOfMonth.firstDueDate(statementDay: day, daysAfter: 1, today: date(2027, 3, 1), calendar: calendar),
                           date(2027, 3, 1))
        }
        XCTAssertNil(DayOfMonth.firstDueDate(statementDay: 31, daysAfter: 61, today: Date(), calendar: calendar))
    }

    func testZeroIsRejectedForNewPlansButExistingAmountsAndPendingRemainValid() throws {
        var draft = BillPlanDraft(
            title: "车贷", kind: .life, category: .carLoan, amountMode: .fixed, amountText: "0.00",
            startDate: Date(), recurrenceUnit: .month, intervalText: "1", reminderOffsets: [3],
            reminderHour: 9, reminderMinute: 0, cardID: nil, note: ""
        )
        XCTAssertThrowsError(try draft.validated()) { XCTAssertEqual($0 as? ValidationError, .invalidAmount) }
        draft.legacyFixedAmount = 0
        XCTAssertEqual(try draft.validated().fixedAmount, 0)
        draft.legacyFixedAmount = nil
        draft.kind = .creditCard
        draft.category = .creditCard
        draft.amountMode = .perOccurrence
        XCTAssertThrowsError(try draft.validated()) { XCTAssertEqual($0 as? ValidationError, .invalidAmount) }
        draft.amountText = ""
        XCTAssertNil(try draft.validated().initialAmount)
        draft.amountText = "150"
        XCTAssertEqual(try draft.validated().initialAmount, 150)
        draft.kind = .life
        draft.category = .reminder
        draft.amountText = ""
        XCTAssertNil(try draft.validated().initialAmount)
    }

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

    /// 锚点计划还了第一期后再「修改设置」：编辑会抬高 scheduleBaseIndex，总期数、进度和还清判断不能跟着变。
    @MainActor
    func testAnchoredPlanKeepsDisplayedLimitAfterEdit() throws {
        let container = try ModelContainer(
            for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let created = date(2026, 11, 12, hour: 10)
        let anchor = try XCTUnwrap(DayOfMonth.ruleAnchor(day: 31, firstDue: date(2026, 11, 30), intervalMonths: 1, calendar: calendar))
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
        try BillPlanCoordinator(modelContext: context, calendar: calendar, now: { created })
            .installNewPlan(plan, asOf: created, skipPastPeriods: true)
        let first = try XCTUnwrap(plan.bills.min { $0.occurrenceIndex < $1.occurrenceIndex })
        let paidDay = date(2026, 11, 30, hour: 12)
        try PaymentRecordCoordinator(modelContext: context, calendar: calendar, now: { paidDay })
            .add(to: first, amount: first.amount, paidAt: paidDay)

        let editDay = date(2026, 12, 1, hour: 9)
        try BillPlanCoordinator(modelContext: context, calendar: calendar, now: { editDay })
            .replaceFutureInstances(for: plan, from: editDay) { $0.reminderHour = 20 }
        XCTAssertGreaterThan(plan.scheduleBaseIndex, anchor.skipped, "前提：编辑把 scheduleBaseIndex 抬到已还那期之后")

        XCTAssertEqual(plan.displayedOccurrenceLimit, 3, "编辑表单仍显示 3 期，存回去不会少一期")
        XCTAssertEqual(installmentProgressText(plan, now: editDay, calendar: calendar), "第 2/3 期 · 进行中")
        let payments = PaymentRecordCoordinator(modelContext: context, calendar: calendar, now: { editDay })
        for bill in plan.bills where bill.isOpen {
            try payments.add(to: bill, amount: bill.amount, paidAt: editDay)
        }
        XCTAssertEqual(installmentProgressText(plan, now: editDay, calendar: calendar), "共 3 期 · 已全部还清")
    }

    /// 普通计划：先动了第 2 期（改金额），再只改提醒时间：还没到期、没动过的第 1 期必须保留，总期数仍是 12。
    @MainActor
    func testEditDeletingEarlierCleanPeriodDoesNotShrinkDisplayedLimit() throws {
        let container = try ModelContainer(
            for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let cal = Calendar.current
        let now = Date()
        let start = cal.date(byAdding: .day, value: 10, to: cal.startOfDay(for: now))!
        let plan = BillPlan(
            title: "车贷", kind: .life, category: .carLoan, amountMode: .fixed, fixedAmount: 1_000,
            startDate: start, recurrenceUnit: .month, recurrenceInterval: 1, occurrenceLimit: 12
        )
        context.insert(plan)
        let coordinator = BillPlanCoordinator(modelContext: context, calendar: cal, now: { now })
        try coordinator.installNewPlan(plan, asOf: now)
        let second = try XCTUnwrap(plan.bills.first { $0.occurrenceIndex == 1 })
        second.amount = 1_200
        second.isEdited = true
        try context.save()
        try coordinator.replaceFutureInstances(for: plan, from: now) { $0.reminderHour = 20 }
        XCTAssertTrue(plan.bills.contains { $0.occurrenceIndex == 0 }, "排在已改账期之前的第 1 期不能被删，否则账单和提醒都会丢")
        XCTAssertEqual(Set(plan.bills.map(\.occurrenceIndex)), Set(0..<12), "12 期一期不少、不重复")
        XCTAssertEqual(plan.installmentCountingBase, 0)
        XCTAssertEqual(plan.displayedOccurrenceLimit, 12)
    }

    /// 先动了第 3 期、再把总期数改到 1：跳过期多于总期数时，进度计算不能构造倒序区间崩溃。
    @MainActor
    func testProgressDoesNotCrashWhenSkippedPeriodsExceedLimit() throws {
        let container = try ModelContainer(
            for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let cal = Calendar.current
        let now = Date()
        let start = cal.date(byAdding: .month, value: -5, to: cal.startOfDay(for: now))!
        let plan = BillPlan(
            title: "车贷", kind: .life, category: .carLoan, amountMode: .fixed, fixedAmount: 1_000,
            startDate: start, recurrenceUnit: .month, recurrenceInterval: 1, occurrenceLimit: 24
        )
        context.insert(plan)
        try BillPlanCoordinator(modelContext: context, calendar: cal, now: { now }).installNewPlan(plan, asOf: now)
        for bill in plan.bills where bill.occurrenceIndex != 2 { context.delete(bill) }
        try context.save()
        plan.scheduleBaseIndex = 3
        plan.occurrenceLimit = 1
        XCTAssertGreaterThan(plan.installmentCountingBase, plan.occurrenceLimit ?? 0, "前提：跳过期多于总期数")
        XCTAssertEqual(plan.displayedOccurrenceLimit, 0)
        XCTAssertNil(installmentProgressText(plan, now: now, calendar: cal))
    }

    /// 总期数先校验用户看到的值，再加跳过期数：填 0 不能因加了偏移而通过，存储值也不能超过 600。
    func testStoredLimitValidatesShownValueBeforeOffset() {
        XCTAssertNil(PlanOccurrenceLimit.storedLimit(shown: 0, offset: 1))
        XCTAssertNil(PlanOccurrenceLimit.storedLimit(shown: 0, offset: 10))
        XCTAssertNil(PlanOccurrenceLimit.storedLimit(shown: -3, offset: 10))
        XCTAssertNil(PlanOccurrenceLimit.storedLimit(shown: Int.max, offset: 10), "超长输入不能溢出崩溃")
        XCTAssertNil(PlanOccurrenceLimit.storedLimit(shown: 595, offset: 10))
        XCTAssertEqual(PlanOccurrenceLimit.storedLimit(shown: 590, offset: 10), 600)
        XCTAssertEqual(PlanOccurrenceLimit.storedLimit(shown: 24, offset: 1), 25)
        XCTAssertEqual(PlanOccurrenceLimit.storedLimit(shown: 1, offset: 0), 1)
        XCTAssertNil(PlanOccurrenceLimit.storedLimit(shown: 601, offset: 0))
    }

    /// 引导页加卡：已授权但对账失败时不能写「首次提醒」。
    @MainActor
    func testOnboardingQuickCardReportsReconcileFailure() {
        let authFailure = NotificationReconcileFailure(billID: nil, identifier: nil, stage: .authorization, message: "denied")
        let addFailure = NotificationReconcileFailure(billID: UUID(), identifier: nil, stage: .add, message: "add failed")
        typealias Sheet = OnboardingQuickCardSheet
        XCTAssertEqual(Sheet.reminderOutcome(NotificationReconcileReport(), isAuthorized: true), .reconciled)
        XCTAssertEqual(Sheet.reminderOutcome(NotificationReconcileReport(failures: [addFailure]), isAuthorized: true), .failed)
        XCTAssertEqual(Sheet.reminderOutcome(NotificationReconcileReport(failures: [authFailure]), isAuthorized: true), .notificationsOff)
        XCTAssertEqual(Sheet.reminderOutcome(NotificationReconcileReport(), isAuthorized: false), .notificationsOff)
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

    /// 首期当天提醒已过、逾期提醒关闭时，即使下期已排上也不能借用它的提醒。
    @MainActor
    func testReceiptUsesOnlyActualPendingRemindersFromFirstPeriod() async throws {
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
            startDate: date(2026, 11, 12),
            recurrenceUnit: .month,
            recurrenceInterval: 1,
            reminderOffsets: [3],
            reminderHour: 9,
            reminderMinute: 0
        )
        context.insert(plan)
        try BillPlanCoordinator(modelContext: context, calendar: calendar, now: { today })
            .installNewPlan(plan, asOf: today)
        let center = UITestNotificationCenterClient(status: .authorized)
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { today },
            preferencesProvider: { NotificationPreferences(overdueFrequency: .off, privacyMode: .hideAmount) }
        )
        let first = try XCTUnwrap(plan.bills.first { $0.occurrenceIndex == 0 })
        let report = await scheduler.reconcile(plan.bills.map { BillReminderSnapshot(bill: $0) })
        let pending = await scheduler.upcomingBillReminders(limit: 200)
        XCTAssertEqual(pending.first?.fireDate, date(2026, 12, 9, hour: 9))
        XCTAssertFalse(pending.contains { $0.billID == first.id })
        let off = await scheduler.firstReminderReceipt(for: plan, report: report, after: today, calendar: calendar)
        XCTAssertFalse(off.scheduled)
        XCTAssertTrue(off.text.contains("逾期提醒已关闭"))

        let daily = NotificationScheduler(
            center: center, calendar: calendar, now: { today },
            preferencesProvider: { NotificationPreferences(overdueFrequency: .dailyOnce, privacyMode: .hideAmount) }
        )
        let dailyReport = await daily.reconcile(plan.bills.map { BillReminderSnapshot(bill: $0) })
        let actual = await daily.firstReminderReceipt(for: plan, report: dailyReport, after: today, calendar: calendar)
        XCTAssertTrue(actual.scheduled)
        XCTAssertTrue(actual.text.contains("逾期提醒"))
        XCTAssertTrue(actual.text.contains(ReminderSettingsView.timeText(date(2026, 11, 13, hour: 9), calendar: calendar)))
        await daily.cancel(billIDs: [first.id]).value
        let missing = await daily.firstReminderReceipt(
            for: plan, report: NotificationReconcileReport(candidateCount: 61, targetCount: 60),
            after: today, calendar: calendar
        )
        XCTAssertFalse(missing.scheduled)
        XCTAssertTrue(missing.text.contains("本期暂未安排提醒"))
    }

    // MARK: 短信识别预填

    func testConflictingOrInvalidDatesCannotReplaceAmountsInEitherForm() {
        let now = date(2026, 11, 1)
        let selected = date(2026, 11, 20)
        for text in [
            "2026年1月账单，2026年11月账单，本期应还300元，还款日11月20日",
            "本期应还300元，最后还款日11月20日，最后还款日12月20日",
            "本期应还300元，到期还款日11月20日，最后还款日12月20日",
            "2025年1月账单，本期应还300元，最后还款日2027年1月20日",
            "本期应还300元，还款日2月30日",
            "本期应还300元，还款日13月20日",
            "本期应还300元，还款日2月29日",
            "2026年13月账单，本期应还300元，还款日11月20日",
        ] {
            let parsed = BillTextParser.parse(text + "，最低还款30元", now: now, calendar: calendar)
            XCTAssertTrue(parsed.hasDateConflict, text)
            XCTAssertNil(parsed.dueDate, text)
            XCTAssertEqual(parsed.statementAmount, 300)
            var amount = "500"
            var minimum = "50"
            XCTAssertNotNil(parsed.fillAmountFields(
                for: selected, category: .creditCard, amount: &amount, minimum: &minimum, calendar: calendar
            ), text)
            XCTAssertEqual(amount, "500")
            XCTAssertEqual(minimum, "50")
            let prefill = CardPrefill.make(from: parsed, currentTitle: "", today: now, calendar: calendar)
            XCTAssertNil(prefill.amountText)
            XCTAssertNil(prefill.exactStartDate)
            XCTAssertTrue(prefill.skippedAmount)
        }
    }

    func testAmountOnlyAndConsistentDatesStillFillTheSelectedPeriod() {
        let selected = date(2026, 11, 20)
        for text in [
            "本期应还300元，最低还款30元",
            "2026年11月账单，本期应还300元，最低还款30元，最后还款日2026年11月20日",
            "本期应还300元，最低还款30元，最后还款日2026年11月20日，请于11月20日前还款",
            "本期应还300元，最低还款30元，优惠券12/25到期，最后还款日11月20日",
        ] {
            let parsed = BillTextParser.parse(text, now: selected, calendar: calendar)
            var amount = "500"
            var minimum = "50"
            XCTAssertFalse(parsed.hasDateConflict, text)
            XCTAssertNil(parsed.fillAmountFields(
                for: selected, category: .creditCard, amount: &amount, minimum: &minimum, calendar: calendar
            ), text)
            XCTAssertEqual(amount, "300")
            XCTAssertEqual(minimum, "30")
        }
    }

    func testStatementOnlyRecognitionChecksTheSelectedCardsBillingCycle() {
        let cases: [(due: Date, day: Int, offset: Int?, scheduledDay: Int?, text: String, matches: Bool)] = [
            (date(2027, 1, 5), 25, nil, nil, "账单日2026年12月25日", true),
            (date(2027, 1, 5), 25, nil, nil, "2026年12月账单", true),
            (date(2027, 1, 5), 25, nil, nil, "2027年1月账单", false),
            (date(2027, 1, 5), 25, nil, nil, "账单日2026年12月24日", false),
            (date(2026, 12, 25), 5, nil, nil, "11月账单", false),
            (date(2026, 11, 30), 30, nil, 31, "2026年11月账单", true),
            (date(2026, 11, 30), 30, nil, 31, "2026年10月账单", false),
            (date(2027, 3, 1), 31, 60, nil, "账单日2026年12月31日", true),
            (date(2027, 3, 1), 31, 60, nil, "2026年12月账单", true),
            (date(2027, 3, 1), 31, 60, nil, "2027年1月账单", false)
        ]
        for item in cases {
            let parsed = BillTextParser.parse(
                item.text + "，本期应还300元，最低还款30元", now: item.due, calendar: calendar
            )
            var amount = "100", minimum = "10"
            let error = parsed.fillAmountFields(
                for: item.due, category: .creditCard, statementDay: item.day, dueDaysAfterStatement: item.offset,
                scheduledDay: item.scheduledDay, amount: &amount, minimum: &minimum, calendar: calendar
            )
            XCTAssertEqual(error == nil, item.matches, item.text)
            XCTAssertEqual([amount, minimum], item.matches ? ["300", "30"] : ["100", "10"], item.text)
        }
    }

    func testMatchingDueDateStillRequiresConsistentStatementForKnownRule() {
        let selected = date(2026, 12, 25)
        let cases: [(day: Int?, offset: Int?, statement: String, matches: Bool)] = [
            (5, nil, "2026年11月账单", false),
            (5, nil, "2026年12月账单", true),
            (5, nil, "账单日2026年12月4日", false),
            (5, nil, "账单日2026年12月5日", true),
            (5, 50, "2026年11月账单", true),
            (5, 50, "2026年12月账单", false),
            (5, 50, "账单日2026年11月5日", true),
            (5, 50, "账单日2026年11月6日", false),
            (nil, nil, "账单日2026年11月5日", true)
        ]
        for item in cases {
            let text = item.statement + "，最后还款日2026年12月25日，本期应还300元，最低还款30元"
            let parsed = BillTextParser.parse(text, now: selected, calendar: calendar)
            XCTAssertEqual(parsed.dueDate, selected, text)
            var amount = "100", minimum = "10"
            let error = parsed.fillAmountFields(
                for: selected, category: .creditCard, statementDay: item.day, dueDaysAfterStatement: item.offset,
                amount: &amount, minimum: &minimum, calendar: calendar
            )
            XCTAssertEqual(error == nil, item.matches, text)
            XCTAssertEqual([amount, minimum], item.matches ? ["300", "30"] : ["100", "10"], text)
        }
    }

    func testStatementMonthWithoutDueDateDoesNotPrefillNewPlan() {
        let today = date(2026, 12, 25)
        let parsed = BillTextParser.parse("12月账单，本期应还300元，最低还款30元", now: today, calendar: calendar)
        let result = CardPrefill.forNewPlan(
            from: parsed, currentTitle: "", currentAmount: "", usesStatementOffset: false,
            firstDueDate: nil, today: today, calendar: calendar
        )
        XCTAssertNil(result.fields.amountText)
        XCTAssertNil(result.fields.statementDay)
        XCTAssertTrue(result.fields.skippedAmount)
        XCTAssertNotNil(result.note)
    }

    func testRecognitionPreservesFieldsWhenSelectedPeriodConflicts() {
        let selected = date(2026, 12, 25, hour: 17)
        var amount = "500"
        var minimum = "50"
        var parsed = BillTextParser.parse(
            "本期应还300元，最低还款30元，最后还款日2025年12月25日", now: selected, calendar: calendar
        )
        XCTAssertNotNil(parsed.fillAmountFields(
            for: selected, category: .creditCard, amount: &amount, minimum: &minimum, calendar: calendar
        ))
        XCTAssertEqual(amount, "500")
        XCTAssertEqual(minimum, "50")
        parsed.dueDate = date(2026, 12, 25)
        XCTAssertNil(parsed.fillAmountFields(
            for: selected, category: .creditCard, amount: &amount, minimum: &minimum, calendar: calendar
        ))
        XCTAssertEqual(amount, "300")
        XCTAssertEqual(minimum, "30")
        parsed = ParsedBillText(statementAmount: 100, minimumPayment: 10)
        XCTAssertNil(parsed.fillAmountFields(
            for: selected, category: .rent, amount: &amount, minimum: &minimum, calendar: calendar
        ))
        XCTAssertEqual(amount, "100")
        XCTAssertEqual(minimum, "30")
    }

    func testOldStatementMonthNeverPrefillsNextYearsAmount() {
        let now = date(2026, 12, 12)
        let parsed = BillTextParser.parse("2026年1月账单，本期应还100元，最后还款日1月20日", now: now, calendar: calendar)
        XCTAssertEqual(parsed.dueDate, date(2026, 1, 20))
        let result = CardPrefill.make(from: parsed, currentTitle: "", today: now, calendar: calendar)
        XCTAssertNil(result.exactStartDate)
        XCTAssertNil(result.amountText)
        XCTAssertTrue(result.skippedAmount)
    }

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

    func testRepeatedRecognitionKeepsExistingAmountAndPeriodTogether() throws {
        let now = date(2026, 12, 12)
        let first = CardPrefill.forNewPlan(
            from: BillTextParser.parse("本期应还100元，最后还款日2026年12月25日", now: now, calendar: calendar),
            currentTitle: "", currentAmount: "", usesStatementOffset: false, firstDueDate: nil,
            today: now, calendar: calendar
        )
        let amount = try XCTUnwrap(first.fields.amountText)
        XCTAssertEqual(amount, "100")
        XCTAssertEqual(first.fields.exactStartDate, date(2026, 12, 25))
        XCTAssertNil(first.note)
        for text in [
            "本期应还200元，最后还款日2026年11月20日",
            "本期应还200元，最后还款日2026年12月28日",
            "账单日2026年12月8日，最后还款日2026年12月28日"
        ] {
            let parsed = BillTextParser.parse(text, now: now, calendar: calendar)
            XCTAssertNotNil(parsed.dueDate, text)
            let next = CardPrefill.forNewPlan(
                from: parsed, currentTitle: "", currentAmount: amount, usesStatementOffset: false,
                firstDueDate: first.fields.exactStartDate, today: now, calendar: calendar
            )
            XCTAssertEqual(next.fields, CardPrefill(), text)
            XCTAssertTrue(next.note?.contains("未使用") == true, text)
        }
    }

    func testRecognitionDoesNotMoveManualAmountOrOverrideComputedDueDate() {
        let now = date(2026, 12, 12)
        let parsed = ParsedBillText(statementAmount: 200, dueDate: date(2026, 12, 20), statementDate: date(2026, 12, 1))
        let manual = CardPrefill.forNewPlan(
            from: parsed, currentTitle: "", currentAmount: "125.50", usesStatementOffset: true,
            firstDueDate: date(2026, 12, 25), today: now, calendar: calendar
        )
        XCTAssertEqual(manual.fields, CardPrefill())
        XCTAssertTrue(manual.note?.contains("原金额和日期") == true)
        let mismatch = CardPrefill.forNewPlan(
            from: parsed, currentTitle: "", currentAmount: "", usesStatementOffset: true,
            firstDueDate: date(2026, 12, 25), today: now, calendar: calendar
        )
        XCTAssertEqual(mismatch.fields, CardPrefill())
        XCTAssertNotNil(mismatch.note)
        let same = CardPrefill.forNewPlan(
            from: parsed, currentTitle: "", currentAmount: "", usesStatementOffset: true,
            firstDueDate: date(2026, 12, 20), today: now, calendar: calendar
        )
        XCTAssertEqual(same.fields, CardPrefill(amountText: "200"))
        XCTAssertNil(same.note)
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
