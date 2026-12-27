import XCTest
@testable import CreditCardManager

final class BillRulesTests: XCTestCase {
    func testModelsKeepSuppliedIdentifiersAndDefaults() {
        let cardID = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!
        let billID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
        let dueDate = Date(timeIntervalSince1970: 0)
        let card = CreditCard(
            id: cardID,
            bankName: "云鑫银行",
            nickname: "日常卡",
            statementDay: 20,
            dueDay: 8
        )
        let bill = Bill(
            id: billID,
            billingMonth: dueDate,
            amount: 100,
            dueDate: dueDate,
            card: card
        )

        XCTAssertEqual(card.id, cardID)
        XCTAssertEqual(card.colorName, "blue")
        XCTAssertEqual(bill.id, billID)
        XCTAssertEqual(bill.paidAmount, 0)
        XCTAssertTrue(bill.card === card)
    }

    func testStatusPriorityAndDueDayBoundary() {
        let calendar = Calendar(identifier: .gregorian)
        let due = calendar.date(from: DateComponents(year: 2026, month: 7, day: 13))!

        XCTAssertEqual(
            BillRules.status(amount: 100, paid: 100, dueDate: due, now: due, calendar: calendar),
            .paid
        )
        XCTAssertEqual(
            BillRules.status(amount: 100, paid: 20, dueDate: due, now: due, calendar: calendar),
            .partial
        )

        let tomorrow = calendar.date(byAdding: .day, value: 1, to: due)!
        XCTAssertEqual(
            BillRules.status(amount: 100, paid: 20, dueDate: due, now: tomorrow, calendar: calendar),
            .overdue
        )
    }

