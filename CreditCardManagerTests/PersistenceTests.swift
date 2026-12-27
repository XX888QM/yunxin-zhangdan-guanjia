import SwiftData
import SwiftUI
import UserNotifications
import XCTest
@testable import CreditCardManager

final class PersistenceTests: XCTestCase {
    private let sampleCard = CreditCard(
        bankName: "云鑫银行",
        nickname: "日常卡",
        statementDay: 20,
        dueDay: 8
    )

    func testPlanDraftRequiresNamePositiveIntervalAndFixedAmount() {
        XCTAssertThrowsError(try BillPlanDraft(
            title: " ", kind: .life, category: .rent, amountMode: .fixed,
            amountText: "6500", startDate: Date(), recurrenceUnit: .month,
            intervalText: "1", reminderOffsets: [3], reminderHour: 9, reminderMinute: 30,
            cardID: nil, note: ""
        ).validated())

        XCTAssertThrowsError(try BillPlanDraft(
            title: "房租", kind: .life, category: .rent, amountMode: .fixed,
            amountText: "", startDate: Date(), recurrenceUnit: .month,
            intervalText: "0", reminderOffsets: [3], reminderHour: 9, reminderMinute: 30,
            cardID: nil, note: ""
        ).validated())
    }

    @MainActor
    func testPlanCoordinatorGeneratesFixedAndPendingBillsWithoutDuplicates() throws {
        let container = try ModelContainer(
            for: CreditCard.self,
            Bill.self,
            BillPlan.self,
            PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let today = Date(timeIntervalSince1970: 1_783_996_800)
        let fixed = BillPlan(
            title: "房租", kind: .life, category: .rent, amountMode: .fixed,
            fixedAmount: 6500, startDate: today, recurrenceUnit: .month,
            recurrenceInterval: 1
        )
        let variable = BillPlan(
            title: "招商信用卡", kind: .creditCard, category: .creditCard,
            amountMode: .perOccurrence, fixedAmount: nil, startDate: today,
            recurrenceUnit: .month, recurrenceInterval: 1
        )
        context.insert(fixed)
        context.insert(variable)
        try context.save()

        let coordinator = BillPlanCoordinator(modelContext: context, calendar: .current, now: { today })
        try coordinator.reconcile()
        try coordinator.reconcile()

        let bills = try context.fetch(FetchDescriptor<Bill>())
        XCTAssertEqual(Set(bills.map { "\($0.plan!.id)-\($0.dueDate.timeIntervalSince1970)" }).count, bills.count)
        XCTAssertTrue(bills.contains { $0.plan?.id == fixed.id && $0.amount == 6500 && !$0.amountPending })
        XCTAssertTrue(bills.contains { $0.plan?.id == variable.id && $0.amount == 0 && $0.amountPending })
    }

    @MainActor
    func testReplaceFutureInstancesKeepsPaidEditedAndHistoryDeletesOrdinary() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "GMT")!

        let container = try ModelContainer(
            for: CreditCard.self,
            Bill.self,
            BillPlan.self,
            PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext

        // 多账期对账会保留全部历史和逾期债务，并额外生成最近一个未来账期。
        // 契约：编辑计划（从「今天」生效重排）时——已还历史、已手动编辑、以及今天及以前的账单一律保留；
        // 只有失效的纯净未来账期才被清掉。
        let planStart = Date(timeIntervalSince1970: 1_775_001_600)      // 2026-04-01 计划开始
        let today = Date(timeIntervalSince1970: 1_778_803_200)         // 2026-05-15（当前）
        let paidAprDue = Date(timeIntervalSince1970: 1_775_001_600)    // 2026-04-01 已还（历史）
        let overdueDue = Date(timeIntervalSince1970: 1_777_593_600)    // 2026-05-01 逾期未还（当前期）
        let editedFutureDue = Date(timeIntervalSince1970: 1_782_864_000) // 2026-07-01 已编辑（未来）
        let strayFutureDue = Date(timeIntervalSince1970: 1_785_628_800)  // 2026-08-02 不在每月 1 日规则上

        let plan = BillPlan(
            title: "房租", kind: .life, category: .rent, amountMode: .fixed,
            fixedAmount: 6500, startDate: planStart, recurrenceUnit: .month,
            recurrenceInterval: 1
        )
        context.insert(plan)

        // 月计划从 2026-04-01 起：Apr=0、May=1、Jul=3、Aug=4；账单已有合法账期身份（迁移/导入赋予）。
        let paidApr = Bill(
            billingMonth: paidAprDue, amount: 6500, paidAmount: 6500,
            dueDate: paidAprDue, occurrenceIndex: 0, scheduledDueDate: paidAprDue,
            occurrenceKey: Bill.occurrenceKey(planID: plan.id, index: 0), plan: plan, card: nil
        )
        let overdueBill = Bill(
            billingMonth: overdueDue, amount: 6500, dueDate: overdueDue,
            occurrenceIndex: 1, scheduledDueDate: overdueDue,
            occurrenceKey: Bill.occurrenceKey(planID: plan.id, index: 1), plan: plan, card: nil
        )
        let editedBill = Bill(
            billingMonth: editedFutureDue, amount: 7000, dueDate: editedFutureDue,
            isEdited: true, occurrenceIndex: 3, scheduledDueDate: editedFutureDue,
            occurrenceKey: Bill.occurrenceKey(planID: plan.id, index: 3), plan: plan, card: nil
        )
        let strayBill = Bill(
            billingMonth: strayFutureDue, amount: 6500, dueDate: strayFutureDue,
            occurrenceIndex: 4, scheduledDueDate: strayFutureDue,
            occurrenceKey: Bill.occurrenceKey(planID: plan.id, index: 4), plan: plan, card: nil
        )
        [paidApr, overdueBill, editedBill, strayBill].forEach(context.insert)
        try context.save()

        let paidAprID = paidApr.id
        let overdueID = overdueBill.id
        let editedID = editedBill.id
        let strayID = strayBill.id

        let coordinator = BillPlanCoordinator(modelContext: context, calendar: calendar, now: { today })
        try coordinator.replaceFutureInstances(for: plan, from: today)

        let survivingIDs = Set(try context.fetch(FetchDescriptor<Bill>()).map(\.id))
        XCTAssertTrue(survivingIDs.contains(paidAprID), "已还历史账单应保留")
        XCTAssertTrue(survivingIDs.contains(overdueID), "今天及以前的逾期未还账单绝不能被删")
        XCTAssertTrue(survivingIDs.contains(editedID), "已手动编辑账单应保留")
        XCTAssertFalse(survivingIDs.contains(strayID), "未来多生成的纯净未还实例应被清理")
    }

