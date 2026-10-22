import XCTest
@testable import CreditCardManager

final class BackupReminderPolicyTests: XCTestCase {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    private func day(_ value: Int) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 10, day: value))!
    }

    private func remind(last: Date?, earliest: Date?, snoozed: Date? = nil, now: Date) -> Bool {
        BackupReminderPolicy.shouldRemind(
            lastBackupAt: last, earliestDataAt: earliest, snoozedUntil: snoozed, now: now, calendar: calendar
        )
    }

    func testNoDataNeverReminds() {
        XCTAssertFalse(remind(last: nil, earliest: nil, now: day(30)))
    }

    func testNeverBackedUpRemindsAfterSevenDaysOfData() {
        XCTAssertFalse(remind(last: nil, earliest: day(1), now: day(7)))
        XCTAssertTrue(remind(last: nil, earliest: day(1), now: day(8)))
    }

    func testBackedUpRemindsAfterThirtyDays() {
        let last = calendar.date(byAdding: .day, value: -29, to: day(30))!
        XCTAssertFalse(remind(last: last, earliest: day(1), now: day(30)))
        XCTAssertTrue(remind(last: calendar.date(byAdding: .day, value: -30, to: day(30))!, earliest: day(1), now: day(30)))
    }

    func testSnoozeSuppressesUntilExpiry() {
        XCTAssertFalse(remind(last: nil, earliest: day(1), snoozed: day(20), now: day(15)))
        XCTAssertTrue(remind(last: nil, earliest: day(1), snoozed: day(20), now: day(21)))
    }

    func testDaysSinceBackup() {
        XCTAssertNil(BackupReminderPolicy.daysSinceBackup(nil, now: day(10), calendar: calendar))
        XCTAssertEqual(BackupReminderPolicy.daysSinceBackup(day(1), now: day(10), calendar: calendar), 9)
    }
}
