import SwiftData
import XCTest
@testable import CreditCardManager

final class OccurrenceTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    @MainActor
    func testMonthlyPlanGeneratesEveryOverdueOccurrence() throws {
        let (container, plan) = try makePlan(start: date(2026, 1, 10))
        let context = container.mainContext
        try BillPlanCoordinator(
            modelContext: context,
            calendar: calendar,
            now: { self.date(2026, 3, 20) }
        ).reconcile()

        let bills = try bills(for: plan, in: context)
        XCTAssertEqual(bills.map(\.occurrenceIndex), [0, 1, 2, 3])
        XCTAssertEqual(bills.map { day($0.scheduledDueDate) }, [
            "2026-01-10", "2026-02-10", "2026-03-10", "2026-04-10"
        ])
        XCTAssertEqual(
            bills.filter { $0.scheduledDueDate < self.date(2026, 3, 20) }.count,
            3
        )
    }

    @MainActor
    func testReconcileIsIdempotent() throws {
        let (container, plan) = try makePlan(start: date(2026, 1, 10))
        let context = container.mainContext
        let coordinator = BillPlanCoordinator(
            modelContext: context,
            calendar: calendar,
            now: { self.date(2026, 3, 20) }
        )

        try coordinator.reconcile()
        try coordinator.reconcile()
        try coordinator.reconcile()

        let bills = try bills(for: plan, in: context)
        XCTAssertEqual(bills.count, 4)
        XCTAssertEqual(Set(bills.map(\.occurrenceKey)).count, 4)
    }

    @MainActor
    func testPaidPastOccurrenceDoesNotBlockLaterOccurrences() throws {
        let (container, plan) = try makePlan(start: date(2026, 1, 10))
        let context = container.mainContext
        var today = date(2026, 1, 20)
        let coordinator = BillPlanCoordinator(
            modelContext: context,
            calendar: calendar,
            now: { today }
        )
        try coordinator.reconcile()
        let january = try XCTUnwrap(try bills(for: plan, in: context).first)
        january.paidAmount = january.amount
        try context.save()

        today = date(2026, 3, 20)
        try coordinator.reconcile()

        XCTAssertEqual(try bills(for: plan, in: context).map(\.occurrenceIndex), [0, 1, 2, 3])
    }

    @MainActor
    func testPartialPastOccurrenceDoesNotBlockLaterOccurrences() throws {
        let (container, plan) = try makePlan(start: date(2026, 1, 10))
        let context = container.mainContext
        var today = date(2026, 1, 20)
        let coordinator = BillPlanCoordinator(
            modelContext: context,
            calendar: calendar,
            now: { today }
        )
        try coordinator.reconcile()
        let january = try XCTUnwrap(try bills(for: plan, in: context).first)
        january.paidAmount = 1_000
        try context.save()

        today = date(2026, 3, 20)
        try coordinator.reconcile()

        XCTAssertEqual(try bills(for: plan, in: context).map(\.occurrenceIndex), [0, 1, 2, 3])
    }

    @MainActor
    func testPlanEditKeepsHistoricalAndOverdueOccurrences() throws {
        let today = date(2026, 3, 20)
        let (container, plan) = try makePlan(start: date(2026, 1, 10))
        let context = container.mainContext
        let coordinator = BillPlanCoordinator(
            modelContext: context,
            calendar: calendar,
            now: { today }
        )
        try coordinator.reconcile()
        let original = try bills(for: plan, in: context)
        let historicalIDs = Set(original.filter {
            self.calendar.startOfDay(for: $0.scheduledDueDate) <= today
        }.map(\.id))
        original.first { $0.occurrenceIndex == 0 }?.paidAmount = 6_500
        original.first { $0.occurrenceIndex == 1 }?.paidAmount = 1_000

        plan.startDate = date(2026, 1, 15)
        plan.recurrenceInterval = 2
        try coordinator.replaceFutureInstances(for: plan, from: today)

        let after = try bills(for: plan, in: context)
        XCTAssertTrue(historicalIDs.isSubset(of: Set(after.map(\.id))))
        XCTAssertEqual(after.first { $0.id == original[0].id }?.paidAmount, 6_500)
        XCTAssertEqual(after.first { $0.id == original[1].id }?.paidAmount, 1_000)
    }

    @MainActor
    func testPlanEditReplacesOnlyCleanFutureOccurrences() throws {
        let today = date(2026, 3, 20)
        let (container, plan) = try makePlan(start: date(2026, 1, 10))
        let context = container.mainContext
        let coordinator = BillPlanCoordinator(
            modelContext: context,
            calendar: calendar,
            now: { today }
        )
        try coordinator.reconcile()
        let cleanFuture = try XCTUnwrap(
            try bills(for: plan, in: context).first { $0.occurrenceIndex == 3 }
        )
        let cleanFutureID = cleanFuture.id
        let protectedDate = date(2026, 5, 10)
        let protected = Bill.makeOccurrence(
            plan: plan,
            occurrence: RecurrenceOccurrence(index: 4, scheduledDate: protectedDate),
            calendar: calendar,
            now: today
        )
        protected.isEdited = true
        context.insert(protected)
        try context.save()
        let protectedID = protected.id

        plan.startDate = date(2026, 1, 15)
        try coordinator.replaceFutureInstances(for: plan, from: today)

        let after = try bills(for: plan, in: context)
        XCTAssertFalse(after.contains { $0.id == cleanFutureID })
        XCTAssertTrue(after.contains { $0.id == protectedID })
        XCTAssertTrue(after.contains {
            !$0.isEdited
                && self.calendar.startOfDay(for: $0.scheduledDueDate) > today
                && $0.scheduledDueDate != protectedDate
        })
    }

    @MainActor
    func testOccurrenceKeyRemainsStableWhenDueDateIsEdited() throws {
        let today = date(2026, 3, 20)
        let (container, plan) = try makePlan(start: date(2026, 1, 10))
        let context = container.mainContext
        let coordinator = BillPlanCoordinator(
            modelContext: context,
            calendar: calendar,
            now: { today }
        )
        try coordinator.reconcile()
        let bill = try XCTUnwrap(try bills(for: plan, in: context).first { $0.occurrenceIndex == 2 })
        let key = bill.occurrenceKey
        let scheduled = bill.scheduledDueDate
        bill.dueDate = date(2026, 3, 25)
        bill.isEdited = true
        try context.save()

        try coordinator.reconcile()

        XCTAssertEqual(bill.occurrenceKey, key)
        XCTAssertEqual(bill.scheduledDueDate, scheduled)
        XCTAssertEqual(try bills(for: plan, in: context).filter { $0.occurrenceKey == key }.count, 1)
    }

    @MainActor
    func testMonthlyThirtyFirstClampsWithoutDuplicateIndexes() throws {
        let (container, plan) = try makePlan(start: date(2026, 1, 31))
        let context = container.mainContext
        try BillPlanCoordinator(
            modelContext: context,
            calendar: calendar,
            now: { self.date(2026, 3, 31) }
        ).reconcile()

        let bills = try bills(for: plan, in: context)
        XCTAssertEqual(bills.map(\.occurrenceIndex), [0, 1, 2, 3])
        XCTAssertEqual(bills.map { day($0.scheduledDueDate) }, [
            "2026-01-31", "2026-02-28", "2026-03-31", "2026-04-30"
        ])
        XCTAssertEqual(Set(bills.map(\.occurrenceIndex)).count, 4)
    }

    @MainActor
    func testOneTimePlanCreatesExactlyOneOccurrence() throws {
        let (container, plan) = try makePlan(
            start: date(2026, 1, 10),
            recurrence: .none
        )
        let context = container.mainContext
        let coordinator = BillPlanCoordinator(
            modelContext: context,
            calendar: calendar,
            now: { self.date(2026, 3, 20) }
        )
        try coordinator.reconcile()
        try coordinator.reconcile()

        let bills = try bills(for: plan, in: context)
        XCTAssertEqual(bills.count, 1)
        XCTAssertEqual(bills.first?.occurrenceIndex, 0)
    }

    @MainActor
    func testInstallNewPlanRejectsMoreThan2000DerivedOccurrencesWithoutSavingBills() throws {
        let (container, plan) = try makePlan(
            start: date(2020, 1, 1),
            recurrence: .day
        )
        let context = container.mainContext

        XCTAssertThrowsError(try BillPlanCoordinator(
            modelContext: context,
            calendar: calendar,
            now: { self.date(2025, 6, 22) }
        ).installNewPlan(plan, asOf: date(2025, 6, 22)))
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Bill>()), 0)
    }

    @MainActor
    func testReconcileRejectsAggregateDerivedOccurrenceLimitBeforeInsertingAnyBills() throws {
        let container = try ModelContainer(
            for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        for index in 0..<3 {
            context.insert(BillPlan(
                title: "日计划\(index)",
                kind: .life,
                category: .custom,
                amountMode: .fixed,
                fixedAmount: 1,
                startDate: date(2022, 1, 1),
                recurrenceUnit: .day,
                recurrenceInterval: 1
            ))
        }
        try context.save()

        XCTAssertThrowsError(try BillPlanCoordinator(
            modelContext: context,
            calendar: calendar,
            now: { self.date(2026, 9, 4) }
        ).reconcile())
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Bill>()), 0)
    }

    @MainActor
    func testEditingOneTimePlanFromFutureToTodayKeepsOneOccurrence() throws {
        let today = date(2026, 7, 23)
        let (container, plan) = try makePlan(start: date(2026, 8, 1), recurrence: .none)
        let context = container.mainContext
        let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { today })
        try coordinator.reconcile()
        XCTAssertEqual(try bills(for: plan, in: context).count, 1)

        plan.startDate = today
        try coordinator.replaceFutureInstances(for: plan, from: today)

        let after = try bills(for: plan, in: context)
        XCTAssertEqual(after.count, 1)
        XCTAssertEqual(after.first.map { day($0.scheduledDueDate) }, "2026-07-23")

        // 重复 reconcile 不生成第二个账期
        try coordinator.reconcile()
        XCTAssertEqual(try bills(for: plan, in: context).count, 1)
    }

    @MainActor
    func testEditingOneTimePlanFromFutureToPastKeepsOneOccurrence() throws {
        let today = date(2026, 7, 23)
        let (container, plan) = try makePlan(start: date(2026, 8, 1), recurrence: .none)
        let context = container.mainContext
        let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { today })
        try coordinator.reconcile()

        plan.startDate = date(2026, 6, 1)
        try coordinator.replaceFutureInstances(for: plan, from: today)

        let after = try bills(for: plan, in: context)
        XCTAssertEqual(after.count, 1)
        XCTAssertEqual(after.first.map { day($0.scheduledDueDate) }, "2026-06-01")

        try coordinator.reconcile()
        XCTAssertEqual(try bills(for: plan, in: context).count, 1)
    }

    @MainActor
    func testEditingOneTimePlanNeverLeavesPlanWithoutBill() throws {
        let today = date(2026, 7, 23)
        let (container, plan) = try makePlan(start: date(2026, 8, 1), recurrence: .none)
        let context = container.mainContext
        let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { today })
        try coordinator.reconcile()

        // 未来 → 今天 → 过去 → 未来，任何一步后都恰好一个账期
        for newStart in [today, date(2026, 6, 1), date(2026, 9, 1)] {
            plan.startDate = newStart
            try coordinator.replaceFutureInstances(for: plan, from: today)
            XCTAssertEqual(try bills(for: plan, in: context).count, 1, "编辑到 \(day(newStart)) 后应恰好一个账期")
            try coordinator.reconcile()
            XCTAssertEqual(try bills(for: plan, in: context).count, 1)
        }
    }

    @MainActor
    func testPlanEditPreservesSkippedOccurrence() throws {
        let today = date(2026, 3, 20)
        let (container, plan) = try makePlan(start: date(2026, 1, 10))
        let context = container.mainContext
        let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { today })
        try coordinator.reconcile()
        let future = try XCTUnwrap(try bills(for: plan, in: context).first { $0.occurrenceIndex == 3 })
        future.isSkipped = true
        try context.save()
        let skippedID = future.id

        plan.startDate = date(2026, 1, 15)
        try coordinator.replaceFutureInstances(for: plan, from: today)

        XCTAssertTrue(
            try bills(for: plan, in: context).contains { $0.id == skippedID },
            "已跳过账期应保留"
        )
    }

    @MainActor
    func testPlanEditPreservesFutureOccurrenceWithVoidedPaymentHistory() throws {
        let today = date(2026, 3, 20)
        let (container, plan) = try makePlan(start: date(2026, 1, 10))
        let context = container.mainContext
        let coordinator = BillPlanCoordinator(
            modelContext: context,
            calendar: calendar,
            now: { today }
        )
        try coordinator.reconcile()
        let future = try XCTUnwrap(
            try bills(for: plan, in: context).first { $0.occurrenceIndex == 3 }
        )
        let futureID = future.id
        let originalKey = future.occurrenceKey
        let originalScheduledDate = future.scheduledDueDate
        // 模拟「记录过还款，随后全部撤销」；即使兼容字段回到 0 且 isEdited 被异常重置，
        // 流水历史本身也必须阻止计划编辑把这期当作纯净未来账期删除。
        future.paidAmount = 0
        future.isEdited = false
        context.insert(PaymentRecord(
            amount: 1_000,
            paidAt: date(2026, 3, 18),
            source: .manual,
            voidedAt: today,
            createdAt: date(2026, 3, 18),
            updatedAt: today,
            bill: future
        ))
        try context.save()
        XCTAssertEqual(future.payments.count, 1)

        try coordinator.replaceFutureInstances(
            for: plan,
            from: today,
            applyFields: { $0.startDate = self.date(2026, 1, 15) }
        )

        let preserved = try XCTUnwrap(
            try bills(for: plan, in: context).first { $0.id == futureID }
        )
        XCTAssertEqual(preserved.paidAmount, 0)
        XCTAssertFalse(preserved.isEdited)
        XCTAssertEqual(preserved.payments.count, 1)
        XCTAssertTrue(preserved.payments[0].isVoided)
        XCTAssertEqual(preserved.occurrenceKey, originalKey)
        XCTAssertEqual(preserved.scheduledDueDate, originalScheduledDate)
    }

    func testDashboardOutstandingUsesRemainingAmount() {
        let now = date(2026, 3, 20)
        let summary = BillRules.dashboardSummary(
            snapshots: [
                DashboardBillSnapshot(
                    amount: 1_000, paid: 400, dueDate: date(2026, 3, 25),
                    amountPending: false, skipped: false
                ),
                DashboardBillSnapshot(
                    amount: 500, paid: 500, dueDate: date(2026, 3, 10),
                    amountPending: false, skipped: false
                )
            ],
            now: now,
            calendar: calendar
        )

        XCTAssertEqual(summary.currentMonthOutstanding, 600)
        XCTAssertEqual(summary.allOutstanding, 600)
    }

    func testMultipleOverduePeriodsAreAllIncludedInOutstanding() {
        let summary = BillRules.dashboardSummary(
            snapshots: [
                DashboardBillSnapshot(
                    amount: 6_500, paid: 0, dueDate: date(2026, 1, 10),
                    amountPending: false, skipped: false
                ),
                DashboardBillSnapshot(
                    amount: 6_500, paid: 1_000, dueDate: date(2026, 2, 10),
                    amountPending: false, skipped: false
                ),
                DashboardBillSnapshot(
                    amount: 6_500, paid: 0, dueDate: date(2026, 3, 10),
                    amountPending: false, skipped: false
                ),
                DashboardBillSnapshot(
                    amount: 6_500, paid: 6_500, dueDate: date(2025, 12, 10),
                    amountPending: false, skipped: false
                )
            ],
            now: date(2026, 3, 20),
            calendar: calendar
        )

        XCTAssertEqual(summary.overdueOutstanding, 18_500)
        XCTAssertEqual(summary.allOutstanding, 18_500)
    }

    @MainActor
    private func makePlan(
        start: Date,
        recurrence: RecurrenceUnit = .month
    ) throws -> (ModelContainer, BillPlan) {
        let container = try ModelContainer(
            for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let plan = BillPlan(
            title: "房租",
            kind: .life,
            category: .rent,
            amountMode: .fixed,
            fixedAmount: 6_500,
            startDate: start,
            recurrenceUnit: recurrence,
            recurrenceInterval: 1
        )
        context.insert(plan)
        try context.save()
        return (container, plan)
    }

    @MainActor
    private func bills(for plan: BillPlan, in context: ModelContext) throws -> [Bill] {
        try context.fetch(FetchDescriptor<Bill>())
            .filter { $0.plan?.id == plan.id }
            .sorted { $0.occurrenceIndex < $1.occurrenceIndex }
    }

    private func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }

    private func day(_ date: Date) -> String {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        return String(
            format: "%04d-%02d-%02d",
            components.year ?? 0,
            components.month ?? 0,
            components.day ?? 0
        )
    }
}