    /// 守卫专项：一条不在当前期、且早于今天的未还账单（逾期欠款），reconcile 绝不能删。
    @MainActor
    func testReconcileNeverDeletesUnpaidBillDatedOnOrBeforeToday() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "GMT")!
        let container = try ModelContainer(
            for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext

        let planStart = Date(timeIntervalSince1970: 1_775_001_600) // 2026-04-01
        let today = Date(timeIntervalSince1970: 1_781_481_600)     // 2026-06-15
        let pastUnpaidDue = Date(timeIntervalSince1970: 1_775_779_200) // 2026-04-10（非周期日、早于今天、未还）

        let plan = BillPlan(
            title: "房租", kind: .life, category: .rent, amountMode: .fixed,
            fixedAmount: 6500, startDate: planStart, recurrenceUnit: .month,
            recurrenceInterval: 1
        )
        context.insert(plan)
        let pastUnpaid = Bill(
            billingMonth: pastUnpaidDue, amount: 6500, dueDate: pastUnpaidDue,
            plan: plan, card: nil
        )
        context.insert(pastUnpaid)
        try context.save()
        let pastUnpaidID = pastUnpaid.id

        try BillPlanCoordinator(modelContext: context, calendar: calendar, now: { today }).reconcile()

        let survivingIDs = Set(try context.fetch(FetchDescriptor<Bill>()).map(\.id))
        XCTAssertTrue(survivingIDs.contains(pastUnpaidID), "今天及以前的未还账单（逾期欠款）绝不能被对账删除")
    }

    func testAppCalendarAlwaysUsesBeijingTime() {
        XCTAssertEqual(Calendar.current.timeZone.identifier, BeijingTime.zone.identifier)
    }

    @MainActor
    func testDatesSavedInAnotherTimeZoneKeepTheirDayAfterReconcileAndRestore() throws {
        var beijing = Calendar(identifier: .gregorian)
        beijing.timeZone = BeijingTime.zone
        func day(_ date: Date, in calendar: Calendar) -> DateComponents {
            calendar.dateComponents([.year, .month, .day], from: date)
        }

        for identifier in ["Asia/Tokyo", "Pacific/Auckland", "Asia/Bangkok", "Europe/London", "America/Los_Angeles"] {
            let zone = try XCTUnwrap(TimeZone(identifier: identifier))
            var local = Calendar(identifier: .gregorian)
            local.timeZone = zone
            let container = try ModelContainer(
                for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
                configurations: ModelConfiguration(isStoredInMemoryOnly: true)
            )
            let context = container.mainContext
            let now = try XCTUnwrap(local.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 12)))
            let plan = BillPlan(
                title: "房贷", kind: .life, category: .mortgage, amountMode: .fixed, fixedAmount: 6500,
                startDate: try XCTUnwrap(local.date(from: DateComponents(year: 2026, month: 11, day: 25))),
                recurrenceUnit: .month, recurrenceInterval: 1
            )
            context.insert(plan)
            try BillPlanCoordinator(modelContext: context, calendar: local, now: { now }).installNewPlan(plan, asOf: now)
            let paid = try XCTUnwrap(plan.bills.min { $0.dueDate < $1.dueDate })
            let paidAt = try XCTUnwrap(local.date(from: DateComponents(year: 2026, month: 11, day: 24)))
            context.insert(PaymentRecord(amount: 6500, paidAt: paidAt, source: .manual, bill: paid))
            paid.paidAmount = 6500
            try context.save()

            let start = day(plan.startDate, in: local)
            let due = Dictionary(uniqueKeysWithValues: plan.bills.map { ($0.id, day($0.dueDate, in: local)) })
            let scheduled = Dictionary(uniqueKeysWithValues: plan.bills.map { ($0.id, day($0.scheduledDueDate, in: local)) })
            let month = Dictionary(uniqueKeysWithValues: plan.bills.map { ($0.id, day($0.billingMonth, in: local)) })
            let backup = try BillBackupService.exportData(modelContext: context, now: now)

            let coordinator = BillPlanCoordinator(
                modelContext: context, calendar: beijing, now: { now }, systemTimeZone: zone
            )
            try coordinator.reconcile()
            try coordinator.reconcile()

            XCTAssertEqual(day(plan.startDate, in: beijing), start, identifier)
            XCTAssertEqual(plan.bills.count, due.count, identifier)
            for bill in plan.bills {
                XCTAssertEqual(day(bill.dueDate, in: beijing), due[bill.id], identifier)
                XCTAssertEqual(day(bill.scheduledDueDate, in: beijing), scheduled[bill.id], identifier)
                XCTAssertEqual(day(bill.billingMonth, in: beijing), month[bill.id], identifier)
            }
            XCTAssertEqual(
                try XCTUnwrap(paid.payments.first?.paidAt), beijing.date(from: DateComponents(year: 2026, month: 11, day: 24)),
                identifier
            )

            let restored = try BillBackupService.decode(backup, systemTimeZone: zone)
            let record = try XCTUnwrap(restored.plans.first)
            XCTAssertEqual(day(record.startDate, in: beijing), start, identifier)
            for bill in record.bills {
                XCTAssertEqual(day(bill.dueDate, in: beijing), due[bill.id], identifier)
                XCTAssertEqual(try day(XCTUnwrap(bill.scheduledDueDate), in: beijing), scheduled[bill.id], identifier)
            }
            XCTAssertEqual(try BillBackupService.preflight(restored, modelContext: context).existing, record.bills.count + 1)
        }
    }

    @MainActor
    func testDatesSavedInBeijingAreUntouchedWhileTravelling() throws {
        let container = try ModelContainer(
            for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        var beijing = Calendar(identifier: .gregorian)
        beijing.timeZone = BeijingTime.zone
        let now = try XCTUnwrap(beijing.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 12)))
        let plan = BillPlan(
            title: "房贷", kind: .life, category: .mortgage, amountMode: .fixed, fixedAmount: 6500,
            startDate: try XCTUnwrap(beijing.date(from: DateComponents(year: 2026, month: 12, day: 25))),
            recurrenceUnit: .month, recurrenceInterval: 1
        )
        context.insert(plan)
        try BillPlanCoordinator(modelContext: context, calendar: beijing, now: { now }).installNewPlan(plan, asOf: now)
        let dates = plan.bills.map(\.dueDate).sorted()

        for identifier in ["Asia/Bangkok", "Europe/London", "Asia/Tokyo"] {
            try BillPlanCoordinator(
                modelContext: context, calendar: beijing, now: { now },
                systemTimeZone: try XCTUnwrap(TimeZone(identifier: identifier))
            ).reconcile()
            XCTAssertEqual(plan.bills.map(\.dueDate).sorted(), dates, identifier)
        }
    }

    @MainActor
    func testBackupRoundTripPreservesLegacyCreditCardBillIdentity() throws {
        let source = try ModelContainer(
            for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let sourceContext = source.mainContext
        let card = CreditCard(
            bankName: "云鑫银行",
            nickname: "旧版日常卡",
            statementDay: 20,
            dueDay: 8
        )
        let billID = UUID()
        sourceContext.insert(card)
        sourceContext.insert(Bill(
            id: billID,
            billingMonth: Date(timeIntervalSince1970: 1_775_001_600),
            amount: 888,
            dueDate: Date(timeIntervalSince1970: 1_777_593_600),
            card: card
        ))
        try sourceContext.save()

        let data = try BillBackupService.exportData(modelContext: sourceContext, now: Date())
        let document = try BillBackupService.decode(data)
        let target = try ModelContainer(
            for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let targetContext = target.mainContext

        XCTAssertEqual(try BillBackupService.restore(document, modelContext: targetContext), 1)
        let restored = try XCTUnwrap(
            try targetContext.fetch(FetchDescriptor<Bill>()).first { $0.id == billID }
        )
        XCTAssertEqual(restored.displayName, "旧版日常卡")
        XCTAssertEqual(restored.category, .creditCard)
        XCTAssertEqual(restored.kind, .creditCard)
        XCTAssertNil(restored.card, "旧独立账单保留名称，但备份不含原卡片关联")
    }

    @MainActor
    func testRestoreIntoStoppedPlanSkipsCleanFutureButKeepsOperationHistory() throws {
        let container = try ModelContainer(
            for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let now = Date()
        let start = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 3, to: now))
        let plan = BillPlan(
            title: "房租", kind: .life, category: .rent, amountMode: .fixed,
            fixedAmount: 100, startDate: start, recurrenceUnit: .month, recurrenceInterval: 1, occurrenceLimit: 4
        )
        context.insert(plan)
        let coordinator = BillPlanCoordinator(modelContext: context)
        try coordinator.installNewPlan(plan, asOf: now)
        var backup = try BillBackupService.decode(BillBackupService.exportData(modelContext: context, now: now))
        XCTAssertEqual(try coordinator.stopPlan(plan, asOf: now).count, 4)
        let summary = try BillBackupService.restoreWithSummary(backup, modelContext: context)
        XCTAssertEqual(summary, .init(outdatedFuture: 4, differentSettings: 1))
        XCTAssertFalse(plan.isActive)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Bill>()), 0)

        backup.plans[0].bills[0].isEdited = true
        backup.plans[0].bills[1].isSkipped = true
        backup.plans[0].bills[2].payments = [PaymentBackupRecord(
            id: UUID(), amount: 50, paidAt: now, note: nil, sourceRaw: PaymentRecordSource.manual.rawValue,
            voidedAt: now, createdAt: now, updatedAt: now
        )]
        let preview = try BillBackupService.preflight(backup, modelContext: context)
        XCTAssertEqual(preview, .init(added: 3, outdatedFuture: 1, differentSettings: 1))
        XCTAssertFalse(context.hasChanges)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Bill>()), 0)
        XCTAssertEqual(try BillBackupService.restoreWithSummary(backup, modelContext: context), preview)
        try coordinator.reconcile()
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Bill>()), 3)
        XCTAssertTrue(try XCTUnwrap(try context.fetch(FetchDescriptor<PaymentRecord>()).first).isVoided)
        XCTAssertEqual(try BillBackupService.restore(backup, modelContext: context), 0)
    }

    @MainActor
    private func makeBackupContainer() throws -> ModelContainer {
        try ModelContainer(
            for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
    }

    @MainActor
    func testMergeKeepsLocalPaymentsAndRestoresHistoryOnAnotherDay() throws {
        let container = try makeBackupContainer()
        let context = container.mainContext
        let today = Calendar.current.startOfDay(for: Date())
        let plan = BillPlan(
            title: "房租", kind: .life, category: .rent, amountMode: .fixed,
            fixedAmount: 100, startDate: today, recurrenceUnit: .month, recurrenceInterval: 1, occurrenceLimit: 2
        )
        context.insert(plan)
        let coordinator = BillPlanCoordinator(modelContext: context)
        try coordinator.installNewPlan(plan, asOf: today)
        let local = try XCTUnwrap(plan.bills.first { $0.occurrenceIndex == 0 })
        let payment = try PaymentRecordCoordinator(modelContext: context).add(to: local, amount: 30, paidAt: today)
        var document = try BillBackupService.decode(BillBackupService.exportData(modelContext: context, now: today))
        var incoming = try XCTUnwrap(document.plans[0].bills.first { $0.id == local.id })
        incoming.id = UUID()
        incoming.occurrenceIndex = 2
        incoming.occurrenceKey = Bill.occurrenceKey(planID: plan.id, index: 2)
        incoming.payments?[0].id = UUID()
        var historical = incoming
        historical.id = UUID()
        historical.occurrenceIndex = -1
        historical.occurrenceKey = Bill.occurrenceKey(planID: plan.id, index: -1)
        historical.payments?[0].id = UUID()
        historical.dueDate = today.addingTimeInterval(-7 * 86400)
        historical.scheduledDueDate = historical.dueDate
        document.plans[0].bills = [incoming, historical]

        let preview = try BillBackupService.preflight(document, modelContext: context)
        XCTAssertEqual(preview, .init(added: 1, existing: 1, conflictingOccurrences: 1))
        XCTAssertTrue(BackupSettingsView.restorePreview(document, summary: preview).contains("不合并备份中的还款记录"))
        XCTAssertFalse(context.hasChanges)
        XCTAssertEqual(try BillBackupService.restoreWithSummary(document, modelContext: context), preview)
        try coordinator.reconcile()
        XCTAssertEqual(plan.bills.filter { $0.dueDate == today }.map(\.id), [local.id])
        XCTAssertEqual(local.payments.map(\.id), [payment.id])
        XCTAssertEqual(local.amount - local.paidAmount, 70)
        XCTAssertEqual(plan.bills.first { $0.id == historical.id }?.paidAmount, 30)
        XCTAssertEqual(try BillBackupService.restore(document, modelContext: context), 0)
    }

    @MainActor
    func testCrossIndexPaymentMergeIsAtomicIdempotentAndDoesNotReverseLocalVoids() throws {
        let container = try makeBackupContainer()
        let context = container.mainContext
        let today = Calendar.current.startOfDay(for: Date())
        let plan = BillPlan(
            title: "房租", kind: .life, category: .rent, amountMode: .fixed, fixedAmount: 100,
            startDate: today, recurrenceUnit: .month, recurrenceInterval: 2, occurrenceLimit: 2
        )
        context.insert(plan)
        let coordinator = BillPlanCoordinator(modelContext: context)
        try coordinator.installNewPlan(plan, asOf: today)
        let local = try XCTUnwrap(plan.bills.first { $0.occurrenceIndex == 1 })
        let updated = local.updatedAt
        var document = try BillBackupService.decode(BillBackupService.exportData(modelContext: context, now: today))
        var incoming = try XCTUnwrap(document.plans[0].bills.first { $0.id == local.id })
        let paymentID = UUID()
        incoming.id = UUID()
        incoming.occurrenceIndex = 2
        incoming.occurrenceKey = Bill.occurrenceKey(planID: plan.id, index: 2)
        incoming.paidAmount = 30
        incoming.isEdited = true
        incoming.payments = [PaymentBackupRecord(
            id: paymentID, amount: 30, paidAt: today, note: "首笔", sourceRaw: PaymentRecordSource.manual.rawValue,
            createdAt: today, updatedAt: today
        )]
        document.plans[0].recurrenceInterval = 1
        document.plans[0].occurrenceLimit = 3
        document.plans[0].bills = [incoming]
        let preview = try BillBackupService.preflight(document, modelContext: context)
        XCTAssertEqual(preview.restoredPaymentTargets, [paymentID: local.id])
        XCTAssertTrue(BackupSettingsView.restorePreview(document, summary: preview).contains("补入 1 条还款记录"))
        XCTAssertFalse(context.hasChanges)
        XCTAssertThrowsError(try BillBackupService.restoreWithSummary(
            document, modelContext: context, confirmedPaymentTargets: [:]
        ))
        XCTAssertThrowsError(try BillBackupService.restoreWithSummary(document, modelContext: context, save: {
            throw PersistenceTestError.saveFailed
        })) { error in
            XCTAssertEqual(error as? PersistenceTestError, .saveFailed)
        }
        XCTAssertEqual(local.updatedAt, updated)
        XCTAssertFalse(local.isEdited)
        XCTAssertTrue(local.payments.isEmpty)
        XCTAssertEqual(local.paidAmount, 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PaymentRecord>()), 0)
        XCTAssertEqual(try BillBackupService.restoreWithSummary(
            document, modelContext: context, confirmedPaymentTargets: preview.restoredPaymentTargets
        ), preview)
        try coordinator.reconcile()
        XCTAssertEqual(local.amount - local.paidAmount, 70)
        XCTAssertEqual(local.occurrenceIndex, 1)
        XCTAssertGreaterThan(local.updatedAt, updated)
        XCTAssertTrue(local.isEdited)
        XCTAssertEqual(local.payments.map(\.id), [paymentID])
        XCTAssertEqual(try BillBackupService.restore(document, modelContext: context), 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Bill>()), 2)
        let restored = try XCTUnwrap(local.payments.first)
        try PaymentRecordCoordinator(modelContext: context).void(restored)
        let afterVoid = try BillBackupService.restoreWithSummary(document, modelContext: context)
        XCTAssertEqual(afterVoid.added, 0)
        XCTAssertEqual(afterVoid.conflictingOccurrences, 1)
        XCTAssertTrue(restored.isVoided)
        XCTAssertEqual(local.paidAmount, 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PaymentRecord>()), 1)
    }

    @MainActor
    func testFullyPaidMergeCancelsOnlyStillSettledTargetsIfReminderRefreshFails() async throws {
        let container = try makeBackupContainer()
        let context = container.mainContext
        let today = Calendar.current.startOfDay(for: Date())
        let plan = BillPlan(
            title: "房租", kind: .life, category: .rent, amountMode: .fixed, fixedAmount: 100,
            startDate: today, recurrenceUnit: .month, recurrenceInterval: 2, occurrenceLimit: 2
        )
        context.insert(plan)
        try BillPlanCoordinator(modelContext: context).installNewPlan(plan, asOf: today)
        let local = try XCTUnwrap(plan.bills.first { $0.occurrenceIndex == 1 })
        let other = try XCTUnwrap(plan.bills.first { $0.occurrenceIndex == 0 })
        var document = try BillBackupService.decode(BillBackupService.exportData(modelContext: context, now: today))
        var incoming = try XCTUnwrap(document.plans[0].bills.first { $0.id == local.id })
        incoming.id = UUID()
        incoming.occurrenceIndex = 2
        incoming.occurrenceKey = Bill.occurrenceKey(planID: plan.id, index: 2)
        incoming.paidAmount = 100
        incoming.isEdited = true
        incoming.payments = [PaymentBackupRecord(
            id: UUID(), amount: 100, paidAt: today, sourceRaw: PaymentRecordSource.manual.rawValue,
            createdAt: today, updatedAt: today
        )]
        document.plans[0].bills = [incoming]
        let summary = try BillBackupService.restoreWithSummary(document, modelContext: context)
        XCTAssertEqual(summary.settledPaymentTargets.map(\.id), [local.id])
        for undo in [false, true] {
            let center = OrderedNotificationCenterClient(pendingBillIDs: [local.id, other.id])
            let notifications = NotificationCoordinator(modelContext: context, scheduler: NotificationScheduler(center: center))
            if undo {
                try PaymentRecordCoordinator(modelContext: context).void(XCTUnwrap(local.payments.first))
            }
            _ = await BackupSettingsView.finishRestore(summary, coordinator: notifications) { _ in
                var failed = NotificationReconcileReport()
                failed.failures.append(NotificationReconcileFailure(billID: nil, identifier: nil, stage: .fetch, message: "读取失败"))
                return failed
            }
            XCTAssertTrue(center.pending.contains { $0.identifier.contains(other.id.uuidString) })
            XCTAssertEqual(center.pending.contains { $0.identifier.contains(local.id.uuidString) }, undo)
        }
    }

    @MainActor
    func testStoppedOrdinaryPeriodCannotBeReplacedByDifferentPaidDayWithSameIndex() throws {
        let local = try makeBackupContainer()
        let remote = try makeBackupContainer()
        let calendar = Calendar.current
        let stop = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 12)))
        let first = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 25)))
        let changed = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: first))
        let second = try XCTUnwrap(calendar.date(byAdding: .month, value: 1, to: first))
        let plan = BillPlan(
            title: "房贷", kind: .life, category: .mortgage, amountMode: .fixed, fixedAmount: 100,
            startDate: first, recurrenceUnit: .month, recurrenceInterval: 1, occurrenceLimit: 2
        )
        let context = local.mainContext
        context.insert(plan)
        let coordinator = BillPlanCoordinator(modelContext: context, now: { stop })
        try coordinator.installNewPlan(plan, asOf: stop)
        let common = try BillBackupService.decode(BillBackupService.exportData(modelContext: context, now: stop))
        try BillBackupService.restore(common, modelContext: remote.mainContext)
        XCTAssertEqual(try coordinator.stopPlan(plan, asOf: stop).count, 2)
        XCTAssertNil(plan.stoppedTransitions)

        let copy = try XCTUnwrap(try remote.mainContext.fetch(FetchDescriptor<BillPlan>()).first)
        let other = BillPlanCoordinator(modelContext: remote.mainContext, now: { stop })
        try other.replaceFutureInstances(for: copy, from: stop) { $0.startDate = changed }
        let paid = try XCTUnwrap(copy.bills.first { $0.occurrenceIndex == 0 })
        XCTAssertEqual(paid.scheduledDueDate, changed)
        try PaymentRecordCoordinator(modelContext: remote.mainContext, now: { stop }).add(to: paid, amount: 100, paidAt: stop)
        let backup = try BillBackupService.decode(BillBackupService.exportData(modelContext: remote.mainContext, now: stop))
        let preview = try BillBackupService.preflight(backup, modelContext: context)
        XCTAssertEqual(preview.conflictingOccurrences, 1)
        XCTAssertEqual(preview.added, 0)
        XCTAssertEqual(try BillBackupService.restoreWithSummary(backup, modelContext: context), preview)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Bill>()), 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PaymentRecord>()), 0)
        _ = try coordinator.resumePlan(plan, asOf: stop)
        try coordinator.reconcile()
        let restored = try BillBackupService.decode(BillBackupService.exportData(modelContext: context, now: stop))
        XCTAssertEqual(restored.plans[0].bills.map(\.dueDate).sorted(), [first, second])
        XCTAssertTrue(restored.plans[0].bills.allSatisfy { $0.paidAmount == 0 })
    }

    @MainActor
    func testMergeProtectsUnmaterializedIndexButPreservesMatchingPaymentAndEarlierHistory() throws {
        let container = try makeBackupContainer()
        let context = container.mainContext
        let calendar = Calendar.current
        let start = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 25)))
        let effective = try XCTUnwrap(calendar.date(byAdding: .month, value: 1, to: start))
        let expected = try XCTUnwrap(calendar.date(byAdding: .month, value: 12, to: effective))
        let plan = BillPlan(
            title: "房租", kind: .life, category: .rent, amountMode: .fixed, fixedAmount: 100,
            startDate: start, recurrenceUnit: .month, recurrenceInterval: 1,
            scheduleEffectiveDate: effective, scheduleBaseIndex: 5, occurrenceLimit: 18
        )
        context.insert(plan)
        try BillPlanCoordinator(modelContext: context, now: { start }).installNewPlan(plan, asOf: start)
        XCTAssertFalse(plan.bills.contains { $0.occurrenceIndex == 17 })
        var backup = try BillBackupService.decode(BillBackupService.exportData(modelContext: context, now: start))
        let sample = try XCTUnwrap(backup.plans[0].bills.first)
        func paidPeriod(_ index: Int, _ due: Date) -> BillBackupRecord {
            var period = sample
            period.id = UUID()
            period.occurrenceIndex = index
            period.occurrenceKey = Bill.occurrenceKey(planID: plan.id, index: index)
            period.scheduledDueDate = due
            period.dueDate = due
            period.billingMonth = due
            period.paidAmount = 30
            period.isEdited = true
            period.payments = [PaymentBackupRecord(
                id: UUID(), amount: 30, paidAt: start, sourceRaw: PaymentRecordSource.manual.rawValue,
                createdAt: start, updatedAt: start
            )]
            return period
        }
        let old = paidPeriod(4, start.addingTimeInterval(-86400))
        backup.plans[0].bills = [old, paidPeriod(17, expected.addingTimeInterval(86400))]
        let result = try BillBackupService.restoreWithSummary(backup, modelContext: context)
        XCTAssertEqual(result.conflictingOccurrences, 1)
        XCTAssertEqual(result.added, 1)
        XCTAssertTrue(plan.bills.contains { $0.id == old.id && $0.paidAmount == 30 })
        XCTAssertFalse(plan.bills.contains { $0.occurrenceIndex == 17 })
        let matching = paidPeriod(17, expected)
        backup.plans[0].bills = [matching]
        XCTAssertEqual(try BillBackupService.restore(backup, modelContext: context), 1)
        try BillPlanCoordinator(modelContext: context, now: { effective }).reconcile()
        XCTAssertEqual(plan.bills.filter { $0.occurrenceIndex == 17 }.map(\.id), [matching.id])
        XCTAssertEqual(plan.bills.first { $0.id == matching.id }?.paidAmount, 30)
    }

    @MainActor
    func testStoppedPlanReservesBothIndexAndDateDuringMergeAndResume() throws {
        let source = try makeBackupContainer()
        let target = try makeBackupContainer()
        let calendar = Calendar.current
        let stop = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 10)))
        let kept = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 28)))
        let next = try XCTUnwrap(calendar.date(from: DateComponents(year: 2027, month: 1, day: 10)))
        let transition = StoppedTransition(index: 0, scheduledDate: kept)
        let local = BillPlan(
            title: "车贷", kind: .life, category: .carLoan, amountMode: .fixed, fixedAmount: 100,
            startDate: stop, recurrenceUnit: .month, recurrenceInterval: 1, isActive: false,
            scheduleEffectiveDate: next, scheduleBaseIndex: 1, occurrenceLimit: 2,
            stoppedAt: stop, stoppedTransitions: [transition]
        )
        let context = target.mainContext
        context.insert(local)
        try context.save()
        let plan = BillPlan(
            id: local.id, title: local.title, kind: .life, category: local.category, amountMode: .fixed, fixedAmount: 100,
            startDate: next, recurrenceUnit: .month, recurrenceInterval: 1, occurrenceLimit: 1
        )
        source.mainContext.insert(plan)
        try BillPlanCoordinator(modelContext: source.mainContext, now: { stop }).installNewPlan(plan, asOf: stop)
        let other = try XCTUnwrap(plan.bills.first)
        try PaymentRecordCoordinator(modelContext: source.mainContext, now: { stop }).add(to: other, amount: 30, paidAt: stop)
        var backup = try BillBackupService.decode(BillBackupService.exportData(modelContext: source.mainContext, now: stop))
        let conflict = BillBackupService.RestoreSummary(conflictingOccurrences: 1, differentSettings: 1)
        XCTAssertEqual(try BillBackupService.restoreWithSummary(backup, modelContext: context), conflict)
        backup.plans[0].bills[0].occurrenceIndex = 3
        backup.plans[0].bills[0].occurrenceKey = Bill.occurrenceKey(planID: local.id, index: 3)
        XCTAssertEqual(try BillBackupService.restoreWithSummary(backup, modelContext: context), conflict)
        backup.plans[0].bills[0].dueDate = next.addingTimeInterval(86400)
        backup.plans[0].bills[0].scheduledDueDate = next.addingTimeInterval(86400)
        backup.plans[0].bills[0].occurrenceIndex = 0
        backup.plans[0].bills[0].occurrenceKey = Bill.occurrenceKey(planID: local.id, index: 0)
        XCTAssertEqual(try BillBackupService.restoreWithSummary(backup, modelContext: context), conflict)
        XCTAssertEqual(local.stoppedTransitions, [transition])
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PaymentRecord>()), 0)
        let coordinator = BillPlanCoordinator(modelContext: context, now: { stop })
        _ = try coordinator.resumePlan(local, asOf: stop)
        try coordinator.reconcile()
        let exported = try BillBackupService.decode(BillBackupService.exportData(modelContext: context, now: stop))
        XCTAssertEqual(exported.plans[0].bills.map(\.dueDate).sorted(), [kept, next])
        XCTAssertNil(exported.plans[0].stoppedTransitions)
    }

    @MainActor
    func testDetachedPaymentBlocksOnlyItsOriginalPlanDuringMixedRestore() throws {
        let source = try makeBackupContainer()
        let target = try makeBackupContainer()
        let today = Calendar.current.startOfDay(for: Date())
        let plan = BillPlan(
            title: "房租", kind: .life, category: .rent, amountMode: .fixed,
            fixedAmount: 100, startDate: today, recurrenceUnit: .month, recurrenceInterval: 1, occurrenceLimit: 2
        )
        source.mainContext.insert(plan)
        try BillPlanCoordinator(modelContext: source.mainContext).installNewPlan(plan, asOf: today)
        let unrelated = Bill(billingMonth: today, amount: 25, dueDate: today, title: "水费", card: nil)
        source.mainContext.insert(unrelated)
        try source.mainContext.save()
        let document = try BillBackupService.decode(BillBackupService.exportData(modelContext: source.mainContext, now: today))
        let context = target.mainContext
        let id = try XCTUnwrap(plan.bills.first { $0.occurrenceIndex == 0 }?.id)
        let local = Bill(id: id, billingMonth: today, amount: 100, dueDate: today, title: plan.title, card: nil)
        context.insert(local)
        let payment = try PaymentRecordCoordinator(modelContext: context).add(to: local, amount: 100, paidAt: today)
        let preview = try BillBackupService.preflight(document, modelContext: context)
        XCTAssertEqual(preview, .init(added: 1, conflictingPlans: 1))
        XCTAssertTrue(BackupSettingsView.restorePreview(document, summary: preview).contains("为避免重复记账"))
        XCTAssertEqual(try BillBackupService.restoreWithSummary(document, modelContext: context), preview)
        try BillPlanCoordinator(modelContext: context).reconcile()
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<BillPlan>()), 0)
        XCTAssertEqual(Set(try context.fetch(FetchDescriptor<Bill>()).map(\.id)), [id, unrelated.id])
        XCTAssertEqual(local.payments.map(\.id), [payment.id])
        XCTAssertNil(local.plan)
        XCTAssertFalse(local.isOpen)
        XCTAssertEqual(try BillBackupService.restore(document, modelContext: context), 0)
    }

    @MainActor
    func testStoppedPlanKeepsOlderDebtAndPaymentsButSkipsLaterUnprocessedDays() throws {
        let source = try makeBackupContainer()
        let target = try makeBackupContainer()
        let today = Calendar.current.startOfDay(for: Date())
        let first = today.addingTimeInterval(-3 * 86400)
        let stoppedAt = today.addingTimeInterval(-2 * 86400)
        let plan = BillPlan(
            title: "租金", kind: .life, category: .rent, amountMode: .fixed,
            fixedAmount: 100, startDate: first, recurrenceUnit: .day, recurrenceInterval: 1, occurrenceLimit: 4
        )
        source.mainContext.insert(plan)
        try BillPlanCoordinator(modelContext: source.mainContext).installNewPlan(plan, asOf: today)
        let paid = try XCTUnwrap(plan.bills.first { $0.occurrenceIndex == 3 })
        try PaymentRecordCoordinator(modelContext: source.mainContext).add(to: paid, amount: 40, paidAt: today)
        var document = try BillBackupService.decode(BillBackupService.exportData(modelContext: source.mainContext, now: today))
        let context = target.mainContext
        let local = BillPlan(
            id: plan.id, title: plan.title, kind: .life, category: .rent, amountMode: .fixed, fixedAmount: 100,
            startDate: first, recurrenceUnit: .day, recurrenceInterval: 1, isActive: false, occurrenceLimit: 4,
            stoppedAt: stoppedAt
        )
        context.insert(local)
        try context.save()
        let preview = try BillBackupService.preflight(document, modelContext: context)
        XCTAssertEqual(preview, .init(added: 3, outdatedFuture: 1, differentSettings: 1))
        local.stoppedAt = nil
        try context.save()
        document.version = 5
        document.exportedAt = stoppedAt
        XCTAssertEqual(try BillBackupService.restoreWithSummary(document, modelContext: context), preview)
        XCTAssertEqual(local.bills.map(\.occurrenceIndex).sorted(), [0, 1, 3])
        XCTAssertEqual(local.bills.first { $0.id == paid.id }?.paidAmount, 40)
        XCTAssertFalse(local.isActive)
    }

    @MainActor
    func testStoppedScheduleBackupRejectsDuplicateOrInvalidReservationsBeforeWriting() throws {
        let source = try makeBackupContainer()
        let target = try makeBackupContainer()
        let today = Calendar.current.startOfDay(for: Date())
        let due = today.addingTimeInterval(86400)
        let later = today.addingTimeInterval(2 * 86400)
        let first = StoppedTransition(index: 0, scheduledDate: due)
        let plan = BillPlan(
            title: "租金", kind: .life, category: .rent, amountMode: .fixed, fixedAmount: 100, startDate: later,
            recurrenceUnit: .month, recurrenceInterval: 1, isActive: false, scheduleBaseIndex: 2, occurrenceLimit: 4,
            stoppedAt: today, stoppedTransitions: [first]
        )
        source.mainContext.insert(plan)
        try source.mainContext.save()
        let valid = try BillBackupService.decode(BillBackupService.exportData(modelContext: source.mainContext, now: today))
        let context = target.mainContext
        let changes: [(inout PlanBackupRecord) -> Void] = [
            { $0.isActive = true },
            { $0.stoppedAt = nil },
            { $0.stoppedAt = due },
            { $0.stoppedTransitions = [StoppedTransition(index: 0, scheduledDate: later)] },
            { $0.recurrenceUnitRaw = RecurrenceUnit.none.rawValue; $0.occurrenceLimit = nil },
            { $0.stoppedTransitions = [first, StoppedTransition(index: 0, scheduledDate: later)] },
            { $0.stoppedTransitions = [first, StoppedTransition(index: 1, scheduledDate: due.addingTimeInterval(60))] },
            { $0.stoppedTransitions = [StoppedTransition(index: 2, scheduledDate: later)] },
            { $0.stoppedTransitions = [StoppedTransition(index: -1, scheduledDate: due)] }
        ]
        for change in changes {
            var bad = valid
            change(&bad.plans[0])
            XCTAssertThrowsError(try BillBackupService.restore(bad, modelContext: context))
            XCTAssertFalse(context.hasChanges)
        }
        var old = valid
        old.version = 5
        XCTAssertThrowsError(try BillBackupService.restore(old, modelContext: context))
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<BillPlan>()), 0)
        XCTAssertEqual(try BillBackupService.restore(valid, modelContext: context), 1)
        let restored = try XCTUnwrap(try context.fetch(FetchDescriptor<BillPlan>()).first)
        XCTAssertEqual(restored.stoppedAt, today)
        XCTAssertEqual(restored.stoppedTransitions, [first])
    }

    @MainActor
    func testLegacyPaymentDateExportPreservesLedgerAndLeavesOriginalUntouched() throws {
        let source = try makeBackupContainer()
        let target = try makeBackupContainer()
        let context = source.mainContext
        let today = Calendar.current.startOfDay(for: Date())
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = BeijingTime.zone
        let old = try XCTUnwrap(calendar.date(from: DateComponents(year: 1899, month: 12, day: 31)))
        let boundary = try XCTUnwrap(calendar.date(from: DateComponents(year: 1900, month: 1, day: 1)))
        let bill = Bill(billingMonth: today, amount: 100, paidAmount: 10, dueDate: today, title: "房租", card: nil)
        let first = PaymentRecord(amount: 10, paidAt: boundary, bill: bill)
        context.insert(bill)
        context.insert(first)
        try context.save()
        var warned = false
        let normal = try BillBackupService.decode(BackupExport.data(modelContext: context, now: today) { warned = true })
        XCTAssertFalse(warned)
        let normalDate = try XCTUnwrap(normal.looseBills[0].payments?.first?.paidAt)
        XCTAssertTrue(calendar.isDate(normalDate, inSameDayAs: boundary))
        let active = PaymentRecord(amount: 20, paidAt: old, note: "首笔", bill: bill)
        let voided = PaymentRecord(amount: 30, paidAt: old, voidedAt: today, bill: bill)
        bill.paidAmount = 30
        context.insert(active)
        context.insert(voided)
        try context.save()
        let backup = try BillBackupService.decode(BackupExport.data(modelContext: context, now: today) { warned = true })
        XCTAssertTrue(warned)
        XCTAssertEqual(active.paidAt, old)
        XCTAssertEqual(active.source, .manual)
        XCTAssertEqual(voided.paidAt, old)
        XCTAssertFalse(context.hasChanges)
        let index = try XCTUnwrap(backup.looseBills[0].payments?.firstIndex { $0.id == active.id })
        XCTAssertEqual(backup.looseBills[0].payments?[index].legacyPaidAtSeconds, old.timeIntervalSince1970)
        var invalid = backup
        invalid.looseBills[0].payments?[index].sourceRaw = PaymentRecordSource.manual.rawValue
        invalid.looseBills[0].payments?[index].paidAt = old
        invalid.looseBills[0].payments?[index].legacyPaidAtSeconds = nil
        XCTAssertThrowsError(try BillBackupService.restore(invalid, modelContext: target.mainContext))
        XCTAssertFalse(target.mainContext.hasChanges)
        let preview = try BillBackupService.preflight(backup, modelContext: target.mainContext)
        XCTAssertTrue(BackupSettingsView.restorePreview(backup, summary: preview).contains("历史累计还款"))
        XCTAssertEqual(try BillBackupService.restoreWithSummary(backup, modelContext: target.mainContext), preview)
        let restored = try XCTUnwrap(try target.mainContext.fetch(FetchDescriptor<Bill>()).first)
        XCTAssertEqual(restored.paidAmount, 30)
        XCTAssertEqual(restored.payments.count, 3)
        XCTAssertTrue(restored.payments.first { $0.id == voided.id }?.isVoided == true)
        let payment = try XCTUnwrap(restored.payments.first { $0.id == active.id })
        XCTAssertNil(payment.paidAt)
        XCTAssertEqual(payment.source, .migratedAggregate)
        XCTAssertEqual(payment.note, "首笔")
        try PaymentRecordCoordinator(modelContext: target.mainContext).void(payment)
        XCTAssertEqual(restored.paidAmount, 10)
        XCTAssertNoThrow(try BillBackupService.exportData(modelContext: target.mainContext, now: today))
    }

    @MainActor
    func testMergeRechecksLocalLimitRuleAndOccurrenceIdentityAfterPreview() throws {
        let container = try ModelContainer(
            for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let now = Date()
        let start = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 3, to: now))
        let plan = BillPlan(
            title: "房租", kind: .life, category: .rent, amountMode: .fixed,
            fixedAmount: 100, startDate: start, recurrenceUnit: .month, recurrenceInterval: 1, occurrenceLimit: 3
        )
        context.insert(plan)
        try context.save()
        var backup = try BillBackupService.decode(BillBackupService.exportData(modelContext: context, now: now))
        backup.plans[0].bills = try (0..<3).map { index in
            let due = try XCTUnwrap(Calendar.current.date(byAdding: .month, value: index, to: start))
            return BillBackupRecord(
                id: UUID(), billingMonth: due, amount: 100, paidAmount: 0, dueDate: due,
                note: nil, title: plan.title, categoryRaw: plan.categoryRaw, amountPending: false,
                isEdited: false, isSkipped: false, occurrenceIndex: index, scheduledDueDate: due,
                occurrenceKey: Bill.occurrenceKey(planID: plan.id, index: index), createdAt: now, updatedAt: now,
                payments: []
            )
        }
        XCTAssertEqual(try BillBackupService.preflight(backup, modelContext: context).added, 3)
        plan.occurrenceLimit = 2
        try context.save()
        XCTAssertEqual(try BillBackupService.preflight(backup, modelContext: context).outdatedFuture, 1)
        plan.recurrenceInterval = 2
        try context.save()
        let summary = try BillBackupService.restoreWithSummary(backup, modelContext: context)
        XCTAssertEqual(summary, .init(added: 1, outdatedFuture: 2, differentSettings: 1))
        try BillPlanCoordinator(modelContext: context).reconcile()
        let bills = try context.fetch(FetchDescriptor<Bill>()).sorted { $0.occurrenceIndex < $1.occurrenceIndex }
        XCTAssertEqual(bills.map(\.occurrenceIndex), [0, 1])
        XCTAssertEqual(bills.first?.id, backup.plans[0].bills[0].id)
        XCTAssertTrue(Calendar.current.isDate(try XCTUnwrap(bills.last?.dueDate), inSameDayAs: backup.plans[0].bills[2].dueDate))
        XCTAssertEqual(try BillBackupService.preflight(backup, modelContext: context).conflictingOccurrences, 1)
    }

    @MainActor
    func testCommittedRestoreRefreshesWidgetAndRemindersEvenWhenGenerationFails() async throws {
        let container = try ModelContainer(
            for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        context.insert(BillPlan(
            title: "超限日计划", kind: .life, category: .rent, amountMode: .fixed,
            fixedAmount: 100, startDate: Date(timeIntervalSince1970: -2_208_988_800),
            recurrenceUnit: .day, recurrenceInterval: 1
        ))
        try context.save()
        let due = Date().addingTimeInterval(3 * 86_400)
        let bill = v1BillRecord(id: UUID(), dueDate: due, amount: 100, paid: 0, title: "房租")
        let backup = BillBackupDocumentModel(version: 1, exportedAt: Date(), plans: [], looseBills: [bill])
        let summary = try BillBackupService.restoreWithSummary(backup, modelContext: context)
        for fail in [false, true] {
            let center = PersistenceNotificationCenter(shouldFailAdds: fail)
            var snapshotIDs: [UUID] = []
            let notifications = NotificationCoordinator(
                modelContext: context, scheduler: NotificationScheduler(center: center),
                widgetRefresh: { bills, _ in snapshotIDs = bills.map(\.id) }
            )
            let result = await BackupSettingsView.finishRestore(summary, coordinator: notifications)
            XCTAssertEqual(snapshotIDs, [bill.id])
            XCTAssertEqual(center.addedRequestCount > 0, !fail)
            XCTAssertTrue(result.contains("已恢复 1 条记录"))
            XCTAssertTrue(result.contains("以后各期未能更新"))
            XCTAssertEqual(result.contains("提醒未能更新"), fail)
        }
    }

    @MainActor
    func testBackupRoundTripPreservesEditedPlanScheduleIdentity() throws {
        let source = try ModelContainer(
            for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let sourceContext = source.mainContext
        let start = Date(timeIntervalSince1970: 1_767_139_200)
        let effective = Date(timeIntervalSince1970: 1_774_051_200)
        let scheduled = Date(timeIntervalSince1970: 1_776_729_600)
        let plan = BillPlan(
            title: "编辑后的房租",
            kind: .life,
            category: .rent,
            amountMode: .fixed,
            fixedAmount: 6_500,
            startDate: start,
            recurrenceUnit: .month,
            recurrenceInterval: 1,
            scheduleEffectiveDate: effective,
            scheduleBaseIndex: 4,
            occurrenceLimit: 24
        )
        let bill = Bill(
            billingMonth: scheduled,
            amount: 6_500,
            dueDate: scheduled,
            occurrenceIndex: 4,
            scheduledDueDate: scheduled,
            occurrenceKey: Bill.occurrenceKey(planID: plan.id, index: 4),
            plan: plan,
            card: nil
        )
        sourceContext.insert(plan)
        sourceContext.insert(bill)
        try sourceContext.save()

        let data = try BillBackupService.exportData(modelContext: sourceContext, now: Date())
        let document = try BillBackupService.decode(data, systemTimeZone: BeijingTime.zone)
        let target = try ModelContainer(
            for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        XCTAssertEqual(
            try BillBackupService.restore(document, modelContext: target.mainContext),
            2
        )

        let restoredPlan = try XCTUnwrap(
            try target.mainContext.fetch(FetchDescriptor<BillPlan>()).first
        )
        let restoredBill = try XCTUnwrap(
            try target.mainContext.fetch(FetchDescriptor<Bill>()).first
        )
        XCTAssertEqual(restoredPlan.scheduleEffectiveDate, effective)
        XCTAssertEqual(restoredPlan.scheduleBaseIndex, 4)
        XCTAssertEqual(restoredPlan.occurrenceLimit, 24)
        XCTAssertEqual(restoredBill.occurrenceIndex, 4)

        // 旧版本备份不可能带总期数；带了说明文件被篡改或来源不明。
        var legacy = document
        legacy.version = 3
        let limitedTarget = try ModelContainer(
            for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        XCTAssertThrowsError(try BillBackupService.restore(legacy, modelContext: limitedTarget.mainContext))
        legacy.plans[0].occurrenceLimit = nil
        XCTAssertEqual(try BillBackupService.restore(legacy, modelContext: limitedTarget.mainContext), 2)
        XCTAssertEqual(
            restoredBill.occurrenceKey,
            Bill.occurrenceKey(planID: restoredPlan.id, index: 4)
        )
    }

    @MainActor
    func testBackupRoundTripPreservesStatementDay31ForPlanCardBillAndReminderSnapshot() throws {
        let source = try ModelContainer(
            for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let sourceContext = source.mainContext
        let scheduled = Date(timeIntervalSince1970: 1_780_000_000)
        let card = CreditCard(
            bankName: "云鑫信用卡",
            nickname: "31日卡",
            statementDay: 31,
            dueDay: 8
        )
        let plan = BillPlan(
            title: "31日卡账单",
            kind: .creditCard,
            category: .creditCard,
            amountMode: .fixed,
            fixedAmount: 1_000,
            startDate: scheduled,
            recurrenceUnit: .month,
            recurrenceInterval: 1,
            card: card
        )
        let bill = Bill(
            billingMonth: scheduled,
            amount: 1_000,
            dueDate: scheduled,
            title: plan.title,
            occurrenceIndex: 0,
            scheduledDueDate: scheduled,
            occurrenceKey: Bill.occurrenceKey(planID: plan.id, index: 0),
            plan: plan,
            card: card
        )
        sourceContext.insert(card)
        sourceContext.insert(plan)
        sourceContext.insert(bill)
        try sourceContext.save()

        let data = try BillBackupService.exportData(modelContext: sourceContext, now: scheduled)
        let document = try BillBackupService.decode(data)
        let target = try ModelContainer(
            for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        XCTAssertEqual(
            try BillBackupService.restore(document, modelContext: target.mainContext),
            2
        )

        let restoredPlan = try XCTUnwrap(
            try target.mainContext.fetch(FetchDescriptor<BillPlan>()).first
        )
        let restoredBill = try XCTUnwrap(
            try target.mainContext.fetch(FetchDescriptor<Bill>()).first
        )
        XCTAssertEqual(restoredPlan.card?.statementDay, 31)
        XCTAssertEqual(restoredBill.card?.statementDay, 31)
        XCTAssertEqual(BillReminderSnapshot(bill: restoredBill).statementDay, 31)
    }

    /// 单次 save 边界：编辑计划时若最终 save 失败，计划字段与账期改动必须整体回滚，磁盘也不留半成品。
    @MainActor
    func testPlanEditSaveFailureRollsBackPlanFieldsAndOccurrences() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("CreditCardManager.store")

        let originalStart = cal.date(from: DateComponents(year: 2026, month: 1, day: 10))!
        let today = cal.date(from: DateComponents(year: 2026, month: 3, day: 20))!

        do {
            let container = try ModelContainer(
            for: Schema(versionedSchema: AppSchemaV6.self),
                configurations: [ModelConfiguration(url: storeURL)]
            )
            let context = container.mainContext
            let card = CreditCard(
                bankName: "原卡", nickname: "原卡", statementDay: 20, dueDay: 10
            )
            let plan = BillPlan(
                title: "原卡", kind: .creditCard, category: .creditCard, amountMode: .fixed,
                fixedAmount: 6500, startDate: originalStart, recurrenceUnit: .month,
                recurrenceInterval: 1, card: card
            )
            context.insert(card)
            context.insert(plan)
            try context.save()
            try BillPlanCoordinator(modelContext: context, calendar: cal, now: { today }).reconcile()
            // 同卡的独立账单不属于被编辑计划，恢复卡片反向集合时也不能丢失。
            context.insert(Bill(billingMonth: originalStart, amount: 99, dueDate: today, card: card))
            try context.save()
        }

        let container = try ModelContainer(
            for: Schema(versionedSchema: AppSchemaV6.self),
            configurations: [ModelConfiguration(url: storeURL)]
        )
        let context = container.mainContext
        let plan = try XCTUnwrap(try context.fetch(FetchDescriptor<BillPlan>()).first)
        let originalCard = try XCTUnwrap(plan.card)
        let beforeIDs = Set(try context.fetch(FetchDescriptor<Bill>()).map(\.id))
        let beforePlanIDs = Set(plan.bills.map(\.id))
        let beforeCardIDs = Set(originalCard.bills.map(\.id))
        XCTAssertTrue(try context.fetch(FetchDescriptor<Bill>()).contains {
            cal.startOfDay(for: $0.scheduledDueDate) > cal.startOfDay(for: today)
        }, "编辑前应存在纯净未来账期")

        let editedStart = cal.date(from: DateComponents(year: 2026, month: 1, day: 15))!
        let coordinator = BillPlanCoordinator(modelContext: context, calendar: cal, now: { today })
        XCTAssertThrowsError(try coordinator.replaceFutureInstances(
            for: plan,
            from: today,
            applyFields: { p in
                p.title = "改成别的名字"
                p.startDate = editedStart
                PlanStatementCard.apply(to: p, statementDay: 25, context: context)
            },
            save: { throw PersistenceTestError.saveFailed }
        ))

        XCTAssertEqual(plan.title, "原卡", "计划名回滚")
        XCTAssertEqual(plan.startDate, originalStart, "计划开始日回滚")
        XCTAssertEqual(plan.card?.id, originalCard.id, "计划卡片关联回滚")
        XCTAssertEqual(originalCard.bankName, "原卡", "卡片名称回滚")
        XCTAssertEqual(originalCard.nickname, "原卡", "卡片昵称回滚")
        XCTAssertEqual(originalCard.statementDay, 20, "账单日回滚")
        XCTAssertEqual(originalCard.dueDay, 10, "还款日回滚")
        XCTAssertTrue(plan.bills.allSatisfy { $0.card?.id == originalCard.id }, "账期卡片关联回滚")
        XCTAssertEqual(plan.bills.count, beforePlanIDs.count, "计划关系不能残留回滚时已撤销的新账期")
        XCTAssertEqual(originalCard.bills.count, beforeCardIDs.count, "卡片关系不能残留回滚时已撤销的新账期")
        XCTAssertEqual(
            Set(try context.fetch(FetchDescriptor<Bill>()).map(\.id)),
            beforeIDs,
            "回滚后账期集合与编辑前一致：未来账期没被删、也没有新增残留"
        )

        // 回滚后的内存对象也必须干净，后续正常保存不能把失败编辑写回磁盘。
        try context.save()
        let reopened = try ModelContainer(
            for: Schema(versionedSchema: AppSchemaV6.self),
            configurations: [ModelConfiguration(url: storeURL)]
        )
        let rc = reopened.mainContext
        let reopenedPlan = try XCTUnwrap(try rc.fetch(FetchDescriptor<BillPlan>()).first)
        XCTAssertEqual(reopenedPlan.title, "原卡")
        XCTAssertEqual(reopenedPlan.startDate, originalStart)
        XCTAssertEqual(reopenedPlan.card?.statementDay, 20)
        XCTAssertEqual(reopenedPlan.card?.dueDay, 10)
        XCTAssertEqual(Set(reopenedPlan.bills.map(\.id)), beforePlanIDs)
        XCTAssertEqual(Set(try XCTUnwrap(reopenedPlan.card).bills.map(\.id)), beforeCardIDs)
        XCTAssertEqual(Set(try rc.fetch(FetchDescriptor<Bill>()).map(\.id)), beforeIDs)
    }

    @MainActor
    func testRemovingStatementDayClearsExistingBillFallback() throws {
        let container = try ModelContainer(
            for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let dueDate = Date(timeIntervalSince1970: 1_786_838_400)
        let card = CreditCard(bankName: "招行", nickname: "招行", statementDay: 20, dueDay: 8)
        let plan = BillPlan(
            title: "招行", kind: .creditCard, category: .creditCard,
            amountMode: .perOccurrence, fixedAmount: nil, startDate: dueDate,
            recurrenceUnit: .month, recurrenceInterval: 1, card: card
        )
        let bill = Bill(
            billingMonth: dueDate, amount: 0, dueDate: dueDate,
            amountPending: true, occurrenceIndex: 0,
            occurrenceKey: Bill.occurrenceKey(planID: plan.id, index: 0),
            plan: plan, card: card
        )
        context.insert(card)
        context.insert(plan)
        context.insert(bill)
        try context.save()

        PlanStatementCard.apply(to: plan, statementDay: nil, context: context)

        XCTAssertNil(plan.card)
        XCTAssertNil(bill.card)
        XCTAssertNil(BillReminderSnapshot(bill: bill).statementDay)
    }

    // MARK: - v1 备份导入 legacy segment 规范化

    /// v1 JSON 计划当前规则已改（每 2 个月），含两笔旧 closest 会撞到同一 index 的历史账单；
    /// 导入后历史日期不变、当前规则账期全部生成、occurrenceKey 全局唯一，磁盘重开仍正确。
    @MainActor
    func testV1BackupWithEditedRuleRestoresLegacySegmentAndReconciles() throws {
        let cal = gregorianUTC()
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("CreditCardManager.store")

        let planID = UUID()
        let billAID = UUID()   // 2026-01-05
        let billBID = UUID()   // 2026-02-05（旧 closest 会和 A 撞同一 index）
        let currentStart = ymd(cal, 2026, 1, 15)   // 已改过：每 2 个月 → 1/15, 3/15, 5/15, 7/15, 9/15…
        let billADue = ymd(cal, 2026, 1, 5)
        let billBDue = ymd(cal, 2026, 2, 5)

        let document = v1PlanDocument(
            planID: planID, startDate: currentStart, interval: 2,
            bills: [
                v1BillRecord(id: billAID, dueDate: billADue, amount: 1_000, paid: 200, title: "一月房租"),
                v1BillRecord(id: billBID, dueDate: billBDue, amount: 1_000, paid: 0, title: "二月房租")
            ]
        )

        let container = try ModelContainer(
            for: Schema(versionedSchema: AppSchemaV6.self),
            configurations: [ModelConfiguration(url: storeURL)]
        )
        let context = container.mainContext
        let added = try BillBackupService.restore(document, modelContext: context)
        XCTAssertEqual(added, 3)

        let bills = try context.fetch(FetchDescriptor<Bill>())
        let a = try XCTUnwrap(bills.first { $0.id == billAID })
        let b = try XCTUnwrap(bills.first { $0.id == billBID })
        XCTAssertEqual(a.dueDate, billADue)
        XCTAssertEqual(a.scheduledDueDate, billADue, "历史真实日期不得被改写")
        XCTAssertEqual(a.paidAmount, 200)
        XCTAssertEqual(b.dueDate, billBDue)
        XCTAssertNotEqual(a.occurrenceIndex, b.occurrenceIndex, "两条历史账单不得落到同一 index")
        XCTAssertEqual(Set([a.occurrenceIndex, b.occurrenceIndex]), [0, 1])
        let plan = try XCTUnwrap(try context.fetch(FetchDescriptor<BillPlan>()).first { $0.id == planID })
        XCTAssertEqual(plan.scheduleBaseIndex, 2)

        try BillPlanCoordinator(modelContext: context, calendar: cal, now: { self.ymd(cal, 2026, 7, 23) }).reconcile()

        let afterReconcile = try context.fetch(FetchDescriptor<Bill>())
        let scheduled = Set(afterReconcile.map(\.scheduledDueDate))
        for expected in [ymd(cal, 2026, 3, 15), ymd(cal, 2026, 5, 15), ymd(cal, 2026, 7, 15), ymd(cal, 2026, 9, 15)] {
            XCTAssertTrue(scheduled.contains(expected), "缺少当前规则账期 \(expected)")
        }
        XCTAssertEqual(afterReconcile.first { $0.id == billAID }?.dueDate, billADue)
        XCTAssertEqual(afterReconcile.first { $0.id == billBID }?.dueDate, billBDue)
        XCTAssertEqual(Set(afterReconcile.map(\.occurrenceKey)).count, afterReconcile.count, "occurrenceKey 全局唯一")

        let reopened = try ModelContainer(
                for: Schema(versionedSchema: AppSchemaV6.self),
            configurations: [ModelConfiguration(url: storeURL)]
        )
        let reopenedBills = try reopened.mainContext.fetch(FetchDescriptor<Bill>())
        XCTAssertEqual(reopenedBills.count, afterReconcile.count)
        XCTAssertEqual(Set(reopenedBills.map(\.occurrenceKey)).count, reopenedBills.count)
        XCTAssertEqual(reopenedBills.first { $0.id == billAID }?.dueDate, billADue)
    }

    @MainActor
    func testV1UneditedPeriodUsesTheOriginalCalendarAcrossDaylightSavingTime() throws {
        var sydney = gregorianUTC(), beijing = gregorianUTC()
        sydney.timeZone = try XCTUnwrap(TimeZone(identifier: "Australia/Sydney"))
        beijing.timeZone = BeijingTime.zone
        let original = ymd(sydney, 2026, 10, 25)
        var record = v1BillRecord(id: UUID(), dueDate: original, amount: 1000, paid: 0, title: "十月房租")
        record.billingMonth = ymd(sydney, 2026, 10, 1)
        let document = v1PlanDocument(planID: UUID(), startDate: original, interval: 1, bills: [record])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let backup = try BillBackupService.decode(encoder.encode(document), systemTimeZone: beijing.timeZone)
        XCTAssertEqual(backup.plans[0].bills[0].dueDate, ymd(beijing, 2026, 10, 25))
        let db = try ModelContainer(for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
                                    configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = db.mainContext
        let today = ymd(beijing, 2026, 10, 25)
        let coordinator = BillPlanCoordinator(modelContext: context, calendar: beijing, now: { today },
                                              systemTimeZone: beijing.timeZone)
        for added in [2, 0] {
            XCTAssertEqual(try BillBackupService.restore(backup, modelContext: context), added)
            try coordinator.reconcile()
            let dates = try context.fetch(FetchDescriptor<Bill>()).map(\.dueDate).sorted()
            XCTAssertEqual(dates, try (0...12).map { try XCTUnwrap(beijing.date(byAdding: .month, value: $0, to: today)) })
        }
    }

    @MainActor
    func testV1BackupRestoreIsIdempotent() throws {
        let cal = gregorianUTC()
        let container = try ModelContainer(
            for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let planID = UUID()
        let document = v1PlanDocument(
            planID: planID, startDate: ymd(cal, 2026, 1, 15), interval: 2,
            bills: [
                v1BillRecord(id: UUID(), dueDate: ymd(cal, 2026, 1, 5), amount: 1_000, paid: 0, title: "一月"),
                v1BillRecord(id: UUID(), dueDate: ymd(cal, 2026, 2, 5), amount: 1_000, paid: 0, title: "二月")
            ]
        )
        let coordinator = BillPlanCoordinator(modelContext: context, calendar: cal, now: { self.ymd(cal, 2026, 7, 23) })

        let firstAdded = try BillBackupService.restore(document, modelContext: context)
        try coordinator.reconcile()
        let countAfterFirst = try context.fetchCount(FetchDescriptor<Bill>())
        let keysAfterFirst = Set(try context.fetch(FetchDescriptor<Bill>()).map(\.occurrenceKey))

        let secondAdded = try BillBackupService.restore(document, modelContext: context)
        try coordinator.reconcile()
        let countAfterSecond = try context.fetchCount(FetchDescriptor<Bill>())

        XCTAssertGreaterThan(firstAdded, 0)
        XCTAssertEqual(secondAdded, 0, "重复导入不应新增")
        XCTAssertEqual(countAfterSecond, countAfterFirst, "重复导入+reconcile 幂等")
        XCTAssertEqual(Set(try context.fetch(FetchDescriptor<Bill>()).map(\.occurrenceKey)).count, countAfterSecond)
        XCTAssertEqual(keysAfterFirst.count, countAfterFirst)
    }

    /// v1 记录导入到已存在 V2 计划：用不阻塞的负 index 身份，不改现有 segment，后续账期照常生成。
    @MainActor
    func testV1BackupIntoExistingV2PlanDoesNotBlockCurrentSegment() throws {
        let cal = gregorianUTC()
        let container = try ModelContainer(
            for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let planID = UUID()
        let startDate = ymd(cal, 2026, 3, 1)
        let plan = BillPlan(
            id: planID, title: "房租", kind: .life, category: .rent, amountMode: .fixed,
            fixedAmount: 1_000, startDate: startDate, recurrenceUnit: .month, recurrenceInterval: 1
        )
        context.insert(plan)
        try context.save()
        let coordinator = BillPlanCoordinator(modelContext: context, calendar: cal, now: { self.ymd(cal, 2026, 6, 20) })
        try coordinator.reconcile()
        let baseIndexBefore = plan.scheduleBaseIndex
        let effectiveBefore = plan.scheduleEffectiveDate
        let futureBefore = Set(try context.fetch(FetchDescriptor<Bill>())
            .filter { $0.plan?.id == planID }.map(\.scheduledDueDate))
        XCTAssertTrue(futureBefore.contains(ymd(cal, 2026, 6, 1)))

        // 同一 plan id 的 v1 备份，带一笔更早的历史账单（无身份）。
        let legacyBillID = UUID()
        let legacyDue = ymd(cal, 2026, 1, 15)
        let document = v1PlanDocument(
            planID: planID, startDate: startDate, interval: 1,
            bills: [v1BillRecord(id: legacyBillID, dueDate: legacyDue, amount: 1_000, paid: 500, title: "一月")]
        )
        let added = try BillBackupService.restore(document, modelContext: context)
        XCTAssertEqual(added, 1, "计划已存在，只导入 1 笔历史账单")

        let imported = try XCTUnwrap(try context.fetch(FetchDescriptor<Bill>()).first { $0.id == legacyBillID })
        XCTAssertEqual(imported.dueDate, legacyDue)
        XCTAssertEqual(imported.scheduledDueDate, legacyDue)
        XCTAssertLessThan(imported.occurrenceIndex, 0, "导入到已存在计划应用不阻塞的负 index")
        XCTAssertEqual(imported.occurrenceKey, Bill.occurrenceKey(planID: planID, index: imported.occurrenceIndex))
        XCTAssertEqual(plan.scheduleBaseIndex, baseIndexBefore, "不得改动已存在计划的 schedule segment")
        XCTAssertEqual(plan.scheduleEffectiveDate, effectiveBefore)

        // 再 reconcile：当前 segment 不被负 index 阻塞，未来账期继续生成。
        try BillPlanCoordinator(modelContext: context, calendar: cal, now: { self.ymd(cal, 2026, 8, 20) }).reconcile()
        let scheduledAfter = Set(try context.fetch(FetchDescriptor<Bill>())
            .filter { $0.plan?.id == planID }.map(\.scheduledDueDate))
        XCTAssertTrue(scheduledAfter.contains(ymd(cal, 2026, 8, 1)), "当前规则新账期未被阻塞")
        let all = try context.fetch(FetchDescriptor<Bill>())
        XCTAssertEqual(Set(all.map(\.occurrenceKey)).count, all.count, "occurrenceKey 全局唯一")
    }

    @MainActor
    func testLegacyBackupDoesNotRecreateStoppedFutureInstallments() throws {
        let container = try ModelContainer(
            for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let today = Calendar.current.startOfDay(for: Date())
        let start = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 8, to: today))
        let other = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 11, to: today))
        let plan = BillPlan(title: "房租", kind: .life, category: .rent, amountMode: .fixed,
                            fixedAmount: 1_000, startDate: start, recurrenceUnit: .month, recurrenceInterval: 1, isActive: false)
        context.insert(plan)
        try context.save()
        let clean = v1BillRecord(id: UUID(), dueDate: start, amount: 1_000, paid: 0, title: "房租")
        let separate = v1BillRecord(id: UUID(), dueDate: other, amount: 1_000, paid: 0, title: "独立账期")
        let legacy = v1PlanDocument(planID: plan.id, startDate: start, interval: 1, bills: [clean, separate])
        let expected = BillBackupService.RestoreSummary(added: 1, outdatedFuture: 1, differentSettings: 1)
        XCTAssertEqual(try BillBackupService.preflight(legacy, modelContext: context), expected)
        XCTAssertEqual(try BillBackupService.restoreWithSummary(legacy, modelContext: context), expected)
        try BillPlanCoordinator(modelContext: context).reconcile()
        XCTAssertFalse(plan.isActive)
        XCTAssertEqual(try context.fetch(FetchDescriptor<Bill>()).map(\.id), [separate.id])
    }

    @MainActor
    func testFutureLegacyOccurrenceSurvivesMergeAndReexportWithoutTakingCurrentIndex() throws {
        let source = try ModelContainer(
            for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let target = try ModelContainer(
            for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let now = Calendar.current.startOfDay(for: Date())
        let start = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 14, to: now))
        let due = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 5, to: now))
        let planID = UUID()
        for context in [source.mainContext, target.mainContext] {
            context.insert(BillPlan(
                id: planID, title: "房租", kind: .life, category: .rent, amountMode: .fixed,
                fixedAmount: 1_000, startDate: start, recurrenceUnit: .month, recurrenceInterval: 1
            ))
            try context.save()
        }
        let bill = v1BillRecord(id: UUID(), dueDate: due, amount: 1_000, paid: 0, title: "旧账期")
        let legacy = v1PlanDocument(planID: planID, startDate: start, interval: 1, bills: [bill])
        XCTAssertEqual(try BillBackupService.restore(legacy, modelContext: source.mainContext), 1)
        var backup = try BillBackupService.decode(BillBackupService.exportData(modelContext: source.mainContext, now: now))
        let record = try XCTUnwrap(backup.plans.first?.bills.first)
        XCTAssertEqual(record.occurrenceIndex, -1)
        let context = target.mainContext
        XCTAssertEqual(try BillBackupService.preflight(backup, modelContext: context), .init(added: 1, existing: 1))
        XCTAssertEqual(try BillBackupService.restore(backup, modelContext: context), 1)
        XCTAssertEqual(try BillBackupService.restore(backup, modelContext: context), 0)
        backup.plans[0].bills[0].id = UUID()
        XCTAssertEqual(try BillBackupService.restoreWithSummary(backup, modelContext: context),
                       .init(added: 0, existing: 1, conflictingOccurrences: 1))
        try BillPlanCoordinator(modelContext: context).reconcile()
        let bills = try context.fetch(FetchDescriptor<Bill>())
        let restored = try XCTUnwrap(bills.first { $0.id == bill.id })
        XCTAssertEqual(restored.occurrenceKey, record.occurrenceKey)
        XCTAssertEqual(restored.occurrenceIndex, -1)
        XCTAssertEqual(restored.dueDate, due)
        XCTAssertEqual(bills.filter { $0.occurrenceIndex < 0 }.count, 1)
        XCTAssertTrue(bills.contains { $0.occurrenceIndex == 0 && $0.dueDate == start })
    }

    @MainActor
    func testV1BackupRejectsDifferentBillIDOnExistingPlanSameDayWithoutMutatingData() throws {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let container = try ModelContainer(
            for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let plan = BillPlan(
            title: "本机房租", kind: .life, category: .rent, amountMode: .fixed,
            fixedAmount: 1_000, startDate: today, recurrenceUnit: .month, recurrenceInterval: 1
        )
        context.insert(plan)
        try context.save()
        try BillPlanCoordinator(modelContext: context, calendar: calendar, now: { today }).reconcile()
        let existing = try XCTUnwrap(try context.fetch(FetchDescriptor<Bill>()).first { $0.plan?.id == plan.id })
        let countBefore = try context.fetchCount(FetchDescriptor<Bill>())
        let document = v1PlanDocument(
            planID: plan.id,
            startDate: today,
            interval: 1,
            bills: [v1BillRecord(id: UUID(), dueDate: existing.dueDate, amount: 2_000, paid: 0, title: "冲突账期")]
        )

        XCTAssertThrowsError(try BillBackupService.preflight(document, modelContext: context)) { error in
            guard case BackupError.legacyOccurrenceDateConflict = error else { return XCTFail("预检应识别同日冲突") }
        }
        XCTAssertFalse(context.hasChanges)
        XCTAssertThrowsError(try BillBackupService.restore(document, modelContext: context)) { error in
            guard case BackupError.legacyOccurrenceDateConflict? = error as? BackupError else {
                return XCTFail("应拒绝同日旧账期冲突，实际为 \(error)")
            }
        }
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Bill>()), countBefore)
        XCTAssertEqual(existing.amount, 1_000)
    }

    @MainActor
    func testV1BackupRejectsFutureRuleOccurrenceNotGeneratedYetWithoutMutatingData() throws {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let container = try ModelContainer(
            for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let plan = BillPlan(
            title: "本机房租", kind: .life, category: .rent, amountMode: .fixed,
            fixedAmount: 1_000, startDate: today, recurrenceUnit: .month, recurrenceInterval: 1
        )
        context.insert(plan)
        try context.save()
        try BillPlanCoordinator(modelContext: context, calendar: calendar, now: { today }).reconcile()
        let futureDate = try XCTUnwrap(calendar.date(byAdding: .month, value: 24, to: today))
        XCTAssertFalse((try context.fetch(FetchDescriptor<Bill>())).contains {
            calendar.isDate($0.dueDate, inSameDayAs: futureDate)
        })
        let countBefore = try context.fetchCount(FetchDescriptor<Bill>())
        let document = v1PlanDocument(
            planID: plan.id,
            startDate: today,
            interval: 1,
            bills: [v1BillRecord(id: UUID(), dueDate: futureDate, amount: 1_000, paid: 0, title: "将来冲突账期")]
        )

        XCTAssertThrowsError(try BillBackupService.restore(document, modelContext: context)) { error in
            guard case BackupError.legacyOccurrenceDateConflict? = error as? BackupError else {
                return XCTFail("应拒绝将来规则账期冲突，实际为 \(error)")
            }
        }
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Bill>()), countBefore)
    }

    @MainActor
    func testV1BackupSameBillIDRemainsIdempotentAndNonConflictingLegacyDateImports() throws {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let container = try ModelContainer(
            for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let plan = BillPlan(
            title: "本机房租", kind: .life, category: .rent, amountMode: .fixed,
            fixedAmount: 1_000, startDate: today, recurrenceUnit: .month, recurrenceInterval: 1
        )
        context.insert(plan)
        try context.save()
        try BillPlanCoordinator(modelContext: context, calendar: calendar, now: { today }).reconcile()
        let existing = try XCTUnwrap(try context.fetch(FetchDescriptor<Bill>()).first { $0.plan?.id == plan.id })
        let sameID = v1PlanDocument(
            planID: plan.id,
            startDate: today,
            interval: 1,
            bills: [v1BillRecord(id: existing.id, dueDate: existing.dueDate, amount: 9_999, paid: 0, title: "同 UUID")]
        )
        XCTAssertEqual(try BillBackupService.restore(sameID, modelContext: context), 0)

        let legacyDate = try XCTUnwrap(calendar.date(byAdding: .day, value: -45, to: today))
        let nonConflicting = v1PlanDocument(
            planID: plan.id,
            startDate: today,
            interval: 1,
            bills: [v1BillRecord(id: UUID(), dueDate: legacyDate, amount: 700, paid: 0, title: "旧独立账期")]
        )
        XCTAssertEqual(try BillBackupService.restore(nonConflicting, modelContext: context), 1)
        XCTAssertTrue((try context.fetch(FetchDescriptor<Bill>())).contains {
            $0.plan?.id == plan.id && calendar.isDate($0.dueDate, inSameDayAs: legacyDate)
        })
    }

    @MainActor
    func testV1BackupCanRestoreOnlyOccurrenceIntoExistingEmptyOneTimePlan() throws {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let container = try ModelContainer(
            for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let plan = BillPlan(
            title: "一次性费用", kind: .life, category: .rent, amountMode: .fixed,
            fixedAmount: 800, startDate: today, recurrenceUnit: .none, recurrenceInterval: 1
        )
        context.insert(plan)
        try context.save()
        let document = v1PlanDocument(
            planID: plan.id,
            startDate: today,
            interval: 1,
            bills: [v1BillRecord(id: UUID(), dueDate: today, amount: 800, paid: 0, title: "一次性费用")]
        )

        XCTAssertEqual(try BillBackupService.restore(document, modelContext: context), 1)
        try BillPlanCoordinator(modelContext: context, calendar: calendar, now: { today }).reconcile()
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Bill>()), 1)
    }

    @MainActor
    func testV1BackupRejectsTwoDifferentIncomingBillsOnSameDayForExistingPlan() throws {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let container = try ModelContainer(
            for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let plan = BillPlan(
            title: "已停止计划", kind: .life, category: .rent, amountMode: .fixed,
            fixedAmount: 500, startDate: today, recurrenceUnit: .month, recurrenceInterval: 1,
            isActive: false
        )
        context.insert(plan)
        try context.save()
        let document = v1PlanDocument(
            planID: plan.id,
            startDate: today,
            interval: 1,
            bills: [
                v1BillRecord(id: UUID(), dueDate: today, amount: 500, paid: 0, title: "冲突一"),
                v1BillRecord(id: UUID(), dueDate: today, amount: 600, paid: 0, title: "冲突二")
            ]
        )

        XCTAssertThrowsError(try BillBackupService.restore(document, modelContext: context)) { error in
            guard case BackupError.legacyOccurrenceDateConflict? = error as? BackupError else {
                return XCTFail("应拒绝同日旧账期冲突，实际为 \(error)")
            }
        }
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Bill>()), 0)
    }

    @MainActor
    func testV1BackupWithExistingRecentBillIDRejectsGenerationBeforePersistingPlan() throws {
        let recent = Date()
        let ancient = Date(timeIntervalSince1970: -2_208_988_800)
        let existingBillID = UUID()
        let document = BillBackupDocumentModel(
            version: 1,
            exportedAt: recent,
            plans: [PlanBackupRecord(
                id: UUID(),
                title: "超限日计划",
                kindRaw: BillKind.life.rawValue,
                categoryRaw: BillCategory.rent.rawValue,
                amountModeRaw: AmountMode.fixed.rawValue,
                fixedAmount: 1_000,
                startDate: ancient,
                recurrenceUnitRaw: RecurrenceUnit.day.rawValue,
                recurrenceInterval: 1,
                reminderOffsetsRaw: "3,0",
                reminderHour: 9,
                reminderMinute: 0,
                isActive: true,
                note: nil,
                bankCardNumber: nil,
                payeeName: nil,
                scheduleEffectiveDate: nil,
                scheduleBaseIndex: nil,
                statementDay: nil,
                bills: [v1BillRecord(
                    id: existingBillID,
                    dueDate: recent,
                    amount: 1_000,
                    paid: 0,
                    title: "近期账单"
                )]
            )],
            looseBills: []
        )
        let target = try ModelContainer(
            for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = target.mainContext
        let existingBill = Bill(
            id: existingBillID,
            billingMonth: recent,
            amount: 1_000,
            dueDate: recent,
            title: "原有近期账单",
            card: nil
        )
        context.insert(existingBill)
        try context.save()

        XCTAssertThrowsError(try BillBackupService.preflight(document, modelContext: context)) { error in
            guard case BackupError.tooManyGeneratedOccurrences = error else { return XCTFail("预检应识别补期超限") }
        }
        XCTAssertFalse(context.hasChanges)
        XCTAssertThrowsError(
            try BillBackupService.restore(document, modelContext: context)
        ) { error in
            guard case BackupError.tooManyGeneratedOccurrences = error else {
                return XCTFail("应先返回 tooManyGeneratedOccurrences，实际为 \(error)")
            }
        }
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<BillPlan>()), 0)
        let preservedBill = try XCTUnwrap(
            try context.fetch(FetchDescriptor<Bill>()).first { $0.id == existingBillID }
        )
        XCTAssertEqual(preservedBill.title, "原有近期账单")
        XCTAssertEqual(preservedBill.amount, 1_000)
    }

    @MainActor
    func testNearOperationLimitBackupRestoresAndKeepsEveryPlansNearestFutureOccurrence() throws {
        // restore 的预算预检使用 Calendar.current；这里必须同口径构造自然日，避免 UTC
        // 午夜在本机时区落到前一天，意外把三份历史各多算一期而不再是 4,998 的基线。
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let start = try XCTUnwrap(calendar.date(byAdding: .day, value: -1_664, to: today))
        let plans = (0..<3).map { index in
            PlanBackupRecord(
                id: UUID(),
                title: "历史日计划\(index)",
                kindRaw: BillKind.life.rawValue,
                categoryRaw: BillCategory.rent.rawValue,
                amountModeRaw: AmountMode.fixed.rawValue,
                fixedAmount: 1,
                startDate: start,
                recurrenceUnitRaw: RecurrenceUnit.day.rawValue,
                recurrenceInterval: 1,
                reminderOffsetsRaw: "0",
                reminderHour: 9,
                reminderMinute: 0,
                isActive: true,
                note: nil,
                bankCardNumber: nil,
                payeeName: nil,
                scheduleEffectiveDate: start,
                scheduleBaseIndex: 0,
                statementDay: nil,
                occurrenceLimit: nil,
                bills: []
            )
        }
        let document = BillBackupDocumentModel(
            version: 4,
            exportedAt: today,
            plans: plans,
            looseBills: []
        )
        let container = try ModelContainer(
            for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext

        XCTAssertEqual(try BillBackupService.restore(document, modelContext: context), 3)
        try BillPlanCoordinator(modelContext: context, calendar: calendar, now: { today }).reconcile()

        let bills = try context.fetch(FetchDescriptor<Bill>())
        XCTAssertEqual(bills.count, BillPlanCoordinator.maximumNewOccurrencesPerOperation)
        for record in plans {
            let planBills = bills.filter { $0.plan?.id == record.id }
            XCTAssertGreaterThanOrEqual(planBills.count, 1_666)
            XCTAssertGreaterThanOrEqual(
                planBills.filter { calendar.startOfDay(for: $0.scheduledDueDate) > today }.count,
                1
            )
        }
    }

    /// reconcile 自身 save 失败：整体 rollback，已有账单身份零改动、无新账期残留、磁盘不落脏。
    @MainActor
    func testReconcileSaveFailureLeavesNoDirtyLegacyIdentityChanges() throws {
        let cal = gregorianUTC()
        let container = try ModelContainer(
            for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let planID = UUID()
        let plan = BillPlan(
            id: planID, title: "房租", kind: .life, category: .rent, amountMode: .fixed,
            fixedAmount: 1_000, startDate: ymd(cal, 2026, 1, 10), recurrenceUnit: .month, recurrenceInterval: 1
        )
        context.insert(plan)
        let existing = Bill(
            billingMonth: ymd(cal, 2026, 1, 10), amount: 1_000, dueDate: ymd(cal, 2026, 1, 10),
            occurrenceIndex: 0, scheduledDueDate: ymd(cal, 2026, 1, 10),
            occurrenceKey: Bill.occurrenceKey(planID: planID, index: 0), plan: plan, card: nil
        )
        context.insert(existing)
        try context.save()

        let idBefore = existing.occurrenceIndex
        let keyBefore = existing.occurrenceKey
        let scheduledBefore = existing.scheduledDueDate
        let updatedBefore = existing.updatedAt

        let coordinator = BillPlanCoordinator(modelContext: context, calendar: cal, now: { self.ymd(cal, 2026, 5, 20) })
        XCTAssertThrowsError(try coordinator.reconcile(save: { throw PersistenceTestError.saveFailed }))

        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Bill>()), 1, "生成的新账期应随 rollback 清除")
        XCTAssertEqual(existing.occurrenceIndex, idBefore)
        XCTAssertEqual(existing.occurrenceKey, keyBefore)
        XCTAssertEqual(existing.scheduledDueDate, scheduledBefore)
        XCTAssertEqual(existing.updatedAt, updatedBefore, "reconcile 不得改写已有账单身份/时间戳")
    }

    private func gregorianUTC() -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }

    private func ymd(_ cal: Calendar, _ year: Int, _ month: Int, _ day: Int) -> Date {
        cal.date(from: DateComponents(year: year, month: month, day: day))!
    }

    private func v1BillRecord(id: UUID, dueDate: Date, amount: Decimal, paid: Decimal, title: String) -> BillBackupRecord {
        BillBackupRecord(
            id: id, billingMonth: dueDate, amount: amount, paidAmount: paid,
            dueDate: dueDate, note: nil, title: title, categoryRaw: BillCategory.rent.rawValue,
            amountPending: false, isEdited: false, isSkipped: false,
            occurrenceIndex: nil, scheduledDueDate: nil, occurrenceKey: nil,
            createdAt: nil, updatedAt: nil
        )
    }

    private func v1PlanDocument(planID: UUID, startDate: Date, interval: Int, bills: [BillBackupRecord]) -> BillBackupDocumentModel {
        let plan = PlanBackupRecord(
            id: planID, title: "房租", kindRaw: BillKind.life.rawValue,
            categoryRaw: BillCategory.rent.rawValue, amountModeRaw: AmountMode.fixed.rawValue,
            fixedAmount: 1_000, startDate: startDate,
            recurrenceUnitRaw: RecurrenceUnit.month.rawValue, recurrenceInterval: interval,
            reminderOffsetsRaw: "3,0", reminderHour: 9, reminderMinute: 0,
            isActive: true, note: nil, bankCardNumber: nil, payeeName: nil,
            scheduleEffectiveDate: nil, scheduleBaseIndex: nil, bills: bills
        )
        return BillBackupDocumentModel(version: 1, exportedAt: startDate, plans: [plan], looseBills: [])
    }

    func testBillDraftRejectsNegativeAmount() {
        let draft = BillDraft(
            amountText: "-0.01",
            paidAmountText: "0",
            dueDate: Date(),
            billingMonth: Date(),
            note: ""
        )

        XCTAssertThrowsError(try draft.validated(card: sampleCard)) { error in
            XCTAssertEqual(error as? ValidationError, .negativeAmount)
        }
    }

    func testBillDraftRejectsNonNumericAmount() {
        for amountText in ["abc", "100abc", "1.2.3"] {
            let draft = BillDraft(
                amountText: amountText,
                paidAmountText: "0",
                dueDate: Date(),
                billingMonth: Date(),
                note: ""
            )

            XCTAssertThrowsError(try draft.validated(card: sampleCard)) { error in
                XCTAssertEqual(error as? ValidationError, .invalidAmount)
            }
        }
    }

    func testBillDraftRejectsPaidAmountAboveTotal() {
        let draft = BillDraft(
            amountText: "100",
            paidAmountText: "101",
            dueDate: Date(),
            billingMonth: Date(),
            note: ""
        )

        XCTAssertThrowsError(try draft.validated(card: sampleCard)) { error in
            XCTAssertEqual(error as? ValidationError, .paidAmountExceedsAmount)
        }
    }

    func testBillDraftRejectsNegativePaidAmount() {
        let draft = BillDraft(
            amountText: "100",
            paidAmountText: "-0.01",
            dueDate: Date(),
            billingMonth: Date(),
            note: ""
        )

        XCTAssertThrowsError(try draft.validated(card: sampleCard)) { error in
            XCTAssertEqual(error as? ValidationError, .negativeAmount)
        }
    }

    func testValidatedDraftsNormalizeBillingMonthAndEmptyOptionalFields() throws {
        let calendar = Calendar.current
        let billingMonth = calendar.date(
            from: DateComponents(year: 2026, month: 7, day: 29, hour: 15)
        )!
        let billValues = try BillDraft(
            amountText: "100.50",
            paidAmountText: "",
            dueDate: nil,
            billingMonth: billingMonth,
            note: " "
        ).validated(card: sampleCard)

        XCTAssertEqual(
            billValues.billingMonth,
            calendar.date(from: DateComponents(year: 2026, month: 7, day: 1))
        )
        XCTAssertEqual(billValues.amount, Decimal(string: "100.50")!)
        XCTAssertEqual(billValues.paidAmount, 0)
        XCTAssertEqual(
            billValues.dueDate,
            try XCTUnwrap(BillRules.defaultDueDate(
                billingMonth: billingMonth,
                statementDay: sampleCard.statementDay,
                dueDay: sampleCard.dueDay,
                calendar: calendar
            ))
        )
        XCTAssertNil(billValues.note)
    }

    @MainActor
    func testInMemoryCRUDRelationshipAndCascadeDelete() throws {
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(
            for: CreditCard.self,
            Bill.self,
            BillPlan.self,
            PaymentRecord.self,
            configurations: configuration
        )
        let context = container.mainContext
        let card = CreditCard(
            bankName: "云鑫银行",
            nickname: "日常卡",
            statementDay: 20,
            dueDay: 8
        )
        let bill = Bill(
            billingMonth: Date(),
            amount: 100,
            dueDate: Date(),
            card: card
        )

        context.insert(card)
        context.insert(bill)
        try context.save()

        let storedCard = try XCTUnwrap(context.fetch(FetchDescriptor<CreditCard>()).first)
        let storedBill = try XCTUnwrap(context.fetch(FetchDescriptor<Bill>()).first)
        XCTAssertEqual(storedCard.bills.map(\.id), [storedBill.id])
        XCTAssertEqual(storedBill.card?.id, storedCard.id)

        storedCard.nickname = "工作卡"
        try context.save()
        XCTAssertEqual(
            try context.fetch(FetchDescriptor<CreditCard>()).first?.nickname,
            "工作卡"
        )

        context.delete(storedCard)
        try context.save()
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<CreditCard>()), 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Bill>()), 0)
    }

    @MainActor
    func testBillPlanPersistsInstancesAndLegacyBillRemainsReadable() throws {
        let container = try ModelContainer(
            for: CreditCard.self,
            Bill.self,
            BillPlan.self,
            PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let plan = BillPlan(
            title: "房租",
            kind: .life,
            category: .rent,
            amountMode: .fixed,
            fixedAmount: 6500,
            startDate: Date(timeIntervalSince1970: 1_800_000_000),
            recurrenceUnit: .month,
            recurrenceInterval: 1
        )
        let generated = Bill(
            billingMonth: plan.startDate,
            amount: 6500,
            dueDate: plan.startDate,
            title: plan.title,
            category: .rent,
            plan: plan,
            card: nil
        )
        let legacy = Bill(
            billingMonth: Date(),
            amount: 100,
            dueDate: Date(),
            card: sampleCard
        )
        context.insert(plan)
        context.insert(generated)
        context.insert(legacy)
        try context.save()

        XCTAssertEqual(try context.fetch(FetchDescriptor<BillPlan>()).first?.title, "房租")
        XCTAssertEqual(generated.plan?.id, plan.id)
        XCTAssertEqual(generated.displayName, "房租")
        XCTAssertEqual(legacy.kind, .creditCard)
        XCTAssertFalse(legacy.amountPending)
    }

    @MainActor
    func testDiskContainerPersistsAfterReopening() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("CreditCardManager.store")
        let planID = UUID()
        let generatedBillID = UUID()
        let legacyBillID = UUID()

        do {
            let configuration = ModelConfiguration(url: storeURL)
            let container = try ModelContainer(
                for: CreditCard.self,
                Bill.self,
                BillPlan.self,
                PaymentRecord.self,
                configurations: configuration
            )
            let card = CreditCard(
                bankName: "云鑫银行",
                nickname: "持久卡",
                statementDay: 20,
                dueDay: 8
            )
            let plan = BillPlan(
                id: planID,
                title: "持久房租",
                kind: .life,
                category: .rent,
                amountMode: .fixed,
                fixedAmount: 6500,
                startDate: Date(timeIntervalSince1970: 1_800_000_000),
                recurrenceUnit: .month,
                recurrenceInterval: 1
            )
            container.mainContext.insert(card)
            container.mainContext.insert(plan)
            container.mainContext.insert(
                Bill(
                    id: generatedBillID,
                    billingMonth: plan.startDate,
                    amount: 6500,
                    dueDate: plan.startDate,
                    title: plan.title,
                    category: .rent,
                    plan: plan,
                    card: nil
                )
            )
            container.mainContext.insert(
                Bill(
                    id: legacyBillID,
                    billingMonth: Date(),
                    amount: 88,
                    dueDate: Date(),
                    card: card
                )
            )
            try container.mainContext.save()
        }

        let configuration = ModelConfiguration(url: storeURL)
        let reopened = try ModelContainer(
            for: CreditCard.self,
            Bill.self,
            BillPlan.self,
            PaymentRecord.self,
            configurations: configuration
        )
        let storedCard = try XCTUnwrap(
            reopened.mainContext.fetch(FetchDescriptor<CreditCard>()).first
        )
        let storedPlan = try XCTUnwrap(
            reopened.mainContext.fetch(FetchDescriptor<BillPlan>()).first {
                $0.id == planID
            }
        )
        let storedBills = try reopened.mainContext.fetch(FetchDescriptor<Bill>())
        let generatedBill = try XCTUnwrap(
            storedBills.first { $0.id == generatedBillID }
        )
        let legacyBill = try XCTUnwrap(
            storedBills.first { $0.id == legacyBillID }
        )
        XCTAssertEqual(storedCard.nickname, "持久卡")
        XCTAssertEqual(storedPlan.title, "持久房租")
        XCTAssertEqual(generatedBill.plan?.id, storedPlan.id)
        XCTAssertEqual(generatedBill.displayName, "持久房租")
        XCTAssertEqual(legacyBill.amount, 88)
        XCTAssertEqual(legacyBill.card?.id, storedCard.id)
        XCTAssertEqual(legacyBill.kind, .creditCard)
        XCTAssertFalse(legacyBill.amountPending)
    }

    @MainActor
    func testDeleteAllRollsBackAndDoesNotCancelNotificationsWhenSaveFails() async {
        let billID = UUID()
        var didDelete = false
        var didRollback = false
        var didRunAfterSave = false
        var cancelledBillIDs: [UUID] = []

        do {
            try await LocalDataDeletion.perform(
                billIDs: [billID],
                delete: { didDelete = true },
                save: { throw PersistenceTestError.saveFailed },
                rollback: { didRollback = true },
                afterSave: { didRunAfterSave = true },
                cancelNotifications: { cancelledBillIDs = $0 }
            )
            XCTFail("保存失败时应该抛出错误")
        } catch {
            XCTAssertEqual(error as? PersistenceTestError, .saveFailed)
        }

        XCTAssertTrue(didDelete)
        XCTAssertTrue(didRollback)
        XCTAssertFalse(didRunAfterSave)
        XCTAssertTrue(cancelledBillIDs.isEmpty)
    }

    @MainActor
    func testDeleteAllRunsWidgetCleanupAfterSaveBeforeNotificationCancellation() async throws {
        var events: [String] = []

        try await LocalDataDeletion.perform(
            billIDs: [UUID()],
            delete: { events.append("delete") },
            save: { events.append("save") },
            rollback: { events.append("rollback") },
            afterSave: { events.append("widget") },
            cancelNotifications: { _ in events.append("notifications") }
        )

        XCTAssertEqual(events, ["delete", "save", "widget", "notifications"])
    }

    @MainActor
    func testDeleteAllPersistsAfterReopeningAndCancelsAllNotifications() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("CreditCardManager.store")
        let center = PersistenceNotificationCenter()
        let scheduler = NotificationScheduler(center: center)
        let firstBillID = UUID()
        let secondBillID = UUID()

        do {
            let configuration = ModelConfiguration(url: storeURL)
            let container = try ModelContainer(
                for: CreditCard.self,
                Bill.self,
                BillPlan.self,
                PaymentRecord.self,
                configurations: configuration
            )
            let context = container.mainContext
            let card = CreditCard(
                bankName: "云鑫银行",
                nickname: "待清空卡片",
                statementDay: 20,
                dueDay: 8
            )
            let bills = [
                Bill(
                    id: firstBillID,
                    billingMonth: Date(),
                    amount: 100,
                    dueDate: Date(),
                    card: card
                ),
                Bill(
                    id: secondBillID,
                    billingMonth: Date(),
                    amount: 200,
                    dueDate: Date(),
                    card: card
                )
            ]
            context.insert(card)
            bills.forEach(context.insert)
            try context.save()

            try await LocalDataDeletion.deleteAll(
                bills: bills,
                plans: [],
                cards: [card],
                modelContext: context,
                notificationScheduler: scheduler
            )
        }

        let reopened = try ModelContainer(
            for: CreditCard.self,
            Bill.self,
            BillPlan.self,
            PaymentRecord.self,
            configurations: ModelConfiguration(url: storeURL)
        )
        XCTAssertEqual(try reopened.mainContext.fetchCount(FetchDescriptor<CreditCard>()), 0)
        XCTAssertEqual(try reopened.mainContext.fetchCount(FetchDescriptor<Bill>()), 0)

        XCTAssertTrue(center.didRemoveAllPending)
        XCTAssertTrue(center.didRemoveAllDelivered)
    }

    @MainActor
    func testClearingAllDataForgetsBackupHistoryWithoutRemindingToBackUp() async throws {
        let suite = "PersistenceTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let container = try ModelContainer(
            for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let now = Date()
        let bill = Bill(
            billingMonth: now, amount: 100, dueDate: now, createdAt: now.addingTimeInterval(-40 * 86_400), card: nil
        )
        context.insert(bill)
        try context.save()
        let session = AppSession(defaults: defaults)
        func remindsToBackUp() throws -> Bool {
            BackupReminderPolicy.shouldRemind(
                lastBackupAt: session.lastSuccessfulBackupAt,
                earliestDataAt: try context.fetch(FetchDescriptor<Bill>()).map(\.createdAt).min(),
                snoozedUntil: session.backupReminderSnoozedUntil, now: now
            )
        }
        XCTAssertTrue(try remindsToBackUp(), "有老数据又没备份过，本来应该提醒")
        session.recordSuccessfulBackup(at: now)
        session.snoozeBackupReminder(until: now.addingTimeInterval(86_400))
        XCTAssertTrue(session.shouldShowReminderCapacityWarning(uncoveredBillIDs: [bill.id]))

        try await LocalDataDeletion.deleteAll(
            bills: [bill], plans: [], cards: [], modelContext: context,
            notificationScheduler: NotificationScheduler(center: PersistenceNotificationCenter())
        )
        session.clearBackupHistory()

        XCTAssertNil(session.lastSuccessfulBackupAt)
        XCTAssertNil(session.backupReminderSnoozedUntil)
        XCTAssertFalse(try remindsToBackUp(), "账本已空，不能因为备份时间归零就提醒备份")
        XCTAssertNil(AppSession(defaults: defaults).lastSuccessfulBackupAt, "重新打开后也不能恢复旧的备份时间")
        XCTAssertEqual(defaults.persistentDomain(forName: suite)?.keys.sorted() ?? [], [])
    }

    @MainActor
    func testClearingAllDataResetsSettingsButKeepsAppearanceAndLock() throws {
        let suite = "PersistenceTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let kept = ["appTheme", "elderModeEnabled", "faceIDEnabled", "hasCompletedOnboarding"]
        let cleared = [
            "monthlyBudget", "defaultReminderOffset", "defaultReminderHour", "defaultReminderMinute",
            "notification.overdueFrequency", "notification.privacyMode",
            "ratingPrompt.paidCount", "ratingPrompt.firstUseAt", "ratingPrompt.lastRequestAt",
            "autoBackup.deviceTags"
        ]
        for key in kept + cleared { defaults.set(1, forKey: key) }

        LocalDataDeletion.resetSettings(in: defaults)

        XCTAssertEqual(defaults.persistentDomain(forName: suite)?.keys.sorted(), kept.sorted())
    }

    @MainActor
    func testClearingRemovesLegacyStoreOnlyWhenAnotherStoreIsInUse() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let legacy = root.appendingPathComponent("app", isDirectory: true)
        let shared = root.appendingPathComponent("group", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for directory in [legacy, shared] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            for name in ["default.store", "default.store-wal", "default.store-shm", "other.txt"] {
                try Data(name.utf8).write(to: directory.appendingPathComponent(name))
            }
        }
        func names(in directory: URL) throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
        }
        let everything = try names(in: legacy)

        let unsure = [
            nil,
            legacy.appendingPathComponent("default.store"),
            shared.appendingPathComponent("missing/default.store"),
            URL(fileURLWithPath: "/dev/null")
        ]
        for activeStore in unsure {
            try LocalDataDeletion.removeLegacyStore(activeStore: activeStore, legacyDirectory: legacy)
            XCTAssertEqual(try names(in: legacy), everything, "拿不准就不删：\(String(describing: activeStore))")
        }

        try LocalDataDeletion.removeLegacyStore(
            activeStore: shared.appendingPathComponent("default.store"), legacyDirectory: legacy
        )
        XCTAssertEqual(try names(in: legacy), ["other.txt"])
        XCTAssertEqual(try names(in: shared), everything, "正在用的数据库不能动")
    }

    @MainActor
    func testClearingFinishesWithoutWaitingForNotificationCleanup() async throws {
        let container = try ModelContainer(
            for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let bill = Bill(billingMonth: Date(), amount: 100, dueDate: Date(), card: nil)
        context.insert(bill)
        try context.save()
        let center = OrderedNotificationCenterClient(pendingBillIDs: [bill.id])
        center.isStalled = true
        let scheduler = NotificationScheduler(center: center)

        let clearing = Task {
            try await LocalDataDeletion.deleteAll(
                bills: [bill], plans: [], cards: [], modelContext: context, notificationScheduler: scheduler
            ) { center.events.append("结果") }
            center.events.append("通知清理完")
        }
        for _ in 0..<100 where !center.events.contains("结果") { try await Task.sleep(for: .milliseconds(20)) }

        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Bill>()), 0)
        XCTAssertEqual(center.events.first, "结果", "先给出结果，再清理通知")
        XCTAssertFalse(center.events.contains("通知清理完"), "系统通知没有回应时，也不能挡住结果")
        center.isStalled = false
        try await clearing.value
        XCTAssertTrue(center.pending.isEmpty)
    }

    @MainActor
    func testNewerBackupAfterOlderOneReportsDifferencesInsteadOfNothingNew() throws {
        func makeContainer() throws -> ModelContainer {
            try ModelContainer(
                for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
                configurations: ModelConfiguration(isStoredInMemoryOnly: true)
            )
        }
        let monday = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-21T00:05:00Z"))
        let tuesday = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-21T16:30:00Z"))
        let oldPhone = try makeContainer(), newPhone = try makeContainer()
        let bills = (0..<5).map { Bill(billingMonth: monday, amount: 100.05, dueDate: monday, title: "账单\($0)", card: nil) }
        bills[1].amount = 0
        bills[1].amountPending = true
        bills.forEach(oldPhone.mainContext.insert)
        try oldPhone.mainContext.save()
        let older = try BillBackupService.decode(
            BillBackupService.exportData(modelContext: oldPhone.mainContext, now: monday)
        )
        _ = try PaymentRecordCoordinator(modelContext: oldPhone.mainContext).add(to: bills[0], amount: 40, paidAt: monday)
        bills[1].amount = 80
        bills[1].amountPending = false
        bills[2].isSkipped = true
        bills[3].completedAt = monday
        try oldPhone.mainContext.save()
        let newer = try BillBackupService.decode(
            BillBackupService.exportData(modelContext: oldPhone.mainContext, now: tuesday)
        )

        let preview = try BillBackupService.preflight(older, modelContext: newPhone.mainContext)
        let previewText = BackupSettingsView.restorePreview(older, summary: preview)
        XCTAssertTrue(previewText.contains("备份时间：12月21日 08:05"), previewText)
        XCTAssertEqual(try BillBackupService.restore(older, modelContext: newPhone.mainContext), 5)

        let summary = try BillBackupService.restoreWithSummary(newer, modelContext: newPhone.mainContext)
        XCTAssertEqual(summary, .init(existing: 1, different: 4))
        let text = BackupSettingsView.nothingToRestore(newer, summary: summary)
        XCTAssertTrue(text.contains("备份时间：12月22日 00:30"), text)
        XCTAssertTrue(text.contains("有 4 期与本机不同，保留本机记录"), text)
        XCTAssertFalse(text.contains("清空"), text)
        XCTAssertFalse(text.contains("没有可恢复的新记录"), text)
        let kept = try newPhone.mainContext.fetch(FetchDescriptor<Bill>())
        XCTAssertTrue(kept.allSatisfy { $0.paidAmount == 0 && !$0.isSkipped && $0.completedAt == nil }, "不覆盖本机记录")

        let repeated = try BillBackupService.preflight(older, modelContext: newPhone.mainContext)
        XCTAssertEqual(repeated, .init(existing: 5))
        XCTAssertTrue(BackupSettingsView.nothingToRestore(older, summary: repeated).contains("没有可恢复的新记录"))
    }

    @MainActor
    func testRestoreChecksDatesReminderSettingsAndPaymentsWithoutOverwriting() throws {
        let container = try ModelContainer(
            for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let earlier = try XCTUnwrap(calendar.date(byAdding: .day, value: -7, to: today))
        let plan = BillPlan(
            title: "房贷", kind: .life, category: .mortgage, amountMode: .fixed,
            fixedAmount: 100, startDate: today, recurrenceUnit: .month, recurrenceInterval: 1,
            reminderOffsets: [3, 0], occurrenceLimit: 2
        )
        context.insert(plan)
        try BillPlanCoordinator(modelContext: context).installNewPlan(plan, asOf: today)
        let bill = try XCTUnwrap(plan.bills.first { $0.occurrenceIndex == 0 })
        let payments = PaymentRecordCoordinator(modelContext: context)
        try payments.add(to: bill, amount: 30, paidAt: today)
        try payments.add(to: bill, amount: 20, paidAt: today)
        let original = try BillBackupService.decode(BillBackupService.exportData(modelContext: context, now: today))
        let index = try XCTUnwrap(original.plans[0].bills.firstIndex { $0.id == bill.id })

        func check(_ backup: BillBackupDocumentModel, _ expected: BillBackupService.RestoreSummary) throws {
            XCTAssertEqual(try BillBackupService.preflight(backup, modelContext: context), expected)
            XCTAssertFalse(context.hasChanges)
            XCTAssertEqual(try BillBackupService.restoreWithSummary(backup, modelContext: context), expected)
            XCTAssertFalse(context.hasChanges)
        }

        var edited = original
        edited.plans[0].bills[index].dueDate = earlier
        try check(edited, .init(existing: 2, different: 1))
        XCTAssertEqual(bill.dueDate, today)

        edited = original
        edited.plans[0].reminderMinute = 30
        let settings = BillBackupService.RestoreSummary(existing: 2, differentSettings: 1)
        try check(edited, settings)
        let message = BackupSettingsView.nothingToRestore(edited, summary: settings)
        XCTAssertTrue(message.contains("1 笔账单的设置"), message)
        XCTAssertFalse(message.contains("没有可恢复的新记录"), message)
        XCTAssertFalse(message.contains("清空"), message)
        XCTAssertEqual(plan.reminderMinute, 0)
        edited.plans[0].reminderMinute = 0
        edited.plans[0].reminderOffsetsRaw = "1,0"
        try check(edited, settings)
        XCTAssertEqual(plan.reminderOffsets, [3, 0])

        edited = original
        var ledger = try XCTUnwrap(edited.plans[0].bills[index].payments)
        ledger.reverse()
        edited.plans[0].bills[index].payments = ledger
        try check(edited, .init(existing: 3))
        ledger[0].paidAt = earlier
        edited.plans[0].bills[index].payments = ledger
        try check(edited, .init(existing: 2, different: 1))
        ledger[0].paidAt = today
        ledger[0].amount += 5
        ledger[1].amount -= 5
        edited.plans[0].bills[index].payments = ledger
        try check(edited, .init(existing: 2, different: 1))
        XCTAssertEqual(bill.payments.map(\.amount).sorted(), [20, 30])
        XCTAssertTrue(bill.payments.allSatisfy { $0.paidAt == today })
    }

    func testLongNoteMessageKeepsBeijingDateAbroad() throws {
        let due = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-24T16:00:00Z"))
        let message = try XCTUnwrap(BackupError.exportNoteTooLong(billName: "房租", dueDate: due).errorDescription)
        XCTAssertTrue(message.contains("「房租」2026年12月25日这一期"), message)
    }

    @MainActor
    func testBillsLeftBehindByDeletedPlanStillExportAndRestoreIntact() throws {
        func makeContainer() throws -> ModelContainer {
            try ModelContainer(
                for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
                configurations: ModelConfiguration(isStoredInMemoryOnly: true)
            )
        }
        let source = try makeContainer(), target = try makeContainer()
        let due = Calendar.current.startOfDay(for: Date())
        let planID = UUID()
        let unrecorded = Bill(
            billingMonth: due, amount: 1_200, paidAmount: 500, dueDate: due, note: "尾款", title: "装修尾款",
            category: .custom, isEdited: true, occurrenceIndex: 0, scheduledDueDate: due,
            occurrenceKey: Bill.occurrenceKey(planID: planID, index: 0), card: nil
        )
        let partlyRecorded = Bill(
            billingMonth: due, amount: 900, paidAmount: 300, dueDate: due, title: "房贷", category: .mortgage,
            occurrenceIndex: 5, scheduledDueDate: due, occurrenceKey: Bill.occurrenceKey(planID: planID, index: 5), card: nil
        )
        let payment = PaymentRecord(amount: 100, paidAt: due, note: "首笔", bill: partlyRecorded)
        source.mainContext.insert(unrecorded)
        source.mainContext.insert(partlyRecorded)
        source.mainContext.insert(payment)
        try source.mainContext.save()

        let document = try BillBackupService.decode(
            BillBackupService.exportData(modelContext: source.mainContext, now: Date())
        )
        XCTAssertEqual(try BillBackupService.restore(document, modelContext: target.mainContext), 2)

        let restored = try target.mainContext.fetch(FetchDescriptor<Bill>())
        let first = try XCTUnwrap(restored.first { $0.id == unrecorded.id })
        XCTAssertEqual(first.amount, 1_200)
        XCTAssertEqual(first.paidAmount, 500)
        XCTAssertEqual(first.dueDate, due)
        XCTAssertEqual(first.title, "装修尾款")
        XCTAssertEqual(first.note, "尾款")
        XCTAssertTrue(first.isEdited)
        XCTAssertEqual(first.payments.map(\.amount), [500])
        XCTAssertEqual(first.payments.first?.source, .migratedAggregate)
        let second = try XCTUnwrap(restored.first { $0.id == partlyRecorded.id })
        XCTAssertEqual(second.paidAmount, 300)
        XCTAssertEqual(second.payments.map(\.amount).sorted(), [100, 200])
        XCTAssertEqual(second.payments.first { $0.id == payment.id }?.note, "首笔")
        XCTAssertNoThrow(try BillBackupService.exportData(modelContext: target.mainContext, now: Date()))
        XCTAssertEqual(unrecorded.occurrenceIndex, 0, "导出不改本机数据")
        XCTAssertTrue(unrecorded.payments.isEmpty, "导出不改本机数据")
    }

    @MainActor
    func testDeletingRightAfterRejectedEditRemovesBillFromStore() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("default.store")
        let now = Date()
        let due = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 10, to: Calendar.current.startOfDay(for: now)))
        try autoreleasepool {
            let container = try openStore(storeURL)
            let context = container.mainContext
            let plan = BillPlan(
                title: "装修尾款", kind: .life, category: .custom, amountMode: .fixed, fixedAmount: 1_200,
                startDate: due, recurrenceUnit: .none, recurrenceInterval: 1
            )
            context.insert(plan)
            try BillPlanCoordinator(modelContext: context).installNewPlan(plan, asOf: now)
            _ = try PaymentRecordCoordinator(modelContext: context).add(to: try XCTUnwrap(plan.bills.first), amount: 500, paidAt: now)
        }

        let container = try openStore(storeURL)
        let context = container.mainContext
        let plan = try XCTUnwrap(try context.fetch(FetchDescriptor<BillPlan>()).first)
        XCTAssertThrowsError(try BillPlanCoordinator(modelContext: context).replaceFutureInstances(
            for: plan, from: now, applyFields: { $0.fixedAmount = 300 }
        ), "金额改到已还金额以下应被拒绝")
        await (try BillPlanDeletion.delete(
            plan, modelContext: context, notificationScheduler: NotificationScheduler(center: PersistenceNotificationCenter())
        )).value

        let fresh = try openStore(storeURL)
        XCTAssertEqual(try fresh.mainContext.fetchCount(FetchDescriptor<BillPlan>()), 0)
        XCTAssertEqual(try fresh.mainContext.fetchCount(FetchDescriptor<Bill>()), 0, "被拒后马上删除，库里也要真的没了")
        XCTAssertNoThrow(try BillBackupService.exportData(modelContext: fresh.mainContext, now: now))
    }

    @MainActor
    func testAlternatingRejectedEditsKeepBothPlansIntact() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("default.store")
        let now = Date()
        let start = try XCTUnwrap(Calendar.current.date(
            byAdding: DateComponents(month: -3, day: 10), to: Calendar.current.startOfDay(for: now)
        ))
        try autoreleasepool {
            let container = try openStore(storeURL)
            let context = container.mainContext
            for title in ["房贷", "车贷"] {
                let plan = BillPlan(
                    title: title, kind: .life, category: .custom, amountMode: .fixed, fixedAmount: 1_200,
                    startDate: start, recurrenceUnit: .month, recurrenceInterval: 1
                )
                context.insert(plan)
                try BillPlanCoordinator(modelContext: context).installNewPlan(plan, asOf: now)
                for index in [0, 1, 5] {
                    let bill = try XCTUnwrap(plan.bills.first { $0.occurrenceIndex == index })
                    _ = try PaymentRecordCoordinator(modelContext: context).add(to: bill, amount: 1_200, paidAt: now)
                }
            }
        }

        let container = try openStore(storeURL)
        let context = container.mainContext
        let plans = try context.fetch(FetchDescriptor<BillPlan>(sortBy: [SortDescriptor(\.title)]))
        let coordinator = BillPlanCoordinator(modelContext: context)
        for plan in [plans[0], plans[1], plans[0]] {
            XCTAssertThrowsError(try coordinator.replaceFutureInstances(
                for: plan, from: now, applyFields: { $0.recurrenceInterval = 2 }
            ), "提前还过的那期与新日期冲突，应被拒绝")
        }
        try context.save()

        let fresh = try openStore(storeURL)
        let bills = try fresh.mainContext.fetch(FetchDescriptor<Bill>())
        XCTAssertEqual(bills.filter { $0.plan == nil }.count, 0)
        XCTAssertEqual(bills.filter { $0.paidAmount == 1_200 }.count, 6)
        XCTAssertEqual(try fresh.mainContext.fetchCount(FetchDescriptor<PaymentRecord>()), 6)
        XCTAssertNoThrow(try BillBackupService.exportData(modelContext: fresh.mainContext, now: now))
    }

    @MainActor
    private func openStore(_ url: URL) throws -> ModelContainer {
        try ModelContainer(
            for: Schema(versionedSchema: AppSchemaV6.self), migrationPlan: AppSchemaMigrationPlan.self,
            configurations: [ModelConfiguration(url: url)]
        )
    }

    @MainActor
    func testBillDeletionSavesThenCancelsUUIDBeforeReconcilingRemainingBills() async throws {
        let container = try ModelContainer(
            for: CreditCard.self,
            Bill.self,
            BillPlan.self,
            PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let card = CreditCard(
            bankName: "云鑫银行",
            nickname: "删除测试卡",
            statementDay: 20,
            dueDay: 8
        )
        let deletedBill = Bill(
            billingMonth: Date(),
            amount: 100,
            dueDate: Calendar.current.date(byAdding: .day, value: 20, to: Date())!,
            card: card
        )
        let remainingBill = Bill(
            billingMonth: Date(),
            amount: 200,
            dueDate: Calendar.current.date(byAdding: .day, value: 25, to: Date())!,
            card: card
        )
        context.insert(card)
        context.insert(deletedBill)
        context.insert(remainingBill)
        try context.save()
        let center = OrderedNotificationCenterClient(pendingBillIDs: [
            deletedBill.id,
            remainingBill.id
        ])
        let scheduler = NotificationScheduler(center: center)

        try await BillDeletion.delete(
            deletedBill,
            modelContext: context,
            notificationScheduler: scheduler,
            save: {
                center.events.append("save")
                try context.save()
            }
        )

        XCTAssertEqual(try context.fetch(FetchDescriptor<Bill>()).map(\.id), [remainingBill.id])
        XCTAssertEqual(center.events.first, "save")
        let firstCancel = try XCTUnwrap(center.events.firstIndex {
            $0.hasPrefix("removePending:\(deletedBill.id.uuidString)")
        })
        let reconcile = try XCTUnwrap(center.events.firstIndex(of: "pendingRequests"))
        XCTAssertLessThan(firstCancel, reconcile)
        XCTAssertTrue(center.pending.allSatisfy {
            $0.identifier.contains(remainingBill.id.uuidString)
        })
        XCTAssertTrue(center.removedDeliveredIDs.contains {
            $0.contains(deletedBill.id.uuidString)
        })
    }

    @MainActor
    func testBillDeletionRollsBackAndNeverCancelsWhenSaveFails() async throws {
        let container = try ModelContainer(
            for: CreditCard.self,
            Bill.self,
            BillPlan.self,
            PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let card = CreditCard(
            bankName: "云鑫银行",
            nickname: "回滚测试卡",
            statementDay: 20,
            dueDay: 8
        )
        let bill = Bill(
            billingMonth: Date(),
            amount: 100,
            dueDate: Calendar.current.date(byAdding: .day, value: 20, to: Date())!,
            card: card
        )
        context.insert(card)
        context.insert(bill)
        try context.save()
        let center = OrderedNotificationCenterClient(pendingBillIDs: [bill.id])
        let scheduler = NotificationScheduler(center: center)

        do {
            try await BillDeletion.delete(
                bill,
                modelContext: context,
                notificationScheduler: scheduler,
                save: { throw PersistenceTestError.saveFailed }
            )
            XCTFail("保存失败时应该抛出错误")
        } catch {
            XCTAssertEqual(error as? PersistenceTestError, .saveFailed)
        }

        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Bill>()), 1)
        XCTAssertTrue(center.events.isEmpty)
        XCTAssertTrue(center.removedDeliveredIDs.isEmpty)
    }

    @MainActor
    func testSkippingPlannedOccurrenceKeepsPlanAndOtherOccurrenceNotifications() async throws {
        let container = try ModelContainer(
            for: CreditCard.self,
            Bill.self,
            BillPlan.self,
            PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let plan = BillPlan(
            title: "房租",
            kind: .life,
            category: .rent,
            amountMode: .fixed,
            fixedAmount: 6_500,
            startDate: Date(),
            recurrenceUnit: .month,
            recurrenceInterval: 1
        )
        let skippedBill = Bill(
            billingMonth: Date(),
            amount: 6_500,
            dueDate: Calendar.current.date(byAdding: .day, value: 20, to: Date())!,
            occurrenceIndex: 0,
            occurrenceKey: Bill.occurrenceKey(planID: plan.id, index: 0),
            plan: plan,
            card: nil
        )
        let remainingBill = Bill(
            billingMonth: Date(),
            amount: 6_500,
            dueDate: Calendar.current.date(byAdding: .day, value: 50, to: Date())!,
            occurrenceIndex: 1,
            occurrenceKey: Bill.occurrenceKey(planID: plan.id, index: 1),
            plan: plan,
            card: nil
        )
        context.insert(plan)
        context.insert(skippedBill)
        context.insert(remainingBill)
        try context.save()
        let center = OrderedNotificationCenterClient(pendingBillIDs: [
            skippedBill.id,
            remainingBill.id
        ])
        let scheduler = NotificationScheduler(center: center)
        let originalDueDate = skippedBill.dueDate
        let originalScheduledDueDate = skippedBill.scheduledDueDate
        let originalOccurrenceIndex = skippedBill.occurrenceIndex
        let originalOccurrenceKey = skippedBill.occurrenceKey
        let originalPaidAmount = skippedBill.paidAmount
        let originalEdited = skippedBill.isEdited

        try await BillOccurrenceSkipping.skip(
            skippedBill,
            modelContext: context,
            notificationScheduler: scheduler
        )

        XCTAssertEqual(try context.fetchCount(FetchDescriptor<BillPlan>()), 1)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Bill>()), 2)
        XCTAssertTrue(skippedBill.isSkipped)
        XCTAssertEqual(skippedBill.dueDate, originalDueDate)
        XCTAssertEqual(skippedBill.scheduledDueDate, originalScheduledDueDate)
        XCTAssertEqual(skippedBill.occurrenceIndex, originalOccurrenceIndex)
        XCTAssertEqual(skippedBill.occurrenceKey, originalOccurrenceKey)
        XCTAssertEqual(skippedBill.paidAmount, originalPaidAmount)
        XCTAssertEqual(skippedBill.isEdited, originalEdited)
        XCTAssertTrue(center.pending.allSatisfy {
            $0.identifier.contains(remainingBill.id.uuidString)
        })
        XCTAssertFalse(center.pending.contains {
            $0.identifier.contains(skippedBill.id.uuidString)
        })
        XCTAssertTrue(center.removedDeliveredIDs.contains {
            $0.contains(skippedBill.id.uuidString)
        })
        // 差量 reconcile 会清理成功账单的 stale delivered（含未入选的逾期槽位），
        // 但不得清空其他账期的 pending。
        XCTAssertFalse(center.pending.isEmpty)
        XCTAssertFalse(center.events.contains("removeAllPending"))
        XCTAssertFalse(center.events.contains("removeAllDelivered"))
    }

    @MainActor
    func testRestoringPlannedOccurrenceKeepsIdentityAndReschedulesIt() async throws {
        let container = try ModelContainer(
            for: CreditCard.self,
            Bill.self,
            BillPlan.self,
            PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let plan = BillPlan(
            title: "房租",
            kind: .life,
            category: .rent,
            amountMode: .fixed,
            fixedAmount: 6_500,
            startDate: Date(),
            recurrenceUnit: .month,
            recurrenceInterval: 1
        )
        let restoredBill = Bill(
            billingMonth: Date(),
            amount: 6_500,
            dueDate: Calendar.current.date(byAdding: .day, value: 20, to: Date())!,
            isSkipped: true,
            occurrenceIndex: 0,
            occurrenceKey: Bill.occurrenceKey(planID: plan.id, index: 0),
            plan: plan,
            card: nil
        )
        let remainingBill = Bill(
            billingMonth: Date(),
            amount: 6_500,
            dueDate: Calendar.current.date(byAdding: .day, value: 50, to: Date())!,
            occurrenceIndex: 1,
            occurrenceKey: Bill.occurrenceKey(planID: plan.id, index: 1),
            plan: plan,
            card: nil
        )
        let paymentID = UUID()
        restoredBill.paidAmount = 1_200
        let historicalPayment = PaymentRecord(
            id: paymentID,
            amount: 1_200,
            paidAt: Date().addingTimeInterval(-86_400),
            note: "历史还款",
            createdAt: Date().addingTimeInterval(-86_400),
            bill: restoredBill
        )
        context.insert(plan)
        context.insert(restoredBill)
        context.insert(remainingBill)
        context.insert(historicalPayment)
        try context.save()
        let center = OrderedNotificationCenterClient(pendingBillIDs: [remainingBill.id])
        let scheduler = NotificationScheduler(center: center)
        let originalDueDate = restoredBill.dueDate
        let originalScheduledDueDate = restoredBill.scheduledDueDate
        let originalOccurrenceIndex = restoredBill.occurrenceIndex
        let originalOccurrenceKey = restoredBill.occurrenceKey
        let originalPaidAmount = restoredBill.paidAmount
        let originalEdited = restoredBill.isEdited

        try await BillOccurrenceSkipping.restore(
            restoredBill,
            modelContext: context,
            notificationScheduler: scheduler
        )

        XCTAssertFalse(restoredBill.isSkipped)
        XCTAssertEqual(restoredBill.dueDate, originalDueDate)
        XCTAssertEqual(restoredBill.scheduledDueDate, originalScheduledDueDate)
        XCTAssertEqual(restoredBill.occurrenceIndex, originalOccurrenceIndex)
        XCTAssertEqual(restoredBill.occurrenceKey, originalOccurrenceKey)
        XCTAssertEqual(restoredBill.paidAmount, originalPaidAmount)
        XCTAssertEqual(restoredBill.isEdited, originalEdited)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<BillPlan>()), 1)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Bill>()), 2)
        let records = try context.fetch(FetchDescriptor<PaymentRecord>())
        XCTAssertEqual(records.count, 1)
        let restoredPayment = try XCTUnwrap(records.first { $0.id == paymentID })
        XCTAssertEqual(restoredPayment.bill?.id, restoredBill.id)
        XCTAssertEqual(restoredBill.paidAmount, 1_200)
        XCTAssertTrue(center.pending.contains {
            $0.identifier.contains(restoredBill.id.uuidString)
        })
        XCTAssertTrue(center.pending.contains {
            $0.identifier.contains(remainingBill.id.uuidString)
        })
        XCTAssertFalse(center.events.contains("removeAllPending"))
        XCTAssertFalse(center.events.contains("removeAllDelivered"))
    }

    @MainActor
    func testSkipAndRestoreSaveFailuresRestoreMaterializedFieldsWithoutTouchingNotifications() async throws {
        let container = try ModelContainer(
            for: CreditCard.self,
            Bill.self,
            BillPlan.self,
            PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let plan = BillPlan(
            title: "房租",
            kind: .life,
            category: .rent,
            amountMode: .fixed,
            fixedAmount: 6_500,
            startDate: Date(),
            recurrenceUnit: .month,
            recurrenceInterval: 1
        )
        let originalUpdatedAt = Date(timeIntervalSince1970: 1_700_000_000)
        let skippableBill = Bill(
            billingMonth: Date(),
            amount: 6_500,
            dueDate: Calendar.current.date(byAdding: .day, value: 20, to: Date())!,
            occurrenceIndex: 0,
            occurrenceKey: Bill.occurrenceKey(planID: plan.id, index: 0),
            createdAt: originalUpdatedAt,
            updatedAt: originalUpdatedAt,
            plan: plan,
            card: nil
        )
        let restorableBill = Bill(
            billingMonth: Date(),
            amount: 6_500,
            dueDate: Calendar.current.date(byAdding: .day, value: 50, to: Date())!,
            isSkipped: true,
            occurrenceIndex: 1,
            occurrenceKey: Bill.occurrenceKey(planID: plan.id, index: 1),
            createdAt: originalUpdatedAt,
            updatedAt: originalUpdatedAt,
            plan: plan,
            card: nil
        )
        context.insert(plan)
        context.insert(skippableBill)
        context.insert(restorableBill)
        try context.save()
        let center = OrderedNotificationCenterClient(pendingBillIDs: [skippableBill.id])
        let scheduler = NotificationScheduler(center: center)
        let skippableIdentity = (
            skippableBill.dueDate,
            skippableBill.scheduledDueDate,
            skippableBill.occurrenceIndex,
            skippableBill.occurrenceKey
        )
        let restorableIdentity = (
            restorableBill.dueDate,
            restorableBill.scheduledDueDate,
            restorableBill.occurrenceIndex,
            restorableBill.occurrenceKey
        )

        do {
            try await BillOccurrenceSkipping.skip(
                skippableBill,
                modelContext: context,
                notificationScheduler: scheduler,
                save: { throw PersistenceTestError.saveFailed }
            )
            XCTFail("跳过保存失败时应该抛出错误")
        } catch {
            XCTAssertEqual(error as? PersistenceTestError, .saveFailed)
        }

        XCTAssertFalse(skippableBill.isSkipped)
        XCTAssertEqual(skippableBill.updatedAt, originalUpdatedAt)
        XCTAssertEqual(skippableBill.dueDate, skippableIdentity.0)
        XCTAssertEqual(skippableBill.scheduledDueDate, skippableIdentity.1)
        XCTAssertEqual(skippableBill.occurrenceIndex, skippableIdentity.2)
        XCTAssertEqual(skippableBill.occurrenceKey, skippableIdentity.3)

        do {
            try await BillOccurrenceSkipping.restore(
                restorableBill,
                modelContext: context,
                notificationScheduler: scheduler,
                save: { throw PersistenceTestError.saveFailed }
            )
            XCTFail("恢复保存失败时应该抛出错误")
        } catch {
            XCTAssertEqual(error as? PersistenceTestError, .saveFailed)
        }

        XCTAssertTrue(restorableBill.isSkipped)
        XCTAssertEqual(restorableBill.updatedAt, originalUpdatedAt)
        XCTAssertEqual(restorableBill.dueDate, restorableIdentity.0)
        XCTAssertEqual(restorableBill.scheduledDueDate, restorableIdentity.1)
        XCTAssertEqual(restorableBill.occurrenceIndex, restorableIdentity.2)
        XCTAssertEqual(restorableBill.occurrenceKey, restorableIdentity.3)
        XCTAssertTrue(center.events.isEmpty)
        XCTAssertTrue(center.removedDeliveredIDs.isEmpty)
    }

    @MainActor
    func testBackgroundRefreshGeneratesOccurrencesAndIsIdempotentAcrossContexts() async throws {
        let container = try ModelContainer(
            for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let mainContext = container.mainContext
        let calendar = Calendar.current
        let startDate = calendar.startOfDay(for: Date())
        mainContext.insert(BillPlan(
            title: "后台补期房租",
            kind: .life,
            category: .rent,
            amountMode: .fixed,
            fixedAmount: 2_000,
            startDate: startDate,
            recurrenceUnit: .month,
            recurrenceInterval: 1
        ))
        try mainContext.save()

        let center = PersistenceNotificationCenter()
        let scheduler = NotificationScheduler(center: center)
        let first = await AppBackgroundRefresh.run(container: container, scheduler: scheduler)
        XCTAssertTrue(first.taskSucceeded)
        XCTAssertTrue(first.didReconcilePlans)
        XCTAssertFalse(first.wasCancelled)
        XCTAssertGreaterThan(center.addedRequestCount, 0, "后台补期后必须差量安排提醒")

        let firstBills = try mainContext.fetch(FetchDescriptor<Bill>())
        XCTAssertEqual(firstBills.count, BillPlanCoordinator.futureOccurrenceCount + 1,
                       "前台 mainContext 必须可见后台生成的当前期和前瞻账期")
        let firstKeys = Set(firstBills.map(\.occurrenceKey))

        let second = await AppBackgroundRefresh.run(container: container, scheduler: scheduler)
        XCTAssertTrue(second.taskSucceeded)
        let secondBills = try mainContext.fetch(FetchDescriptor<Bill>())
        XCTAssertEqual(Set(secondBills.map(\.occurrenceKey)), firstKeys,
                       "前后台连续刷新不得重复生成账期")
    }

    @MainActor
    func testBackgroundRefreshFailureAndCancellationAreNotReportedAsSuccess() async throws {
        let failingContainer = try ModelContainer(
            for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = failingContainer.mainContext
        context.insert(BillPlan(
            title: "超限日计划",
            kind: .life,
            category: .rent,
            amountMode: .fixed,
            fixedAmount: 1_000,
            startDate: Date(timeIntervalSince1970: -2_208_988_800),
            recurrenceUnit: .day,
            recurrenceInterval: 1
        ))
        try context.save()

        let generationFailure = await AppBackgroundRefresh.run(
            container: failingContainer,
            scheduler: NotificationScheduler(center: PersistenceNotificationCenter())
        )
        XCTAssertFalse(generationFailure.didReconcilePlans)
        XCTAssertFalse(generationFailure.taskSucceeded)

        let cancellation = Task {
            await AppBackgroundRefresh.run(
                container: nil,
                scheduler: NotificationScheduler(center: PersistenceNotificationCenter())
            )
        }
        cancellation.cancel()
        let cancelled = await cancellation.value
        XCTAssertTrue(cancelled.wasCancelled)
        XCTAssertFalse(cancelled.taskSucceeded)
    }

    @MainActor
    func testBackgroundRefreshNotificationFailureAndDeniedPermissionNeedNoPrompt() async throws {
        let container = try ModelContainer(
            for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let dueDate = Date().addingTimeInterval(86_400)
        context.insert(Bill(
            billingMonth: dueDate,
            amount: 1_000,
            dueDate: dueDate,
            title: "后台提醒",
            category: .rent,
            card: nil
        ))
        try context.save()

        let failing = await AppBackgroundRefresh.run(
            container: container,
            scheduler: NotificationScheduler(center: PersistenceNotificationCenter(shouldFailAdds: true))
        )
        XCTAssertFalse(failing.taskSucceeded)
        XCTAssertTrue(failing.requiresAttention)

        let deniedCenter = PersistenceNotificationCenter(status: .denied)
        let denied = await AppBackgroundRefresh.run(
            container: container,
            scheduler: NotificationScheduler(center: deniedCenter)
        )
        XCTAssertFalse(denied.taskSucceeded, "通知已关闭时不得伪报后台提醒同步成功")
        XCTAssertEqual(deniedCenter.authorizationRequestCount, 0,
                       "后台刷新不得为关闭通知的用户弹出系统授权请求")
        XCTAssertEqual(deniedCenter.addedRequestCount, 0)
    }

    @MainActor
    func testNotificationLifecycleReturnsPromptWhenOccurrenceGenerationExceedsLimit() async throws {
        let appGroupDefaults = try XCTUnwrap(
            UserDefaults(suiteName: WidgetSnapshotStore.appGroupID)
        )
        let previousSnapshot = appGroupDefaults.object(forKey: WidgetSnapshotStore.dataKey)
        let previousLegacySnapshot = appGroupDefaults.object(forKey: WidgetSnapshotStore.legacyDataKey)
        defer {
            if let previousSnapshot {
                appGroupDefaults.set(previousSnapshot, forKey: WidgetSnapshotStore.dataKey)
            } else {
                appGroupDefaults.removeObject(forKey: WidgetSnapshotStore.dataKey)
            }
            if let previousLegacySnapshot {
                appGroupDefaults.set(previousLegacySnapshot, forKey: WidgetSnapshotStore.legacyDataKey)
            } else {
                appGroupDefaults.removeObject(forKey: WidgetSnapshotStore.legacyDataKey)
            }
        }

        let container = try ModelContainer(
            for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        context.insert(BillPlan(
            title: "超限日计划",
            kind: .life,
            category: .rent,
            amountMode: .fixed,
            fixedAmount: 1_000,
            startDate: Date(timeIntervalSince1970: -2_208_988_800),
            recurrenceUnit: .day,
            recurrenceInterval: 1
        ))
        try context.save()

        let scheduler = NotificationScheduler(center: PersistenceNotificationCenter())
        let prompt = await NotificationLifecycle.reconcileIfActive(
            .active,
            modelContext: context,
            scheduler: scheduler
        )
        XCTAssertFalse(prompt?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }

    @MainActor
    func testNotificationLifecycleReturnsPromptWhenReminderSyncFails() async throws {
        let container = try ModelContainer(
            for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let dueDate = Date().addingTimeInterval(86_400)
        context.insert(Bill(
            billingMonth: dueDate,
            amount: 1_000,
            dueDate: dueDate,
            title: "房租",
            category: .rent,
            card: nil
        ))
        try context.save()

        let center = PersistenceNotificationCenter(shouldFailAdds: true)
        let prompt = await NotificationLifecycle.reconcileIfActive(
            .active,
            modelContext: context,
            scheduler: NotificationScheduler(center: center)
        )

        XCTAssertEqual(prompt, "部分提醒未能安排，请前往「我的」→「通知」，点击「重新安排提醒」。")
    }

    /// 通知没开时首页已有提示，通知页也没有「重新安排提醒」：回前台不能每次都弹「部分提醒未能安排」。
    @MainActor
    func testNotificationLifecycleDoesNotPromptWhenNotificationsAreOff() async throws {
        let container = try ModelContainer(
            for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let dueDate = Date().addingTimeInterval(86_400)
        context.insert(Bill(
            billingMonth: dueDate, amount: 1_000, dueDate: dueDate,
            title: "房租", category: .rent, card: nil
        ))
        try context.save()

        for status in [UNAuthorizationStatus.denied, .notDetermined] {
            let prompt = await NotificationLifecycle.reconcileIfActive(
                .active,
                modelContext: context,
                scheduler: NotificationScheduler(center: PersistenceNotificationCenter(status: status))
            )
            XCTAssertNil(prompt, "status \(status.rawValue)")
        }
    }

    @MainActor
    func testNotificationLifecycleCanPromptWhenReminderCapacityIsExceeded() async throws {
        let container = try ModelContainer(
            for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let dueDate = Date().addingTimeInterval(86_400 * 3)
        for _ in 0..<61 {
            context.insert(Bill(
                billingMonth: dueDate, amount: 100, dueDate: dueDate,
                title: "账单", category: .rent, card: nil
            ))
        }
        try context.save()
        let scheduler = NotificationScheduler(
            center: PersistenceNotificationCenter(),
            capacityWarningPolicy: { !$0.isEmpty }
        )
        let prompt = await NotificationLifecycle.reconcileIfActive(
            .active,
            modelContext: context,
            scheduler: scheduler
        )
        XCTAssertTrue(prompt?.contains("笔账单暂未安排提醒") ?? false)
    }
}

private enum PersistenceTestError: Error {
    case saveFailed
}

@MainActor
private final class PersistenceNotificationCenter: NotificationCenterClient {
    var removedPendingIDs: [String] = []
    var removedDeliveredIDs: [String] = []
    var didRemoveAllPending = false
    var didRemoveAllDelivered = false
    private(set) var addedRequestCount = 0
    private(set) var authorizationRequestCount = 0
    private var pending: [UNNotificationRequest] = []
    private let shouldFailAdds: Bool
    private let status: UNAuthorizationStatus

    init(
        shouldFailAdds: Bool = false,
        status: UNAuthorizationStatus = .authorized
    ) {
        self.shouldFailAdds = shouldFailAdds
        self.status = status
    }

    func authorizationStatus() async -> UNAuthorizationStatus { status }
    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool {
        authorizationRequestCount += 1
        return status == .authorized
    }
    func add(_ request: UNNotificationRequest) async throws {
        if shouldFailAdds { throw PersistenceTestError.saveFailed }
        addedRequestCount += 1
        pending.removeAll { $0.identifier == request.identifier }
        pending.append(request)
    }
    func pendingRequests() async -> [UNNotificationRequest] { pending }
    func removePending(ids: [String]) {
        removedPendingIDs.append(contentsOf: ids)
        pending.removeAll { ids.contains($0.identifier) }
    }
    func removeDelivered(ids: [String]) { removedDeliveredIDs.append(contentsOf: ids) }
    func removeAllPending() {
        didRemoveAllPending = true
        pending.removeAll()
    }
    func removeAllDelivered() { didRemoveAllDelivered = true }
}

@MainActor
private final class OrderedNotificationCenterClient: NotificationCenterClient {
    var events: [String] = []
    var isStalled = false
    private(set) var pending: [UNNotificationRequest]
    private(set) var removedDeliveredIDs: [String] = []

    init(pendingBillIDs: [UUID]) {
        pending = pendingBillIDs.map { billID in
            UNNotificationRequest(
                identifier: "ccm.bill.\(billID.uuidString).day.7",
                content: UNMutableNotificationContent(),
                trigger: nil
            )
        }
    }

    func authorizationStatus() async -> UNAuthorizationStatus { .authorized }
    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool { true }
    func add(_ request: UNNotificationRequest) async throws {
        events.append("add:\(request.identifier)")
        pending.removeAll { $0.identifier == request.identifier }
        pending.append(request)
    }
    func pendingRequests() async -> [UNNotificationRequest] {
        events.append("pendingRequests")
        return pending
    }
    func removePending(ids: [String]) {
        let billID = ids.first?
            .split(separator: ".")
            .dropFirst(2)
            .first
            .map(String.init) ?? ""
        events.append("removePending:\(billID)")
        pending.removeAll { ids.contains($0.identifier) }
    }
    func removeDelivered(ids: [String]) {
        events.append("removeDelivered")
        removedDeliveredIDs.append(contentsOf: ids)
    }
    func removeAllPending() {
        events.append("removeAllPending")
        pending.removeAll()
    }
    func removeAllDelivered() { events.append("removeAllDelivered") }
    func setBadgeCount(_ count: Int) async {
        while isStalled { try? await Task.sleep(for: .milliseconds(20)) }
    }
}
