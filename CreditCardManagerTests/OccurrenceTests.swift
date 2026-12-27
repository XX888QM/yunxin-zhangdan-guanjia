import SwiftData
import UserNotifications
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
        XCTAssertEqual(bills.map(\.occurrenceIndex), Array(0...14))
        XCTAssertEqual(day(try XCTUnwrap(bills.last?.scheduledDueDate)), "2027-03-10")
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
        XCTAssertEqual(bills.count, 15)
        XCTAssertEqual(Set(bills.map(\.occurrenceKey)).count, 15)
    }

    @MainActor
    func testReconcileRollsBackAlignedDatesAndGeneratedBillsTogether() throws {
        let start = date(2026, 1, 10)
        let today = date(2026, 1, 15)
        var beijing = calendar
        beijing.timeZone = BeijingTime.zone
        for unit in [RecurrenceUnit.none, .month] {
            let (container, plan) = try makePlan(start: start, recurrence: unit)
            let context = container.mainContext
            let bill = Bill.makeOccurrence(
                plan: plan, occurrence: RecurrenceOccurrence(index: 0, scheduledDate: start),
                calendar: calendar, now: start
            )
            context.insert(bill)
            let payment = try PaymentRecordCoordinator(modelContext: context, calendar: calendar, now: { today })
                .add(to: bill, amount: 30, paidAt: start)
            let coordinator = BillPlanCoordinator(
                modelContext: context, calendar: beijing, now: { today }, systemTimeZone: calendar.timeZone
            )
            var attempts = 0
            XCTAssertThrowsError(try coordinator.reconcile(save: {
                attempts += 1
                XCTAssertEqual(bill.dueDate, beijing.startOfDay(for: start))
                throw CocoaError(.fileWriteUnknown)
            }))
            XCTAssertEqual(attempts, 1)
            XCTAssertEqual(plan.startDate, start)
            XCTAssertEqual(plan.scheduleEffectiveDate, start)
            XCTAssertEqual(bill.billingMonth, date(2026, 1, 1))
            XCTAssertEqual(bill.dueDate, start)
            XCTAssertEqual(bill.scheduledDueDate, start)
            XCTAssertEqual(payment.paidAt, start)
            XCTAssertEqual(try bills(for: plan, in: context).map(\.id), [bill.id])
            let fresh = ModelContext(container)
            let persisted = try XCTUnwrap(try fresh.fetch(FetchDescriptor<Bill>()).first)
            XCTAssertEqual(persisted.plan?.startDate, start)
            XCTAssertEqual(persisted.dueDate, start)
            XCTAssertEqual(persisted.payments.first?.paidAt, start)

            try coordinator.reconcile()
            XCTAssertEqual(try bills(for: plan, in: context).count, unit == .none ? 1 : 13)
            XCTAssertEqual(bill.dueDate, beijing.startOfDay(for: start))
            XCTAssertEqual(payment.paidAt, beijing.startOfDay(for: start))
            try coordinator.reconcile(save: { XCTFail("日期和账单都没有变化时不应再次保存") })
        }
    }

    @MainActor
    func testReconcileRestoresAlignedDatesWhenProjectionFailsBeforeSave() throws {
        let start = date(2019, 1, 10)
        let (container, plan) = try makePlan(start: start, recurrence: .day)
        var beijing = calendar
        beijing.timeZone = BeijingTime.zone
        let coordinator = BillPlanCoordinator(
            modelContext: container.mainContext, calendar: beijing,
            now: { self.date(2026, 1, 15) }, systemTimeZone: calendar.timeZone
        )
        XCTAssertThrowsError(try coordinator.reconcile(save: { XCTFail("超出账单数量限制时不应保存") }))
        XCTAssertEqual(plan.startDate, start)
        XCTAssertEqual(plan.scheduleEffectiveDate, start)
        let fresh = ModelContext(container)
        XCTAssertEqual(try fresh.fetch(FetchDescriptor<BillPlan>()).first?.startDate, start)
        XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<Bill>()), 0)
    }

    @MainActor
    func testDailyPlanKeepsOnlyTwelveFutureOccurrences() throws {
        let today = date(2026, 3, 20)
        let (container, plan) = try makePlan(start: date(2026, 3, 1), recurrence: .day)
        let context = container.mainContext
        let coordinator = BillPlanCoordinator(
            modelContext: context,
            calendar: calendar,
            now: { today }
        )

        try coordinator.reconcile()
        try coordinator.reconcile()

        let generated = try bills(for: plan, in: context)
        XCTAssertEqual(generated.map(\.occurrenceIndex), Array(0...31))
        XCTAssertEqual(
            generated.filter { self.calendar.startOfDay(for: $0.scheduledDueDate) > today }.count,
            BillPlanCoordinator.futureOccurrenceCount
        )
    }

    @MainActor
    func testNearPerPlanLimitKeepsHistoricalBillsAndFallsBackToOneFutureOccurrence() throws {
        let today = date(2026, 3, 20)
        let start = try XCTUnwrap(calendar.date(byAdding: .day, value: -1_998, to: today))
        let (container, plan) = try makePlan(start: start, recurrence: .day)
        let context = container.mainContext

        try BillPlanCoordinator(
            modelContext: context,
            calendar: calendar,
            now: { today }
        ).reconcile()

        let generated = try bills(for: plan, in: context)
        XCTAssertEqual(generated.count, BillPlanCoordinator.maximumNewOccurrencesPerPlan)
        XCTAssertEqual(
            generated.filter { self.calendar.startOfDay(for: $0.scheduledDueDate) > today }.count,
            1,
            "前瞻额度不足时必须保留历史和最近未来一期"
        )
    }

    @MainActor
    func testNearOperationLimitPreservesEveryPlansHistoryAndNearestFutureOccurrence() throws {
        let today = date(2026, 3, 20)
        let start = try XCTUnwrap(calendar.date(byAdding: .day, value: -1_664, to: today))
        let container = try ModelContainer(
            for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let plans = (0..<3).map { index in
            BillPlan(
                title: "日计划\(index)",
                kind: .life,
                category: .rent,
                amountMode: .fixed,
                fixedAmount: 1,
                startDate: start,
                recurrenceUnit: .day,
                recurrenceInterval: 1
            )
        }
        plans.forEach(context.insert)
        try context.save()

        try BillPlanCoordinator(
            modelContext: context,
            calendar: calendar,
            now: { today }
        ).reconcile()

        let generated = try context.fetch(FetchDescriptor<Bill>())
        XCTAssertEqual(generated.count, BillPlanCoordinator.maximumNewOccurrencesPerOperation)
        for plan in plans {
            let planBills = generated.filter { $0.plan?.id == plan.id }
            XCTAssertGreaterThanOrEqual(planBills.count, 1_666)
            XCTAssertGreaterThanOrEqual(
                planBills.filter { self.calendar.startOfDay(for: $0.scheduledDueDate) > today }.count,
                1,
                "总量预算紧张时每个计划都必须保留最近未来一期"
            )
        }
    }

    @MainActor
    func testYearlyLeapDayPlanKeepsTwelveFutureOccurrences() throws {
        let today = date(2025, 3, 1)
        let (container, plan) = try makePlan(start: date(2024, 2, 29), recurrence: .year)
        let context = container.mainContext
        try BillPlanCoordinator(
            modelContext: context,
            calendar: calendar,
            now: { today }
        ).reconcile()

        let generated = try bills(for: plan, in: context)
        XCTAssertEqual(generated.map(\.occurrenceIndex), Array(0...13))
        XCTAssertEqual(
            generated.filter { self.calendar.startOfDay(for: $0.scheduledDueDate) > today }.count,
            BillPlanCoordinator.futureOccurrenceCount
        )
        XCTAssertEqual(day(try XCTUnwrap(generated.first { $0.occurrenceIndex == 4 }?.scheduledDueDate)), "2028-02-29")
    }

    @MainActor
    func testStoppingPlanPreservesHistoryAndRemovesCleanFutureBills() throws {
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
        let overdue = try XCTUnwrap(original.first { $0.occurrenceIndex == 0 })
        overdue.paidAmount = 1_000
        let cleanFuture = try XCTUnwrap(original.first { $0.occurrenceIndex == 3 })
        var userOperatedFutures: [Bill] = []
        for index in 15...18 {
            let occurrence = try XCTUnwrap(RecurrenceCalculator.occurrence(
                rule: plan.recurrenceRule,
                index: index,
                calendar: calendar
            ))
            let bill = Bill.makeOccurrence(
                plan: plan,
                occurrence: occurrence,
                calendar: calendar,
                now: today
            )
            context.insert(bill)
            userOperatedFutures.append(bill)
        }
        userOperatedFutures[0].isEdited = true
        userOperatedFutures[1].isSkipped = true
        userOperatedFutures[2].paidAmount = 500
        let futureWithHistory = userOperatedFutures[3]
        context.insert(PaymentRecord(
            amount: 500,
            paidAt: date(2026, 3, 18),
            source: .manual,
            voidedAt: today,
            createdAt: date(2026, 3, 18),
            updatedAt: today,
            bill: futureWithHistory
        ))
        try context.save()

        let removedIDs = try coordinator.stopPlan(plan, asOf: today)

        let remaining = try bills(for: plan, in: context)
        XCTAssertFalse(plan.isActive)
        XCTAssertEqual(Set(remaining.map(\.occurrenceIndex)), [0, 1, 2, 15, 16, 17, 18])
        XCTAssertEqual(removedIDs.count, 12)
        XCTAssertTrue(removedIDs.contains(cleanFuture.id))
        XCTAssertEqual(try XCTUnwrap(remaining.first { $0.occurrenceIndex == 0 }).paidAmount, 1_000)
        XCTAssertTrue(try XCTUnwrap(remaining.first { $0.occurrenceIndex == 15 }).isEdited)
        XCTAssertTrue(try XCTUnwrap(remaining.first { $0.occurrenceIndex == 16 }).isSkipped)
        XCTAssertEqual(try XCTUnwrap(remaining.first { $0.occurrenceIndex == 17 }).paidAmount, 500)
        let retainedHistory = try XCTUnwrap(remaining.first { $0.occurrenceIndex == 18 })
        XCTAssertEqual(retainedHistory.payments.count, 1)
        XCTAssertTrue(retainedHistory.payments[0].isVoided)

        try coordinator.reconcile()
        XCTAssertEqual(Set(try bills(for: plan, in: context).map(\.occurrenceIndex)), [0, 1, 2, 15, 16, 17, 18])
        try coordinator.replaceFutureInstances(
            for: plan,
            from: today,
            applyFields: { $0.startDate = self.date(2026, 1, 15) }
        )
        try coordinator.reconcile()
        XCTAssertEqual(Set(try bills(for: plan, in: context).map(\.occurrenceIndex)), [0, 1, 2, 15, 16, 17, 18])
    }

    @MainActor
    func testStoppedInstallmentDoesNotClaimMissingFuturePeriodsAreInProgress() throws {
        let today = date(2026, 3, 20)
        let (store, plan) = try makePlan(start: today)
        plan.occurrenceLimit = 12
        let coordinator = BillPlanCoordinator(modelContext: store.mainContext, calendar: calendar, now: { today })
        try coordinator.reconcile()
        _ = try coordinator.stopPlan(plan, asOf: today)
        XCTAssertEqual(plan.bills.count, 1)
        XCTAssertEqual(installmentProgressText(plan, now: today, calendar: calendar), "原定 12 期 · 已停止")
        XCTAssertTrue(plan.bills.first?.isOpen == true)
    }

    @MainActor
    func testResumingStoppedInstallmentKeepsNumbersAndOriginalLastDate() throws {
        for interval in 1...3 {
            let start = date(2026, 1, 10)
            let (container, plan) = try makePlan(start: start)
            let context = container.mainContext
            plan.recurrenceInterval = interval
            plan.occurrenceLimit = 12
            var now = date(2026, 5, 20)
            let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { now })
            try coordinator.reconcile()
            let history = try bills(for: plan, in: context).filter { $0.scheduledDueDate <= now }
            history.forEach { $0.paidAmount = $0.amount }
            try context.save()
            _ = try coordinator.stopPlan(plan, asOf: now)

            now = date(2026, 8, 12)
            try coordinator.resumePlan(plan, asOf: now)
            XCTAssertTrue(plan.isActive)
            let schedule = (0..<12).map { date(2026, 1 + interval * $0, 10) }
            let expected = schedule.indices.filter { schedule[$0] <= date(2026, 5, 20) || schedule[$0] >= now }
            var rows = try bills(for: plan, in: context)
            XCTAssertEqual(rows.map(\.occurrenceIndex), expected, "每 \(interval) 个月")
            XCTAssertEqual(rows.map(\.scheduledDueDate), expected.map { schedule[$0] }, "每 \(interval) 个月")
            XCTAssertEqual(rows.prefix(history.count).map(\.id), history.map(\.id))

            now = date(2030, 1, 1)
            try coordinator.reconcile()
            rows = try bills(for: plan, in: context)
            XCTAssertEqual(rows.map(\.scheduledDueDate), expected.map { schedule[$0] }, "以后也不能补出停止期间的")
            XCTAssertNotEqual(installmentProgressText(plan, now: now, calendar: calendar), "共 12 期 · 已结束")
            rows.forEach { $0.paidAmount = $0.amount }
            try context.save()
            XCTAssertEqual(installmentProgressText(plan, now: now, calendar: calendar), "共 12 期 · 已结束")
        }
    }

    @MainActor
    func testResumeStartsTodayWithoutRepeatingThisMonthOrLosingHandledPeriods() throws {
        let cases: [(stop: Date, resume: Date, next: Date)] = [
            (date(2026, 5, 20), date(2026, 5, 20), date(2026, 6, 10)),
            (date(2026, 5, 20), date(2026, 9, 10), date(2026, 9, 10)),
            (date(2026, 5, 20), date(2026, 9, 11), date(2026, 10, 10)),
            (date(2026, 5, 10), date(2026, 5, 10), date(2026, 6, 10)),
            (date(2026, 11, 20), date(2027, 2, 1), date(2027, 2, 10))
        ]
        for item in cases {
            let message = "\(day(item.stop)) 停止，\(day(item.resume)) 恢复"
            let (container, plan) = try makePlan(start: date(2026, 4, 10))
            let context = container.mainContext
            var now = item.stop
            let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { now })
            try coordinator.reconcile()
            let handled = try XCTUnwrap(try bills(for: plan, in: context).last)
            handled.isSkipped = true
            try context.save()
            _ = try coordinator.stopPlan(plan, asOf: now)
            let kept = try bills(for: plan, in: context)
            now = item.resume
            try coordinator.resumePlan(plan, asOf: now)
            let rows = try bills(for: plan, in: context)
            let added = rows.filter { row in !kept.contains { $0.id == row.id } }
            XCTAssertEqual(added.first?.scheduledDueDate, item.next, message)
            XCTAssertTrue(kept.allSatisfy { old in rows.contains { $0.id == old.id } }, message)
            for row in rows {
                XCTAssertEqual(row.scheduledDueDate, calendar.date(byAdding: .month, value: row.occurrenceIndex, to: date(2026, 4, 10)), message)
            }
            XCTAssertEqual(Set(rows.map(\.occurrenceIndex)).count, rows.count, message)
        }
    }

    @MainActor
    func testResumeAfterChangingRepaymentDayWhileStoppedDoesNotExtendInstallment() throws {
        let cases: [(edited: Date, newStarts: [Date], afterResume: Date?, months: ClosedRange<Int>)] = [
            (date(2026, 6, 1), [date(2026, 1, 25)], nil, 8...12),
            (date(2026, 6, 1), [date(2026, 1, 5)], nil, 9...12),
            (date(2026, 8, 12), [date(2026, 8, 25)], nil, 8...12),
            (date(2026, 8, 12), [date(2026, 10, 25)], nil, 10...12),
            (date(2026, 8, 12), [date(2026, 10, 25), date(2026, 8, 25)], nil, 8...12),
            (date(2026, 8, 12), [date(2026, 10, 25)], date(2026, 8, 25), 8...12)
        ]
        for (edited, newStarts, afterResume, months) in cases {
            var now = date(2026, 5, 20)
            let newDay = calendar.component(.day, from: newStarts[0])
            let (container, plan) = try makePlan(start: date(2026, 1, 10))
            let context = container.mainContext
            plan.occurrenceLimit = 12
            let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { now })
            try coordinator.reconcile()
            _ = try coordinator.stopPlan(plan, asOf: now)
            now = edited
            for newStart in newStarts {
                try coordinator.replaceFutureInstances(for: plan, from: now) { $0.startDate = newStart }
            }
            XCTAssertEqual(try bills(for: plan, in: context).count, 5)
            now = date(2026, 8, 12)
            try coordinator.resumePlan(plan, asOf: now)
            if let afterResume {
                try coordinator.replaceFutureInstances(for: plan, from: now) { $0.startDate = afterResume }
            }
            let rows = try bills(for: plan, in: context)
            XCTAssertEqual(rows.dropFirst(5).map(\.scheduledDueDate), months.map { date(2026, $0, newDay) })
            XCTAssertEqual(rows.dropFirst(5).map(\.occurrenceIndex), months.map { $0 - 1 })
        }
    }

    @MainActor
    func testChangingRepaymentDayRightAfterResumeKeepsInstallmentNumbersAndLastMonth() throws {
        for (newDay, first) in [(25, 7), (5, 8)] {
            var now = date(2026, 5, 20)
            let (container, plan) = try makePlan(start: date(2026, 1, 10))
            let context = container.mainContext
            plan.occurrenceLimit = 12
            let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { now })
            try coordinator.reconcile()
            _ = try coordinator.stopPlan(plan, asOf: now)
            now = date(2026, 8, 12)
            try coordinator.resumePlan(plan, asOf: now)
            XCTAssertEqual(try bills(for: plan, in: context).dropFirst(5).map(\.occurrenceIndex), Array(8...11))
            now = date(2026, 8, 14)
            try coordinator.replaceFutureInstances(for: plan, from: now) { $0.startDate = self.date(2026, 1, newDay) }
            let rows = try bills(for: plan, in: context).dropFirst(5)
            XCTAssertEqual(rows.map(\.occurrenceIndex), Array(first...11), "改成 \(newDay) 号")
            XCTAssertEqual(rows.map(\.scheduledDueDate), (first...11).map { date(2026, 1 + $0, newDay) }, "改成 \(newDay) 号")
        }
    }

    @MainActor
    func testMovingDayOfInstallmentRecordedFromItsNextPeriodKeepsTheLastMonth() throws {
        let today = date(2026, 8, 14)
        let cases: [(start: Date, first: Int, dates: [Date])] = [
            (date(2026, 1, 25), 7, (8...12).map { date(2026, $0, 25) }),
            (date(2026, 1, 5), 8, (9...12).map { date(2026, $0, 5) }),
            (date(2026, 8, 25), 8, (8...11).map { date(2026, $0, 25) })
        ]
        for item in cases {
            let (container, plan) = try makePlan(start: date(2026, 1, 10))
            let context = container.mainContext
            plan.occurrenceLimit = 12
            let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { today })
            try coordinator.installNewPlan(plan, asOf: today, skipPastPeriods: true)
            XCTAssertEqual(try bills(for: plan, in: context).map(\.occurrenceIndex), Array(8...11))
            try coordinator.replaceFutureInstances(for: plan, from: today) { $0.startDate = item.start }
            let rows = try bills(for: plan, in: context)
            XCTAssertEqual(rows.map(\.occurrenceIndex), Array(item.first...11), day(item.start))
            XCTAssertEqual(rows.map(\.scheduledDueDate), item.dates, day(item.start))
            XCTAssertEqual(plan.displayedOccurrenceLimit, rows.count, day(item.start))
        }
    }

    @MainActor
    func testStopAndResumeOnTheSameDayChangesNothing() throws {
        let cases: [(start: Date, unit: RecurrenceUnit, interval: Int, today: Date, newStart: Date, sameWhenEditedStopped: Bool)] = [
            (date(2026, 1, 10), .month, 1, date(2026, 5, 20), date(2026, 1, 10), true),
            (date(2026, 1, 10), .month, 1, date(2026, 5, 20), date(2026, 1, 25), true),
            (date(2026, 1, 10), .month, 1, date(2026, 5, 20), date(2026, 8, 25), false),
            (date(2026, 1, 10), .month, 2, date(2026, 3, 12), date(2026, 4, 20), true),
            (date(2026, 6, 1), .week, 1, date(2026, 6, 25), date(2026, 6, 3), true),
            (date(2024, 6, 10), .year, 1, date(2026, 7, 1), date(2026, 8, 20), true)
        ]
        for item in cases {
            func rows(_ steps: [(BillPlanCoordinator, BillPlan) throws -> Void]) throws -> [String] {
                let (container, plan) = try makePlan(start: item.start, recurrence: item.unit)
                plan.recurrenceInterval = item.interval
                plan.occurrenceLimit = 12
                let coordinator = BillPlanCoordinator(modelContext: container.mainContext, calendar: calendar, now: { item.today })
                try coordinator.reconcile()
                try steps.forEach { try $0(coordinator, plan) }
                return try bills(for: plan, in: container.mainContext).map { "\($0.occurrenceIndex) \(day($0.scheduledDueDate))" }
            }
            let edit: (BillPlanCoordinator, BillPlan) throws -> Void = { try $0.replaceFutureInstances(for: $1, from: item.today) { $0.startDate = item.newStart } }
            let stop: (BillPlanCoordinator, BillPlan) throws -> Void = { _ = try $0.stopPlan($1, asOf: item.today) }
            let resume: (BillPlanCoordinator, BillPlan) throws -> Void = { try $0.resumePlan($1, asOf: item.today) }
            let edited = try rows([edit])
            XCTAssertEqual(try rows([edit, stop, resume]), edited)
            if item.sameWhenEditedStopped { XCTAssertEqual(try rows([stop, edit, resume]), edited) }
        }

        var now = date(2026, 12, 1)
        let (container, plan) = try makePlan(start: date(2026, 6, 10), recurrence: .year)
        let context = container.mainContext
        let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { now })
        try coordinator.reconcile()
        try XCTUnwrap(try bills(for: plan, in: context).first { $0.occurrenceIndex == 2 }).isSkipped = true
        try context.save()
        try coordinator.replaceFutureInstances(for: plan, from: now) { $0.startDate = self.date(2026, 9, 6) }
        now = date(2028, 7, 1)
        try coordinator.reconcile()
        _ = try coordinator.stopPlan(plan, asOf: now)
        try coordinator.resumePlan(plan, asOf: now)
        XCTAssertEqual(try bills(for: plan, in: context).prefix(4).map { "\($0.occurrenceIndex) \(day($0.scheduledDueDate))" }, ["0 2026-06-10", "1 2027-09-06", "2 2028-06-10", "3 2029-09-06"])
    }

    @MainActor
    func testYearlyDateChangedWhileStoppedKeepsNumbersAndNeverRepeatsADate() throws {
        let cases: [(interval: Int, edited: Date, newStart: Date, expected: [String])] = [
            (1, date(2026, 9, 1), date(2024, 8, 20), ["3 2027-08-20", "4 2028-08-20", "5 2029-08-20"]),
            (1, date(2026, 9, 1), date(2024, 4, 20), ["3 2027-04-20", "4 2028-04-20", "5 2029-04-20"]),
            (1, date(2026, 7, 1), date(2026, 8, 20), ["3 2026-08-20", "4 2027-08-20", "5 2028-08-20"]),
            (3, date(2026, 9, 1), date(2024, 12, 20), ["1 2027-12-20", "2 2030-12-20", "3 2033-12-20", "4 2036-12-20", "5 2039-12-20"])
        ]
        for item in cases {
            var now = date(2026, 7, 1)
            let (container, plan) = try makePlan(start: date(2024, 6, 10), recurrence: .year)
            let context = container.mainContext
            plan.recurrenceInterval = item.interval
            plan.occurrenceLimit = 6
            let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { now })
            try coordinator.reconcile()
            _ = try coordinator.stopPlan(plan, asOf: now)
            let past = plan.bills.count
            now = item.edited
            try coordinator.replaceFutureInstances(for: plan, from: now) { $0.startDate = item.newStart }
            try coordinator.resumePlan(plan, asOf: now)
            let rows = try bills(for: plan, in: context).dropFirst(past)
            XCTAssertEqual(rows.map { "\($0.occurrenceIndex) \(day($0.scheduledDueDate))" }, item.expected)
        }

        var now = date(2026, 7, 1)
        let (container, plan) = try makePlan(start: date(2026, 6, 10), recurrence: .year)
        let context = container.mainContext
        let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { now })
        try coordinator.reconcile()
        try coordinator.replaceFutureInstances(for: plan, from: now) { $0.startDate = self.date(2026, 8, 1) }
        let next = try XCTUnwrap(try bills(for: plan, in: context).first { $0.occurrenceIndex == 1 })
        next.isSkipped = true
        try context.save()
        _ = try coordinator.stopPlan(plan, asOf: now)
        now = date(2026, 7, 5)
        try coordinator.resumePlan(plan, asOf: now)
        let rows = try bills(for: plan, in: context)
        XCTAssertEqual(rows.prefix(3).map { "\($0.occurrenceIndex) \(day($0.scheduledDueDate))" }, ["0 2026-06-10", "1 2026-08-01", "2 2027-08-01"])
        XCTAssertEqual(Set(rows.map(\.scheduledDueDate)).count, rows.count)
    }

    @MainActor
    func testStoppedYearlyAndRescheduledBillsKeepTheChosenFirstDate() throws {
        let cases: [(unit: RecurrenceUnit, start: Date, edited: Date, newStart: Date, resumed: Date, expected: [String])] = [
            (.year, date(2027, 6, 10), date(2026, 12, 12), date(2027, 2, 10), date(2026, 12, 12), ["0 2027-02-10", "1 2028-02-10"]),
            (.month, date(2026, 12, 25), date(2026, 10, 6), date(2026, 11, 10), date(2026, 10, 7), ["0 2026-11-10", "1 2026-12-10"]),
            (.month, date(2026, 8, 16), date(2026, 9, 23), date(2026, 12, 5), date(2027, 1, 6), ["2 2027-02-05", "3 2027-03-05"]),
            (.month, date(2026, 8, 16), date(2026, 9, 23), date(2026, 8, 12), date(2026, 9, 23), ["2 2026-10-12", "3 2026-11-12"])
        ]
        for item in cases {
            var now = date(2026, 8, 1)
            let (container, plan) = try makePlan(start: item.start, recurrence: item.unit)
            let context = container.mainContext
            plan.occurrenceLimit = 6
            let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { now })
            try coordinator.reconcile()
            _ = try coordinator.stopPlan(plan, asOf: now)
            XCTAssertTrue(plan.bills.isEmpty)
            now = item.edited
            try coordinator.replaceFutureInstances(for: plan, from: now) { $0.startDate = item.newStart }
            now = item.resumed
            try coordinator.resumePlan(plan, asOf: now)
            let rows = try bills(for: plan, in: context)
            XCTAssertEqual(rows.prefix(2).map { "\($0.occurrenceIndex) \(day($0.scheduledDueDate))" }, item.expected)
            XCTAssertEqual(rows.last?.occurrenceIndex, 5)
        }
    }

    @MainActor
    func testResumeUsesTheDateChosenWhileStoppedBeforeAnyPeriodWasDue() throws {
        for (edited, resumed, firstIndex) in [(date(2026, 12, 2), date(2026, 12, 5), 0), (date(2027, 2, 15), date(2027, 2, 16), 3)] {
            var now = date(2026, 12, 1)
            let (container, plan) = try makePlan(start: date(2026, 12, 25))
            let context = container.mainContext
            plan.occurrenceLimit = 6
            let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { now })
            try coordinator.reconcile()
            _ = try coordinator.stopPlan(plan, asOf: now)
            XCTAssertTrue(plan.bills.isEmpty)
            now = edited
            for newDay in [20, 10] {
                try coordinator.replaceFutureInstances(for: plan, from: now) { $0.startDate = self.date(2026, 12, newDay) }
            }
            XCTAssertTrue(plan.bills.isEmpty)
            now = resumed
            try coordinator.resumePlan(plan, asOf: now)
            let rows = try bills(for: plan, in: context)
            XCTAssertEqual(rows.map(\.occurrenceIndex), Array(firstIndex...5))
            XCTAssertEqual(rows.map(\.dueDate), (firstIndex...5).map { date(2026, 12 + $0, 10) })
        }
    }

    @MainActor
    func testResumeCoversWeeklyYearlyStatementAndOneTimePlans() throws {
        func resumed(_ plan: BillPlan, _ container: ModelContainer, stop: Date, resume: Date) throws -> [String] {
            var now = stop
            let coordinator = BillPlanCoordinator(modelContext: container.mainContext, calendar: calendar, now: { now })
            try coordinator.reconcile()
            _ = try coordinator.stopPlan(plan, asOf: now)
            let old = Set(plan.bills.map(\.id))
            now = resume
            try coordinator.resumePlan(plan, asOf: now)
            return try bills(for: plan, in: container.mainContext).filter { !old.contains($0.id) }.prefix(2)
                .map { "\($0.occurrenceIndex) \(day($0.scheduledDueDate))" }
        }
        let (weekly, weeklyPlan) = try makePlan(start: date(2026, 11, 2), recurrence: .week)
        XCTAssertEqual(try resumed(weeklyPlan, weekly, stop: date(2026, 11, 10), resume: date(2026, 12, 1)), ["5 2026-12-07", "6 2026-12-14"])
        let (yearly, yearlyPlan) = try makePlan(start: date(2025, 3, 8), recurrence: .year)
        XCTAssertEqual(try resumed(yearlyPlan, yearly, stop: date(2026, 1, 1), resume: date(2026, 12, 1)), ["2 2027-03-08", "3 2028-03-08"])
        let (cardStore, cardPlan) = try makePlan(start: date(2026, 9, 25))
        cardPlan.kind = .creditCard
        cardPlan.category = .creditCard
        cardPlan.dueDaysAfterStatement = 20
        PlanStatementCard.apply(to: cardPlan, statementDay: 5, context: cardStore.mainContext)
        XCTAssertEqual(try resumed(cardPlan, cardStore, stop: date(2026, 10, 1), resume: date(2026, 12, 12)), ["3 2026-12-25", "4 2027-01-25"])
        let (single, singlePlan) = try makePlan(start: date(2026, 12, 25), recurrence: .none)
        XCTAssertEqual(try resumed(singlePlan, single, stop: date(2026, 12, 1), resume: date(2026, 12, 12)), ["0 2026-12-25"])
    }

    @MainActor
    func testResumeIsUnavailableOnceEveryPeriodHasPassedOrExists() throws {
        func canResume(_ plan: BillPlan, _ today: Date) -> Bool {
            BillPlanCoordinator.resumeSchedule(
                for: plan, rule: plan.recurrenceRule, limit: plan.occurrenceLimit, today: today, calendar: calendar
            ) != nil
        }
        let (container, plan) = try makePlan(start: date(2026, 1, 10))
        let context = container.mainContext
        plan.occurrenceLimit = 6
        var now = date(2026, 4, 20)
        let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { now })
        try coordinator.reconcile()
        XCTAssertFalse(canResume(plan, now), "没停止的不需要恢复")
        let futures = try bills(for: plan, in: context).suffix(2)
        futures.first?.isSkipped = true
        _ = try coordinator.stopPlan(plan, asOf: now)
        XCTAssertTrue(canResume(plan, now))
        XCTAssertTrue(canResume(plan, date(2026, 6, 10)))
        XCTAssertFalse(canResume(plan, date(2026, 6, 11)))
        now = date(2026, 6, 11)
        XCTAssertEqual(try coordinator.resumePlan(plan, asOf: now), [])
        XCTAssertFalse(plan.isActive)
        XCTAssertEqual(try bills(for: plan, in: context).count, 5)

        let (single, singlePlan) = try makePlan(start: date(2026, 1, 10), recurrence: .none)
        let singleCoordinator = BillPlanCoordinator(modelContext: single.mainContext, calendar: calendar, now: { now })
        try singleCoordinator.reconcile()
        _ = try singleCoordinator.stopPlan(singlePlan, asOf: now)
        XCTAssertFalse(canResume(singlePlan, now))
    }

    @MainActor
    func testResumeSaveFailureRestoresStoppedPlanAndBackupKeepsResumedSchedule() throws {
        var now = date(2026, 5, 20)
        let (container, plan) = try makePlan(start: date(2026, 1, 10))
        let context = container.mainContext
        plan.occurrenceLimit = 12
        let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { now })
        try coordinator.reconcile()
        _ = try coordinator.stopPlan(plan, asOf: now)
        let stopped = try bills(for: plan, in: context).map(\.id)
        let segment = (plan.scheduleBaseIndex, plan.scheduleEffectiveDate)
        now = date(2026, 8, 12)
        XCTAssertThrowsError(try coordinator.resumePlan(plan, asOf: now, save: { throw CocoaError(.fileWriteUnknown) }))
        XCTAssertFalse(plan.isActive)
        XCTAssertEqual(plan.scheduleBaseIndex, segment.0)
        XCTAssertEqual(plan.scheduleEffectiveDate, segment.1)
        try context.save()
        XCTAssertEqual(try bills(for: plan, in: ModelContext(container)).map(\.id), stopped)

        try coordinator.resumePlan(plan, asOf: now)
        let expected = try bills(for: plan, in: context).map { "\($0.occurrenceKey) \(day($0.dueDate))" }
        let data = try BillBackupService.exportData(modelContext: context, now: now)
        let restored = try ModelContainer(
            for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        try BillBackupService.restore(BillBackupService.decode(data, systemTimeZone: BeijingTime.zone), modelContext: restored.mainContext)
        try BillPlanCoordinator(modelContext: restored.mainContext, calendar: calendar, now: { now }).reconcile()
        let copy = try XCTUnwrap(try restored.mainContext.fetch(FetchDescriptor<BillPlan>()).first)
        XCTAssertEqual(try bills(for: copy, in: restored.mainContext).map { "\($0.occurrenceKey) \(day($0.dueDate))" }, expected)
    }

    @MainActor
    func testStopPlanSaveFailureRestoresPlanAndBills() throws {
        let today = date(2026, 3, 20)
        let (container, plan) = try makePlan(start: date(2026, 1, 10))
        let context = container.mainContext
        let card = CreditCard(
            bankName: "测试银行",
            nickname: "测试卡",
            statementDay: 1,
            dueDay: 10
        )
        context.insert(card)
        plan.card = card
        let coordinator = BillPlanCoordinator(
            modelContext: context,
            calendar: calendar,
            now: { today }
        )
        try coordinator.reconcile()
        let original = try bills(for: plan, in: context)
        let originalIDs = Set(original.map(\.id))
        let cleanFuture = try XCTUnwrap(original.first { $0.occurrenceIndex == 3 })
        cleanFuture.amount = 9_000
        cleanFuture.amountPending = true
        cleanFuture.dueDate = date(2026, 4, 20)
        cleanFuture.title = "内存标题"
        cleanFuture.note = "内存备注"
        let historical = try XCTUnwrap(original.first { $0.occurrenceIndex == 0 })
        historical.paidAmount = 1_000
        context.insert(PaymentRecord(
            amount: 1_000,
            paidAt: date(2026, 1, 15),
            source: .manual,
            createdAt: date(2026, 1, 15),
            updatedAt: today,
            bill: historical
        ))
        let cleanFutureID = cleanFuture.id
        let originalOccurrenceKey = cleanFuture.occurrenceKey
        let originalScheduledDate = cleanFuture.scheduledDueDate
        try context.save()

        XCTAssertThrowsError(try coordinator.stopPlan(plan, asOf: today) {
            throw NSError(domain: "OccurrenceTests", code: 1)
        })

        XCTAssertTrue(plan.isActive)
        XCTAssertEqual(Set(try bills(for: plan, in: context).map(\.id)), originalIDs)
        XCTAssertEqual(cleanFuture.amount, 9_000)
        XCTAssertTrue(cleanFuture.amountPending)
        XCTAssertEqual(cleanFuture.dueDate, date(2026, 4, 20))
        XCTAssertEqual(cleanFuture.title, "内存标题")
        XCTAssertEqual(cleanFuture.note, "内存备注")
        XCTAssertEqual(cleanFuture.occurrenceKey, originalOccurrenceKey)
        XCTAssertEqual(cleanFuture.scheduledDueDate, originalScheduledDate)
        XCTAssertEqual(cleanFuture.plan?.id, plan.id)
        XCTAssertEqual(cleanFuture.card?.id, card.id)
        XCTAssertEqual(plan.card?.id, card.id)

        try context.save()
        let reloadedContext = ModelContext(container)
        let reloadedBills = try reloadedContext.fetch(FetchDescriptor<Bill>())
            .filter { $0.plan?.id == plan.id }
        XCTAssertEqual(reloadedBills.count, originalIDs.count)
        XCTAssertEqual(Set(reloadedBills.map(\.id)), originalIDs)
        let reloadedCleanFuture = try XCTUnwrap(reloadedBills.first { $0.id == cleanFutureID })
        XCTAssertEqual(reloadedCleanFuture.amount, 9_000)
        XCTAssertTrue(reloadedCleanFuture.amountPending)
        XCTAssertEqual(reloadedCleanFuture.plan?.id, plan.id)
        XCTAssertEqual(reloadedCleanFuture.card?.id, card.id)
        XCTAssertEqual(try XCTUnwrap(reloadedContext.fetch(FetchDescriptor<BillPlan>()).first).card?.id, card.id)
        let reloadedHistorical = try XCTUnwrap(reloadedBills.first { $0.occurrenceIndex == 0 })
        XCTAssertEqual(reloadedHistorical.paidAmount, 1_000)
        XCTAssertEqual(reloadedHistorical.payments.count, 1)
    }

    @MainActor
    func testStopPlanDiskSaveFailureRestoresRelationshipsAndHistory() throws {
        let today = date(2026, 3, 20)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("CreditCardManager.store")

        var planID = UUID()
        var cardID = UUID()
        var billIDs = Set<UUID>()
        var cleanFutureID = UUID()
        var historyBillID = UUID()
        do {
            let (container, plan) = try makePlan(
                start: date(2026, 1, 10),
                configuration: ModelConfiguration(url: storeURL)
            )
            let context = container.mainContext
            let card = CreditCard(
                bankName: "磁盘银行",
                nickname: "磁盘卡",
                statementDay: 1,
                dueDay: 10
            )
            context.insert(card)
            plan.card = card
            let coordinator = BillPlanCoordinator(
                modelContext: context,
                calendar: calendar,
                now: { today }
            )
            try coordinator.reconcile()
            let original = try bills(for: plan, in: context)
            let cleanFuture = try XCTUnwrap(original.first { $0.occurrenceIndex == 3 })
            let historical = try XCTUnwrap(original.first { $0.occurrenceIndex == 0 })
            historical.paidAmount = 1_000
            context.insert(PaymentRecord(
                amount: 1_000,
                paidAt: date(2026, 1, 15),
                source: .manual,
                createdAt: date(2026, 1, 15),
                updatedAt: today,
                bill: historical
            ))
            try context.save()
            planID = plan.id
            cardID = card.id
            billIDs = Set(original.map(\.id))
            cleanFutureID = cleanFuture.id
            historyBillID = historical.id

            XCTAssertThrowsError(try coordinator.stopPlan(plan, asOf: today) {
                throw NSError(domain: "OccurrenceTests", code: 1)
            })
            XCTAssertTrue(plan.isActive)
            XCTAssertEqual(Set(try bills(for: plan, in: context).map(\.id)), billIDs)
            XCTAssertEqual(cleanFuture.plan?.id, plan.id)
            XCTAssertEqual(cleanFuture.card?.id, card.id)
            XCTAssertEqual(historical.payments.count, 1)
            try context.save()
        }

        let reopened = try ModelContainer(
            for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
            configurations: ModelConfiguration(url: storeURL)
        )
        let context = reopened.mainContext
        let plan = try XCTUnwrap(context.fetch(FetchDescriptor<BillPlan>()).first)
        let reopenedBills = try context.fetch(FetchDescriptor<Bill>())
        XCTAssertEqual(plan.id, planID)
        XCTAssertTrue(plan.isActive)
        XCTAssertEqual(plan.card?.id, cardID)
        XCTAssertEqual(Set(reopenedBills.map(\.id)), billIDs)
        let cleanFuture = try XCTUnwrap(reopenedBills.first { $0.id == cleanFutureID })
        XCTAssertEqual(cleanFuture.plan?.id, planID)
        XCTAssertEqual(cleanFuture.card?.id, cardID)
        let historical = try XCTUnwrap(reopenedBills.first { $0.id == historyBillID })
        XCTAssertEqual(historical.paidAmount, 1_000)
        XCTAssertEqual(historical.payments.count, 1)
    }

    @MainActor
    func testInstallNewPlanAppliesInitialAmountOnlyToFirstPendingOccurrence() throws {
        let today = date(2026, 3, 20)
        let (container, plan) = try makePlan(start: date(2026, 1, 10))
        plan.amountMode = .perOccurrence
        plan.fixedAmount = nil
        let context = container.mainContext

        try BillPlanCoordinator(modelContext: context, calendar: calendar)
            .installNewPlan(plan, asOf: today, initialAmount: 3_000)

        let bills = try bills(for: plan, in: context)
        let first = try XCTUnwrap(bills.first { $0.occurrenceIndex == 0 })
        XCTAssertEqual(first.amount, 3_000)
        XCTAssertFalse(first.amountPending)
        XCTAssertTrue(first.isEdited)
        XCTAssertTrue(bills.filter { $0.occurrenceIndex != 0 }.allSatisfy(\.amountPending))
    }

    @MainActor
    func testInstallNewFuturePlanAppliesInitialAmountToFirstOccurrenceOnly() throws {
        let futureStart = date(2026, 8, 10)
        let (container, plan) = try makePlan(start: futureStart)
        plan.amountMode = .perOccurrence
        plan.fixedAmount = nil
        let context = container.mainContext

        var now = date(2026, 3, 20)
        let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { now })
        try coordinator.installNewPlan(plan, asOf: now, initialAmount: 3_000)

        var installedBills = try bills(for: plan, in: context)
        XCTAssertEqual(installedBills.count, 12)
        XCTAssertEqual(installedBills.first?.amount, 3_000)
        XCTAssertFalse(try XCTUnwrap(installedBills.first).amountPending)
        XCTAssertTrue(try XCTUnwrap(installedBills.first).isEdited)

        now = date(2026, 8, 20)
        try coordinator.reconcile()
        installedBills = try bills(for: plan, in: context)
        XCTAssertEqual(installedBills.count, 13)
        XCTAssertTrue(try XCTUnwrap(installedBills.last).amountPending)
    }

    @MainActor
    func testInstallNewPlanDoesNotOverrideFixedAmount() throws {
        let (container, plan) = try makePlan(start: date(2026, 3, 10))

        try BillPlanCoordinator(modelContext: container.mainContext, calendar: calendar)
            .installNewPlan(plan, asOf: date(2026, 3, 20), initialAmount: 3_000)

        XCTAssertEqual(try bills(for: plan, in: container.mainContext).map(\.amount), Array(repeating: 6_500, count: 13))
    }

    @MainActor
    func testInstallNewPlanRejectsInvalidInitialAmount() throws {
        for invalidAmount in [Decimal(-1), Decimal.zero, BillInputRules.maximumAmount + 1] {
            let container = try ModelContainer(
                for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
                configurations: ModelConfiguration(isStoredInMemoryOnly: true)
            )
            let context = container.mainContext
            let plan = BillPlan(
                title: "按次计划",
                kind: .life,
                category: .rent,
                amountMode: .perOccurrence,
                fixedAmount: nil,
                startDate: date(2026, 3, 10),
                recurrenceUnit: .month,
                recurrenceInterval: 1
            )
            context.insert(plan)

            XCTAssertThrowsError(try BillPlanCoordinator(modelContext: context, calendar: calendar)
                .installNewPlan(plan, asOf: date(2026, 3, 20), initialAmount: invalidAmount))
            XCTAssertTrue(try context.fetch(FetchDescriptor<BillPlan>()).isEmpty)
            XCTAssertTrue(try context.fetch(FetchDescriptor<Bill>()).isEmpty)
        }
    }

    @MainActor
    func testZeroFixedAmountRejectedOnlyForNewMonetaryPlans() throws {
        let today = date(2026, 12, 12)
        let (container, plan) = try makePlan(start: today)
        let context = container.mainContext
        let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { today })
        plan.fixedAmount = 0
        XCTAssertThrowsError(try coordinator.installNewPlan(plan, asOf: today)) { error in
            XCTAssertEqual(error as? ValidationError, .invalidAmount)
        }
        XCTAssertTrue(try bills(for: plan, in: context).isEmpty)
        plan.category = .reminder
        plan.fixedAmount = 0
        try coordinator.installNewPlan(plan, asOf: today)
        XCTAssertTrue(try bills(for: plan, in: context).allSatisfy { $0.isReminderItem && $0.isOpen && !$0.amountPending })
    }

    @MainActor
    func testInstallNewPlanSaveFailureLeavesNoPlanOrBills() throws {
        let container = try ModelContainer(
            for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let plan = BillPlan(
            title: "按次计划",
            kind: .life,
            category: .rent,
            amountMode: .perOccurrence,
            fixedAmount: nil,
            startDate: date(2026, 3, 10),
            recurrenceUnit: .month,
            recurrenceInterval: 1
        )
        context.insert(plan)

        XCTAssertThrowsError(try BillPlanCoordinator(modelContext: context, calendar: calendar)
            .installNewPlan(plan, asOf: date(2026, 3, 20), initialAmount: 3_000) {
                throw NSError(domain: "OccurrenceTests", code: 1)
            })

        XCTAssertTrue(try context.fetch(FetchDescriptor<BillPlan>()).isEmpty)
        XCTAssertTrue(try context.fetch(FetchDescriptor<Bill>()).isEmpty)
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

        XCTAssertEqual(try bills(for: plan, in: context).map(\.occurrenceIndex), Array(0...14))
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

        XCTAssertEqual(try bills(for: plan, in: context).map(\.occurrenceIndex), Array(0...14))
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
        let protectedDate = date(2027, 4, 10) // 索引 15，与已有的第 5 期分开。
        let protected = Bill.makeOccurrence(
            plan: plan,
            occurrence: RecurrenceOccurrence(index: 15, scheduledDate: protectedDate),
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
        XCTAssertEqual(bills.map(\.occurrenceIndex), Array(0...14))
        XCTAssertEqual(day(try XCTUnwrap(bills.last?.scheduledDueDate)), "2027-03-31")
        XCTAssertEqual(Set(bills.map(\.occurrenceIndex)).count, 15)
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
    func testOccurrenceLimitStopsGenerationAfterLastPeriod() throws {
        let (container, plan) = try makePlan(start: date(2026, 1, 10))
        plan.occurrenceLimit = 3
        let context = container.mainContext
        let coordinator = BillPlanCoordinator(
            modelContext: context,
            calendar: calendar,
            now: { self.date(2026, 2, 20) }
        )
        try coordinator.reconcile()
        XCTAssertEqual(try bills(for: plan, in: context).map(\.occurrenceIndex), [0, 1, 2])
        XCTAssertTrue(plan.hasGeneratedLastOccurrence)

        // 一年后再对账，也不能超过总期数。
        try BillPlanCoordinator(
            modelContext: context,
            calendar: calendar,
            now: { self.date(2027, 2, 20) }
        ).reconcile()
        XCTAssertEqual(try bills(for: plan, in: context).map(\.occurrenceIndex), [0, 1, 2])
    }

    @MainActor
    func testEditingLimitDownRemovesCleanFutureBeyondLimitAndKeepsHistory() throws {
        let today = date(2026, 3, 20)
        let (container, plan) = try makePlan(start: date(2026, 1, 10))
        let context = container.mainContext
        let coordinator = BillPlanCoordinator(
            modelContext: context,
            calendar: calendar,
            now: { today }
        )
        try coordinator.reconcile()
        XCTAssertEqual(try bills(for: plan, in: context).map(\.occurrenceIndex), Array(0...14))

        try coordinator.replaceFutureInstances(for: plan, from: today, applyFields: {
            $0.occurrenceLimit = 3
        })
        XCTAssertEqual(try bills(for: plan, in: context).map(\.occurrenceIndex), [0, 1, 2])

        try coordinator.replaceFutureInstances(for: plan, from: today, applyFields: {
            $0.occurrenceLimit = nil
        })
        XCTAssertEqual(try bills(for: plan, in: context).count, 15, "改回不限期后恢复未来 12 期")
    }

    @MainActor
    func testPlanEditAfterPrepaidFutureDoesNotDuplicateThatPeriod() throws {
        let today = date(2026, 3, 20)
        let (container, plan) = try makePlan(start: date(2026, 1, 10))
        plan.occurrenceLimit = 6
        let context = container.mainContext
        let coordinator = BillPlanCoordinator(
            modelContext: context,
            calendar: calendar,
            now: { today }
        )
        try coordinator.reconcile()
        let prepaid = try XCTUnwrap(try bills(for: plan, in: context).first { $0.occurrenceIndex == 3 })
        prepaid.paidAmount = prepaid.amount
        try context.save()

        try coordinator.replaceFutureInstances(for: plan, from: today, applyFields: { $0.title = "车贷" })

        let after = try bills(for: plan, in: context)
        XCTAssertEqual(after.map(\.occurrenceIndex), [0, 1, 2, 3, 4, 5])
        XCTAssertEqual(
            Set(after.map { day($0.scheduledDueDate) }).count, after.count,
            "提前还清的未来账期不能在同一天被再生成一次"
        )
        XCTAssertEqual(day(after[4].scheduledDueDate), "2026-05-10")
    }

    @MainActor
    func testMovingFirstDateAroundProcessedSecondPeriodKeepsFirstReminderAndLedger() async throws {
        let today = date(2026, 12, 12)
        for prepaid in [false, true] {
            let (container, plan) = try makePlan(start: date(2026, 12, 20))
            let context = container.mainContext
            plan.occurrenceLimit = 3
            let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { today })
            try coordinator.installNewPlan(plan, asOf: today)
            let original = try bills(for: plan, in: context)
            let oldIDs = original.map(\.id)
            let second = try XCTUnwrap(original.first { $0.occurrenceIndex == 1 })
            if prepaid {
                try PaymentRecordCoordinator(modelContext: context, calendar: calendar, now: { today })
                    .add(to: second, amount: second.amount, paidAt: today)
            } else {
                second.isSkipped = true
                try context.save()
            }
            let scheduler = NotificationScheduler(
                center: UITestNotificationCenterClient(status: .authorized), calendar: calendar, now: { today }
            )
            let notifications = NotificationCoordinator(modelContext: context, scheduler: scheduler, widgetRefresh: { _, _ in })
            let initial = await notifications.reconcile()
            XCTAssertTrue(initial.isSuccessful)
            let newStart = date(2026, 12, 15)
            let removed = try coordinator.replaceFutureInstances(for: plan, from: today) { $0.startDate = newStart }
            XCTAssertEqual(removed, [oldIDs[0], oldIDs[2]])
            await scheduler.cancel(billIDs: Array(removed)).value
            let report = await notifications.reconcile()
            XCTAssertTrue(report.isSuccessful)
            let reminders = await scheduler.upcomingBillReminders(limit: 60)
            let first = try XCTUnwrap(try bills(for: plan, in: context).first { $0.occurrenceIndex == 0 })
            XCTAssertTrue(reminders.contains {
                $0.billID == first.id && $0.kind == .dueToday && self.calendar.isDate($0.fireDate, inSameDayAs: newStart)
            })
            XCTAssertFalse(reminders.contains { removed.contains($0.billID) || $0.billID == second.id })
            try coordinator.reconcile()
            let reopened = ModelContext(container)
            let later = BillPlanCoordinator(modelContext: reopened, calendar: calendar, now: { self.date(2027, 3, 12) })
            try later.reconcile()
            try later.reconcile()
            let rows = try bills(for: plan, in: reopened)
            XCTAssertEqual(rows.map(\.occurrenceIndex), [0, 1, 2])
            XCTAssertEqual(rows.map(\.scheduledDueDate), [newStart, date(2027, 1, 20), date(2027, 2, 15)])
            let retained = try XCTUnwrap(rows.first { $0.id == oldIDs[1] })
            XCTAssertEqual(retained.isSkipped, !prepaid)
            XCTAssertEqual(retained.payments.count, prepaid ? 1 : 0)
            XCTAssertEqual(retained.paidAmount, prepaid ? retained.amount : 0)
        }
    }

    @MainActor
    func testShorteningBeforeSkippedThirdRemovesOnlySecondAndCanExtendAgain() throws {
        let today = date(2026, 12, 12)
        let (container, plan) = try makePlan(start: date(2026, 12, 20))
        let context = container.mainContext
        plan.occurrenceLimit = 3
        let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { today })
        try coordinator.installNewPlan(plan, asOf: today)
        let original = try bills(for: plan, in: context)
        let ids = original.map(\.id)
        original[2].isSkipped = true
        try context.save()
        let removed = try coordinator.replaceFutureInstances(for: plan, from: today) { $0.occurrenceLimit = 1 }
        XCTAssertEqual(removed, [ids[1]])
        try coordinator.reconcile()
        XCTAssertEqual(try bills(for: plan, in: context).map(\.id), [ids[0], ids[2]])
        try coordinator.replaceFutureInstances(for: plan, from: today) { $0.occurrenceLimit = 3 }
        try coordinator.reconcile()
        let extended = try bills(for: plan, in: context)
        XCTAssertEqual(extended.map(\.occurrenceIndex), [0, 1, 2])
        XCTAssertEqual(extended.last?.id, ids[2])
        XCTAssertEqual(extended.last?.isSkipped, true)
    }

    @MainActor
    func testChangingAmountModeKeepsSameDayIDsAndProtectsSkippedPeriod() throws {
        let today = date(2026, 12, 12)
        let (container, plan) = try makePlan(start: date(2026, 12, 20))
        let context = container.mainContext
        plan.occurrenceLimit = 3
        plan.fixedAmount = 100
        let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { today })
        try coordinator.installNewPlan(plan, asOf: today)
        let original = try bills(for: plan, in: context)
        let ids = original.map(\.id)
        original[1].isSkipped = true
        try context.save()
        let removed = try coordinator.replaceFutureInstances(for: plan, from: today) {
            $0.title = "水费"
            $0.amountMode = .perOccurrence
            $0.fixedAmount = nil
        }
        XCTAssertTrue(removed.isEmpty)
        try coordinator.reconcile()
        let pending = try bills(for: plan, in: context)
        XCTAssertEqual(pending.map(\.id), ids)
        XCTAssertEqual(pending.map(\.amount), [0, 100, 0])
        XCTAssertEqual(pending.map(\.amountPending), [true, false, true])
        XCTAssertEqual(pending.map(\.displayName), ["水费", "房租", "水费"])
        XCTAssertGreaterThan(pending[0].updatedAt, today)
        let revision = pending[0].updatedAt
        try coordinator.replaceFutureInstances(for: plan, from: today) {
            $0.amountMode = .fixed
            $0.fixedAmount = 500
        }
        XCTAssertEqual(original.map(\.amount), [500, 100, 500])
        XCTAssertTrue(original.allSatisfy { !$0.isEdited && !$0.amountPending })
        XCTAssertGreaterThan(original[0].updatedAt, revision)
    }

    @MainActor
    func testRenamingAfterMovedFirstPeriodDoesNotAdvanceThirdIntoSkippedMonth() throws {
        let today = date(2026, 12, 12)
        let (container, plan) = try makePlan(start: date(2026, 12, 20))
        let context = container.mainContext
        plan.occurrenceLimit = 3
        let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { today })
        try coordinator.installNewPlan(plan, asOf: today)
        let second = try XCTUnwrap(plan.bills.first { $0.occurrenceIndex == 1 })
        second.isSkipped = true
        try context.save()
        try coordinator.replaceFutureInstances(for: plan, from: today) { $0.startDate = self.date(2026, 12, 25) }
        let ids = try bills(for: plan, in: context).map(\.id)
        let later = date(2027, 1, 10)
        let renamed = try coordinator.replaceFutureInstances(for: plan, from: later) { $0.title = "物业费" }
        XCTAssertTrue(renamed.isEmpty)
        let rows = try bills(for: plan, in: context)
        XCTAssertEqual(rows.map(\.id), ids)
        XCTAssertEqual(rows.map(\.scheduledDueDate), [date(2026, 12, 25), date(2027, 1, 20), date(2027, 2, 25)])
    }

    @MainActor
    func testExtendingAfterShorteningPreservesSkippedPeriodPositionWithoutThirdRow() throws {
        let today = date(2026, 12, 12)
        let (container, plan) = try makePlan(start: date(2026, 12, 20))
        let context = container.mainContext
        plan.occurrenceLimit = 3
        let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { today })
        try coordinator.installNewPlan(plan, asOf: today)
        let second = try XCTUnwrap(plan.bills.first { $0.occurrenceIndex == 1 })
        second.isSkipped = true
        try context.save()
        try coordinator.replaceFutureInstances(for: plan, from: today) { $0.startDate = self.date(2026, 12, 25) }
        try coordinator.replaceFutureInstances(for: plan, from: today) { $0.occurrenceLimit = 2 }
        XCTAssertEqual(try bills(for: plan, in: context).map(\.occurrenceIndex), [0, 1])
        let later = date(2027, 1, 10)
        let reopened = ModelContext(container)
        let saved = try XCTUnwrap(try reopened.fetch(FetchDescriptor<BillPlan>()).first)
        let edit = BillPlanCoordinator(modelContext: reopened, calendar: calendar, now: { later })
        try edit.replaceFutureInstances(for: saved, from: later) { $0.occurrenceLimit = 3 }
        try edit.reconcile()
        let rows = try bills(for: saved, in: reopened)
        XCTAssertEqual(rows.map(\.scheduledDueDate), [date(2026, 12, 25), date(2027, 1, 20), date(2027, 2, 25)])
        XCTAssertEqual(rows.first(where: { $0.isSkipped })?.id, second.id)
    }

    @MainActor
    func testPrefilledFirstPeriodConsumesItsSlotWhenNewStartMovesLater() throws {
        let today = date(2026, 12, 12)
        let (container, plan) = try makePlan(start: date(2026, 12, 20))
        let context = container.mainContext
        plan.occurrenceLimit = 3
        plan.amountMode = .perOccurrence
        plan.fixedAmount = nil
        let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { today })
        try coordinator.installNewPlan(plan, asOf: today, initialAmount: 100)
        let first = try XCTUnwrap(plan.bills.first { $0.occurrenceIndex == 0 })
        try coordinator.replaceFutureInstances(for: plan, from: today) { $0.startDate = self.date(2026, 12, 25) }
        try coordinator.reconcile()
        let rows = try bills(for: plan, in: context)
        XCTAssertEqual(rows.map(\.scheduledDueDate), [date(2026, 12, 20), date(2027, 1, 25), date(2027, 2, 25)])
        XCTAssertEqual(rows.first?.id, first.id)
        XCTAssertEqual(rows.map(\.amount), [100, 0, 0])
        XCTAssertEqual(rows.map(\.amountPending), [false, true, true])
    }

    @MainActor
    func testProcessedFirstPeriodIsCountedOnceWhenMovingStartWithinOrAcrossMonths() throws {
        let today = date(2026, 12, 12)
        let firstDate = date(2026, 12, 20)
        let variants = [
            (1, date(2026, 12, 1), date(2027, 1, 1), date(2027, 2, 1)),
            (1, date(2026, 12, 15), date(2027, 1, 15), date(2027, 2, 15)),
            (1, date(2026, 12, 25), date(2027, 1, 25), date(2027, 2, 25)),
            (2, date(2026, 12, 1), date(2027, 2, 1), date(2027, 4, 1)),
            (2, date(2026, 11, 15), date(2027, 1, 15), date(2027, 3, 15)),
            (2, date(2026, 8, 25), date(2027, 2, 25), date(2027, 4, 25))
        ]
        for (interval, newStart, second, third) in variants {
            for prefilled in [true, false] {
                let (container, plan) = try makePlan(start: firstDate)
                let context = container.mainContext
                plan.occurrenceLimit = 3
                plan.recurrenceInterval = interval
                plan.amountMode = .perOccurrence
                plan.fixedAmount = nil
                let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { today })
                try coordinator.installNewPlan(plan, asOf: today, initialAmount: prefilled ? 100 : nil)
                let first = try XCTUnwrap(plan.bills.first { $0.occurrenceIndex == 0 })
                if !prefilled {
                    first.isSkipped = true
                    try context.save()
                }
                try coordinator.replaceFutureInstances(for: plan, from: today) { $0.startDate = newStart }
                try coordinator.reconcile()
                let rows = try bills(for: plan, in: context)
                XCTAssertEqual(rows.map(\.scheduledDueDate), [firstDate, second, third], "改为 \(newStart)，间隔 \(interval) 月")
                XCTAssertEqual(rows.map(\.occurrenceIndex), [0, 1, 2])
                XCTAssertEqual(rows.first?.id, first.id)
                XCTAssertEqual(rows.first?.isSkipped, !prefilled)
                XCTAssertEqual(rows.first?.amount, prefilled ? 100 : 0)
                XCTAssertTrue(rows.dropFirst().allSatisfy(\.amountPending))
            }
        }
    }

    @MainActor
    func testChangedAnchorKeepsDisplayedThreePeriodsWhenEditingLimitAgain() throws {
        let today = date(2026, 11, 12)
        let (container, plan) = try makePlan(start: date(2026, 10, 31))
        let context = container.mainContext
        plan.occurrenceLimit = 4
        let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { today })
        try coordinator.installNewPlan(plan, asOf: today, skipPastPeriods: true)
        try coordinator.replaceFutureInstances(for: plan, from: today) { $0.startDate = self.date(2026, 11, 28) }
        XCTAssertEqual(plan.installmentCountingBase, 1)
        XCTAssertEqual(plan.displayedOccurrenceLimit, 3)
        let stored = try XCTUnwrap(PlanOccurrenceLimit.storedLimit(shown: 3, offset: plan.installmentCountingBase))
        try coordinator.replaceFutureInstances(for: plan, from: today) { $0.occurrenceLimit = stored }
        try coordinator.reconcile()
        let rows = try bills(for: plan, in: context)
        XCTAssertEqual(rows.map(\.occurrenceIndex), [1, 2, 3])
        XCTAssertEqual(rows.map(\.scheduledDueDate), [date(2026, 11, 28), date(2026, 12, 28), date(2027, 1, 28)])
        XCTAssertEqual(installmentProgressText(plan, now: today, calendar: calendar), "第 1/3 期 · 进行中")
    }

    @MainActor
    func testLegacyOrMisorderedProtectedPeriodRejectsConflictingGridWithoutDataLoss() throws {
        let today = date(2026, 3, 20)
        let start = date(2026, 1, 10)
        for (index, day) in [(-1, date(2026, 5, 15)), (-2, date(2028, 5, 15)), (15, date(2026, 5, 10))] {
            let (container, plan) = try makePlan(start: start)
            let context = container.mainContext
            let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { today })
            try coordinator.installNewPlan(plan, asOf: today)
            let protected = Bill.makeOccurrence(
                plan: plan, occurrence: .init(index: index, scheduledDate: day), calendar: calendar, now: today
            )
            protected.isEdited = true
            protected.amount = 987
            context.insert(protected)
            try context.save()
            let ids = try bills(for: plan, in: context).map(\.id)
            XCTAssertThrowsError(try coordinator.replaceFutureInstances(for: plan, from: today) {
                $0.startDate = self.date(2026, 1, 15)
            }) { error in
                guard case ScheduleIntegrityError.conflictingSchedule = error else { return XCTFail("意外错误：\(error)") }
            }
            XCTAssertEqual(plan.startDate, start)
            try context.save()
            let reopened = ModelContext(container)
            let rows = try bills(for: plan, in: reopened)
            XCTAssertEqual(rows.map(\.id), ids)
            let retained = try XCTUnwrap(rows.first { $0.id == protected.id })
            XCTAssertEqual(retained.amount, 987)
            XCTAssertEqual(retained.scheduledDueDate, day)
        }
    }

    @MainActor
    func testRenamingKeepsIdentityButInvalidatesOldNotificationAction() async throws {
        let today = date(2026, 12, 12)
        let (container, plan) = try makePlan(start: date(2026, 12, 20))
        let context = container.mainContext
        let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { today })
        try coordinator.installNewPlan(plan, asOf: today)
        let first = try XCTUnwrap(plan.bills.first { $0.occurrenceIndex == 0 })
        let stale = NotificationQuickActionPerformer.revision(for: first.updatedAt)
        let removed = try coordinator.replaceFutureInstances(for: plan, from: today) { $0.title = "学费" }
        XCTAssertTrue(removed.isEmpty)
        XCTAssertEqual(first.displayName, "学费")
        let actions = BillQuickActions(
            modelContext: context, notificationScheduler: NotificationScheduler(center: UITestNotificationCenterClient(status: .authorized))
        )
        let result = await NotificationQuickActionPerformer.perform(.markPaid(billID: first.id, revision: stale), actions: actions)
        XCTAssertNil(result.undoToken)
        XCTAssertEqual(first.paidAmount, 0)
        XCTAssertTrue(first.payments.isEmpty)
    }

    @MainActor
    func testSkipAndRestoreReturnNotificationFailuresAfterSaving() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: WidgetSnapshotStore.appGroupID))
        let current = defaults.object(forKey: WidgetSnapshotStore.dataKey)
        let legacy = defaults.object(forKey: WidgetSnapshotStore.legacyDataKey)
        defer {
            defaults.set(current, forKey: WidgetSnapshotStore.dataKey)
            defaults.set(legacy, forKey: WidgetSnapshotStore.legacyDataKey)
        }
        let today = date(2026, 12, 12)
        let (container, plan) = try makePlan(start: date(2026, 12, 20))
        let context = container.mainContext
        plan.occurrenceLimit = 2
        try BillPlanCoordinator(modelContext: context, calendar: calendar, now: { today })
            .installNewPlan(plan, asOf: today)
        let first = try XCTUnwrap(plan.bills.first { $0.occurrenceIndex == 0 })
        let scheduler = NotificationScheduler(
            center: UITestNotificationCenterClient(status: .authorized, failsToAdd: true),
            calendar: calendar, now: { today }
        )
        let skipped = try await BillOccurrenceSkipping.skip(first, modelContext: context, notificationScheduler: scheduler)
        XCTAssertTrue(first.isSkipped)
        XCTAssertTrue(skipped.failures.contains { $0.stage == .add && $0.billID != first.id })
        let revision = first.updatedAt
        let restored = try await BillOccurrenceSkipping.restore(first, modelContext: context, notificationScheduler: scheduler)
        XCTAssertFalse(first.isSkipped)
        XCTAssertGreaterThan(first.updatedAt, revision)
        XCTAssertTrue(restored.failures.contains { $0.stage == .add && $0.billID == first.id })
        let reopened = ModelContext(container)
        XCTAssertEqual(try bills(for: plan, in: reopened).first?.isSkipped, false)
    }

    @MainActor
    func testMovingRecurringStartToTodayIncludesTodayOnlyOnce() throws {
        let today = date(2026, 12, 12)
        let (container, plan) = try makePlan(start: date(2026, 12, 20))
        let context = container.mainContext
        plan.occurrenceLimit = 3
        let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { today })
        try coordinator.installNewPlan(plan, asOf: today)
        try coordinator.replaceFutureInstances(for: plan, from: today) { $0.startDate = today }
        let ids = try bills(for: plan, in: context).map(\.id)
        let removed = try coordinator.replaceFutureInstances(for: plan, from: today) { $0.reminderHour = 12 }
        XCTAssertTrue(removed.isEmpty)
        try coordinator.reconcile()
        let rows = try bills(for: plan, in: context)
        XCTAssertEqual(rows.map(\.id), ids)
        XCTAssertEqual(rows.map(\.scheduledDueDate), [today, date(2027, 1, 12), date(2027, 2, 12)])
    }

    private enum PeriodState: CaseIterable { case open, paid, skipped }

    @MainActor
    func testMovingRepaymentDayKeepsExactlyOnePeriodInTheCurrentMonth() throws {
        let today = date(2026, 12, 12)
        let cases: [(old: Int, new: Int, state: PeriodState, december: Int)] = [
            (25, 10, .open, 25), (25, 12, .open, 12), (20, 25, .open, 25), (10, 25, .open, 10), (12, 25, .open, 12),
            (10, 25, .paid, 10), (10, 25, .skipped, 10), (20, 15, .paid, 20), (20, 25, .skipped, 20),
            (1, 25, .open, 1), (1, 25, .paid, 1), (1, 25, .skipped, 1), (25, 1, .open, 25), (25, 1, .paid, 25)
        ]
        for interval in 1...3 {
            for item in cases {
                let message = "每 \(interval) 个月，\(item.old) 号改 \(item.new) 号，\(item.state)"
                let (container, plan) = try makePlan(start: date(2026, 12 - interval, item.old))
                let context = container.mainContext
                plan.recurrenceInterval = interval
                plan.occurrenceLimit = 5
                var now = today
                let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { now })
                try coordinator.reconcile()
                let original = try bills(for: plan, in: context)
                original[0].paidAmount = original[0].amount
                if item.state == .paid { original[1].paidAmount = original[1].amount }
                original[1].isSkipped = item.state == .skipped
                try context.save()

                try coordinator.replaceFutureInstances(for: plan, from: today) {
                    $0.startDate = self.date(2026, 12 - interval, item.new)
                }
                try coordinator.reconcile()
                let expected = [date(2026, 12 - interval, item.old), date(2026, 12, item.december)]
                    + (1...3).map { date(2026, 12 + interval * $0, item.new) }
                var rows = try bills(for: plan, in: context)
                XCTAssertEqual(rows.map(\.scheduledDueDate), expected, message)
                XCTAssertEqual(rows.map(\.dueDate), expected, message)
                XCTAssertEqual(rows.map(\.occurrenceIndex), Array(0...4), message)
                if item.december == item.old { XCTAssertEqual(rows[1].id, original[1].id, message) }

                now = date(2029, 1, 1)
                try coordinator.reconcile()
                rows = try bills(for: plan, in: context)
                XCTAssertEqual(rows.map(\.scheduledDueDate), expected, message)
            }
        }
    }

    @MainActor
    func testChangingStatementDayOrDaysKeepsOnePeriodPerMonth() throws {
        typealias Rule = (day: Int, days: Int)
        let cases: [(today: Date, old: Rule, new: Rule, paid: Bool, expected: [Date])] = [
            (date(2026, 12, 12), (5, 20), (20, 20), false,
             [date(2026, 11, 25), date(2026, 12, 25), date(2027, 1, 9), date(2027, 2, 9)]),
            (date(2026, 12, 12), (5, 20), (8, 20), false,
             [date(2026, 11, 25), date(2026, 12, 28), date(2027, 1, 28), date(2027, 2, 28)]),
            (date(2026, 12, 26), (5, 20), (8, 20), true,
             [date(2026, 11, 25), date(2026, 12, 25), date(2027, 1, 28), date(2027, 2, 28)]),
            (date(2026, 12, 12), (5, 20), (5, 5), false,
             [date(2026, 11, 25), date(2026, 12, 25), date(2027, 1, 10), date(2027, 2, 10)]),
            (date(2026, 12, 12), (5, 5), (5, 20), true,
             [date(2026, 11, 10), date(2026, 12, 10), date(2027, 1, 25), date(2027, 2, 25)]),
            (date(2026, 12, 12), (5, 5), (5, 20), false,
             [date(2026, 11, 10), date(2026, 12, 10), date(2027, 1, 25), date(2027, 2, 25)])
        ]
        for item in cases {
            let message = "账单日 \(item.old) 改 \(item.new)，今天 \(day(item.today))"
            let created = date(2026, 11, 1)
            let (container, plan) = try makePlan(start: try XCTUnwrap(DayOfMonth.firstDueDate(
                statementDay: item.old.day, daysAfter: item.old.days, today: created, calendar: calendar
            )))
            let context = container.mainContext
            plan.kind = .creditCard
            plan.category = .creditCard
            plan.occurrenceLimit = 4
            plan.dueDaysAfterStatement = item.old.days
            PlanStatementCard.apply(to: plan, statementDay: item.old.day, context: context)
            let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { item.today })
            try coordinator.installNewPlan(plan, asOf: created)
            let december = try XCTUnwrap(try bills(for: plan, in: context).first { $0.occurrenceIndex == 1 })
            if item.paid { december.paidAmount = december.amount }
            try context.save()
            let start = try XCTUnwrap(DayOfMonth.firstDueDate(
                statementDay: item.new.day, daysAfter: item.new.days, today: item.today, calendar: calendar
            ))
            try coordinator.replaceFutureInstances(for: plan, from: item.today) {
                $0.startDate = start
                $0.dueDaysAfterStatement = item.new.days
                PlanStatementCard.apply(to: $0, statementDay: item.new.day, context: context)
            }
            try coordinator.reconcile()
            let rows = try bills(for: plan, in: context)
            XCTAssertEqual(rows.map(\.scheduledDueDate), item.expected, message)
            XCTAssertEqual(rows.map(\.occurrenceIndex), Array(0...3), message)
        }
    }

    @MainActor
    func testChangingStatementRuleFollowsTheStatementInsteadOfTheDueMonth() throws {
        typealias Rule = (day: Int, days: Int?)
        let cases: [(created: Date, today: Date, old: Rule, new: Rule, expected: [Date])] = [
            (date(2026, 2, 5), date(2026, 4, 5), (10, 25), (10, 20), [date(2026, 3, 7), date(2026, 4, 4), date(2026, 4, 30), date(2026, 5, 30)]),
            (date(2026, 2, 1), date(2026, 4, 2), (10, 20), (10, 25), [date(2026, 3, 2), date(2026, 3, 30), date(2026, 5, 5), date(2026, 6, 4)]),
            (date(2026, 3, 1), date(2026, 5, 6), (3, nil), (10, 20), [date(2026, 3, 3), date(2026, 4, 3), date(2026, 5, 3), date(2026, 5, 30)]),
            (date(2026, 6, 4), date(2026, 6, 4), (7, 16), (7, 25), [date(2026, 7, 2), date(2026, 8, 1), date(2026, 9, 1), date(2026, 10, 2)])
        ]
        for item in cases {
            let message = "\(item.old) 改 \(item.new)，今天 \(day(item.today))"
            let first = item.old.days.flatMap {
                DayOfMonth.firstDueDate(statementDay: item.old.day, daysAfter: $0, today: item.created, calendar: calendar)
            } ?? date(2026, 3, item.old.day)
            let (container, plan) = try makePlan(start: first)
            let context = container.mainContext
            plan.kind = .creditCard
            plan.category = .creditCard
            plan.dueDaysAfterStatement = item.old.days
            if item.old.days != nil { PlanStatementCard.apply(to: plan, statementDay: item.old.day, context: context) }
            let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { item.today })
            try coordinator.installNewPlan(plan, asOf: item.created)
            try coordinator.reconcile()
            for bill in try bills(for: plan, in: context) where bill.scheduledDueDate <= item.today { bill.paidAmount = bill.amount }
            try context.save()

            let days = try XCTUnwrap(item.new.days)
            let start = try XCTUnwrap(DayOfMonth.firstDueDate(
                statementDay: item.new.day, daysAfter: days, today: item.today, calendar: calendar
            ))
            try coordinator.replaceFutureInstances(for: plan, from: item.today) {
                $0.startDate = start
                $0.dueDaysAfterStatement = days
                PlanStatementCard.apply(to: $0, statementDay: item.new.day, context: context)
            }
            try coordinator.reconcile()
            let rows = try bills(for: plan, in: context)
            XCTAssertEqual(rows.prefix(4).map(\.scheduledDueDate), item.expected, message)
            XCTAssertEqual(rows.map(\.occurrenceIndex), Array(0..<rows.count), message)
        }
    }

    @MainActor
    func testTurningPlanIntoOneTimeAlwaysLeavesTheChosenDateOpen() throws {
        let today = date(2026, 12, 12)
        for (chosen, expected) in [(date(2026, 12, 25), [date(2026, 12, 25)]), (date(2027, 1, 20), [date(2027, 1, 20)])] {
            let (container, plan) = try makePlan(start: date(2026, 7, 25))
            let context = container.mainContext
            let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { today })
            try coordinator.reconcile()
            for bill in try bills(for: plan, in: context) where bill.scheduledDueDate <= today { bill.paidAmount = bill.amount }
            try context.save()
            try coordinator.replaceFutureInstances(for: plan, from: today) {
                $0.recurrenceUnit = .none
                $0.startDate = chosen
            }
            try coordinator.reconcile()
            XCTAssertEqual(try bills(for: plan, in: context).filter(\.isOpen).map(\.dueDate), expected)
            XCTAssertEqual(try bills(for: plan, in: context).filter { !$0.isOpen }.count, 5)
        }
    }

    @MainActor
    func testOneTimeConflictWithMovedHistoryCannotRemoveAnUnpaidBill() throws {
        let start = date(2026, 11, 25)
        let today = date(2026, 12, 12)
        let next = date(2026, 12, 25)
        for (paid, skip, day) in [(100, false, 25), (30, false, 25), (0, true, 25), (0, false, 25), (100, false, 24)] {
            let (container, plan) = try makePlan(start: start)
            let context = container.mainContext
            plan.fixedAmount = 100
            let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { today })
            try coordinator.reconcile()
            let original = try bills(for: plan, in: context)
            let ids = original.map(\.id)
            let history = try XCTUnwrap(original.first)
            if paid > 0 {
                try PaymentRecordCoordinator(modelContext: context, calendar: calendar, now: { today })
                    .add(to: history, amount: Decimal(paid), paidAt: start)
            }
            let moved = date(2026, 12, day)
            if day == 25 {
                XCTAssertThrowsError(try BillEditTransaction.perform(bill: history, modelContext: context) {
                    history.dueDate = moved
                }) { error in
                    guard case ScheduleIntegrityError.conflictingSchedule = error else { return XCTFail("错误类型不符") }
                }
                XCTAssertEqual(history.dueDate, start)
            }
            history.dueDate = moved
            history.isEdited = true
            history.isSkipped = skip
            try context.save()
            let payments = history.payments.map(\.id)
            XCTAssertThrowsError(try coordinator.replaceFutureInstances(for: plan, from: today, applyFields: {
                $0.recurrenceUnit = .none
                $0.startDate = moved
                $0.fixedAmount = 350
            }, save: { XCTFail("日期冲突时不得保存") })) { error in
                guard case ScheduleIntegrityError.conflictingSchedule = error else { return XCTFail("意外错误：\(error)") }
            }
            XCTAssertEqual(plan.recurrenceUnit, .month)
            XCTAssertEqual(plan.startDate, start)
            XCTAssertEqual(plan.fixedAmount, 100)
            XCTAssertEqual(try bills(for: plan, in: context).map(\.id), ids)
            try coordinator.reconcile()
            try context.save()
            let reopened = ModelContext(container)
            let rows = try bills(for: plan, in: reopened)
            XCTAssertEqual(rows.map(\.id), ids)
            let saved = try XCTUnwrap(rows.first)
            XCTAssertEqual(saved.scheduledDueDate, start)
            XCTAssertEqual(saved.dueDate, moved)
            XCTAssertEqual(saved.isSkipped, skip)
            XCTAssertEqual(saved.paidAmount, Decimal(paid))
            XCTAssertEqual(saved.payments.map(\.id), payments)
            let unpaid = try XCTUnwrap(rows.dropFirst().first)
            XCTAssertEqual(unpaid.dueDate, next)
            XCTAssertEqual(unpaid.amount, 100)
            XCTAssertTrue(unpaid.isOpen)
        }
    }

    @MainActor
    func testOneTimeKeepsTheUnpaidBillWhenMovedHistoryFallsOnAnotherDay() throws {
        let start = date(2026, 11, 25)
        let today = date(2026, 12, 12)
        let chosen = date(2026, 12, 25)
        let (container, plan) = try makePlan(start: start)
        let context = container.mainContext
        let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { today })
        plan.fixedAmount = 100
        try coordinator.reconcile()
        let original = try bills(for: plan, in: context)
        let history = try XCTUnwrap(original.first)
        let ids = original.prefix(2).map(\.id)
        try PaymentRecordCoordinator(modelContext: context, calendar: calendar, now: { today })
            .add(to: history, amount: 100, paidAt: start)
        history.dueDate = date(2026, 12, 24)
        history.isEdited = true
        try context.save()
        let removed = try coordinator.replaceFutureInstances(for: plan, from: today) {
            $0.recurrenceUnit = .none
            $0.startDate = chosen
            $0.fixedAmount = 350
        }
        try coordinator.reconcile()
        let rows = try bills(for: plan, in: context)
        XCTAssertTrue(removed.isDisjoint(with: ids))
        XCTAssertEqual(rows.map(\.id), ids)
        XCTAssertEqual(rows.map(\.amount), [100, 350])
        XCTAssertEqual(rows.filter(\.isOpen).map(\.dueDate), [chosen])
    }

    @MainActor
    func testSwitchingToOneTimeKeepsHandledBillInsteadOfItsCleanDuplicate() throws {
        let today = date(2026, 12, 12)
        let chosen = date(2026, 12, 25)
        for partiallyPaid in [true, false] {
            let (container, plan) = try makePlan(start: date(2026, 11, 25))
            let context = container.mainContext
            plan.fixedAmount = 100
            let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { today })
            try coordinator.reconcile()
            let original = try bills(for: plan, in: context)
            let first = try XCTUnwrap(original.first)
            let key = first.occurrenceKey
            let futureIDs = Set(original.dropFirst().map(\.id))
            XCTAssertEqual(original.dropFirst().first?.dueDate, chosen)
            if partiallyPaid {
                try PaymentRecordCoordinator(modelContext: context, calendar: calendar, now: { today })
                    .add(to: first, amount: 30, paidAt: today)
            } else {
                first.amount = 90
                first.isEdited = true
                try context.save()
            }

            let removed = try coordinator.replaceFutureInstances(for: plan, from: today) {
                $0.recurrenceUnit = .none
                $0.startDate = chosen
            }
            try coordinator.reconcile()
            let rows = try bills(for: plan, in: context)
            XCTAssertEqual(removed, futureIDs)
            XCTAssertEqual(rows.map(\.id), [first.id])
            XCTAssertEqual(rows.map(\.occurrenceKey), [key])
            XCTAssertEqual(rows.map(\.dueDate), [chosen])
            XCTAssertEqual(first.payments.map(\.amount), partiallyPaid ? [30] : [])
            XCTAssertEqual(first.amount - first.paidAmount, partiallyPaid ? 70 : 90)
        }
    }

    @MainActor
    func testBackdatingReusedOneTimeBillKeepsTheUnpaidBillAndSettledHistory() throws {
        let paidDate = date(2026, 11, 25)
        let today = date(2026, 12, 12)
        let future = date(2026, 12, 25)
        let past = date(2026, 12, 5)
        let (container, plan) = try makePlan(start: paidDate, recurrence: .none)
        let context = container.mainContext
        plan.fixedAmount = 100
        let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { today })
        try coordinator.reconcile()
        let paid = try XCTUnwrap(plan.bills.first)
        let payment = try PaymentRecordCoordinator(modelContext: context, calendar: calendar, now: { today })
            .add(to: paid, amount: 100, paidAt: paidDate)
        try coordinator.replaceFutureInstances(for: plan, from: today) { $0.startDate = future }
        let unpaid = try XCTUnwrap(plan.bills.first(where: \.isOpen))
        let key = unpaid.occurrenceKey

        XCTAssertThrowsError(try coordinator.replaceFutureInstances(for: plan, from: today) { $0.startDate = paidDate })
        XCTAssertEqual(plan.startDate, future)
        XCTAssertEqual(unpaid.dueDate, future)
        let removed = try coordinator.replaceFutureInstances(for: plan, from: today) {
            $0.startDate = past
            $0.fixedAmount = 350
        }
        try coordinator.reconcile()
        let rows = try bills(for: plan, in: context)
        XCTAssertTrue(removed.isEmpty)
        XCTAssertEqual(rows.map(\.id), [paid.id, unpaid.id])
        XCTAssertEqual(rows.map(\.dueDate), [paidDate, past])
        XCTAssertEqual(rows.map(\.amount), [100, 350])
        XCTAssertEqual(paid.payments.map(\.id), [payment.id])
        XCTAssertEqual(unpaid.occurrenceKey, key)
        XCTAssertEqual(unpaid.scheduledDueDate, past)
        XCTAssertTrue(unpaid.isOverdue(now: today, calendar: calendar))
    }

    @MainActor
    func testReusingSettledOneTimePlanCreatesTheNewDateAndKeepsHistory() throws {
        var now = date(2026, 12, 21)
        let (container, plan) = try makePlan(start: date(2026, 12, 20))
        let context = container.mainContext
        plan.recurrenceUnit = .none
        let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { now })
        try coordinator.reconcile()
        let paid = try XCTUnwrap(try bills(for: plan, in: context).first)
        paid.paidAmount = paid.amount
        try context.save()

        try coordinator.replaceFutureInstances(for: plan, from: now) { $0.title = "只改名" }
        XCTAssertEqual(try bills(for: plan, in: context).count, 1)
        try coordinator.replaceFutureInstances(for: plan, from: now) {
            $0.startDate = self.date(2027, 12, 20)
            $0.fixedAmount = 3_200
        }
        var rows = try bills(for: plan, in: context)
        XCTAssertEqual(rows.map(\.dueDate), [date(2026, 12, 20), date(2027, 12, 20)])
        XCTAssertEqual(rows.last?.amount, 3_200)

        now = date(2028, 1, 2)
        try coordinator.replaceFutureInstances(for: plan, from: now) {
            $0.startDate = self.date(2028, 1, 20)
            $0.fixedAmount = 2_800
        }
        rows = try bills(for: plan, in: context)
        XCTAssertEqual(rows.map(\.dueDate), [date(2026, 12, 20), date(2028, 1, 20)], "逾期后再改日期也要生效")
        XCTAssertEqual(rows.last?.amount, 2_800)
        XCTAssertEqual(rows.first?.amount, paid.amount)
    }

    @MainActor
    func testStoppedOneTimePlanFollowsEveryDateChange() throws {
        let today = date(2026, 12, 21)
        let (container, plan) = try makePlan(start: date(2026, 12, 20))
        let context = container.mainContext
        plan.recurrenceUnit = .none
        let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { today })
        try coordinator.reconcile()
        _ = try coordinator.stopPlan(plan, asOf: today)
        for chosen in [date(2027, 1, 20), date(2027, 2, 20)] {
            try coordinator.replaceFutureInstances(for: plan, from: today) { $0.startDate = chosen }
            XCTAssertEqual(try bills(for: plan, in: context).map(\.dueDate), [chosen])
        }
    }

    @MainActor
    func testOneTimeDateFromPlanWithSkippedLeadingPeriodIsNotDuplicated() throws {
        var now = date(2026, 11, 12)
        let (container, plan) = try makePlan(start: date(2026, 10, 31))
        let context = container.mainContext
        let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { now })
        try coordinator.installNewPlan(plan, asOf: now, skipPastPeriods: true)
        try coordinator.replaceFutureInstances(for: plan, from: now) {
            $0.recurrenceUnit = .none
            $0.startDate = self.date(2026, 12, 31)
        }
        XCTAssertEqual(try bills(for: plan, in: context).map(\.dueDate), [date(2026, 12, 31)])
        now = date(2027, 1, 2)
        try coordinator.replaceFutureInstances(for: plan, from: now) { $0.startDate = self.date(2027, 1, 20) }
        XCTAssertEqual(try bills(for: plan, in: context).map(\.dueDate), [date(2027, 1, 20)])
    }

    @MainActor
    func testChangingRecurrenceAfterPayingAheadStartsOnTheChosenDate() throws {
        let today = date(2026, 12, 12)
        let cases: [(start: Date, unit: RecurrenceUnit, newUnit: RecurrenceUnit, chosen: Date)] = [
            (date(2026, 12, 20), .none, .year, date(2027, 12, 20)),
            (date(2025, 12, 25), .year, .month, date(2027, 1, 10)),
            (date(2026, 10, 25), .month, .year, date(2027, 3, 10))
        ]
        for item in cases {
            let (container, plan) = try makePlan(start: item.start)
            let context = container.mainContext
            plan.recurrenceUnit = item.unit
            let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { today })
            try coordinator.reconcile()
            for bill in try bills(for: plan, in: context) where bill.scheduledDueDate < date(2027, 1, 1) { bill.paidAmount = bill.amount }
            try context.save()
            try coordinator.replaceFutureInstances(for: plan, from: today) {
                $0.recurrenceUnit = item.newUnit
                $0.startDate = item.chosen
            }
            XCTAssertEqual(try bills(for: plan, in: context).first(where: \.isOpen)?.dueDate, item.chosen, "\(item.unit) 改 \(item.newUnit)")
        }
    }

    @MainActor
    func testMovingDayOntoAnIndividuallyMovedBillDoesNotDoubleThatDay() throws {
        let today = date(2026, 12, 12)
        let (container, plan) = try makePlan(start: date(2026, 11, 25))
        let context = container.mainContext
        let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { today })
        try coordinator.reconcile()
        let rows = try bills(for: plan, in: context)
        rows[0].paidAmount = rows[0].amount
        rows[1].dueDate = date(2027, 1, 3)
        rows[1].isEdited = true
        try context.save()
        try coordinator.replaceFutureInstances(for: plan, from: today) { $0.startDate = self.date(2027, 1, 3) }
        XCTAssertEqual(
            try bills(for: plan, in: context).prefix(4).map(\.dueDate),
            [date(2026, 11, 25), date(2027, 1, 3), date(2027, 2, 3), date(2027, 3, 3)]
        )
    }

    @MainActor
    func testFirstDateThatWouldShiftAHandledPeriodToAnotherMonthIsRejected() throws {
        let today = date(2026, 2, 8)
        let (container, plan) = try makePlan(start: date(2026, 3, 4))
        let context = container.mainContext
        let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { today })
        try coordinator.reconcile()
        let paidAhead = try bills(for: plan, in: context)[2]
        paidAhead.paidAmount = paidAhead.amount
        try context.save()
        let before = try bills(for: plan, in: context).map(\.dueDate)
        XCTAssertThrowsError(try coordinator.replaceFutureInstances(for: plan, from: today) {
            $0.startDate = self.date(2026, 2, 16)
        })
        XCTAssertEqual(try bills(for: plan, in: context).map(\.dueDate), before)
    }

    @MainActor
    func testMovingBetweenMonthEndDaysNeitherDropsNorRepeatsShortMonths() throws {
        let cases: [(old: Int, new: Int, today: Date, paid: Bool, expected: [Date])] = [
            (31, 5, date(2027, 2, 10), false, [date(2027, 1, 31), date(2027, 2, 28), date(2027, 3, 5), date(2027, 4, 5)]),
            (5, 31, date(2027, 2, 10), true, [date(2027, 1, 5), date(2027, 2, 5), date(2027, 3, 31), date(2027, 4, 30)]),
            (5, 31, date(2027, 2, 3), false, [date(2027, 1, 5), date(2027, 2, 28), date(2027, 3, 31), date(2027, 4, 30)]),
            (31, 29, date(2027, 1, 30), false, [date(2026, 12, 31), date(2027, 1, 31), date(2027, 2, 28), date(2027, 3, 29)]),
            (30, 31, date(2027, 2, 28), false, [date(2027, 1, 30), date(2027, 2, 28), date(2027, 3, 31), date(2027, 4, 30)])
        ]
        for item in cases {
            let message = "\(item.old) 号改 \(item.new) 号，今天 \(day(item.today))"
            let (container, plan) = try makePlan(start: date(2026, 10, item.old))
            let context = container.mainContext
            let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { item.today })
            try coordinator.reconcile()
            let month = try XCTUnwrap(calendar.dateInterval(of: .month, for: item.today))
            for bill in try bills(for: plan, in: context) where bill.scheduledDueDate < month.start
                || (item.paid && month.contains(bill.scheduledDueDate)) {
                bill.paidAmount = bill.amount
            }
            try context.save()
            try coordinator.replaceFutureInstances(for: plan, from: item.today) { $0.startDate = self.date(2026, 10, item.new) }
            try coordinator.reconcile()
            let first = try XCTUnwrap(item.expected.first)
            let rows = try bills(for: plan, in: context).filter { $0.scheduledDueDate >= first }
            XCTAssertEqual(rows.prefix(4).map(\.scheduledDueDate), item.expected, message)
        }
    }

    @MainActor
    func testMovingRepaymentDayTwiceAndBackRestoresTheOriginalDates() throws {
        let today = date(2026, 12, 12)
        let (container, plan) = try makePlan(start: date(2026, 7, 25))
        let context = container.mainContext
        plan.occurrenceLimit = 12
        let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { today })
        try coordinator.reconcile()
        let original = try bills(for: plan, in: context)
        original.prefix(5).forEach { $0.paidAmount = $0.amount }
        try context.save()
        let dates = original.map(\.scheduledDueDate)
        let december = original[5].id
        for (day, decemberDay) in [(10, 25), (5, 25), (25, 25), (10, 25), (28, 28), (25, 25)] {
            try coordinator.replaceFutureInstances(for: plan, from: today) { $0.startDate = self.date(2026, 7, day) }
            try coordinator.reconcile()
            let rows = try bills(for: plan, in: context)
            XCTAssertEqual(rows.map(\.occurrenceIndex), Array(0...11), "改到 \(day) 号")
            XCTAssertEqual(
                rows.map(\.scheduledDueDate),
                dates.prefix(5) + [date(2026, 12, decemberDay)] + (1...6).map { date(2026, 12 + $0, day) },
                "改到 \(day) 号"
            )
            if day == 5 { XCTAssertEqual(rows[5].id, december) }
        }
        XCTAssertEqual(try bills(for: plan, in: context).map(\.scheduledDueDate), dates)
    }

    @MainActor
    func testPeriodKeptOnItsOldDateStillFollowsEveryOtherPlanChange() throws {
        let today = date(2026, 12, 12)
        let (container, plan) = try makePlan(start: date(2026, 11, 25))
        let context = container.mainContext
        plan.occurrenceLimit = 2
        let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { today })
        try coordinator.installNewPlan(plan, asOf: today)
        let kept = try XCTUnwrap(try bills(for: plan, in: context).last)
        let revision = kept.updatedAt
        let removed = try coordinator.replaceFutureInstances(for: plan, from: today) {
            $0.startDate = self.date(2026, 11, 10)
            $0.title = "车贷"
            $0.category = .carLoan
            $0.fixedAmount = 2_000
            $0.note = "新备注"
            $0.reminderOffsetsRaw = "1"
            $0.reminderHour = 20
        }
        XCTAssertTrue(removed.isEmpty)
        XCTAssertEqual(try bills(for: plan, in: context).last?.id, kept.id)
        XCTAssertEqual(kept.dueDate, date(2026, 12, 25))
        XCTAssertEqual(kept.title, "车贷")
        XCTAssertEqual(kept.category, .carLoan)
        XCTAssertEqual(kept.amount, 2_000)
        XCTAssertEqual(kept.note, "新备注")
        XCTAssertGreaterThan(kept.updatedAt, revision)
        let reminder = BillReminderSnapshot(bill: kept)
        XCTAssertEqual(reminder.reminderOffsets, [1])
        XCTAssertEqual(reminder.reminderHour, 20)
        try coordinator.replaceFutureInstances(for: plan, from: today) {
            $0.amountMode = .perOccurrence
            $0.fixedAmount = nil
        }
        XCTAssertTrue(kept.amountPending)
        XCTAssertEqual(kept.amount, 0)
        XCTAssertFalse(kept.isEdited)
        try coordinator.replaceFutureInstances(for: plan, from: today) { $0.occurrenceLimit = 1 }
        XCTAssertEqual(try bills(for: plan, in: context).map(\.scheduledDueDate), [date(2026, 11, 25)])
    }

    @MainActor
    func testPlanWithKeptPeriodSurvivesBackupRoundTrip() throws {
        var now = date(2026, 12, 12)
        for (old, new, paid) in [(25, 10, false), (10, 25, true)] {
            now = date(2026, 12, 12)
            let (container, plan) = try makePlan(start: date(2026, 7, old))
            let context = container.mainContext
            plan.occurrenceLimit = 24
            let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { now })
            try coordinator.reconcile()
            let payments = PaymentRecordCoordinator(modelContext: context, calendar: calendar, now: { now })
            for bill in try bills(for: plan, in: context) where paid && bill.scheduledDueDate <= now {
                try payments.add(to: bill, amount: bill.amount, paidAt: bill.dueDate)
            }
            try coordinator.replaceFutureInstances(for: plan, from: now) { $0.startDate = self.date(2026, 7, new) }
            let data = try BillBackupService.exportData(modelContext: context, now: now)
            let target = try ModelContainer(
                for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
                configurations: ModelConfiguration(isStoredInMemoryOnly: true)
            )
            try BillBackupService.restore(BillBackupService.decode(data, systemTimeZone: BeijingTime.zone), modelContext: target.mainContext)
            let restored = try XCTUnwrap(try target.mainContext.fetch(FetchDescriptor<BillPlan>()).first)
            let other = BillPlanCoordinator(modelContext: target.mainContext, calendar: calendar, now: { now })
            for later in [date(2026, 12, 12), date(2027, 2, 3), date(2029, 1, 1)] {
                now = later
                try coordinator.reconcile()
                try other.reconcile()
                let source = try bills(for: plan, in: context), copy = try bills(for: restored, in: target.mainContext)
                XCTAssertEqual(copy.map(\.occurrenceKey), source.map(\.occurrenceKey))
                XCTAssertEqual(copy.map(\.scheduledDueDate), source.map(\.scheduledDueDate))
                XCTAssertEqual(copy.map(\.dueDate), source.map(\.dueDate))
                XCTAssertEqual(copy.map(\.isOpen), source.map(\.isOpen))
            }
            XCTAssertEqual(try bills(for: plan, in: context).count, 24)
            XCTAssertEqual(
                try bills(for: plan, in: context).filter { calendar.isDate($0.dueDate, equalTo: date(2026, 12, 1), toGranularity: .month) }.count, 1
            )
        }
    }

    @MainActor
    func testMovingYearlyDayKeepsThisYearsUnpaidPeriod() throws {
        let cases: [(today: Date, old: Date, new: Date, paid: Bool, expected: [Date])] = [
            (date(2026, 12, 12), date(2025, 12, 25), date(2025, 12, 10), false, [date(2025, 12, 25), date(2026, 12, 25), date(2027, 12, 10)]),
            (date(2026, 12, 12), date(2025, 12, 10), date(2025, 12, 25), true, [date(2025, 12, 10), date(2026, 12, 10), date(2027, 12, 25)]),
            (date(2026, 12, 12), date(2025, 12, 20), date(2025, 12, 25), false, [date(2025, 12, 20), date(2026, 12, 25), date(2027, 12, 25)]),
            (date(2026, 12, 12), date(2025, 12, 25), date(2026, 1, 5), false, [date(2025, 12, 25), date(2027, 1, 5), date(2028, 1, 5)]),
            (date(2026, 11, 12), date(2025, 12, 25), date(2026, 11, 10), false, [date(2025, 12, 25), date(2026, 12, 25), date(2027, 11, 10)]),
            (date(2026, 2, 12), date(2025, 2, 20), date(2025, 9, 10), false, [date(2025, 2, 20), date(2026, 9, 10), date(2027, 9, 10)])
        ]
        for item in cases {
            let today = item.today
            let (container, plan) = try makePlan(start: item.old, recurrence: .year)
            let context = container.mainContext
            plan.occurrenceLimit = 3
            let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { today })
            try coordinator.reconcile()
            if item.paid {
                try bills(for: plan, in: context).prefix(2).forEach { $0.paidAmount = $0.amount }
                try context.save()
            }
            try coordinator.replaceFutureInstances(for: plan, from: today) { $0.startDate = item.new }
            try coordinator.reconcile()
            XCTAssertEqual(try bills(for: plan, in: context).map(\.scheduledDueDate), item.expected)
        }
    }

    @MainActor
    func testEditingOneTimePlanAfterDueDateUpdatesItsOnlyOpenBill() throws {
        let today = date(2026, 12, 23)
        for due in [date(2026, 12, 20), today] {
            let (container, plan) = try makePlan(start: due, recurrence: .none)
            let context = container.mainContext
            let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { today })
            try coordinator.installNewPlan(plan, asOf: due)
            let bill = try XCTUnwrap(plan.bills.first)
            let key = bill.occurrenceKey
            let revision = bill.updatedAt
            for (start, amount) in [(date(2027, 1, 20), Decimal(2_800)), (date(2026, 12, 21), 2_900), (date(2027, 3, 5), 3_100)] {
                try coordinator.replaceFutureInstances(for: plan, from: today) {
                    $0.title = "平安车险"
                    $0.category = .insurance
                    $0.startDate = start
                    $0.fixedAmount = amount
                    $0.note = "电子保单"
                }
                try coordinator.reconcile()
                let rows = try bills(for: plan, in: context)
                XCTAssertEqual(rows.map(\.dueDate), [start])
                XCTAssertEqual(rows.map(\.scheduledDueDate), [start])
                XCTAssertEqual(rows.map(\.amount), [amount])
                XCTAssertEqual(rows.map(\.displayName), ["平安车险"])
                XCTAssertEqual(rows.map(\.category), [.insurance])
                XCTAssertEqual(rows.map(\.note), ["电子保单"])
                XCTAssertEqual(rows.map(\.occurrenceKey), [key])
                XCTAssertTrue(calendar.isDate(try XCTUnwrap(rows.first).billingMonth, equalTo: start, toGranularity: .month))
            }
            let leftover = try XCTUnwrap(try bills(for: plan, in: context).first)
            XCTAssertGreaterThan(leftover.updatedAt, revision)

            leftover.dueDate = due
            leftover.scheduledDueDate = due
            leftover.amount = 2_000
            leftover.note = nil
            try context.save()
            try coordinator.replaceFutureInstances(for: plan, from: today) { _ in }
            let healed = try XCTUnwrap(try bills(for: plan, in: context).first)
            XCTAssertEqual(healed.dueDate, date(2027, 3, 5), "旧版本没同步上的，再保存一次就要补上")
            XCTAssertEqual(healed.scheduledDueDate, date(2027, 3, 5))
            XCTAssertEqual(healed.amount, 3_100)
            XCTAssertEqual(healed.note, "电子保单")
        }
    }

    @MainActor
    func testEditingOneTimePlanRespectsRecordedPaymentsAndIndividualEdits() throws {
        let today = date(2026, 12, 23)
        let due = date(2026, 12, 20)
        let (container, plan) = try makePlan(start: due, recurrence: .none)
        let context = container.mainContext
        let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { today })
        try coordinator.installNewPlan(plan, asOf: due)
        let bill = try XCTUnwrap(plan.bills.first)
        let payments = PaymentRecordCoordinator(modelContext: context, calendar: calendar, now: { today })
        try payments.add(to: bill, amount: 1_000, paidAt: today)
        try BillEditTransaction.perform(bill: bill, modelContext: context) {
            bill.minimumPayment = 1_500
            bill.dueDate = self.date(2026, 12, 22)
            bill.note = "单独备注"
        }

        for tooSmall in [Decimal(900), nil] {
            XCTAssertThrowsError(try coordinator.replaceFutureInstances(for: plan, from: today) {
                $0.title = "失败编辑"
                $0.fixedAmount = tooSmall
                if tooSmall == nil { $0.amountMode = .perOccurrence }
            }) { XCTAssertEqual($0 as? ValidationError, .paidAmountExceedsAmount) }
            XCTAssertEqual(plan.title, "房租")
            XCTAssertEqual(plan.fixedAmount, 6_500)
            XCTAssertEqual(bill.displayName, "房租")
            XCTAssertEqual(bill.amount, 6_500)
            XCTAssertEqual(bill.minimumPayment, 1_500)
        }

        try coordinator.replaceFutureInstances(for: plan, from: today) { $0.title = "学费" }
        XCTAssertEqual(bill.displayName, "学费")
        XCTAssertEqual(bill.amount, 6_500)
        XCTAssertEqual(bill.dueDate, date(2026, 12, 22), "日期没改时保留单独改过的日期")
        XCTAssertEqual(bill.note, "单独备注")

        try coordinator.replaceFutureInstances(for: plan, from: today) {
            $0.fixedAmount = 1_200
            $0.startDate = self.date(2027, 1, 8)
        }
        XCTAssertEqual(bill.amount, 1_200)
        XCTAssertEqual(bill.minimumPayment, 1_200)
        XCTAssertEqual(bill.paidAmount, 1_000)
        XCTAssertEqual(bill.dueDate, date(2027, 1, 8))
        XCTAssertEqual(try bills(for: plan, in: context).count, 1)

        try payments.add(to: bill, amount: 200, paidAt: today)
        try coordinator.replaceFutureInstances(for: plan, from: today) {
            $0.title = "车险"
            $0.fixedAmount = 5_000
            $0.startDate = self.date(2027, 2, 8)
        }
        try coordinator.reconcile()
        let settled = try bills(for: plan, in: context)
        XCTAssertEqual(settled.map(\.displayName), ["车险", "车险"])
        XCTAssertEqual(settled.map(\.amount), [1_200, 5_000])
        XCTAssertEqual(settled.map(\.dueDate), [date(2027, 1, 8), date(2027, 2, 8)])
        XCTAssertEqual(settled.map(\.isOpen), [false, true])
    }

    @MainActor
    func testEditingOneTimeCardAndSkippedBillOnlyChangesWhatWasEdited() throws {
        let today = date(2026, 12, 23)
        let (container, plan) = try makePlan(start: date(2027, 1, 10), recurrence: .none)
        let context = container.mainContext
        plan.amountMode = .perOccurrence
        plan.fixedAmount = nil
        let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { today })
        try coordinator.installNewPlan(plan, asOf: today, initialAmount: 3_280)
        let bill = try XCTUnwrap(plan.bills.first)
        try coordinator.replaceFutureInstances(for: plan, from: today) { $0.startDate = self.date(2027, 1, 15) }
        XCTAssertEqual(bill.dueDate, date(2027, 1, 15))
        XCTAssertEqual(bill.amount, 3_280)
        XCTAssertFalse(bill.amountPending)

        bill.isSkipped = true
        try context.save()
        try coordinator.replaceFutureInstances(for: plan, from: today) {
            $0.title = "年费"
            $0.startDate = self.date(2027, 1, 20)
            $0.amountMode = .fixed
            $0.fixedAmount = 99
        }
        let rows = try bills(for: plan, in: context)
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows.last?.dueDate, date(2027, 1, 20))
        XCTAssertEqual(rows.last?.amount, 99)
        XCTAssertEqual(rows.first?.id, bill.id)
        XCTAssertEqual(bill.displayName, "年费")
        XCTAssertEqual(bill.dueDate, date(2027, 1, 15))
        XCTAssertEqual(bill.amount, 3_280)
    }

    @MainActor
    func testTurningOverdueMonthlyPlanIntoOneTimeMovesItsOnlyUnpaidBill() throws {
        let today = date(2026, 12, 12)
        let (container, plan) = try makePlan(start: date(2026, 11, 20))
        let context = container.mainContext
        let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { today })
        try coordinator.installNewPlan(plan, asOf: date(2026, 11, 1))
        let bill = try XCTUnwrap(try bills(for: plan, in: context).first)
        try coordinator.replaceFutureInstances(for: plan, from: today) {
            $0.recurrenceUnit = .none
            $0.startDate = self.date(2027, 1, 15)
            $0.fixedAmount = 900
        }
        try coordinator.reconcile()
        XCTAssertEqual(try bills(for: plan, in: context).map(\.id), [bill.id])
        XCTAssertEqual(bill.dueDate, date(2027, 1, 15))
        XCTAssertEqual(bill.amount, 900)
    }

    @MainActor
    func testRenamingPlanRenamesEveryUnsettledPeriodAndLeavesSettledHistory() throws {
        let today = date(2026, 12, 12)
        for stopped in [false, true] {
            let (container, plan) = try makePlan(start: date(2026, 8, 10))
            let context = container.mainContext
            plan.occurrenceLimit = 10
            let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { today })
            try coordinator.reconcile()
            let rows = try bills(for: plan, in: context)
            rows[0].paidAmount = rows[0].amount
            rows[1].paidAmount = 500
            rows[2].isSkipped = true
            rows[5].isEdited = true
            rows[5].dueDate = date(2027, 1, 12)
            rows[6].amountPending = true
            rows[6].isEdited = true
            rows[7].paidAmount = rows[7].amount
            try context.save()
            if stopped { _ = try coordinator.stopPlan(plan, asOf: today) }
            let overdueRevision = rows[3].updatedAt
            try coordinator.replaceFutureInstances(for: plan, from: today) { $0.title = "车贷" }
            let renamed = try bills(for: plan, in: context)
            for bill in renamed {
                XCTAssertEqual(bill.displayName, [0, 2, 7].contains(bill.occurrenceIndex) ? "房租" : "车贷", "第 \(bill.occurrenceIndex) 期")
            }
            XCTAssertEqual(renamed.map(\.occurrenceIndex), stopped ? Array(0...7) : Array(0...9))
            XCTAssertGreaterThan(rows[3].updatedAt, overdueRevision)
            XCTAssertEqual(rows[5].dueDate, date(2027, 1, 12))
            XCTAssertEqual(rows[1].paidAmount, 500)
        }
    }

    @MainActor
    func testConflictingDatesOrFailedSaveLeaveProtectedPeriodAndOriginalFieldsIntact() throws {
        let today = date(2026, 12, 12)
        let start = date(2026, 12, 20)
        let (container, plan) = try makePlan(start: start)
        let context = container.mainContext
        plan.occurrenceLimit = 3
        let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { today })
        try coordinator.installNewPlan(plan, asOf: today)
        let original = try bills(for: plan, in: context)
        let ids = original.map(\.id)
        original[1].isSkipped = true
        try context.save()
        for invalid in [date(2027, 1, 20), date(2027, 2, 1)] {
            XCTAssertThrowsError(try coordinator.replaceFutureInstances(for: plan, from: today) {
                $0.startDate = invalid
            }) { error in
                guard case ScheduleIntegrityError.conflictingSchedule = error else { return XCTFail("意外错误：\(error)") }
            }
            XCTAssertEqual(plan.startDate, start)
        }
        XCTAssertThrowsError(try coordinator.replaceFutureInstances(
            for: plan, from: today, applyFields: {
                $0.title = "失败编辑"
                $0.amountMode = .perOccurrence
                $0.fixedAmount = nil
                $0.occurrenceLimit = 2
            }, save: { throw CocoaError(.fileWriteUnknown) }
        ))
        XCTAssertEqual(plan.occurrenceLimit, 3)
        XCTAssertEqual(original[0].amount, 6_500)
        XCTAssertFalse(original[0].amountPending)
        XCTAssertEqual(original[0].updatedAt, today)
        try context.save()
        let reopened = ModelContext(container)
        let rows = try bills(for: plan, in: reopened)
        XCTAssertEqual(rows.map(\.id), ids)
        XCTAssertEqual(rows.map(\.isSkipped), [false, true, false])
        XCTAssertTrue(rows.allSatisfy { $0.displayName == "房租" && $0.amount == 6_500 && !$0.amountPending })
    }

    @MainActor
    func testRepeatedFailedEditsNeverCrashOrChangeStoredBills() throws {
        let today = date(2026, 12, 12)
        for onDisk in [false, true] {
            let storeURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).store")
            defer {
                for suffix in ["", "-shm", "-wal"] {
                    try? FileManager.default.removeItem(at: URL(fileURLWithPath: storeURL.path + suffix))
                }
            }
            let (container, plan) = try makePlan(
                start: date(2026, 11, 20), configuration: onDisk ? ModelConfiguration(url: storeURL) : nil
            )
            let context = container.mainContext
            plan.occurrenceLimit = 6
            plan.kind = .creditCard
            plan.category = .creditCard
            PlanStatementCard.apply(to: plan, statementDay: 5, context: context)
            let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { today })
            try coordinator.installNewPlan(plan, asOf: today)
            let original = try bills(for: plan, in: context)
            try PaymentRecordCoordinator(modelContext: context, calendar: calendar, now: { today })
                .add(to: original[0], amount: 1_000, paidAt: today)
            original[1].minimumPayment = 300
            original[3].isSkipped = true
            try context.save()
            let expected = original.map { "\($0.id) \($0.occurrenceKey) \($0.dueDate) \($0.amount) \($0.paidAmount) \($0.minimumPayment ?? -1) \($0.isSkipped) \($0.displayName)" }

            for round in 1...8 {
                XCTAssertThrowsError(try coordinator.replaceFutureInstances(for: plan, from: today) {
                    $0.title = "冲突 \(round)"
                    $0.startDate = self.date(2027, 3, 20)
                    PlanStatementCard.apply(to: $0, statementDay: 9, context: context)
                }) { error in
                    guard case ScheduleIntegrityError.conflictingSchedule = error else { return XCTFail("意外错误：\(error)") }
                }
                XCTAssertThrowsError(try coordinator.replaceFutureInstances(
                    for: plan, from: today, applyFields: {
                        $0.title = "失败 \(round)"
                        $0.startDate = self.date(2026, 11, 28)
                        $0.occurrenceLimit = 2
                    }, save: { throw CocoaError(.fileWriteUnknown) }
                ))
                XCTAssertThrowsError(try coordinator.stopPlan(
                    plan, asOf: today, save: { throw CocoaError(.fileWriteUnknown) }
                ))
                XCTAssertEqual(try bills(for: plan, in: context).count, 6, "第 \(round) 轮")
            }
            XCTAssertEqual(plan.title, "房租")
            XCTAssertTrue(plan.isActive)
            try context.save()
            let rows = try bills(for: plan, in: ModelContext(container))
            XCTAssertEqual(rows.map { "\($0.id) \($0.occurrenceKey) \($0.dueDate) \($0.amount) \($0.paidAmount) \($0.minimumPayment ?? -1) \($0.isSkipped) \($0.displayName)" }, expected)
            XCTAssertEqual(try ModelContext(container).fetchCount(FetchDescriptor<PaymentRecord>()), 1)
            try coordinator.replaceFutureInstances(for: plan, from: today) { $0.title = "招商信用卡" }
            XCTAssertEqual(try bills(for: plan, in: ModelContext(container)).map(\.displayName).filter { $0 == "招商信用卡" }.count, 5)
        }
    }

    @MainActor
    func testOccurrenceLimitEditRollsBackOnSaveFailure() throws {
        let today = date(2026, 3, 20)
        let (container, plan) = try makePlan(start: date(2026, 1, 10))
        plan.occurrenceLimit = 12
        let context = container.mainContext
        let coordinator = BillPlanCoordinator(
            modelContext: context,
            calendar: calendar,
            now: { today }
        )
        try coordinator.reconcile()
        XCTAssertThrowsError(try coordinator.replaceFutureInstances(
            for: plan,
            from: today,
            applyFields: { $0.occurrenceLimit = 2 },
            save: { throw CocoaError(.fileWriteUnknown) }
        ))
        XCTAssertEqual(plan.occurrenceLimit, 12)
    }

    func testPlanDraftValidatesOccurrenceLimit() throws {
        func draft(_ text: String, unit: RecurrenceUnit = .month) -> BillPlanDraft {
            BillPlanDraft(
                title: "车贷", kind: .life, category: .carLoan, amountMode: .fixed,
                amountText: "3000", startDate: date(2026, 1, 10), recurrenceUnit: unit,
                intervalText: "1", reminderOffsets: [1], reminderHour: 9, reminderMinute: 0,
                cardID: nil, note: "", occurrenceLimitText: text
            )
        }
        XCTAssertNil(try draft("").validated().occurrenceLimit)
        XCTAssertEqual(try draft(" 36 ").validated().occurrenceLimit, 36)
        XCTAssertNil(try draft("12", unit: .none).validated().occurrenceLimit, "仅一次不使用总期数")
        for invalid in ["0", "601", "-1", "1.5", "abc"] {
            XCTAssertThrowsError(try draft(invalid).validated()) {
                XCTAssertEqual($0 as? ValidationError, .invalidOccurrenceLimit)
            }
        }
    }

    @MainActor
    func testNewPlanWithOldStartDateCanSkipPastPeriodsAndKeepTotalCount() throws {
        let today = date(2026, 3, 20)
        let (container, plan) = try makePlan(start: date(2025, 3, 10))
        plan.occurrenceLimit = 24
        let context = container.mainContext
        let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { today })
        XCTAssertEqual(
            BillPlanCoordinator.pastOccurrenceCount(
                rule: plan.recurrenceRule, occurrenceLimit: 24, asOf: today, calendar: calendar
            ),
            13,
            "2025-03-10 到 2026-03-10 共 13 期已过去"
        )

        try coordinator.installNewPlan(plan, asOf: today, initialAmount: nil, skipPastPeriods: true)

        let generated = try bills(for: plan, in: context)
        XCTAssertEqual(generated.first.map { day($0.scheduledDueDate) }, "2026-04-10", "不补出任何已过去的账期")
        XCTAssertEqual(generated.first?.occurrenceIndex, 13, "序号接着真实期数，总期数仍按 24 期结束")
        XCTAssertTrue(generated.allSatisfy { $0.scheduledDueDate >= today })

        // 一直对账到最后，也不会超过 24 期。
        try BillPlanCoordinator(modelContext: context, calendar: calendar, now: { self.date(2030, 1, 1) }).reconcile()
        XCTAssertEqual(try bills(for: plan, in: context).map(\.occurrenceIndex).max(), 23)
    }

    @MainActor
    func testEditingSkipPastPlanBeforeFirstPeriodKeepsRealPeriodNumbers() throws {
        let today = date(2026, 3, 20)
        let (container, plan) = try makePlan(start: date(2025, 3, 10))
        plan.occurrenceLimit = 24
        let context = container.mainContext
        let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { today })
        try coordinator.installNewPlan(plan, asOf: today, initialAmount: nil, skipPastPeriods: true)

        // 第一期到期前改个名字：所有未来账期会重排，但序号不能退回 0。
        try coordinator.replaceFutureInstances(for: plan, from: today, applyFields: { $0.title = "房贷" })

        XCTAssertEqual(try bills(for: plan, in: context).map(\.occurrenceIndex).min(), 13)
        try BillPlanCoordinator(modelContext: context, calendar: calendar, now: { self.date(2030, 1, 1) }).reconcile()
        XCTAssertEqual(try bills(for: plan, in: context).map(\.occurrenceIndex).max(), 23)
        XCTAssertEqual(try bills(for: plan, in: context).count, 11, "13 期已跳过，只生成剩下 11 期")
    }

    func testAmountParsingAcceptsDotAndLocaleDecimalSeparator() {
        let german = Locale(identifier: "de_DE")
        XCTAssertEqual(BillInputRules.decimal(from: "12.5", locale: german), Decimal(string: "12.5"))
        XCTAssertEqual(BillInputRules.decimal(from: "12,5", locale: german), Decimal(string: "12.5"))
        XCTAssertEqual(BillInputRules.decimal(from: "12.5", locale: Locale(identifier: "zh_CN")), Decimal(string: "12.5"))
        XCTAssertNil(BillInputRules.decimal(from: "12a", locale: german))
        XCTAssertNil(BillInputRules.decimal(from: "", locale: german))
    }

    @MainActor
    private func makePlan(
        start: Date,
        recurrence: RecurrenceUnit = .month,
        configuration: ModelConfiguration? = nil
    ) throws -> (ModelContainer, BillPlan) {
        let container = try ModelContainer(
            for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
            configurations: configuration ?? ModelConfiguration(isStoredInMemoryOnly: true)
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

extension OccurrenceTests {
    @MainActor
    func testStopAndResumeRestoresKeptPeriodEvenWhenItWasTheLastInstallment() throws {
        let today = date(2026, 12, 12)
        for limit in [2, 3] {
            let (container, plan) = try makePlan(start: date(2026, 11, 25))
            let context = container.mainContext
            plan.occurrenceLimit = limit
            let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { today })
            try coordinator.installNewPlan(plan, asOf: today)
            let history = try XCTUnwrap(try bills(for: plan, in: context).first)
            try PaymentRecordCoordinator(modelContext: context, calendar: calendar, now: { today })
                .add(to: history, amount: history.amount, paidAt: history.dueDate)
            try coordinator.replaceFutureInstances(for: plan, from: today) { $0.startDate = self.date(2026, 11, 10) }
            try coordinator.reconcile()
            let original = try bills(for: plan, in: context)
            let dates = original.map(\.dueDate)
            let keys = original.map(\.occurrenceKey)
            let futureIDs = Set(original.dropFirst().map(\.id))
            XCTAssertEqual(dates, Array([date(2026, 11, 25), date(2026, 12, 25), date(2027, 1, 10)].prefix(limit)))
            XCTAssertEqual(try coordinator.stopPlan(plan, asOf: today), futureIDs)
            try coordinator.reconcile()
            XCTAssertEqual(try bills(for: plan, in: context).map(\.id), [history.id])
            let reopened = ModelContext(container)
            let stopped = try XCTUnwrap(try reopened.fetch(FetchDescriptor<BillPlan>()).first)
            let transitions = [StoppedTransition(index: 1, scheduledDate: date(2026, 12, 25))]
            XCTAssertEqual(stopped.stoppedAt, today)
            XCTAssertEqual(stopped.stoppedTransitions, transitions)
            XCTAssertNotNil(BillPlanCoordinator.resumeSchedule(
                for: stopped, rule: stopped.recurrenceRule, limit: limit, today: today, calendar: calendar
            ))
            let resume = BillPlanCoordinator(modelContext: reopened, calendar: calendar, now: { today })
            XCTAssertThrowsError(try resume.resumePlan(stopped, asOf: today, save: { throw CocoaError(.fileWriteUnknown) }))
            XCTAssertFalse(stopped.isActive)
            XCTAssertEqual(stopped.stoppedAt, today)
            XCTAssertEqual(stopped.stoppedTransitions, transitions)
            try reopened.save()
            XCTAssertEqual(try bills(for: stopped, in: reopened).map(\.id), [history.id])
            try resume.resumePlan(stopped, asOf: today)
            try resume.reconcile()
            let saved = try bills(for: stopped, in: reopened)
            XCTAssertEqual(saved.map(\.dueDate), dates)
            XCTAssertEqual(saved.map(\.occurrenceKey), keys)
            XCTAssertEqual(saved.first?.payments.count, 1)
            XCTAssertEqual(saved.first?.paidAmount, history.amount)
            XCTAssertEqual(stopped.displayedOccurrenceLimit, limit)
            XCTAssertNil(stopped.stoppedAt)
            XCTAssertNil(stopped.stoppedTransitions)
        }
    }

    @MainActor
    func testFailedStopPreservesPeriodsAndShorteningWhileStoppedRemovesOnlyExcludedTransition() throws {
        let today = date(2026, 12, 12)
        let (container, plan) = try makePlan(start: date(2026, 11, 25))
        let context = container.mainContext
        plan.occurrenceLimit = 3
        let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { today })
        try coordinator.installNewPlan(plan, asOf: today)
        try coordinator.replaceFutureInstances(for: plan, from: today) { $0.startDate = self.date(2026, 11, 10) }
        let ids = try bills(for: plan, in: context).map(\.id)
        XCTAssertThrowsError(try coordinator.stopPlan(plan, asOf: today, save: { throw CocoaError(.fileWriteUnknown) }))
        XCTAssertTrue(plan.isActive)
        XCTAssertNil(plan.stoppedAt)
        XCTAssertNil(plan.stoppedTransitions)
        try context.save()
        XCTAssertEqual(try bills(for: plan, in: context).map(\.id), ids)
        _ = try coordinator.stopPlan(plan, asOf: today)
        try coordinator.replaceFutureInstances(for: plan, from: today) { $0.occurrenceLimit = 2 }
        XCTAssertEqual(plan.stoppedTransitions, [StoppedTransition(index: 1, scheduledDate: date(2026, 12, 25))])
        try coordinator.replaceFutureInstances(for: plan, from: today) { $0.occurrenceLimit = 1 }
        XCTAssertNil(plan.stoppedTransitions)
        XCTAssertNil(BillPlanCoordinator.resumeSchedule(
            for: plan, rule: plan.recurrenceRule, limit: plan.occurrenceLimit, today: today, calendar: calendar
        ))
        XCTAssertEqual(try bills(for: plan, in: context).map(\.id), Array(ids.prefix(1)))
    }

    @MainActor
    func testResumingOnOrAfterTransitionDueDayDoesNotBackfillMissedPeriods() throws {
        for resumeDay in [25, 26] {
            var now = date(2026, 12, 12)
            let (container, plan) = try makePlan(start: date(2026, 12, 25))
            let context = container.mainContext
            plan.occurrenceLimit = 2
            let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { now })
            try coordinator.installNewPlan(plan, asOf: now)
            try coordinator.replaceFutureInstances(for: plan, from: now) { $0.startDate = self.date(2026, 12, 10) }
            _ = try coordinator.stopPlan(plan, asOf: now)
            now = date(2026, 12, resumeDay)
            try coordinator.reconcile()
            XCTAssertTrue(try bills(for: plan, in: context).isEmpty)
            try coordinator.replaceFutureInstances(for: plan, from: now) { $0.title = "车贷" }
            try coordinator.resumePlan(plan, asOf: now)
            try coordinator.reconcile()
            let rows = try bills(for: plan, in: context)
            XCTAssertEqual(rows.map(\.occurrenceIndex), resumeDay == 25 ? [0, 1] : [1])
            XCTAssertEqual(rows.map(\.dueDate), resumeDay == 25 ? [now, date(2027, 1, 10)] : [date(2027, 1, 10)])
            XCTAssertTrue(rows.allSatisfy { $0.title == "车贷" })
        }
    }

    @MainActor
    func testRenamingAfterStatementChangeKeepsTheOriginalTransitionAndFollowingDates() throws {
        let today = date(2026, 12, 12)
        let (container, plan) = try makePlan(start: date(2026, 11, 25))
        let context = container.mainContext
        plan.kind = .creditCard
        plan.category = .creditCard
        plan.occurrenceLimit = 4
        plan.dueDaysAfterStatement = 20
        PlanStatementCard.apply(to: plan, statementDay: 5, context: context)
        let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { today })
        try coordinator.installNewPlan(plan, asOf: date(2026, 11, 1))
        try coordinator.replaceFutureInstances(for: plan, from: today) {
            $0.startDate = self.date(2027, 1, 9)
            PlanStatementCard.apply(to: $0, statementDay: 20, context: context)
        }
        try coordinator.reconcile()
        let original = try bills(for: plan, in: context)
        let ids = original.map(\.id)
        let dates = original.map(\.dueDate)
        XCTAssertEqual(dates, [date(2026, 11, 25), date(2026, 12, 25), date(2027, 1, 9), date(2027, 2, 9)])
        let removed = try coordinator.replaceFutureInstances(for: plan, from: today) { $0.title = "生活卡" }
        XCTAssertTrue(removed.isEmpty)
        try coordinator.reconcile()
        let reopened = ModelContext(container)
        let saved = try bills(for: plan, in: reopened)
        XCTAssertEqual(saved.map(\.id), ids)
        XCTAssertEqual(saved.map(\.dueDate), dates)
        XCTAssertTrue(saved.allSatisfy { $0.title == "生活卡" })
    }

    @MainActor
    func testStatementChangeRejectsNextRuleStartingBeforeOrOnKeptDueDay() throws {
        let today = date(2026, 12, 1)
        let first = date(2026, 12, 10)
        for days in [2, 4] {
            let (container, plan) = try makePlan(start: first)
            let context = container.mainContext
            plan.kind = .creditCard
            plan.category = .creditCard
            plan.occurrenceLimit = 3
            plan.dueDaysAfterStatement = 20
            PlanStatementCard.apply(to: plan, statementDay: 20, context: context)
            let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { today })
            try coordinator.installNewPlan(plan, asOf: today)
            let original = try bills(for: plan, in: context)
            let ids = original.map(\.id)
            let dates = original.map(\.dueDate)
            let next = try XCTUnwrap(DayOfMonth.firstDueDate(
                statementDay: 6, daysAfter: days, today: today, calendar: calendar
            ))
            XCTAssertEqual(next, date(2026, 12, 6 + days))
            XCTAssertThrowsError(try coordinator.replaceFutureInstances(for: plan, from: today) {
                $0.startDate = next
                $0.dueDaysAfterStatement = days
                PlanStatementCard.apply(to: $0, statementDay: 6, context: context)
            }) { error in
                guard case ScheduleIntegrityError.conflictingSchedule = error else { return XCTFail("意外错误：\(error)") }
            }
            XCTAssertEqual(plan.startDate, first)
            XCTAssertEqual(plan.dueDaysAfterStatement, 20)
            XCTAssertEqual(plan.card?.statementDay, 20)
            XCTAssertEqual(plan.scheduleBaseIndex, 0)
            try context.save()
            try coordinator.reconcile()
            let reopened = ModelContext(container)
            let rows = try bills(for: plan, in: reopened)
            XCTAssertEqual(rows.map(\.id), ids)
            XCTAssertEqual(rows.map(\.dueDate), dates)
            XCTAssertEqual(rows.first?.plan?.card?.statementDay, 20)
        }
    }

    @MainActor
    func testRenamePreservesLegacyStatementTransitionEvenWhenNewSegmentStartsEarlier() throws {
        for days in [2, 4] {
            var now = date(2026, 12, 1)
            let next = date(2026, 12, 6 + days)
            let (container, plan) = try makePlan(start: next)
            let context = container.mainContext
            plan.kind = .creditCard
            plan.category = .creditCard
            plan.occurrenceLimit = 3
            plan.dueDaysAfterStatement = days
            plan.scheduleBaseIndex = 1
            plan.scheduleEffectiveDate = next
            PlanStatementCard.apply(to: plan, statementDay: 6, context: context)
            let first = date(2026, 12, 10)
            context.insert(Bill.makeOccurrence(
                plan: plan, occurrence: .init(index: 0, scheduledDate: first), calendar: calendar, now: now
            ))
            try context.save()
            let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { now })
            try coordinator.reconcile()
            let ids = try bills(for: plan, in: context).map(\.id)
            for day in [1, 9] {
                now = date(2026, 12, day)
                let title = "信用卡 \(day)"
                let removed = try coordinator.replaceFutureInstances(for: plan, from: now) { $0.title = title }
                XCTAssertTrue(removed.isEmpty)
                try coordinator.reconcile()
                let reopened = ModelContext(container)
                let rows = try bills(for: plan, in: reopened)
                XCTAssertEqual(rows.map(\.id), ids)
                XCTAssertEqual(rows.map(\.dueDate), [first, next, date(2027, 1, 6 + days)])
                XCTAssertTrue(rows.allSatisfy { $0.title == title })
            }
        }
    }

    @MainActor
    func testMovingTheWholePlanOntoAManuallyMovedDateRollsBackWithoutLosingPeriods() throws {
        let today = date(2027, 1, 5)
        let start = date(2027, 1, 10)
        let (container, plan) = try makePlan(start: start)
        let context = container.mainContext
        plan.occurrenceLimit = 3
        let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { today })
        try coordinator.installNewPlan(plan, asOf: today)
        let original = try bills(for: plan, in: context)
        let ids = original.map(\.id)
        let moved = try XCTUnwrap(original.first { $0.occurrenceIndex == 1 })
        moved.dueDate = date(2027, 3, 20)
        moved.isEdited = true
        try context.save()
        XCTAssertThrowsError(try coordinator.replaceFutureInstances(for: plan, from: today) {
            $0.startDate = self.date(2027, 1, 20)
        }) { error in
            guard case ScheduleIntegrityError.conflictingSchedule = error else { return XCTFail("意外错误：\(error)") }
        }
        XCTAssertEqual(plan.startDate, start)
        try coordinator.reconcile()
        let reopened = ModelContext(container)
        let saved = try bills(for: plan, in: reopened)
        XCTAssertEqual(saved.map(\.id), ids)
        XCTAssertEqual(saved.map(\.dueDate), [start, date(2027, 3, 20), date(2027, 3, 10)])
        XCTAssertEqual(saved.map(\.scheduledDueDate), [start, date(2027, 2, 10), date(2027, 3, 10)])
        XCTAssertEqual(saved.map(\.isEdited), [false, true, false])
    }

    @MainActor
    func testManualDueDateChecksUnmaterializedMonthlyPeriodsAndStoppedReservations() throws {
        let today = date(2027, 1, 5)
        let start = date(2027, 1, 10)
        let moved = date(2028, 1, 10)
        for active in [true, false] {
            let (container, plan) = try makePlan(start: start)
            let context = container.mainContext
            let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { today })
            plan.occurrenceLimit = 13
            try coordinator.installNewPlan(plan, asOf: today)
            let first = try XCTUnwrap(try bills(for: plan, in: context).first)
            XCTAssertEqual(plan.bills.count, 12)
            first.isEdited = true
            try context.save()
            if !active { _ = try coordinator.stopPlan(plan, asOf: today) }
            XCTAssertThrowsError(try BillEditTransaction.perform(bill: first, modelContext: context) { first.dueDate = moved })
            XCTAssertEqual(first.dueDate, start)
            plan.occurrenceLimit = 12
            try context.save()
            try BillEditTransaction.perform(bill: first, modelContext: context) { first.dueDate = moved }
            XCTAssertEqual(first.dueDate, moved)
        }
    }

    @MainActor
    func testSameDayMergeWithDifferentIndicesRestoresPaymentOnlyOnce() throws {
        let now = Date()
        let start = Calendar.current.startOfDay(for: now.addingTimeInterval(5 * 86400))
        let (one, plan) = try makePlan(start: start)
        plan.fixedAmount = 100
        plan.occurrenceLimit = 2
        let a = BillPlanCoordinator(modelContext: one.mainContext)
        try a.installNewPlan(plan, asOf: now)
        let common = try BillBackupService.decode(BillBackupService.exportData(modelContext: one.mainContext, now: now))
        let two = try ModelContainer(for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        try BillBackupService.restore(common, modelContext: two.mainContext)
        let local = try XCTUnwrap(try two.mainContext.fetch(FetchDescriptor<BillPlan>()).first)
        let b = BillPlanCoordinator(modelContext: two.mainContext)
        try b.replaceFutureInstances(for: local, from: now) { $0.recurrenceInterval = 2 }
        try b.reconcile()
        try a.replaceFutureInstances(for: plan, from: now) { $0.occurrenceLimit = 3 }
        let third = try bills(for: plan, in: one.mainContext)[2]
        try PaymentRecordCoordinator(modelContext: one.mainContext).add(to: third, amount: 30, paidAt: now)
        let export = try BillBackupService.decode(BillBackupService.exportData(modelContext: one.mainContext, now: now))
        let summary = try BillBackupService.restoreWithSummary(export, modelContext: two.mainContext)
        try b.reconcile()
        XCTAssertEqual(summary.restoredPayments, 1)
        let repeated = try BillBackupService.restoreWithSummary(export, modelContext: two.mainContext)
        XCTAssertEqual(repeated.restoredPayments, 0)
        let matches = try bills(for: local, in: two.mainContext).filter { Calendar.current.isDate($0.dueDate, inSameDayAs: third.dueDate) }
        XCTAssertEqual(matches.count, 1)
        let merged = try XCTUnwrap(matches.first)
        XCTAssertEqual(merged.payments.map(\.id), third.payments.map(\.id))
        XCTAssertEqual(merged.amount - merged.paidAmount, 70)
    }

    @MainActor
    func testStoppedPlanCannotRegainRemovedPeriodsFromOlderBackupAfterMidnight() throws {
        let now = Calendar.current.startOfDay(for: Date())
        let yesterday = now.addingTimeInterval(-86400)
        let (container, plan) = try makePlan(start: now)
        let context = container.mainContext
        let c = BillPlanCoordinator(modelContext: context, now: { yesterday })
        plan.occurrenceLimit = 3
        try c.installNewPlan(plan, asOf: yesterday)
        let doc = try BillBackupService.decode(BillBackupService.exportData(modelContext: context, now: yesterday))
        XCTAssertEqual(try c.stopPlan(plan, asOf: yesterday).count, 3)
        let summary = try BillBackupService.restoreWithSummary(doc, modelContext: context)
        try BillPlanCoordinator(modelContext: context).reconcile()
        XCTAssertEqual(try bills(for: plan, in: context).count, 0, "\(summary)")
    }
}

