import SwiftData
import UserNotifications
import XCTest
@testable import CreditCardManager

@MainActor
final class BillPlanDeletionTests: XCTestCase {
    func testDeletingPlanSavesFirstThenClearsItsRemindersAndOrphanCard() async throws {
        let fixture = try await makeFixture()
        let task = try BillPlanDeletion.delete(
            fixture.plan,
            modelContext: fixture.context,
            notificationScheduler: fixture.scheduler
        )
        await task.value

        XCTAssertEqual(try fixture.context.fetchCount(FetchDescriptor<BillPlan>()), 0)
        XCTAssertEqual(try fixture.context.fetchCount(FetchDescriptor<Bill>()), 0)
        XCTAssertEqual(try fixture.context.fetchCount(FetchDescriptor<CreditCard>()), 0)
        let pending = await fixture.center.pendingRequests()
        XCTAssertFalse(pending.contains { $0.identifier.contains(fixture.billID.uuidString) })
    }

    func testFailedSaveRollsBackAndKeepsReminders() async throws {
        let fixture = try await makeFixture()
        XCTAssertThrowsError(try BillPlanDeletion.delete(
            fixture.plan,
            modelContext: fixture.context,
            notificationScheduler: fixture.scheduler,
            save: { throw CocoaError(.fileWriteUnknown) }
        ))

        XCTAssertEqual(try fixture.context.fetchCount(FetchDescriptor<BillPlan>()), 1)
        XCTAssertEqual(try fixture.context.fetchCount(FetchDescriptor<Bill>()), 1)
        XCTAssertEqual(try fixture.context.fetchCount(FetchDescriptor<CreditCard>()), 1)
        let pending = await fixture.center.pendingRequests()
        XCTAssertTrue(pending.contains { $0.identifier.contains(fixture.billID.uuidString) })
    }

    func testCardStillUsedByAnotherPlanIsKept() async throws {
        let fixture = try await makeFixture()
        let card = try XCTUnwrap(fixture.plan.card)
        let other = BillPlan(
            title: "同卡另一笔",
            kind: .creditCard,
            category: .creditCard,
            amountMode: .fixed,
            fixedAmount: 50,
            startDate: Date(),
            recurrenceUnit: .month,
            recurrenceInterval: 1,
            card: card
        )
        fixture.context.insert(other)
        try fixture.context.save()

        let task = try BillPlanDeletion.delete(
            fixture.plan,
            modelContext: fixture.context,
            notificationScheduler: fixture.scheduler
        )
        await task.value

        XCTAssertEqual(try fixture.context.fetchCount(FetchDescriptor<BillPlan>()), 1)
        XCTAssertEqual(try fixture.context.fetchCount(FetchDescriptor<CreditCard>()), 1, "别的账单还在用的卡不能删")
    }

    private struct Fixture {
        let container: ModelContainer
        let context: ModelContext
        let plan: BillPlan
        let billID: UUID
        let center: UITestNotificationCenterClient
        let scheduler: NotificationScheduler
    }

    private func makeFixture() async throws -> Fixture {
        let container = try ModelContainer(
            for: CreditCard.self,
            Bill.self,
            BillPlan.self,
            PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let card = CreditCard(bankName: "云鑫银行", nickname: "删除计划卡", statementDay: 20, dueDay: 8)
        let plan = BillPlan(
            title: "删除计划卡",
            kind: .creditCard,
            category: .creditCard,
            amountMode: .fixed,
            fixedAmount: 100,
            startDate: Date(),
            recurrenceUnit: .month,
            recurrenceInterval: 1,
            card: card
        )
        let bill = Bill(
            billingMonth: Date(),
            amount: 100,
            dueDate: Calendar.current.date(byAdding: .day, value: 20, to: Date())!,
            occurrenceIndex: 0,
            occurrenceKey: Bill.occurrenceKey(planID: plan.id, index: 0),
            plan: plan,
            card: card
        )
        context.insert(card)
        context.insert(plan)
        context.insert(bill)
        try context.save()

        // 预置一条该账单的待发提醒，验证删除成功才清、失败不清。
        let center = UITestNotificationCenterClient(status: .authorized)
        try await center.add(UNNotificationRequest(
            identifier: "ccm.bill.\(bill.id.uuidString).day.0",
            content: UNMutableNotificationContent(),
            trigger: nil
        ))
        let scheduler = NotificationScheduler(center: center)
        return Fixture(
            container: container,
            context: context,
            plan: plan,
            billID: bill.id,
            center: center,
            scheduler: scheduler
        )
    }
}

/// 账单详情期数分三组：预排的未来期不能挤进「待还」。
@MainActor
final class BillPlanPeriodGroupTests: XCTestCase {
    private let calendar = Calendar(identifier: .gregorian)
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func bill(_ days: Int, paid: Decimal = 0, skipped: Bool = false, index: Int) -> Bill {
        Bill(
            billingMonth: now,
            amount: 100,
            paidAmount: paid,
            dueDate: calendar.date(byAdding: .day, value: days, to: now)!,
            isSkipped: skipped,
            occurrenceIndex: index,
            card: nil
        )
    }

    func testOverdueAndTodayAreDueFutureIsLaterClosedNewestFirst() {
        let paid = bill(-10, paid: 100, index: 1)
        let overdue = bill(-5, index: 2)
        let today = bill(0, index: 3)
        let soon = bill(3, index: 4)
        let far = bill(33, index: 5)
        let skipped = bill(-40, skipped: true, index: 0)
        let groups = BillPlanDetailView.periodGroups(
            [far, skipped, today, paid, soon, overdue],
            now: now,
            calendar: calendar
        )
        XCTAssertEqual(groups.due.map(\.occurrenceIndex), [2, 3])
        XCTAssertEqual(groups.later.map(\.occurrenceIndex), [4, 5])
        XCTAssertEqual(groups.done.map(\.occurrenceIndex), [1, 0])
    }

    func testEarliestFuturePeriodIsDueWhenNothingIsOverdue() {
        let next = bill(12, index: 0)
        let after = bill(42, index: 1)
        let groups = BillPlanDetailView.periodGroups([after, next], now: now, calendar: calendar)
        XCTAssertEqual(groups.due.map(\.occurrenceIndex), [0], "最早一期没还完就算待还，主按钮有得点")
        XCTAssertEqual(groups.later.map(\.occurrenceIndex), [1])
        XCTAssertTrue(groups.done.isEmpty)
    }
}
