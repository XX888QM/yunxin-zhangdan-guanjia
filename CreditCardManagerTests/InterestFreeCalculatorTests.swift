import XCTest
@testable import CreditCardManager

final class InterestFreeCalculatorTests: XCTestCase {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }()

    private func date(_ y: Int, _ m: Int, _ d: Int, hour: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: hour))!
    }

    private func card(
        _ name: String = "卡",
        statement: Int,
        due: DueDayRule
    ) -> InterestFreeCardInput {
        InterestFreeCardInput(id: UUID(), name: name, statementDay: statement, dueRule: due)
    }

    private func result(_ card: InterestFreeCardInput, _ purchase: Date) throws -> InterestFreeResult {
        try XCTUnwrap(InterestFreeCalculator.result(for: card, purchaseDate: purchase, calendar: calendar))
    }

    func testPurchaseBeforeStatementDayUsesSameMonthStatement() throws {
        let r = try result(card(statement: 5, due: .fixedDay(23)), date(2026, 3, 2))
        XCTAssertEqual(r.statementDate, date(2026, 3, 5))
        XCTAssertEqual(r.dueDate, date(2026, 3, 23))
        XCTAssertEqual(r.interestFreeDays, 21)
    }

    func testPurchaseOnStatementDayCountsInThatStatement() throws {
        let r = try result(card(statement: 5, due: .fixedDay(23)), date(2026, 3, 5, hour: 15))
        XCTAssertEqual(r.statementDate, date(2026, 3, 5))
        XCTAssertEqual(r.interestFreeDays, 18)
    }

    func testPurchaseAfterStatementDayGoesToNextStatement() throws {
        let r = try result(card(statement: 5, due: .fixedDay(23)), date(2026, 3, 6))
        XCTAssertEqual(r.statementDate, date(2026, 4, 5))
        XCTAssertEqual(r.dueDate, date(2026, 4, 23))
        XCTAssertEqual(r.interestFreeDays, 48)
    }

    func testFixedDayBeforeStatementDayRollsToNextMonth() throws {
        let r = try result(card(statement: 25, due: .fixedDay(15)), date(2026, 3, 26))
        XCTAssertEqual(r.statementDate, date(2026, 4, 25))
        XCTAssertEqual(r.dueDate, date(2026, 5, 15))
        XCTAssertEqual(r.interestFreeDays, 50)
    }

    func testFixedDayEqualToStatementDayIsStrictlyAfter() {
        XCTAssertEqual(
            InterestFreeCalculator.dueDate(forStatementDate: date(2026, 3, 10), rule: .fixedDay(10), calendar: calendar),
            date(2026, 4, 10)
        )
    }

    func testDaysAfterStatementRule() throws {
        let r = try result(card(statement: 10, due: .daysAfterStatement(20)), date(2026, 3, 1))
        XCTAssertEqual(r.statementDate, date(2026, 3, 10))
        XCTAssertEqual(r.dueDate, date(2026, 3, 30))
        XCTAssertEqual(r.interestFreeDays, 29)
    }

    func testStatementDay31ClampsInFebruary() throws {
        let c = card(statement: 31, due: .daysAfterStatement(20))
        let common = try result(c, date(2026, 2, 10))
        XCTAssertEqual(common.statementDate, date(2026, 2, 28))
        XCTAssertEqual(common.dueDate, date(2026, 3, 20))
        let leap = try result(c, date(2028, 2, 10))
        XCTAssertEqual(leap.statementDate, date(2028, 2, 29))
        XCTAssertEqual(leap.dueDate, date(2028, 3, 20))
    }

    func testPurchaseAfterJan31StatementClampsNextToFebruaryEnd() throws {
        let r = try result(card(statement: 30, due: .fixedDay(10)), date(2026, 1, 31))
        XCTAssertEqual(r.statementDate, date(2026, 2, 28))
        XCTAssertEqual(r.dueDate, date(2026, 3, 10))
        XCTAssertEqual(r.interestFreeDays, 38)
    }

    func testFixedDayClampsToMonthEnd() {
        XCTAssertEqual(
            InterestFreeCalculator.dueDate(forStatementDate: date(2026, 2, 5), rule: .fixedDay(31), calendar: calendar),
            date(2026, 2, 28)
        )
    }

    func testCrossYearDecemberToJanuary() throws {
        let r = try result(card(statement: 20, due: .fixedDay(8)), date(2026, 12, 25))
        XCTAssertEqual(r.statementDate, date(2027, 1, 20))
        XCTAssertEqual(r.dueDate, date(2027, 2, 8))
        XCTAssertEqual(r.interestFreeDays, 45)

        let r2 = try result(card(statement: 25, due: .daysAfterStatement(10)), date(2026, 12, 28))
        XCTAssertEqual(r2.statementDate, date(2027, 1, 25))
        XCTAssertEqual(r2.dueDate, date(2027, 2, 4))
    }

    func testRankedLongestFirstWithNameTieBreak() {
        let cards = [
            card("B", statement: 5, due: .fixedDay(23)),
            card("C", statement: 25, due: .fixedDay(15)),
            card("A", statement: 5, due: .fixedDay(23)),
        ]
        let ranked = InterestFreeCalculator.ranked(cards, purchaseDate: date(2026, 3, 26), calendar: calendar)
        XCTAssertEqual(ranked.map(\.name), ["C", "A", "B"])
        XCTAssertEqual(ranked.map(\.interestFreeDays), [50, 28, 28])
    }

    func testRankedDropsInvalidCards() {
        let cards = [card("好", statement: 5, due: .fixedDay(23)), card("坏", statement: 0, due: .fixedDay(23))]
        let ranked = InterestFreeCalculator.ranked(cards, purchaseDate: date(2026, 3, 1), calendar: calendar)
        XCTAssertEqual(ranked.map(\.name), ["好"])
    }

    func testInvalidInputReturnsNil() {
        let purchase = date(2026, 3, 1)
        let invalid = [
            card(statement: 0, due: .fixedDay(10)),
            card(statement: 32, due: .fixedDay(10)),
            card(statement: 5, due: .fixedDay(0)),
            card(statement: 5, due: .fixedDay(32)),
            card(statement: 5, due: .daysAfterStatement(0)),
            card(statement: 5, due: .daysAfterStatement(61)),
        ]
        for c in invalid {
            XCTAssertNil(InterestFreeCalculator.result(for: c, purchaseDate: purchase, calendar: calendar), "\(c)")
        }
        XCTAssertNil(InterestFreeCalculator.dueDate(forStatementDate: purchase, rule: .daysAfterStatement(61), calendar: calendar))
        XCTAssertNotNil(InterestFreeCalculator.result(for: card(statement: 5, due: .daysAfterStatement(60)), purchaseDate: purchase, calendar: calendar))
    }
}