extension OccurrenceTests {
    @MainActor
    func testRestoringParentOfDetachedPaidBillDoesNotRegenerateDebt() throws {
        let now = Date()
        let due = Calendar.current.startOfDay(for: now)
        let (one, plan) = try makePlan(start: due, recurrence: .none)
        let context = one.mainContext
        let c = BillPlanCoordinator(modelContext: context)
        try c.installNewPlan(plan, asOf: now)
        let bill = try XCTUnwrap(plan.bills.first)
        try PaymentRecordCoordinator(modelContext: context).add(to: bill, amount: bill.amount, paidAt: now)
        let doc = try BillBackupService.decode(BillBackupService.exportData(modelContext: context, now: now))
        bill.plan = nil
        context.delete(plan)
        try context.save()
        let loose = try BillBackupService.decode(BillBackupService.exportData(modelContext: context, now: now))
        XCTAssertEqual(loose.looseBills.count, 1)
        let two = try ModelContainer(for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        try BillBackupService.restore(loose, modelContext: two.mainContext)
        let summary = try BillBackupService.restoreWithSummary(doc, modelContext: two.mainContext)
        try BillPlanCoordinator(modelContext: two.mainContext).reconcile()
        let actual = try two.mainContext.fetch(FetchDescriptor<Bill>())
        XCTAssertEqual(actual.count, 1, "\(summary)")
        XCTAssertEqual(actual.first?.paidAmount, 6500)
        XCTAssertFalse(try XCTUnwrap(actual.first).isOpen)
    }

    @MainActor
    func testRestorePreviewRecognizesChangedCompletionDate() throws {
        let due = Calendar.current.startOfDay(for: Date())
        let (container, plan) = try makePlan(start: due, recurrence: .none)
        let context = container.mainContext
        plan.category = .reminder
        plan.fixedAmount = nil
        plan.amountMode = .perOccurrence
        try BillPlanCoordinator(modelContext: context).installNewPlan(plan, asOf: due)
        let bill = try XCTUnwrap(plan.bills.first)
        bill.completedAt = due.addingTimeInterval(-86400)
        try context.save()
        let doc = try BillBackupService.decode(BillBackupService.exportData(modelContext: context, now: Date()))
        bill.completedAt = due
        try context.save()
        let result = try BillBackupService.preflight(doc, modelContext: context)
        XCTAssertEqual(result.different, 1)
    }
}

extension OccurrenceTests {
    @MainActor
    func testLargeBackupPreservesAllBillsUnderTheCorrectPlan() throws {
        let due = Calendar.current.startOfDay(for: Date()).addingTimeInterval(86400)
        let (one, first) = try makePlan(start: due)
        let context = one.mainContext
        let c = BillPlanCoordinator(modelContext: context)
        for _ in 1..<100 {
            context.insert(BillPlan(title: first.title, kind: .life, category: .rent, amountMode: .fixed, fixedAmount: 100, startDate: due, recurrenceUnit: .month, recurrenceInterval: 1))
        }
        try c.reconcile()
        let document = try BillBackupService.decode(BillBackupService.exportData(modelContext: context, now: Date()))
        XCTAssertEqual(document.plans.count, 100)
        XCTAssertEqual(Set(document.plans.flatMap { $0.bills.map(\.id) }).count, 1200)
        for plan in document.plans {
            XCTAssertEqual(Set(plan.bills.compactMap(\.occurrenceKey)), Set((0..<12).map { Bill.occurrenceKey(planID: plan.id, index: $0) }))
        }
    }
}
