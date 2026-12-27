import SwiftData
import SwiftUI
import UserNotifications
import XCTest
@testable import CreditCardManager

final class StyleAndHelperTests: XCTestCase {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }()

    private func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    @MainActor
    func testRecentPaymentsIncludePartialAndCrossMonthPaymentsInActualPaymentOrder() throws {
        let store = try ModelContainer(
            for: Schema(versionedSchema: AppSchemaV6.self),
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
        )
        let context = store.mainContext
        let lastMonth = date(2026, 11, 30)
        let today = date(2026, 12, 2)
        let oldBill = Bill(billingMonth: lastMonth, amount: 100, paidAmount: 100, dueDate: lastMonth, card: nil)
        let current = Bill(billingMonth: today, amount: 100, paidAmount: 31, dueDate: today, card: nil)
        context.insert(oldBill)
        context.insert(current)
        let first = PaymentRecord(amount: 10, paidAt: lastMonth, createdAt: today, bill: current)
        let second = PaymentRecord(amount: 20, paidAt: today, createdAt: today, bill: current)
        let third = PaymentRecord(amount: 100, paidAt: today, createdAt: today.addingTimeInterval(1), bill: oldBill)
        for record in [first, second, third,
                       PaymentRecord(amount: 1, paidAt: today, voidedAt: today, bill: current),
                       PaymentRecord(amount: 1, paidAt: nil, source: .migratedAggregate, bill: current)] {
            context.insert(record)
        }
        try context.save()
        let result = try context.fetch(HomeView.recentPaymentsQuery())
        XCTAssertEqual(result.map(\.id), [third.id, second.id, first.id])
        for offset in 1...4 {
            context.insert(PaymentRecord(amount: 1, paidAt: lastMonth.addingTimeInterval(-Double(offset)), bill: current))
        }
        try context.save()
        let preview = try context.fetch(HomeView.recentPaymentsQuery())
        let expanded = try context.fetch(HomeView.recentPaymentsQuery(expanded: true))
        XCTAssertEqual(preview.count, 4)
        XCTAssertEqual(expanded.count, 7)
        XCTAssertEqual(preview.map(\.id), expanded.prefix(4).map(\.id))
    }

    func testMonthHeadlineRequiresAllPendingAmountsBeforeCallingBillsPaid() {
        let now = date(2026, 12, 2)
        let paid = Bill(billingMonth: now, amount: 100, paidAmount: 100, dueDate: now, card: nil)
        let pending = Bill(billingMonth: now, amount: 0, dueDate: now, amountPending: true, card: nil)
        func headline(_ bills: [Bill]) -> String {
            StatisticsData(bills: bills, now: now, calendar: calendar).headline
        }
        XCTAssertEqual(headline([pending]), "1 笔金额待填")
        XCTAssertEqual(headline([pending, paid]), "1 笔金额待填")
        pending.dueDate = date(2026, 11, 30)
        XCTAssertEqual(headline([pending, paid]), "1 笔金额待填")
        pending.isSkipped = true
        XCTAssertEqual(headline([pending, paid]), "本月账单已还清")
        pending.isSkipped = false
        pending.dueDate = date(2027, 1, 1)
        XCTAssertEqual(headline([pending, paid]), "本月账单已还清")
    }

    func testDashboardPrioritizesNearestRepaymentAndKeepsOverdueTotals() {
        let today = date(2026, 12, 12)
        let yesterday = date(2026, 12, 11)
        let tomorrow = date(2026, 12, 13)
        let overdue = Bill(billingMonth: today, amount: 200, paidAmount: 50, dueDate: yesterday, card: nil)
        let reminder = Bill(billingMonth: today, amount: 0, dueDate: today, category: .reminder, card: nil)
        let pending = Bill(billingMonth: today, amount: 0, dueDate: tomorrow, amountPending: true, card: nil)
        let known = Bill(billingMonth: today, amount: 100, dueDate: tomorrow, card: nil)
        let bills = [overdue, reminder, pending, known]
        func dashboard() -> HomeDashboard { HomeDashboard(bills: bills, now: today, calendar: calendar) }
        XCTAssertEqual(dashboard().nextOpenBill?.id, known.id)
        XCTAssertEqual(dashboard().overdueOutstanding, 150)
        XCTAssertEqual(dashboard().outstanding, 250)
        known.paidAmount = 100
        XCTAssertEqual(dashboard().nextOpenBill?.id, pending.id)
        pending.isSkipped = true
        XCTAssertEqual(dashboard().nextOpenBill?.id, overdue.id)
        overdue.paidAmount = 200
        XCTAssertEqual(dashboard().nextOpenBill?.id, reminder.id)
        reminder.completedAt = today
        XCTAssertNil(dashboard().nextOpenBill)
    }

    func testMonthlyDetailListsAddUpToTheOutstandingShownOnBothPages() {
        let now = date(2026, 12, 28)
        func bill(_ due: Date, amount: Decimal, paid: Decimal = 0, pending: Bool = false, skipped: Bool = false) -> Bill {
            let bill = Bill(billingMonth: due, amount: amount, paidAmount: paid, dueDate: due, amountPending: pending, card: nil)
            bill.isSkipped = skipped
            return bill
        }
        let bills = [
            bill(date(2026, 10, 15), amount: 500),
            bill(date(2026, 11, 5), amount: 800, paid: 800),
            bill(date(2026, 11, 20), amount: 300, paid: 100),
            bill(date(2026, 11, 25), amount: 0, pending: true),
            bill(date(2026, 12, 3), amount: 1_000),
            bill(date(2026, 12, 8), amount: 50, skipped: true),
            bill(date(2026, 12, 10), amount: 60, paid: 60),
            bill(date(2026, 12, 28), amount: 40),
            bill(date(2026, 12, 28), amount: 20, paid: 5),
            bill(date(2026, 12, 31), amount: 0, pending: true),
            bill(date(2027, 1, 2), amount: 7_000)
        ]
        let stats = StatisticsData(bills: bills, now: now, calendar: calendar)
        let home = HomeDashboard(bills: bills, now: now, calendar: calendar)
        func remaining(_ bills: [Bill]) -> Decimal {
            bills.reduce(Decimal.zero) { $0 + BillRules.remaining(amount: $1.amount, paid: $1.paidAmount) }
        }

        XCTAssertEqual(stats.earlierBills.map(\.dueDate), [date(2026, 10, 15), date(2026, 11, 20), date(2026, 11, 25)])
        XCTAssertEqual(stats.monthBills.count, 5)
        XCTAssertEqual(stats.monthBills.count, home.monthTotalCount)
        XCTAssertEqual(stats.outstandingNow, 1_755)
        XCTAssertEqual(stats.earlierOutstanding, 700)
        XCTAssertEqual(stats.budgetDue, 1_820)
        let unpaid = bills[4]
        unpaid.paidAmount = unpaid.amount
        XCTAssertEqual(StatisticsData(bills: bills, now: now, calendar: calendar).budgetDue, 1_820, "还款后预算余额不能变多")
        unpaid.paidAmount = 0
        let old = bills[0]
        old.paidAmount = old.amount
        old.updatedAt = now
        old.payments = [PaymentRecord(amount: old.amount, paidAt: now, source: .manual, bill: old)]
        XCTAssertEqual(StatisticsData(bills: bills, now: now, calendar: calendar).budgetDue, 1_820, "还掉以前的逾期账单，预算余额也不能变多")
        old.payments = []
        old.paidAmount = 0
        XCTAssertEqual(remaining(stats.earlierBills) + remaining(stats.monthBills), stats.outstandingNow)
        XCTAssertEqual(home.outstanding, stats.outstandingNow)
        XCTAssertEqual(home.overdueOutstanding, 1_700)
        XCTAssertEqual(home.todayDueCount, 2)
        XCTAssertEqual(home.todayDueOutstanding, 55)
        XCTAssertEqual(home.crossMonthWeekOutstanding, 7_000)
    }

    @MainActor
    func testHomeReminderDistinguishesPermissionTimingAndActualDueDayCoverage() {
        let now = date(2026, 12, 12)
        let due = date(2026, 12, 15)
        let snapshot = BillReminderSnapshot(
            billID: UUID(), cardName: "月度账单", dueDate: due, remainingAmount: 100, reminderHour: 12
        )
        let early = UpcomingBillReminder(billID: snapshot.billID, fireDate: date(2026, 12, 14), kind: .preDue)
        let day = UpcomingBillReminder(billID: snapshot.billID, fireDate: due, kind: .dueToday)
        func line(
            _ requests: [UpcomingBillReminder]?, at time: Date? = nil, status: UNAuthorizationStatus = .authorized,
            alerts: UNNotificationSetting = .enabled
        ) -> HomeReminderLine? {
            HomeReminderLine(snapshot: snapshot, authorization: status, alerts: alerts, upcoming: requests,
                             frequency: .off, now: time ?? now, calendar: calendar)
        }
        XCTAssertEqual(line(nil)?.warning, false)
        XCTAssertEqual(line([])?.warning, true)
        XCTAssertEqual(line([early])?.text.contains("仅有提前提醒"), true)
        XCTAssertEqual(line([early, day])?.text.contains("12:00 已安排提醒"), true)
        XCTAssertEqual(line([early, day])?.warning, false)
        XCTAssertNil(line([day], status: .denied), "通知已关闭由下方提示条统一说明")
        XCTAssertNil(line(nil, status: .notDetermined), "通知未开启由下方提示条统一说明")
        XCTAssertEqual(line([day], alerts: .disabled)?.text.contains("横幅已关闭"), true)
        XCTAssertEqual(line([day], at: due)?.text.contains("提醒时间已过"), true)
        XCTAssertEqual(line([], at: due)?.text.contains("逾期提醒已关闭"), true)
        let overdue = UpcomingBillReminder(billID: snapshot.billID, fireDate: date(2026, 12, 16), kind: .overdue)
        XCTAssertEqual(line([overdue], at: due)?.text.contains("明日 12:00 逾期提醒"), true)
    }

    @MainActor
    func testTodayShowsTheRetainedDueReminderOnlyAfterTheNewTimeHasPassed() {
        let noon = date(2026, 12, 26)
        let morning = noon.addingTimeInterval(-3 * 3600)
        let evening = noon.addingTimeInterval(7 * 3600)
        let id = UUID()
        let bill = BillReminderSnapshot(billID: id, cardName: "房租", dueDate: noon, remainingAmount: 100, reminderHour: 9)
        let retained = UpcomingBillReminder(billID: id, fireDate: evening, kind: .dueToday)
        let early = UpcomingBillReminder(billID: id, fireDate: noon.addingTimeInterval(3600), kind: .snoozed)
        func status(at now: Date, queue: [UpcomingBillReminder]) -> OccurrenceReminderStatus {
            OccurrenceReminderStatus(snapshot: bill, upcoming: queue, overdueFrequency: .off, now: now, calendar: calendar)
        }
        let current = status(at: noon, queue: [early, retained])
        XCTAssertEqual(current.due, .scheduled(evening))
        XCTAssertEqual(current.next, early)
        XCTAssertFalse(current.overdueRemindersOff)
        XCTAssertEqual(status(at: morning.addingTimeInterval(-1), queue: [retained]).due, .missing)
        let sameTime = UpcomingBillReminder(billID: id, fireDate: morning, kind: .snoozed)
        XCTAssertEqual(status(at: morning.addingTimeInterval(-1), queue: [sameTime]).due, .scheduled(morning))
        XCTAssertEqual(status(at: morning.addingTimeInterval(-1), queue: [early]).due, .missing)
        XCTAssertEqual(status(at: morning, queue: [retained]).due, .scheduled(evening))
        XCTAssertEqual(status(at: evening, queue: [retained]).due, .passed)
        let unrelated = [
            early, UpcomingBillReminder(billID: id, fireDate: evening, kind: .preDue),
            UpcomingBillReminder(billID: id, fireDate: evening, kind: .overdue),
            UpcomingBillReminder(billID: id, fireDate: evening.addingTimeInterval(86400), kind: .dueToday),
            UpcomingBillReminder(billID: UUID(), fireDate: evening, kind: .dueToday)
        ]
        XCTAssertEqual(status(at: noon, queue: unrelated).due, .passed)
        let home = HomeReminderLine(snapshot: bill, authorization: .authorized, alerts: .enabled,
                                    upcoming: [early, retained], frequency: .off, now: noon, calendar: calendar)
        XCTAssertEqual(home?.text, "到期当天 19:00 已安排提醒")
        XCTAssertEqual(home?.warning, false)
    }

    @MainActor
    func testDefaultReminderSyncExplainsFailuresAndUnconfirmedDelivery() {
        var report = NotificationReconcileReport()
        func message() -> String {
            ReminderSettingsView.syncResultText(count: 2, defaults: "提前1天 09:00", report: report)
        }
        XCTAssertTrue(message().contains("已将 2 笔账单的提醒同步为提前1天"))
        report.unverifiedDeliveryCount = 1
        XCTAssertTrue(message().contains("无法确认是否送达"))
        XCTAssertTrue(message().contains("待办"))
        report.nearTermUncoveredBillIDs = [UUID()]
        XCTAssertTrue(message().contains("缺少到期提醒"))
        report.failures = [.init(billID: nil, identifier: nil, stage: .add, message: "未写入")]
        XCTAssertTrue(message().contains("重新安排提醒"))
        report.failures = [.init(billID: nil, identifier: nil, stage: .authorization, message: "未授权")]
        XCTAssertTrue(message().contains("通知未开启"))
    }

    func testCurrencyUsesThousandsSeparatorAndCentsOnlyWhenNeeded() {
        XCTAssertEqual(AppFormat.currency(3280), "¥3,280")
        XCTAssertEqual(AppFormat.currency(Decimal(string: "3280.5")!), "¥3,280.50")
        XCTAssertEqual(AppFormat.currency(Decimal(string: "1234567.89")!), "¥1,234,567.89")
        XCTAssertEqual(AppFormat.currency(0), "¥0")
        // 历史数据里超过两位的小数不能被四舍五入吞掉。
        XCTAssertEqual(AppFormat.currency(Decimal(string: "12.345")!), "¥12.345")
    }

    func testDueDateShowsWeekdayThisYearAndFullDateOtherYears() {
        let now = date(2026, 11, 12)
        XCTAssertEqual(AppFormat.dueDate(date(2026, 11, 14), now: now, calendar: calendar), "11月14日 周六")
        XCTAssertEqual(AppFormat.dueDate(date(2026, 11, 15), now: now, calendar: calendar), "11月15日 周日")
        XCTAssertEqual(AppFormat.dueDate(date(2027, 1, 5), now: now, calendar: calendar), "2027年1月5日")
        XCTAssertEqual(AppFormat.dueDate(date(2025, 12, 31), now: now, calendar: calendar), "2025年12月31日")
    }

    func testBillStatusStyleUsesPlainWords() {
        XCTAssertEqual(BillStatus.overdue.statusStyle.title, "已逾期")
        XCTAssertEqual(BillStatus.overdue.statusStyle.symbol, "exclamationmark.circle.fill")
        XCTAssertEqual(BillStatus.unpaid.statusStyle.title, "待还款")
        XCTAssertEqual(BillStatus.partial.statusStyle.title, "部分还款")
        XCTAssertEqual(BillStatus.pendingAmount.statusStyle.title, "金额待填")
        XCTAssertEqual(BillStatus.paid.statusStyle.symbol, "checkmark.circle.fill")
    }

    func testBillStatusStyleCoversSoonPartialSkippedAndReminderItems() {
        let now = date(2026, 11, 12)
        func bill(dueIn days: Int, amount: Decimal = 100, paid: Decimal = 0, category: BillCategory = .creditCard) -> Bill {
            Bill(
                billingMonth: now,
                amount: amount,
                paidAmount: paid,
                dueDate: calendar.date(byAdding: .day, value: days, to: now)!,
                category: category,
                card: nil
            )
        }
        XCTAssertEqual(bill(dueIn: 0).statusStyle(now: now, calendar: calendar).title, "今日到期")
        XCTAssertEqual(bill(dueIn: 3).statusStyle(now: now, calendar: calendar).title, "距到期 3 天")
        XCTAssertEqual(bill(dueIn: 4).statusStyle(now: now, calendar: calendar).title, "待还款")
        XCTAssertEqual(bill(dueIn: -1).statusStyle(now: now, calendar: calendar).title, "已逾期")
        XCTAssertEqual(
            bill(dueIn: 10, amount: 3280, paid: 1000).statusStyle(now: now, calendar: calendar).title,
            "剩余应还 ¥2,280"
        )
        XCTAssertEqual(
            bill(dueIn: -3, amount: 6500, paid: 2000).statusStyle(now: now, calendar: calendar).title,
            "已逾期 · 剩余应还 ¥4,500",
            "已部分还款的逾期账单应显示剩余应还金额"
        )
        let skipped = bill(dueIn: 5)
        skipped.isSkipped = true
        XCTAssertEqual(skipped.statusStyle(now: now, calendar: calendar).title, "已跳过")

        let reminder = bill(dueIn: -2, amount: 0, category: .reminder)
        XCTAssertEqual(reminder.statusStyle(now: now, calendar: calendar).title, "已逾期")
        reminder.completedAt = now
        XCTAssertEqual(reminder.statusStyle(now: now, calendar: calendar).title, "已办理")
    }

    @MainActor
    func testReviewLineIsHiddenWhenNothingWasPaidOnTime() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 4, day: 20))!
        let due = calendar.date(from: DateComponents(year: 2026, month: 3, day: 10))!
        let unpaid = Bill(billingMonth: due, amount: 100, dueDate: due, card: nil)
        XCTAssertNil(StatisticsView.reviewLine(bills: [unpaid], now: now, calendar: calendar))

        let paid = Bill(billingMonth: due, amount: 100, dueDate: due, card: nil)
        paid.payments = [PaymentRecord(amount: 100, paidAt: due, bill: paid)]
        XCTAssertEqual(
            StatisticsView.reviewLine(bills: [unpaid, paid], now: now, calendar: calendar)?.hasPrefix("上月 1 笔按期还清"),
            true
        )
    }

    @MainActor
    func testOpeningBillAndItsPeriodFromTheListDoesNotFreezeTheScreen() async throws {
        let container = try ModelContainer(
            for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let start = Calendar.current.startOfDay(for: Date())
        let plan = BillPlan(
            title: "房租", kind: .life, category: .rent, amountMode: .fixed, fixedAmount: 6_500,
            startDate: start, recurrenceUnit: .month, recurrenceInterval: 1
        )
        container.mainContext.insert(plan)
        for index in 0..<3 {
            let due = Calendar.current.date(byAdding: .month, value: index, to: start)!
            container.mainContext.insert(Bill(
                billingMonth: due, amount: 6_500, dueDate: due, occurrenceIndex: index,
                occurrenceKey: Bill.occurrenceKey(planID: plan.id, index: index), plan: plan, card: nil
            ))
        }
        try container.mainContext.save()
        let scheduler = NotificationScheduler(center: UITestNotificationCenterClient(status: .authorized))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        func lists(in view: UIView) -> [UICollectionView] {
            [view as? UICollectionView].compactMap { $0 } + view.subviews.flatMap(lists)
        }

        for _ in 0..<3 {
            let window = UIWindow(windowScene: scene)
            window.rootViewController = UIHostingController(
                rootView: BillHistoryView(notificationScheduler: scheduler)
                    .environment(AppNavigationModel())
                    .modelContainer(container)
            )
            window.makeKeyAndVisible()
            defer { window.isHidden = true }
            func frontList() throws -> UICollectionView {
                try XCTUnwrap(lists(in: window).last {
                    $0.numberOfSections > 0 && abs($0.convert($0.bounds, to: nil).minX) < 1
                })
            }
            try await Task.sleep(for: .seconds(1))
            for section in [1, 0] {
                let list = try frontList()
                let row = IndexPath(item: 0, section: section)
                list.selectItem(at: row, animated: false, scrollPosition: [])
                list.delegate?.collectionView?(list, didSelectItemAt: row)
                list.delegate?.collectionView?(list, performPrimaryActionForItemAt: row)
                let opened = ContinuousClock.now
                try await Task.sleep(for: .seconds(1))
                XCTAssertLessThan(opened.duration(to: .now), .seconds(3), "打开下一页后界面不能卡住")
                XCTAssertNotIdentical(try frontList(), list, "应已打开下一页")
            }
        }
    }
}
