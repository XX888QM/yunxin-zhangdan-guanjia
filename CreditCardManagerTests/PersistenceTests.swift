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
        let strayFutureDue = Date(timeIntervalSince1970: 1_785_542_400)  // 2026-08-01 未来多生成的纯净未还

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
            for: Schema(versionedSchema: AppSchemaV4.self),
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
            for: Schema(versionedSchema: AppSchemaV4.self),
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
            for: Schema(versionedSchema: AppSchemaV4.self),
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
            for: Schema(versionedSchema: AppSchemaV4.self),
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
                for: Schema(versionedSchema: AppSchemaV4.self),
            configurations: [ModelConfiguration(url: storeURL)]
        )
        let reopenedBills = try reopened.mainContext.fetch(FetchDescriptor<Bill>())
        XCTAssertEqual(reopenedBills.count, afterReconcile.count)
        XCTAssertEqual(Set(reopenedBills.map(\.occurrenceKey)).count, reopenedBills.count)
        XCTAssertEqual(reopenedBills.first { $0.id == billAID }?.dueDate, billADue)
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
            BillRules.defaultDueDate(
                billingMonth: billingMonth,
                statementDay: sampleCard.statementDay,
                dueDay: sampleCard.dueDay,
                calendar: calendar
            )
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
        context.insert(plan)
        context.insert(restoredBill)
        context.insert(remainingBill)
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

    func authorizationStatus() async -> UNAuthorizationStatus { .authorized }
    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool { true }
    func add(_ request: UNNotificationRequest) async throws {}
    func pendingRequests() async -> [UNNotificationRequest] { [] }
    func removePending(ids: [String]) { removedPendingIDs.append(contentsOf: ids) }
    func removeDelivered(ids: [String]) { removedDeliveredIDs.append(contentsOf: ids) }
    func removeAllPending() { didRemoveAllPending = true }
    func removeAllDelivered() { didRemoveAllDelivered = true }
}

@MainActor
private final class OrderedNotificationCenterClient: NotificationCenterClient {
    var events: [String] = []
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
}
