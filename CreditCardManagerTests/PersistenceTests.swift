import SwiftData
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
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext

        // 自愈式对账下每个计划最多一条未还账单，currentDue 落在它身上（此处连续 history → 当前期=逾期那条）。
        // 契约：编辑计划（从「今天」生效重排）时——已还历史、已手动编辑、以及今天及以前的账单一律保留；
        // 只有「未来多生成」的纯净未还实例才被清掉。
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

        let paidApr = Bill(
            billingMonth: paidAprDue, amount: 6500, paidAmount: 6500,
            dueDate: paidAprDue, plan: plan, card: nil
        )
        let overdueBill = Bill(
            billingMonth: overdueDue, amount: 6500, dueDate: overdueDue,
            plan: plan, card: nil
        )
        let editedBill = Bill(
            billingMonth: editedFutureDue, amount: 7000, dueDate: editedFutureDue,
            isEdited: true, plan: plan, card: nil
        )
        let strayBill = Bill(
            billingMonth: strayFutureDue, amount: 6500, dueDate: strayFutureDue,
            plan: plan, card: nil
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
            for: CreditCard.self, Bill.self, BillPlan.self,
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
            for: CreditCard.self, Bill.self, BillPlan.self,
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
            for: CreditCard.self, Bill.self, BillPlan.self,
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
        var cancelledBillIDs: [UUID] = []

        do {
            try await LocalDataDeletion.perform(
                billIDs: [billID],
                delete: { didDelete = true },
                save: { throw PersistenceTestError.saveFailed },
                rollback: { didRollback = true },
                cancelNotifications: { cancelledBillIDs = $0 }
            )
            XCTFail("保存失败时应该抛出错误")
        } catch {
            XCTAssertEqual(error as? PersistenceTestError, .saveFailed)
        }

        XCTAssertTrue(didDelete)
        XCTAssertTrue(didRollback)
        XCTAssertTrue(cancelledBillIDs.isEmpty)
    }

    @MainActor
    func testDeleteAllPersistsAfterReopeningAndCancelsOnlyDeletedBillIDs() async throws {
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
            configurations: ModelConfiguration(url: storeURL)
        )
        XCTAssertEqual(try reopened.mainContext.fetchCount(FetchDescriptor<CreditCard>()), 0)
        XCTAssertEqual(try reopened.mainContext.fetchCount(FetchDescriptor<Bill>()), 0)

        let cancelledPendingIdentifiers = Set(center.removedPendingIDs)
        let cancelledDeliveredIdentifiers = Set(center.removedDeliveredIDs)
        for billID in [firstBillID, secondBillID] {
            for offset in [7, 3, 1, 0] {
                let identifier = "ccm.bill.\(billID.uuidString).day.\(offset)"
                XCTAssertTrue(cancelledPendingIdentifiers.contains(identifier))
                XCTAssertTrue(cancelledDeliveredIdentifiers.contains(identifier))
            }
        }
        XCTAssertFalse(center.didRemoveAllPending)
        XCTAssertFalse(center.didRemoveAllDelivered)
    }

    @MainActor
    func testBillDeletionSavesThenCancelsUUIDBeforeReconcilingRemainingBills() async throws {
        let container = try ModelContainer(
            for: CreditCard.self,
            Bill.self,
            BillPlan.self,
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
