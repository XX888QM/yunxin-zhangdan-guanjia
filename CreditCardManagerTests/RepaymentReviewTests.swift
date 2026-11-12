import XCTest
@testable import CreditCardManager

final class RepaymentReviewTests: XCTestCase {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }()

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12, _ min: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    private func bill(
        due: Date,
        amount: Decimal = 100,
        skipped: Bool = false,
        pending: Bool = false,
        grace: Int = 0,
        payments: [ReviewPaymentInput] = []
    ) -> ReviewBillInput {
        ReviewBillInput(dueDate: due, amount: amount, isSkipped: skipped, amountPending: pending, graceDays: grace, payments: payments)
    }

    private func pay(_ amount: Decimal, _ at: Date?) -> ReviewPaymentInput {
        ReviewPaymentInput(amount: amount, paidAt: at)
    }

    private func review(_ bills: [ReviewBillInput], month: Date? = nil, now: Date? = nil) -> MonthlyReview {
        RepaymentReview.review(month: month ?? date(2026, 3, 15), bills: bills, now: now ?? date(2026, 4, 20), calendar: calendar)
    }

    func testOnTimeOnDueDayEndAndLateByOneDay() {
        let due = date(2026, 3, 10, 0, 0)
        let result = review([
            bill(due: due, payments: [pay(100, date(2026, 3, 10, 23, 59))]),
            bill(due: due, payments: [pay(100, date(2026, 3, 11, 0, 0))])
        ])
        XCTAssertEqual(result.totalCount, 2)
        XCTAssertEqual(result.onTimeCount, 1)
        XCTAssertEqual(result.lateCount, 1)
        XCTAssertEqual(result.openCount, 0)
        XCTAssertEqual(result.unknownCount, 0)
        XCTAssertEqual(result.month, date(2026, 3, 1, 0, 0))
    }

    func testEarlyPaymentIsOnTime() {
        let result = review([bill(due: date(2026, 3, 10), payments: [pay(100, date(2026, 2, 1))])])
        XCTAssertEqual(result.onTimeCount, 1)
    }

    func testGraceDaysExtendDeadline() {
        let due = date(2026, 3, 10)
        let paid = [pay(100, date(2026, 3, 12, 18, 0))]
        XCTAssertEqual(review([bill(due: due, grace: 2, payments: paid)]).onTimeCount, 1)
        XCTAssertEqual(review([bill(due: due, grace: 1, payments: paid)]).lateCount, 1)
    }

    func testPartialThenFullPaymentUsesDateTotalReachedAmount() {
        let due = date(2026, 3, 10)
        let lateFinish = review([bill(due: due, payments: [pay(40, date(2026, 3, 9)), pay(60, date(2026, 3, 11))])])
        XCTAssertEqual(lateFinish.lateCount, 1)
        let onTimeFinish = review([bill(due: due, payments: [pay(40, date(2026, 3, 9)), pay(60, date(2026, 3, 10)), pay(10, date(2026, 3, 20))])])
        XCTAssertEqual(onTimeFinish.onTimeCount, 1)
    }

    func testPaymentOrderDoesNotMatter() {
        let due = date(2026, 3, 10)
        let result = review([bill(due: due, payments: [pay(60, date(2026, 3, 10)), pay(40, date(2026, 3, 8))])])
        XCTAssertEqual(result.onTimeCount, 1)
    }

    func testUnderpaidIsOpenEvenWhenOverdue() {
        let result = review([bill(due: date(2026, 3, 10), payments: [pay(99.99, date(2026, 3, 9))])])
        XCTAssertEqual(result.openCount, 1)
        XCTAssertEqual(result.onTimeCount, 0)
        XCTAssertEqual(result.lateCount, 0)
    }

    func testUnknownPaymentDateIsNeitherOnTimeNorLate() {
        let result = review([bill(due: date(2026, 3, 10), payments: [pay(100, nil)])])
        XCTAssertEqual(result.unknownCount, 1)
        XCTAssertEqual(result.onTimeCount, 0)
        XCTAssertEqual(result.lateCount, 0)
    }

    func testKnownOnTimeWinsEvenWithUnknownExtraPayment() {
        let result = review([bill(due: date(2026, 3, 10), payments: [pay(100, date(2026, 3, 10)), pay(5, nil)])])
        XCTAssertEqual(result.onTimeCount, 1)
    }

    func testKnownLateButUnknownPaymentMayHaveBeenEarlierIsUnknown() {
        let result = review([bill(due: date(2026, 3, 10), payments: [pay(100, date(2026, 3, 20)), pay(5, nil)])])
        XCTAssertEqual(result.unknownCount, 1)
        XCTAssertEqual(result.lateCount, 0)
    }

    func testSkippedBillsAreExcluded() {
        let result = review([bill(due: date(2026, 3, 10), skipped: true), bill(due: date(2026, 3, 11), payments: [pay(100, date(2026, 3, 11))])])
        XCTAssertEqual(result.totalCount, 1)
        XCTAssertEqual(result.onTimeCount, 1)
    }

    func testPendingAmountCountsAsOpen() {
        let result = review([bill(due: date(2026, 3, 10), amount: 0, pending: true)])
        XCTAssertEqual(result.openCount, 1)
        XCTAssertEqual(result.onTimeCount, 0)
    }

    func testZeroAmountBillIsOnTime() {
        let result = review([bill(due: date(2026, 3, 10), amount: 0)])
        XCTAssertEqual(result.onTimeCount, 1)
    }

    func testNoBillsGivesEmptyReview() {
        let result = review([])
        XCTAssertEqual(result, MonthlyReview(month: date(2026, 3, 1, 0, 0), totalCount: 0, onTimeCount: 0, lateCount: 0, openCount: 0, unknownCount: 0))
    }

    func testMonthBoundariesInShanghaiTimeZone() {
        // 上海时区 3 月 31 日 23:59 仍属 3 月，4 月 1 日 00:00 属 4 月。
        let marchEnd = date(2026, 3, 31, 23, 59)
        let aprilStart = date(2026, 4, 1, 0, 0)
        let bills = [
            bill(due: marchEnd, payments: [pay(100, marchEnd)]),
            bill(due: aprilStart, payments: [pay(100, aprilStart)])
        ]
        XCTAssertEqual(review(bills, month: date(2026, 3, 1)).totalCount, 1)
        XCTAssertEqual(review(bills, month: date(2026, 4, 30)).totalCount, 1)
        // 3 月 31 日的 23:59 到期，次日 00:00 还款算迟。
        let late = bill(due: marchEnd, payments: [pay(100, aprilStart)])
        XCTAssertEqual(review([late], month: date(2026, 3, 1)).lateCount, 1)
    }

    // MARK: - 连续无逾期

    func testStreakCountsEndedMonthsAndIgnoresCurrentMonth() {
        let now = date(2026, 4, 20)
        let bills = [
            bill(due: date(2026, 1, 10), payments: [pay(100, date(2026, 1, 10))]),
            bill(due: date(2026, 2, 10), payments: [pay(100, date(2026, 2, 9))]),
            bill(due: date(2026, 3, 10), payments: [pay(100, date(2026, 3, 10))]),
            bill(due: date(2026, 4, 10)) // 当月还没结束，不参与
        ]
        XCTAssertEqual(RepaymentReview.onTimeStreakMonths(bills: bills, now: now, calendar: calendar), 3)
    }

    func testStreakSkipsMonthsWithoutBillsWithoutBreakingOrCounting() {
        let now = date(2026, 5, 20)
        let bills = [
            bill(due: date(2026, 1, 10), payments: [pay(100, date(2026, 1, 10))]),
            // 2、3 月没有账单（3 月只有已跳过的）
            bill(due: date(2026, 3, 10), skipped: true),
            bill(due: date(2026, 4, 10), payments: [pay(100, date(2026, 4, 10))])
        ]
        XCTAssertEqual(RepaymentReview.onTimeStreakMonths(bills: bills, now: now, calendar: calendar), 2)
    }

    func testStreakBrokenByLateBill() {
        let now = date(2026, 4, 20)
        let bills = [
            bill(due: date(2026, 1, 10), payments: [pay(100, date(2026, 1, 10))]),
            bill(due: date(2026, 2, 10), payments: [pay(100, date(2026, 2, 12))]),
            bill(due: date(2026, 3, 10), payments: [pay(100, date(2026, 3, 10))])
        ]
        XCTAssertEqual(RepaymentReview.onTimeStreakMonths(bills: bills, now: now, calendar: calendar), 1)
    }

    func testStreakBrokenByOverdueOpenBill() {
        let now = date(2026, 4, 20)
        let bills = [
            bill(due: date(2026, 2, 10), payments: [pay(100, date(2026, 2, 10))]),
            bill(due: date(2026, 3, 10)) // 至今未还
        ]
        XCTAssertEqual(RepaymentReview.onTimeStreakMonths(bills: bills, now: now, calendar: calendar), 0)
    }

    func testOpenBillStillInsideGraceDoesNotBreakStreak() {
        // 3 月 31 日到期，宽限 5 天 -> 4 月 5 日底线；4 月 2 日时 3 月已结束但尚未逾期。
        let now = date(2026, 4, 2)
        let bills = [bill(due: date(2026, 3, 31), grace: 5)]
        XCTAssertEqual(RepaymentReview.onTimeStreakMonths(bills: bills, now: now, calendar: calendar), 1)
        XCTAssertEqual(RepaymentReview.onTimeStreakMonths(bills: bills, now: date(2026, 4, 6), calendar: calendar), 0)
    }

    func testStreakCountsUnknownOnlyMonthAsClean() {
        let now = date(2026, 4, 20)
        let bills = [
            bill(due: date(2026, 2, 10), payments: [pay(100, nil)]),
            bill(due: date(2026, 3, 10), payments: [pay(100, date(2026, 3, 10))])
        ]
        XCTAssertEqual(RepaymentReview.onTimeStreakMonths(bills: bills, now: now, calendar: calendar), 2)
    }

    func testStreakHonorsMaxMonthsAndEmptyInput() {
        let now = date(2026, 4, 20)
        let bills = (1...12).map { offset -> ReviewBillInput in
            let due = calendar.date(byAdding: .month, value: -offset, to: date(2026, 4, 10))!
            return bill(due: due, payments: [pay(100, due)])
        }
        XCTAssertEqual(RepaymentReview.onTimeStreakMonths(bills: bills, now: now, calendar: calendar), 12)
        XCTAssertEqual(RepaymentReview.onTimeStreakMonths(bills: bills, now: now, calendar: calendar, maxMonths: 5), 5)
        XCTAssertEqual(RepaymentReview.onTimeStreakMonths(bills: bills, now: now, calendar: calendar, maxMonths: 0), 0)
        XCTAssertEqual(RepaymentReview.onTimeStreakMonths(bills: [], now: now, calendar: calendar), 0)
    }
}