    func testHistorySortPriorityKeepsCurrentWorkAheadOfFutureAndFinishedBills() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = calendar.date(from: DateComponents(year: 2026, month: 7, day: 20))!
        let yesterday = calendar.date(byAdding: .day, value: -1, to: now)!
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: now)!

        XCTAssertEqual(BillRules.historySortPriority(
            amount: 100, paid: 0, dueDate: yesterday, amountPending: false, skipped: false,
            now: now, calendar: calendar
        ), 0)
        XCTAssertEqual(BillRules.historySortPriority(
            amount: 0, paid: 0, dueDate: now, amountPending: true, skipped: false,
            now: now, calendar: calendar
        ), 0)
        XCTAssertEqual(BillRules.historySortPriority(
            amount: 100, paid: 0, dueDate: tomorrow, amountPending: false, skipped: false,
            now: now, calendar: calendar
        ), 1)
        XCTAssertEqual(BillRules.historySortPriority(
            amount: 100, paid: 100, dueDate: yesterday, amountPending: false, skipped: false,
            now: now, calendar: calendar
        ), 2)
        XCTAssertEqual(BillRules.historySortPriority(
            amount: 100, paid: 0, dueDate: tomorrow, amountPending: false, skipped: true,
            now: now, calendar: calendar
        ), 2)
    }

    func testDecimalDoesNotUseBinaryFloatingPoint() {
        XCTAssertEqual(
            BillRules.remaining(
                amount: Decimal(string: "0.3")!,
                paid: Decimal(string: "0.1")!
            ),
            Decimal(string: "0.2")!
        )
    }

    func testNewAmountsRequireCentPrecisionWhileLegacyAmountsRemainEditable() throws {
        let legacy = Decimal(string: "1.005")!
        XCTAssertFalse(BillInputRules.isAllowedNewAmount(legacy))
        XCTAssertTrue(BillInputRules.isAllowedAmount(legacy))
        XCTAssertEqual(BillInputRules.displayFractionDigits(for: legacy), 3)

        XCTAssertThrowsError(try BillDraft(
            amountText: "1.005",
            paidAmountText: "0",
            dueDate: Date(),
            billingMonth: Date(),
            note: ""
        ).validated(card: nil))

        XCTAssertNoThrow(try BillDraft(
            amountText: "1.005",
            paidAmountText: "0",
            dueDate: Date(),
            billingMonth: Date(),
            note: "",
            legacyAmount: legacy
        ).validated(card: nil))
    }

    func testStatementDateIsInverseOfDefaultDueDateWhenDueCrossesMonth() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let billing = calendar.date(from: DateComponents(year: 2026, month: 7, day: 1))!
        let due = try! XCTUnwrap(BillRules.defaultDueDate(
            billingMonth: billing,
            statementDay: 20,
            dueDay: 8,
            calendar: calendar
        ))
        let statement = try! XCTUnwrap(BillRules.statementDate(forDueDate: due, statementDay: 20, calendar: calendar))
        XCTAssertEqual(calendar.component(.month, from: statement), 7)
        XCTAssertEqual(calendar.component(.day, from: statement), 20)
        XCTAssertEqual(calendar.component(.month, from: due), 8)
        XCTAssertEqual(calendar.component(.day, from: due), 8)
    }

    func testStatementDateStaysInSameMonthWhenDueDayIsLater() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let due = calendar.date(from: DateComponents(year: 2026, month: 7, day: 25))!
        let statement = try! XCTUnwrap(BillRules.statementDate(forDueDate: due, statementDay: 10, calendar: calendar))
        XCTAssertEqual(calendar.component(.month, from: statement), 7)
        XCTAssertEqual(calendar.component(.day, from: statement), 10)
    }

    func testStatementDateUsesNominalDayOnlyWhenClampedAtMonthEnd() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        for (year, day) in [(2027, 28), (2028, 29)] {
            let due = try XCTUnwrap(calendar.date(from: DateComponents(year: year, month: 2, day: day)))
            let prior = try XCTUnwrap(calendar.date(from: DateComponents(year: year, month: 1, day: 30)))
            XCTAssertEqual(BillRules.statementDate(forDueDate: due, statementDay: 30, scheduledDay: 31, calendar: calendar), due)
            XCTAssertEqual(BillRules.statementDate(forDueDate: due, statementDay: 30, scheduledDay: 30, calendar: calendar), prior)
            XCTAssertEqual(BillRules.statementDate(forDueDate: due.addingTimeInterval(-86400), statementDay: 30, scheduledDay: 31, calendar: calendar), prior)
        }
    }

    func testFutureDueDaysShareSlotsAcrossFrequenciesBeforeRepeatReminders() {
        let weekly = (0..<5).map { _ in UUID() }
        let monthly = (0..<4).map { _ in UUID() }
        func day(_ value: Int) -> Date { Date(timeIntervalSinceReferenceDate: TimeInterval(value * 86_400)) }
        func reminder(_ bill: UUID, _ value: Int, _ kind: ReminderKind = .preDue, _ suffix: String = "day.0") -> ReminderPlan {
            ReminderPlan(billID: bill, kind: kind, identifier: "\(bill).\(suffix)", fireDate: day(value), title: "", body: "")
        }
        let currentReminders = [
            reminder(monthly[0], 5, .fillAmount, "fill.0"), reminder(monthly[0], 6, .fillAmount, "fill.1"),
            reminder(monthly[0], 17, .preDue, "day.3"), reminder(monthly[0], 21, .overdue, "od1.1"),
            reminder(monthly[0], 22, .overdue, "od1.2")
        ]
        var plans = weekly.indices.map { reminder(weekly[$0], 2 + 7 * $0) }
        plans += monthly.indices.map { reminder(monthly[$0], 20 + 30 * $0) }
        plans += currentReminders
        func select(_ candidates: [ReminderPlan], limit: Int) -> [ReminderPlan] {
            NotificationPlanAllocator.select(
                plans: candidates, limit: limit, nearTermCutoff: day(8),
                deferredBillIDs: Set(weekly.dropFirst() + monthly.dropFirst()),
                nextBillIDs: [weekly[1], monthly[1]],
                futureDueRanks: [weekly[2]: 2, weekly[3]: 3, weekly[4]: 4, monthly[2]: 2, monthly[3]: 3],
                nextPeriodCutoff: day(93)
            )
        }
        let selected = select(plans, limit: 9)
        XCTAssertEqual(Set(selected.filter(\.isDueDay).map(\.billID)), Set(weekly.prefix(3) + monthly.prefix(3)))
        XCTAssertEqual(selected.filter { !$0.isDueDay }.map(\.identifier).sorted(),
                       [currentReminders[0], currentReminders[2], currentReminders[3]].map(\.identifier).sorted())
        for limit in 0...plans.count {
            let picked = select(plans, limit: limit)
            XCTAssertEqual(picked.count, limit)
            XCTAssertEqual(Set(picked.map(\.identifier)).count, limit)
            XCTAssertEqual(picked, select(plans.reversed(), limit: limit))
        }
    }

    func testFarAnnualOverdueDoesNotDisplaceMonthlyDueDays() {
        let monthly = (0..<4).map { _ in UUID() }
        let annual = UUID()
        func day(_ index: Int) -> Date { Date(timeIntervalSinceReferenceDate: TimeInterval(index * 86_400)) }
        func reminder(_ id: UUID, _ index: Int, _ suffix: String = "day.0", _ kind: ReminderKind = .preDue) -> ReminderPlan {
            ReminderPlan(billID: id, kind: kind, identifier: "\(id).\(suffix)", fireDate: day(index), title: "", body: "")
        }
        var plans = monthly.indices.map { reminder(monthly[$0], 20 + 30 * $0) }
        plans += [
            reminder(monthly[0], 5, "fill.0", .fillAmount), reminder(monthly[0], 17, "day.3"),
            reminder(monthly[0], 21, "od1.1", .overdue), reminder(annual, 250),
            reminder(annual, 247, "day.3"), reminder(annual, 251, "od1.1", .overdue)
        ]
        let selected = NotificationPlanAllocator.select(
            plans: plans, limit: 9, nearTermCutoff: day(8), deferredBillIDs: Set(monthly.dropFirst()),
            nextBillIDs: [monthly[1]], futureDueRanks: [monthly[2]: 2, monthly[3]: 3], nextPeriodCutoff: day(93)
        )
        XCTAssertEqual(Set(selected.map(\.identifier)), Set(plans.dropLast().map(\.identifier)))
    }

    func testNextSevenDaysOutstandingIncludesTodayAndExcludesPending() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        func day(_ value: Int) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 7, day: value))!
        }
        let now = day(20)
        let total = BillRules.nextSevenDaysOutstanding(
            snapshots: [
                DashboardBillSnapshot(amount: 100, paid: 0, dueDate: day(20), amountPending: false, skipped: false),
                DashboardBillSnapshot(amount: 200, paid: 0, dueDate: day(27), amountPending: false, skipped: false),
                DashboardBillSnapshot(amount: 300, paid: 0, dueDate: day(28), amountPending: false, skipped: false),
                DashboardBillSnapshot(amount: 999, paid: 0, dueDate: day(22), amountPending: true, skipped: false),
                DashboardBillSnapshot(amount: 50, paid: 0, dueDate: day(19), amountPending: false, skipped: false)
            ],
            now: now,
            calendar: calendar
        )
        XCTAssertEqual(total, 300) // 20号100 + 27号200；28号超7天；待补不计；19号已过
    }

    func testDefaultDueDateClampsToLeapYearMonthEnd() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let month = calendar.date(from: DateComponents(year: 2028, month: 2, day: 1))!

        XCTAssertEqual(
            calendar.component(
                .day,
                from: try! XCTUnwrap(BillRules.defaultDueDate(
                    billingMonth: month,
                    statementDay: 20,
                    dueDay: 31,
                    calendar: calendar
                ))
            ),
            29
        )
    }

    func testPendingAmountStatusWinsBeforeZeroAmountPaidState() {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(
            BillRules.status(
                amount: 0,
                paid: 0,
                dueDate: date,
                now: date,
                calendar: .current,
                amountPending: true
            ),
            .pendingAmount
        )
    }

    func testMonthlyRecurrenceKeepsAnchorDayAndClampsShortMonths() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let rule = RecurrenceRule(
            startDate: calendar.date(from: DateComponents(year: 2026, month: 1, day: 31))!,
            unit: .month,
            interval: 1
        )
        let dates = RecurrenceCalculator.occurrences(
            rule: rule,
            onOrAfter: rule.startDate,
            through: calendar.date(from: DateComponents(year: 2026, month: 4, day: 30))!,
            limit: 10,
            calendar: calendar
        )
        XCTAssertEqual(dates.map { calendar.dateComponents([.year, .month, .day], from: $0) }, [
            DateComponents(year: 2026, month: 1, day: 31),
            DateComponents(year: 2026, month: 2, day: 28),
            DateComponents(year: 2026, month: 3, day: 31),
            DateComponents(year: 2026, month: 4, day: 30)
        ])
    }

    func testYearlyLeapDayClampsThenReturnsToLeapDay() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let start = calendar.date(from: DateComponents(year: 2028, month: 2, day: 29))!
        let rule = RecurrenceRule(startDate: start, unit: .year, interval: 1)
        let dates = RecurrenceCalculator.occurrences(
            rule: rule,
            onOrAfter: start,
            through: calendar.date(from: DateComponents(year: 2032, month: 2, day: 29))!,
            limit: 10,
            calendar: calendar
        )
        XCTAssertEqual(dates.map { calendar.component(.day, from: $0) }, [29, 28, 28, 28, 29])
    }

    func testYearlyRecurrenceAdvancesCalendarYearInHebrewLeapYear() {
        var calendar = Calendar(identifier: .hebrew)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let start = calendar.date(from: DateComponents(year: 5784, month: 1, day: 1))!
        let end = calendar.date(from: DateComponents(year: 5786, month: 1, day: 1))!
        let dates = RecurrenceCalculator.occurrences(
            rule: RecurrenceRule(startDate: start, unit: .year, interval: 1),
            onOrAfter: start,
            through: end,
            limit: 10,
            calendar: calendar
        )

        XCTAssertEqual(dates.map { calendar.dateComponents([.year, .month, .day], from: $0) }, [
            DateComponents(year: 5784, month: 1, day: 1),
            DateComponents(year: 5785, month: 1, day: 1),
            DateComponents(year: 5786, month: 1, day: 1)
        ])
    }

    func testYearlyRecurrenceUsesNativeHebrewLeapMonthTransition() {
        var calendar = Calendar(identifier: .hebrew)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let start = calendar.date(from: DateComponents(year: 5784, month: 6, day: 15))!
        let expected = calendar.date(byAdding: .year, value: 1, to: start)!

        XCTAssertEqual(
            calendar.dateComponents([.year, .month, .day], from: expected),
            DateComponents(year: 5785, month: 7, day: 15)
        )
        XCTAssertEqual(
            RecurrenceCalculator.occurrences(
                rule: RecurrenceRule(startDate: start, unit: .year, interval: 1),
                onOrAfter: start,
                through: expected,
                limit: 2,
                calendar: calendar
            ),
            [start, expected]
        )
    }

    func testNextOccurrenceSkipsDatesBeforeLowerBound() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let start = calendar.date(from: DateComponents(year: 2026, month: 1, day: 31))!
        let lowerBound = calendar.date(from: DateComponents(year: 2026, month: 3, day: 1))!

        XCTAssertEqual(
            RecurrenceCalculator.nextOccurrence(
                rule: RecurrenceRule(startDate: start, unit: .month, interval: 1),
                onOrAfter: lowerBound,
                calendar: calendar
            ),
            calendar.date(from: DateComponents(year: 2026, month: 3, day: 31))
        )
    }

    func testEveryTwoWeeksAndOneTimeRules() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let start = calendar.date(from: DateComponents(year: 2026, month: 7, day: 14))!
        let end = calendar.date(from: DateComponents(year: 2026, month: 8, day: 31))!
        XCTAssertEqual(
            RecurrenceCalculator.occurrences(
                rule: RecurrenceRule(startDate: start, unit: .week, interval: 2),
                onOrAfter: start,
                through: end,
                limit: 10,
                calendar: calendar
            ).count,
            4
        )
        XCTAssertEqual(
            RecurrenceCalculator.occurrences(
                rule: RecurrenceRule(startDate: start, unit: .none, interval: 1),
                onOrAfter: start,
                through: end,
                limit: 10,
                calendar: calendar
            ),
            [start]
        )
    }

    func testMonthlyTotalsSumsDuePaidOutstandingAndCountsPending() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "GMT")!
        func day(_ value: Int) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 7, day: value))!
        }
        let totals = BillRules.monthlyTotals(
            snapshots: [
                BillStatisticsSnapshot(amount: 1000, paid: 400, dueDate: day(18), amountPending: false, skipped: false),
                BillStatisticsSnapshot(amount: 6500, paid: 6500, dueDate: day(22), amountPending: false, skipped: false),
                BillStatisticsSnapshot(amount: 0, paid: 0, dueDate: day(25), amountPending: true, skipped: false),
                BillStatisticsSnapshot(amount: 999, paid: 0, dueDate: day(19), amountPending: false, skipped: true)
            ],
            monthContaining: day(1),
            now: day(20),
            calendar: calendar
        )
        XCTAssertEqual(totals.due, 7500)
        XCTAssertEqual(totals.paid, 6900)
        XCTAssertEqual(totals.outstanding, 600)
        XCTAssertEqual(totals.overdue, 600)
        XCTAssertEqual(totals.pendingAmountCount, 1)
    }
}
