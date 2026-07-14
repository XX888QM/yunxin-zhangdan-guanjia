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

    func testDecimalDoesNotUseBinaryFloatingPoint() {
        XCTAssertEqual(
            BillRules.remaining(
                amount: Decimal(string: "0.3")!,
                paid: Decimal(string: "0.1")!
            ),
            Decimal(string: "0.2")!
        )
    }

    func testDefaultDueDateClampsToLeapYearMonthEnd() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let month = calendar.date(from: DateComponents(year: 2028, month: 2, day: 1))!

        XCTAssertEqual(
            calendar.component(
                .day,
                from: BillRules.defaultDueDate(
                    billingMonth: month,
                    statementDay: 20,
                    dueDay: 31,
                    calendar: calendar
                )
            ),
            29
        )
    }
}
