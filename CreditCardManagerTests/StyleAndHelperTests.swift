import SwiftData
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
            for: Schema(versionedSchema: AppSchemaV5.self),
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
        ) -> HomeReminderLine {
            HomeReminderLine(snapshot: snapshot, authorization: status, alerts: alerts, upcoming: requests,
                             frequency: .off, now: time ?? now, calendar: calendar)
        }
        XCTAssertFalse(line(nil).warning)
        XCTAssertTrue(line([]).warning)
        XCTAssertTrue(line([early]).text.contains("仅有提前提醒"))
        XCTAssertTrue(line([early, day]).text.contains("12:00 已安排提醒"))
        XCTAssertFalse(line([early, day]).warning)
        XCTAssertTrue(line([day], status: .denied).text.contains("通知已关闭"))
        XCTAssertTrue(line([day], status: .notDetermined).text.contains("未授权"))
        XCTAssertTrue(line([day], alerts: .disabled).text.contains("横幅已关闭"))
        XCTAssertTrue(line([day], at: due).text.contains("提醒时间已过"))
        XCTAssertTrue(line([], at: due).text.contains("逾期提醒已关闭"))
        let overdue = UpcomingBillReminder(billID: snapshot.billID, fireDate: date(2026, 12, 16), kind: .overdue)
        XCTAssertTrue(line([overdue], at: due).text.contains("明日 12:00 逾期提醒"))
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
}
