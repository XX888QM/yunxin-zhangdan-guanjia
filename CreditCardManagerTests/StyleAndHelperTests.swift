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
        XCTAssertEqual(BillStatus.unpaid.statusStyle.title, "待还")
        XCTAssertEqual(BillStatus.partial.statusStyle.title, "还了一部分")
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
        XCTAssertEqual(bill(dueIn: 0).statusStyle(now: now, calendar: calendar).title, "今天到期")
        XCTAssertEqual(bill(dueIn: 3).statusStyle(now: now, calendar: calendar).title, "还剩 3 天")
        XCTAssertEqual(bill(dueIn: 4).statusStyle(now: now, calendar: calendar).title, "待还")
        XCTAssertEqual(bill(dueIn: -1).statusStyle(now: now, calendar: calendar).title, "已逾期")
        XCTAssertEqual(
            bill(dueIn: 10, amount: 3280, paid: 1000).statusStyle(now: now, calendar: calendar).title,
            "还差 ¥2,280"
        )
        XCTAssertEqual(
            bill(dueIn: -3, amount: 6500, paid: 2000).statusStyle(now: now, calendar: calendar).title,
            "已逾期 · 还差 ¥4,500",
            "逾期但还过一部分：要说出还差多少，和「还清这期」按钮金额对得上"
        )
        let skipped = bill(dueIn: 5)
        skipped.isSkipped = true
        XCTAssertEqual(skipped.statusStyle(now: now, calendar: calendar).title, "已跳过")

        let reminder = bill(dueIn: -2, amount: 0, category: .reminder)
        XCTAssertEqual(reminder.statusStyle(now: now, calendar: calendar).title, "已逾期")
        reminder.completedAt = now
        XCTAssertEqual(reminder.statusStyle(now: now, calendar: calendar).title, "已办")
    }
}
