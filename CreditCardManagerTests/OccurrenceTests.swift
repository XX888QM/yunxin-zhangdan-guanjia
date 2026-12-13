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
        XCTAssertEqual(installmentProgressText(plan, now: today, calendar: calendar), "原计划 12 期 · 已停止")
        XCTAssertTrue(plan.bills.first?.isOpen == true)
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
