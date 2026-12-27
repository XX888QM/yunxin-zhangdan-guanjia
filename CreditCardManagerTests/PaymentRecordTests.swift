import SwiftData
import UserNotifications
import XCTest
@testable import CreditCardManager

final class PaymentRecordTests: XCTestCase {
    @MainActor
    func testAddUpdateAndVoidKeepLedgerAndPaidAmountInSync() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let today = date(2026, 8, 7)
        let bill = Bill(
            billingMonth: date(2026, 8, 1),
            amount: 1_000,
            dueDate: date(2026, 8, 20),
            title: "测试账单",
            card: nil
        )
        context.insert(bill)
        try context.save()
        let coordinator = PaymentRecordCoordinator(
            modelContext: context,
            calendar: calendar,
            now: { today }
        )

        let record = try coordinator.add(
            to: bill,
            amount: 400,
            paidAt: date(2026, 8, 6),
            note: "  第一笔  "
        )
        XCTAssertEqual(bill.paidAmount, 400)
        XCTAssertEqual(PaymentRecordCoordinator.activeTotal(for: bill), 400)
        XCTAssertEqual(bill.payments.map(\.id), [record.id])
        XCTAssertEqual(record.paidAt, date(2026, 8, 6))
        XCTAssertEqual(record.note, "第一笔")
        XCTAssertEqual(record.source, .manual)
        XCTAssertTrue(bill.isEdited, "有还款历史的账期不得再被当成纯净未来账期")

        try coordinator.update(
            record,
            amount: 600,
            paidAt: date(2026, 8, 5),
            note: "修改后"
        )
        XCTAssertEqual(bill.paidAmount, 600)
        XCTAssertEqual(PaymentRecordCoordinator.activeTotal(for: bill), 600)
        XCTAssertEqual(record.amount, 600)
        XCTAssertEqual(record.paidAt, date(2026, 8, 5))
        XCTAssertEqual(record.note, "修改后")

        try coordinator.void(record, at: today)
        XCTAssertEqual(bill.paidAmount, 0)
        XCTAssertEqual(PaymentRecordCoordinator.activeTotal(for: bill), 0)
        XCTAssertEqual(record.voidedAt, today)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PaymentRecord>()), 1, "撤销必须保留历史")
        XCTAssertThrowsError(try coordinator.void(record)) { error in
            XCTAssertEqual(error as? PaymentRecordError, .alreadyVoided)
        }

        context.delete(bill)
        try context.save()
        XCTAssertEqual(
            try context.fetchCount(FetchDescriptor<PaymentRecord>()),
            0,
            "删除账单必须级联删除其还款流水"
        )
    }

    @MainActor
    func testValidationAndSaveFailureLeaveNoPartialPayment() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let today = date(2026, 8, 7)
        let bill = Bill(
            billingMonth: date(2026, 8, 1),
            amount: 500,
            dueDate: date(2026, 8, 20),
            card: nil
        )
        context.insert(bill)
        try context.save()
        let coordinator = PaymentRecordCoordinator(
            modelContext: context,
            calendar: calendar,
            now: { today }
        )

        XCTAssertThrowsError(try coordinator.add(
            to: bill,
            amount: 501,
            paidAt: today
        )) { error in
            XCTAssertEqual(error as? PaymentRecordError, .exceedsRemaining)
        }
        XCTAssertThrowsError(try coordinator.add(
            to: bill,
            amount: 100,
            paidAt: date(2026, 8, 8)
        )) { error in
            XCTAssertEqual(error as? PaymentRecordError, .futurePaymentDate)
        }

        XCTAssertThrowsError(try coordinator.add(
            to: bill,
            amount: 100,
            paidAt: today,
            save: { throw PaymentTestError.saveFailed }
        )) { error in
            XCTAssertEqual(error as? PaymentTestError, .saveFailed)
        }
        XCTAssertEqual(bill.paidAmount, 0)
        XCTAssertFalse(bill.isEdited)
        XCTAssertTrue(bill.payments.isEmpty)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PaymentRecord>()), 0)
    }

    @MainActor
    func testLedgerMismatchBlocksMutationInsteadOfSilentlyRepairing() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let bill = Bill(
            billingMonth: date(2026, 8, 1),
            amount: 500,
            paidAmount: 100,
            dueDate: date(2026, 8, 20),
            card: nil
        )
        context.insert(bill)
        try context.save()
        let coordinator = PaymentRecordCoordinator(
            modelContext: context,
            calendar: calendar,
            now: { self.date(2026, 8, 7) }
        )

        XCTAssertThrowsError(try coordinator.add(
            to: bill,
            amount: 50,
            paidAt: date(2026, 8, 7)
        )) { error in
            XCTAssertEqual(
                error as? PaymentRecordError,
                .ledgerMismatch(expected: 100, actual: 0)
            )
        }
        XCTAssertEqual(bill.paidAmount, 100)
        XCTAssertTrue(bill.payments.isEmpty)
    }

    @MainActor
    func testUpdateAndVoidSaveFailuresRestoreRecordAndBill() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let today = date(2026, 8, 7)
        let bill = Bill(
            billingMonth: date(2026, 8, 1),
            amount: 500,
            dueDate: date(2026, 8, 20),
            card: nil
        )
        context.insert(bill)
        try context.save()
        let coordinator = PaymentRecordCoordinator(
            modelContext: context,
            calendar: calendar,
            now: { today }
        )
        let record = try coordinator.add(
            to: bill,
            amount: 300,
            paidAt: date(2026, 8, 5),
            note: "原备注"
        )

        XCTAssertThrowsError(try coordinator.update(
            record,
            amount: 400,
            paidAt: date(2026, 8, 6),
            note: "不应保留",
            save: { throw PaymentTestError.saveFailed }
        )) { error in
            XCTAssertEqual(error as? PaymentTestError, .saveFailed)
        }
        XCTAssertEqual(record.amount, 300)
        XCTAssertEqual(record.paidAt, date(2026, 8, 5))
        XCTAssertEqual(record.note, "原备注")
        XCTAssertEqual(bill.paidAmount, 300)
        XCTAssertEqual(PaymentRecordCoordinator.activeTotal(for: bill), 300)

        XCTAssertThrowsError(try coordinator.void(
            record,
            save: { throw PaymentTestError.saveFailed }
        )) { error in
            XCTAssertEqual(error as? PaymentTestError, .saveFailed)
        }
        XCTAssertNil(record.voidedAt)
        XCTAssertEqual(bill.paidAmount, 300)
        XCTAssertEqual(PaymentRecordCoordinator.activeTotal(for: bill), 300)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PaymentRecord>()), 1)
    }

    @MainActor
    func testAddAndReconcileProvidesPostSaveReport() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let today = date(2026, 8, 7)
        let bill = Bill(
            billingMonth: date(2026, 8, 1),
            amount: 100,
            dueDate: date(2026, 8, 20),
            card: nil
        )
        context.insert(bill)
        try context.save()
        let center = PaymentNotificationCenter()
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { today }
        )
        let coordinator = PaymentRecordCoordinator(
            modelContext: context,
            calendar: calendar,
            now: { today }
        )

        let result = try await coordinator.addAndReconcile(
            to: bill,
            amount: 100,
            paidAt: today,
            notificationScheduler: scheduler
        )
        XCTAssertEqual(result.record.amount, 100)
        XCTAssertTrue(result.postSaveReport.isSuccessful)
        XCTAssertEqual(bill.paidAmount, 100)
    }

    @MainActor
    func testV3BackupRoundTripPreservesActiveAndVoidedPayments() throws {
        let source = try makeContainer()
        let context = source.mainContext
        let today = date(2026, 8, 7)
        let billID = UUID()
        let bill = Bill(
            id: billID,
            billingMonth: date(2026, 8, 1),
            amount: 1_000,
            dueDate: date(2026, 8, 20),
            title: "备份账单",
            createdAt: date(2026, 8, 8),
            updatedAt: date(2026, 8, 8),
            card: nil
        )
        context.insert(bill)
        try context.save()
        let coordinator = PaymentRecordCoordinator(
            modelContext: context,
            calendar: calendar,
            now: { today }
        )
        let first = try coordinator.add(
            to: bill,
            amount: 300,
            paidAt: date(2026, 8, 5),
            note: "首笔"
        )
        let second = try coordinator.add(
            to: bill,
            amount: 200,
            paidAt: date(2026, 8, 6),
            note: "已撤销"
        )
        try coordinator.void(second, at: today)
        XCTAssertGreaterThan(bill.createdAt, bill.updatedAt, "设备时钟回拨不应让合法备份失效")

        let data = try BillBackupService.exportData(modelContext: context, now: today)
        let document = try BillBackupService.decode(data, systemTimeZone: BeijingTime.zone)
        XCTAssertEqual(document.version, BillBackupService.currentVersion)
        XCTAssertEqual(document.looseBills.first?.payments?.count, 2)

        let target = try makeContainer()
        XCTAssertEqual(try BillBackupService.restore(document, modelContext: target.mainContext), 1)
        let restoredBill = try XCTUnwrap(
            try target.mainContext.fetch(FetchDescriptor<Bill>()).first { $0.id == billID }
        )
        let restoredPayments = try target.mainContext.fetch(FetchDescriptor<PaymentRecord>())
        XCTAssertEqual(restoredPayments.count, 2)
        XCTAssertEqual(restoredBill.paidAmount, 300)
        XCTAssertEqual(restoredBill.createdAt, date(2026, 8, 8))
        XCTAssertEqual(restoredBill.updatedAt, today)
        XCTAssertEqual(PaymentRecordCoordinator.activeTotal(for: restoredBill), 300)
        let restoredFirst = try XCTUnwrap(restoredPayments.first { $0.id == first.id })
        XCTAssertEqual(restoredFirst.paidAt, date(2026, 8, 5))
        XCTAssertEqual(restoredFirst.note, "首笔")
        XCTAssertFalse(restoredFirst.isVoided)
        XCTAssertTrue(restoredPayments.first { $0.id == second.id }?.isVoided == true)
        XCTAssertEqual(try BillBackupService.restore(document, modelContext: target.mainContext), 0)
        XCTAssertEqual(try target.mainContext.fetchCount(FetchDescriptor<PaymentRecord>()), 2)
    }

    @MainActor
    func testLegacyFractionalCentBillCanSettleExactlyAndRoundTripBackup() throws {
        let source = try makeContainer()
        let context = source.mainContext
        let today = date(2026, 8, 7)
        let billID = UUID()
        let amount = Decimal(string: "1.005")!
        let firstPayment = Decimal(string: "1.00")!
        let remainder = Decimal(string: "0.005")!
        let bill = Bill(
            id: billID,
            billingMonth: date(2026, 8, 1),
            amount: amount,
            dueDate: date(2026, 8, 20),
            title: "旧账单",
            card: nil
        )
        context.insert(bill)
        try context.save()
        let coordinator = PaymentRecordCoordinator(
            modelContext: context,
            calendar: calendar,
            now: { today }
        )

        try coordinator.add(to: bill, amount: firstPayment, paidAt: today)
        XCTAssertEqual(BillRules.remaining(amount: bill.amount, paid: bill.paidAmount), remainder)
        try coordinator.add(to: bill, amount: remainder, paidAt: today)
        XCTAssertEqual(bill.paidAmount, amount)
        XCTAssertEqual(PaymentRecordCoordinator.activeTotal(for: bill), amount)
        XCTAssertEqual(BillRules.remaining(amount: bill.amount, paid: bill.paidAmount), 0)

        let document = try BillBackupService.decode(
            BillBackupService.exportData(modelContext: context, now: today)
        )
        let target = try makeContainer()
        XCTAssertEqual(try BillBackupService.restore(document, modelContext: target.mainContext), 1)
        let restored = try XCTUnwrap(
            try target.mainContext.fetch(FetchDescriptor<Bill>()).first { $0.id == billID }
        )
        XCTAssertEqual(restored.amount, amount)
        XCTAssertEqual(restored.paidAmount, amount)
        XCTAssertEqual(PaymentRecordCoordinator.activeTotal(for: restored), amount)
    }

    @MainActor
    func testV2BackupKeepsOccurrenceIdentityAndCreatesMigratedAggregate() throws {
        let planID = UUID()
        let billID = UUID()
        let exportedAt = date(2026, 8, 7)
        let occurrenceKey = "\(planID.uuidString):7"
        let billRecord = BillBackupRecord(
            id: billID,
            billingMonth: date(2026, 7, 1),
            amount: 1_000,
            paidAmount: 250,
            dueDate: date(2026, 7, 20),
            note: nil,
            title: "V2 账单",
            categoryRaw: BillCategory.rent.rawValue,
            amountPending: false,
            isEdited: true,
            isSkipped: false,
            occurrenceIndex: 7,
            scheduledDueDate: date(2026, 7, 20),
            occurrenceKey: occurrenceKey,
            createdAt: exportedAt,
            updatedAt: exportedAt
        )
        let planRecord = PlanBackupRecord(
            id: planID,
            title: "V2 计划",
            kindRaw: BillKind.life.rawValue,
            categoryRaw: BillCategory.rent.rawValue,
            amountModeRaw: AmountMode.fixed.rawValue,
            fixedAmount: 1_000,
            startDate: date(2026, 1, 20),
            recurrenceUnitRaw: RecurrenceUnit.month.rawValue,
            recurrenceInterval: 1,
            reminderOffsetsRaw: "",
            reminderHour: 9,
            reminderMinute: 0,
            isActive: true,
            note: nil,
            bankCardNumber: nil,
            payeeName: nil,
            scheduleEffectiveDate: date(2026, 7, 21),
            scheduleBaseIndex: 8,
            bills: [billRecord]
        )
        let document = BillBackupDocumentModel(
            version: 2,
            exportedAt: exportedAt,
            plans: [planRecord],
            looseBills: []
        )
        let target = try makeContainer()

        XCTAssertEqual(try BillBackupService.restore(document, modelContext: target.mainContext), 2)
        let bill = try XCTUnwrap(try target.mainContext.fetch(FetchDescriptor<Bill>()).first)
        let payment = try XCTUnwrap(try target.mainContext.fetch(FetchDescriptor<PaymentRecord>()).first)
        let plan = try XCTUnwrap(try target.mainContext.fetch(FetchDescriptor<BillPlan>()).first)
        XCTAssertEqual(bill.occurrenceIndex, 7, "v2 不得被误当 v1 重新编号")
        XCTAssertEqual(bill.occurrenceKey, occurrenceKey)
        XCTAssertTrue(plan.reminderOffsets.isEmpty, "关闭提醒的空偏移不得被恢复成默认提醒")
        XCTAssertEqual(bill.paidAmount, 250)
        XCTAssertEqual(payment.amount, 250)
        XCTAssertEqual(payment.source, .migratedAggregate)
        XCTAssertNil(payment.paidAt)
        XCTAssertEqual(payment.bill?.id, billID)
        let coordinator = PaymentRecordCoordinator(modelContext: target.mainContext)
        XCTAssertThrowsError(try coordinator.update(payment, amount: 100, paidAt: exportedAt)) { error in
            XCTAssertEqual(error as? PaymentRecordError, .invalidPaymentDate)
        }
        XCTAssertNil(payment.paidAt)
        XCTAssertEqual(bill.paidAmount, 250)
        try coordinator.update(payment, amount: 200, paidAt: nil)
        XCTAssertEqual(bill.paidAmount, 200)
    }

    @MainActor
    func testV3BackupRejectsLedgerMismatchBeforeWriting() throws {
        let billID = UUID()
        let exportedAt = date(2026, 8, 7)
        let billRecord = BillBackupRecord(
            id: billID,
            billingMonth: date(2026, 8, 1),
            amount: 500,
            paidAmount: 100,
            dueDate: date(2026, 8, 20),
            note: nil,
            title: "损坏备份",
            categoryRaw: BillCategory.custom.rawValue,
            amountPending: false,
            isEdited: true,
            isSkipped: false,
            occurrenceIndex: -1,
            scheduledDueDate: date(2026, 8, 20),
            occurrenceKey: Bill.legacyOccurrenceKey(id: billID),
            createdAt: exportedAt,
            updatedAt: exportedAt,
            payments: [
                PaymentBackupRecord(
                    id: UUID(),
                    amount: 90,
                    paidAt: date(2026, 8, 6),
                    note: nil,
                    sourceRaw: PaymentRecordSource.manual.rawValue,
                    voidedAt: nil,
                    createdAt: exportedAt,
                    updatedAt: exportedAt
                )
            ]
        )
        let document = BillBackupDocumentModel(
            version: 3,
            exportedAt: exportedAt,
            plans: [],
            looseBills: [billRecord]
        )
        let target = try makeContainer()

        XCTAssertThrowsError(
            try BillBackupService.restore(document, modelContext: target.mainContext)
        ) { error in
            guard case BackupError.paymentLedgerMismatch(let rejectedID) = error else {
                return XCTFail("应拒绝流水合计不匹配的 v3 备份，实际错误：\(error)")
            }
            XCTAssertEqual(rejectedID, billID)
        }
        XCTAssertEqual(try target.mainContext.fetchCount(FetchDescriptor<Bill>()), 0)
        XCTAssertEqual(try target.mainContext.fetchCount(FetchDescriptor<PaymentRecord>()), 0)
    }

    @MainActor
    func testBackupRejectsOversizedPayloadAndRecordFlood() throws {
        XCTAssertThrowsError(
            try BillBackupService.decode(Data(count: BillBackupService.maximumImportBytes + 1))
        ) { error in
            guard case BackupError.backupTooLarge = error else {
                return XCTFail("超大文件应在 JSON 解析前拒绝，实际错误：\(error)")
            }
        }

        let repeatedPlan = validPlanRecord(id: UUID(), bills: [])
        let document = BillBackupDocumentModel(
            version: 3,
            exportedAt: date(2026, 8, 7),
            plans: Array(
                repeating: repeatedPlan,
                count: BillBackupService.maximumPlanCount + 1
            ),
            looseBills: []
        )
        let target = try makeContainer()
        XCTAssertThrowsError(try BillBackupService.restore(document, modelContext: target.mainContext)) {
            error in
            guard case BackupError.tooManyRecords = error else {
                return XCTFail("记录洪泛应先拒绝，实际错误：\(error)")
            }
        }
        XCTAssertEqual(try target.mainContext.fetchCount(FetchDescriptor<BillPlan>()), 0)
    }

    @MainActor
    func testImportReaderAcceptsExactLimitAndRejectsOneExtraByte() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let exact = directory.appendingPathComponent("exact.json")
        try Data(count: BillBackupService.maximumImportBytes).write(to: exact)
        XCTAssertEqual(
            try BillBackupService.readImportData(from: exact).count,
            BillBackupService.maximumImportBytes
        )

        let oversized = directory.appendingPathComponent("oversized.json")
        try Data(count: BillBackupService.maximumImportBytes + 1).write(to: oversized)
        XCTAssertThrowsError(try BillBackupService.readImportData(from: oversized)) { error in
            guard case BackupError.backupTooLarge = error else {
                return XCTFail("应返回 backupTooLarge，实际为 \(error)")
            }
        }
    }

    @MainActor
    func testBackupRejectsSinglePlanExceedingDerivedOccurrenceLimitBeforeWriting() throws {
        var plan = validPlanRecord(id: UUID(), bills: [])
        plan.startDate = date(2021, 1, 1)
        plan.scheduleEffectiveDate = plan.startDate
        plan.recurrenceUnitRaw = RecurrenceUnit.day.rawValue
        plan.recurrenceInterval = 1
        plan.isActive = true

        try assertRestoreRejectedWithoutWrites(BillBackupDocumentModel(
            version: 3,
            exportedAt: date(2026, 8, 7),
            plans: [plan],
            looseBills: []
        ))
    }

    @MainActor
    func testBackupRejectsAggregateDerivedOccurrenceLimitBeforeWriting() throws {
        let plans = (0..<3).map { _ in
            var plan = validPlanRecord(id: UUID(), bills: [])
            plan.startDate = date(2022, 1, 1)
            plan.scheduleEffectiveDate = plan.startDate
            plan.recurrenceUnitRaw = RecurrenceUnit.day.rawValue
            plan.recurrenceInterval = 1
            plan.isActive = true
            return plan
        }

        try assertRestoreRejectedWithoutWrites(BillBackupDocumentModel(
            version: 3,
            exportedAt: date(2026, 8, 7),
            plans: plans,
            looseBills: []
        ))
    }

    @MainActor
    func testBackupAllowsInactiveV1PlanWithoutGeneratingOccurrences() throws {
        var plan = validPlanRecord(id: UUID(), bills: [])
        plan.startDate = date(1900, 1, 1)
        plan.scheduleEffectiveDate = nil
        plan.scheduleBaseIndex = nil
        plan.recurrenceUnitRaw = RecurrenceUnit.day.rawValue
        plan.recurrenceInterval = 1
        plan.isActive = false

        let target = try makeContainer()
        XCTAssertEqual(try BillBackupService.restore(BillBackupDocumentModel(
            version: 1,
            exportedAt: date(2026, 8, 7),
            plans: [plan],
            looseBills: []
        ), modelContext: target.mainContext), 1)
        let restored = try XCTUnwrap(
            try target.mainContext.fetch(FetchDescriptor<BillPlan>()).first
        )
        XCTAssertFalse(restored.isActive)
        XCTAssertEqual(try target.mainContext.fetchCount(FetchDescriptor<Bill>()), 0)
    }

    @MainActor
    func testBackupDoesNotRejectIgnoredScheduleForExistingPlanID() throws {
        let target = try makeContainer()
        let context = target.mainContext
        let planID = UUID()
        let localPlan = BillPlan(
            id: planID,
            title: "本地计划",
            kind: .life,
            category: .rent,
            amountMode: .fixed,
            fixedAmount: 500,
            startDate: date(2026, 8, 20),
            recurrenceUnit: .month,
            recurrenceInterval: 1
        )
        context.insert(localPlan)
        try context.save()

        var ignored = validPlanRecord(id: planID, bills: [])
        ignored.startDate = date(1900, 1, 1)
        ignored.scheduleEffectiveDate = ignored.startDate
        ignored.recurrenceUnitRaw = RecurrenceUnit.day.rawValue
        ignored.recurrenceInterval = 1

        XCTAssertEqual(try BillBackupService.restore(
            BillBackupDocumentModel(
                version: 3,
                exportedAt: date(2026, 8, 7),
                plans: [ignored],
                looseBills: []
            ),
            modelContext: context
        ), 0)
        XCTAssertEqual(localPlan.title, "本地计划")
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Bill>()), 0)
    }

    @MainActor
    func testBackupRejectsDuplicateIDsAndOccurrenceKeysBeforeWriting() throws {
        let duplicateBill = validV3Bill()
        try assertRestoreRejectedWithoutWrites(BillBackupDocumentModel(
            version: 3,
            exportedAt: date(2026, 8, 7),
            plans: [],
            looseBills: [duplicateBill, duplicateBill]
        ))

        let planID = UUID()
        let first = validV3Bill(planID: planID, occurrenceIndex: 0)
        let second = validV3Bill(planID: planID, occurrenceIndex: 0)
        try assertRestoreRejectedWithoutWrites(BillBackupDocumentModel(
            version: 3,
            exportedAt: date(2026, 8, 7),
            plans: [validPlanRecord(id: planID, bills: [first, second])],
            looseBills: []
        ))

        let paymentID = UUID()
        try assertRestoreRejectedWithoutWrites(BillBackupDocumentModel(
            version: 3,
            exportedAt: date(2026, 8, 7),
            plans: [],
            looseBills: [
                validV3Bill(paymentID: paymentID),
                validV3Bill(paymentID: paymentID)
            ]
        ))
    }

    @MainActor
    func testBackupRejectsMalformedPlanFieldsBeforeWriting() throws {
        let mutations: [(String, (inout PlanBackupRecord) -> Void)] = [
            ("空标题", { $0.title = "   " }),
            ("超长标题", {
                $0.title = String(repeating: "账", count: BillInputRules.maximumNoteLength + 1)
            }),
            ("该分类没有姓名栏", {
                $0.categoryRaw = BillCategory.phone.rawValue
                $0.payeeName = "张三"
            }),
            ("未知枚举", { $0.recurrenceUnitRaw = "quarter" }),
            ("负金额", { $0.fixedAmount = -1 }),
            ("非法周期", { $0.recurrenceInterval = 0 }),
            ("非法提醒时间", { $0.reminderHour = 24 }),
            ("非法提醒偏移", { $0.reminderOffsetsRaw = "3,,0" }),
            ("非法账单日", { $0.statementDay = 32 }),
            ("完整敏感卡号", { $0.bankCardNumber = "6222021234567890" }),
            ("V2+ 缺计划账期边界", { $0.scheduleEffectiveDate = nil })
        ]

        for (name, mutate) in mutations {
            let planID = UUID()
            var plan = validPlanRecord(
                id: planID,
                bills: [validV3Bill(planID: planID, occurrenceIndex: 0)]
            )
            mutate(&plan)
            let document = BillBackupDocumentModel(
                version: 3,
                exportedAt: date(2026, 8, 7),
                plans: [plan],
                looseBills: []
            )
            try assertRestoreRejectedWithoutWrites(document, message: name)
        }
    }

    @MainActor
    func testBackupRejectsMalformedBillAndV2IdentityBeforeWriting() throws {
        let mutations: [(String, (inout BillBackupRecord) -> Void)] = [
            ("未知分类", { $0.categoryRaw = "unknown" }),
            ("非有限金额", { $0.amount = .nan }),
            ("已还超额", { $0.paidAmount = $0.amount + 1 }),
            ("待补金额却已有金额", { $0.amountPending = true }),
            ("异常日期", { $0.dueDate = Date(timeIntervalSince1970: 20_000_000_000) }),
            ("空账单标题", { $0.title = "\n" }),
            ("超长备注", { $0.note = String(repeating: "x", count: 1_001) }),
            ("松散账单 index 非 -1", { $0.occurrenceIndex = 0 }),
            ("松散账单 key 不匹配 id", { $0.occurrenceKey = "legacy:\(UUID().uuidString)" })
        ]

        for (name, mutate) in mutations {
            var bill = validV3Bill()
            mutate(&bill)
            try assertRestoreRejectedWithoutWrites(BillBackupDocumentModel(
                version: 3,
                exportedAt: date(2026, 8, 7),
                plans: [],
                looseBills: [bill]
            ), message: name)
        }

        var v2Bill = validV3Bill()
        v2Bill.payments = nil
        v2Bill.occurrenceKey = nil
        try assertRestoreRejectedWithoutWrites(BillBackupDocumentModel(
            version: 2,
            exportedAt: date(2026, 8, 7),
            plans: [],
            looseBills: [v2Bill]
        ), message: "v2 缺 occurrenceKey")
    }

    @MainActor
    func testBackupRejectsMalformedPaymentRecordsBeforeWriting() throws {
        let mutations: [(String, (inout PaymentBackupRecord) -> Void)] = [
            ("未知来源", { $0.sourceRaw = "bankSync" }),
            ("手工流水缺日期", { $0.paidAt = nil }),
            ("迁移流水伪造日期", {
                $0.sourceRaw = PaymentRecordSource.migratedAggregate.rawValue
            }),
            ("非正金额", { $0.amount = 0 }),
            ("非有限金额", { $0.amount = .nan }),
            ("异常创建日期", { $0.createdAt = Date(timeIntervalSince1970: 20_000_000_000) }),
            ("异常撤销日期", { $0.voidedAt = Date(timeIntervalSince1970: -10_000_000_000) }),
            ("超长备注", {
                $0.note = String(
                    repeating: "x",
                    count: SensitiveReferenceFormatter.noteMaxLength + 1
                )
            })
        ]

        for (name, mutate) in mutations {
            var bill = validV3Bill()
            var payment = try XCTUnwrap(bill.payments?.first)
            mutate(&payment)
            bill.payments = [payment]
            try assertRestoreRejectedWithoutWrites(BillBackupDocumentModel(
                version: 3,
                exportedAt: date(2026, 8, 7),
                plans: [],
                looseBills: [bill]
            ), message: name)
        }
    }

    @MainActor
    func testInvalidTailAndExistingPaymentCollisionLeaveContextUntouched() throws {
        let target = try makeContainer()
        let context = target.mainContext
        let existingBill = Bill(
            billingMonth: date(2026, 7, 1),
            amount: 200,
            paidAmount: 100,
            dueDate: date(2026, 7, 20),
            card: nil
        )
        let existingPaymentID = UUID()
        let existingPayment = PaymentRecord(
            id: existingPaymentID,
            amount: 100,
            paidAt: date(2026, 7, 19),
            createdAt: date(2026, 7, 19),
            updatedAt: date(2026, 7, 19),
            bill: existingBill
        )
        context.insert(existingBill)
        context.insert(existingPayment)
        try context.save()

        let planID = UUID()
        var invalidTail = validV3Bill()
        invalidTail.categoryRaw = "invalid"
        let validPrefix = validPlanRecord(
            id: planID,
            bills: [validV3Bill(planID: planID, occurrenceIndex: 0)]
        )
        XCTAssertThrowsError(try BillBackupService.restore(
            BillBackupDocumentModel(
                version: 3,
                exportedAt: date(2026, 8, 7),
                plans: [validPrefix],
                looseBills: [invalidTail]
            ),
            modelContext: context
        ))
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<BillPlan>()), 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Bill>()), 1)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PaymentRecord>()), 1)

        XCTAssertThrowsError(try BillBackupService.restore(
            BillBackupDocumentModel(
                version: 3,
                exportedAt: date(2026, 8, 7),
                plans: [],
                looseBills: [validV3Bill(paymentID: existingPaymentID)]
            ),
            modelContext: context
        ))
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Bill>()), 1)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PaymentRecord>()), 1)
    }

    private func validPlanRecord(id: UUID, bills: [BillBackupRecord]) -> PlanBackupRecord {
        PlanBackupRecord(
            id: id,
            title: "信用卡",
            kindRaw: BillKind.creditCard.rawValue,
            categoryRaw: BillCategory.creditCard.rawValue,
            amountModeRaw: AmountMode.fixed.rawValue,
            fixedAmount: 500,
            startDate: date(2026, 8, 20),
            recurrenceUnitRaw: RecurrenceUnit.month.rawValue,
            recurrenceInterval: 1,
            reminderOffsetsRaw: "3,0",
            reminderHour: 9,
            reminderMinute: 0,
            isActive: true,
            note: "正常备注",
            bankCardNumber: "1234",
            payeeName: "张三",
            scheduleEffectiveDate: date(2026, 8, 20),
            scheduleBaseIndex: 0,
            bills: bills
        )
    }

    private func validV3Bill(
        id: UUID = UUID(),
        planID: UUID? = nil,
        occurrenceIndex: Int = -1,
        paymentID: UUID = UUID()
    ) -> BillBackupRecord {
        let timestamp = date(2026, 8, 7)
        return BillBackupRecord(
            id: id,
            billingMonth: date(2026, 8, 1),
            amount: 500,
            paidAmount: 100,
            dueDate: date(2026, 8, 20),
            note: "正常备注",
            title: "测试账单",
            categoryRaw: BillCategory.creditCard.rawValue,
            amountPending: false,
            isEdited: true,
            isSkipped: false,
            occurrenceIndex: occurrenceIndex,
            scheduledDueDate: date(2026, 8, 20),
            occurrenceKey: planID.map {
                Bill.occurrenceKey(planID: $0, index: occurrenceIndex)
            } ?? Bill.legacyOccurrenceKey(id: id),
            createdAt: timestamp,
            updatedAt: timestamp,
            payments: [
                PaymentBackupRecord(
                    id: paymentID,
                    amount: 100,
                    paidAt: date(2026, 8, 6),
                    note: "首笔",
                    sourceRaw: PaymentRecordSource.manual.rawValue,
                    voidedAt: nil,
                    createdAt: timestamp,
                    updatedAt: timestamp
                )
            ]
        )
    }

    @MainActor
    private func assertRestoreRejectedWithoutWrites(
        _ document: BillBackupDocumentModel,
        message: String = "",
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let target = try makeContainer()
        XCTAssertThrowsError(
            try BillBackupService.restore(document, modelContext: target.mainContext),
            message,
            file: file,
            line: line
        )
        XCTAssertEqual(
            try target.mainContext.fetchCount(FetchDescriptor<BillPlan>()),
            0,
            message,
            file: file,
            line: line
        )
        XCTAssertEqual(
            try target.mainContext.fetchCount(FetchDescriptor<Bill>()),
            0,
            message,
            file: file,
            line: line
        )
        XCTAssertEqual(
            try target.mainContext.fetchCount(FetchDescriptor<PaymentRecord>()),
            0,
            message,
            file: file,
            line: line
        )
    }

    @MainActor
    func testExportNamesTheBillWhoseLegacyNoteIsTooLong() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let due = Date(timeIntervalSince1970: 1_780_000_000)
        context.insert(Bill(
            billingMonth: due, amount: 10, dueDate: due,
            note: String(repeating: "长", count: BillInputRules.maximumNoteLength + 1),
            title: "老版本房租", category: .rent, card: nil
        ))
        try context.save()
        XCTAssertThrowsError(try BillBackupService.exportData(modelContext: context, now: due)) { error in
            guard case let .exportNoteTooLong(name, _) = error as? BackupError else {
                return XCTFail("应指出具体账单，实际 \(error)")
            }
            XCTAssertEqual(name, "老版本房租")
            XCTAssertTrue((error as? BackupError)?.errorDescription?.contains("老版本房租") == true)
        }
    }

    @MainActor
    func testQuickActionsMarkPaidFillAndUndo() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let scheduler = NotificationScheduler(center: PaymentNotificationCenter())
        let actions = BillQuickActions(modelContext: context, notificationScheduler: scheduler)
        let due = Date().addingTimeInterval(86_400 * 3)

        // 已有金额：一键还清，撤销后恢复未还。
        let bill = Bill(billingMonth: due, amount: 3_200, dueDate: due, title: "招行", card: nil)
        context.insert(bill)
        try context.save()
        try PaymentRecordCoordinator(modelContext: context).add(to: bill, amount: 1_000, paidAt: Date())
        let paid = try await actions.markFullyPaid(bill)
        XCTAssertTrue(paid.isCurrentFullPayment)
        XCTAssertEqual(bill.paidAmount, 3_200)
        XCTAssertFalse(bill.isOpen)
        let token = try XCTUnwrap(paid.undo)
        XCTAssertEqual(BillQuickActions.UndoToken(encoded: token.encoded), token)
        _ = try await actions.undo(token)
        XCTAssertEqual(bill.paidAmount, 1_000)
        do {
            _ = try await actions.undo(token)
            XCTFail("同一笔撤销不能做两次")
        } catch {}

        // 金额未填：一步填金额并还清；撤销只撤还款，金额保留。
        let pending = Bill(billingMonth: due, amount: 0, dueDate: due, title: "工行", amountPending: true, card: nil)
        context.insert(pending)
        try context.save()
        do {
            _ = try await actions.markFullyPaid(pending)
            XCTFail("金额未填时不能直接记已还清")
        } catch {}
        // 不合法的最低还款：整笔不写，金额不能半成功落盘。
        do {
            _ = try await actions.fillAmountAndMarkPaid(pending, amount: 888, minimumPayment: 999)
            XCTFail("最低还款大于本期金额应被拒")
        } catch {}
        XCTAssertTrue(pending.amountPending)
        XCTAssertEqual(pending.payments.count, 0)
        let filled = try await actions.fillAmountAndMarkPaid(pending, amount: 888, minimumPayment: 100)
        XCTAssertEqual(pending.amount, 888)
        XCTAssertFalse(pending.amountPending)
        XCTAssertEqual(pending.minimumPayment, 100, "最低还款随同一次保存写入")
        XCTAssertEqual(pending.paidAmount, 888)
        XCTAssertEqual(pending.payments.count, 1)
        _ = try await actions.undo(try XCTUnwrap(filled.undo))
        XCTAssertEqual(pending.amount, 888)
        XCTAssertEqual(pending.paidAmount, 0)

        // 到期事项：已办 / 撤销。
        let item = Bill(billingMonth: due, amount: 0, dueDate: due, title: "信用卡年费", category: .reminder, card: nil)
        context.insert(item)
        try context.save()
        XCTAssertTrue(item.isOpen)
        let done = try await actions.markDone(item)
        XCTAssertNotNil(item.completedAt)
        XCTAssertFalse(item.isOpen)
        _ = try await actions.undo(try XCTUnwrap(done.undo))
        XCTAssertNil(item.completedAt)
        XCTAssertTrue(item.isOpen)
    }

    func testNotificationAmountInputNormalization() {
        XCTAssertEqual(NotificationQuickActionPerformer.normalizedAmountText(" ¥3,200.50元 "), "3200.50")
        XCTAssertEqual(NotificationQuickActionPerformer.normalizedAmountText("１２３．４"), "123.4")
        XCTAssertEqual(NotificationQuickActionPerformer.normalizedAmountText("1,234"), "1234")
        XCTAssertEqual(NotificationQuickActionPerformer.normalizedAmountText("12,50"), "12,50", "逗号小数点留给本地解析")
        XCTAssertEqual(NotificationQuickActionPerformer.normalizedAmountText(" ￥ １，２３０．５０ 元 "), "1230.50")
        let german = Locale(identifier: "de_DE")
        XCTAssertEqual(BillInputRules.decimal(
            from: NotificationQuickActionPerformer.normalizedAmountText("￥12,50元"), locale: german
        ), Decimal(string: "12.50"))
        for raw in ["10元5", "１０￥５", "3¥200", "¥¥100", "100元元", "1,23元4"] {
            let normalized = NotificationQuickActionPerformer.normalizedAmountText(raw)
            XCTAssertNil(BillInputRules.decimal(from: normalized), raw)
            XCTAssertNil(BillInputRules.decimal(from: normalized, locale: german), raw)
        }
    }

    @MainActor
    func testNotificationRequiresCurrentBillRevisionAndMatchingAction() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let actions = BillQuickActions(modelContext: context, notificationScheduler: NotificationScheduler(center: PaymentNotificationCenter()))
        let due = Date().addingTimeInterval(3 * 86_400)
        let bill = Bill(billingMonth: due, amount: 100, dueDate: due, title: "私密名称", card: nil)
        let pending = Bill(billingMonth: due, amount: 0, dueDate: due, amountPending: true, card: nil)
        let item = Bill(billingMonth: due, amount: 0, dueDate: due, category: .reminder, card: nil)
        context.insert(bill)
        context.insert(pending)
        context.insert(item)
        try context.save()
        let stale = NotificationQuickActionPerformer.revision(for: bill.updatedAt)
        try BillEditTransaction.perform(bill: bill, modelContext: context) {
            bill.amount = 250
            bill.updatedAt = bill.updatedAt.addingTimeInterval(1)
        }
        let current = NotificationQuickActionPerformer.revision(for: bill.updatedAt)
        let rejected: [NotificationScheduler.QuickAction] = [
            .markPaid(billID: bill.id, revision: nil),
            .markPaid(billID: bill.id, revision: stale),
            .markDone(billID: bill.id, revision: current),
            .markDone(billID: item.id, revision: nil),
            .fillAmount(billID: pending.id, text: "250", revision: nil),
            .fillAmount(billID: pending.id, text: "10元5", revision: NotificationQuickActionPerformer.revision(for: pending.updatedAt))
        ]
        for action in rejected {
            let result = await NotificationQuickActionPerformer.perform(action, actions: actions)
            XCTAssertEqual(result.title, "未能处理")
            XCTAssertNil(result.undoToken)
            XCTAssertFalse(result.privateBody.contains("私密名称"))
        }
        XCTAssertEqual(bill.paidAmount, 0)
        XCTAssertTrue(bill.payments.isEmpty)
        XCTAssertTrue(pending.amountPending)
        XCTAssertNil(item.completedAt)
        let paid = await NotificationQuickActionPerformer.perform(.markPaid(billID: bill.id, revision: current), actions: actions)
        XCTAssertNotNil(paid.undoToken)
        XCTAssertEqual(bill.paidAmount, 250)
    }

    @MainActor
    func testPaymentUndoCannotVoidEditMadeDuringReconciliation() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let center = PaymentNotificationCenter()
        let now = Date()
        let actions = BillQuickActions(modelContext: context, notificationScheduler: NotificationScheduler(center: center), now: { now })
        let bill = Bill(billingMonth: now, amount: 0, dueDate: now, amountPending: true, card: nil)
        context.insert(bill)
        try context.save()
        center.onPendingRead = {
            do {
                let record = try XCTUnwrap(bill.payments.first)
                try PaymentRecordCoordinator(modelContext: context, now: { now })
                    .update(record, amount: 60, paidAt: now, note: "已修改")
            } catch { XCTFail("编辑流水失败") }
        }
        let paid = try await actions.fillAmountAndMarkPaid(bill, amount: 100)
        XCTAssertEqual(paid.message, "记录已变更，请核对")
        XCTAssertFalse(paid.isCurrentFullPayment)
        XCTAssertNil(paid.undo)
        let record = try XCTUnwrap(bill.payments.first)
        let token = BillQuickActions.UndoToken.payment(
            billID: bill.id, paymentID: record.id,
            revision: NotificationQuickActionPerformer.revision(for: record.createdAt)
        )
        XCTAssertEqual(record.amount, 60)
        XCTAssertNotEqual(record.createdAt, record.updatedAt)
        XCTAssertNil(BillQuickActions.UndoToken(encoded: "payment:\(record.id.uuidString)"))
        XCTAssertNil(BillQuickActions.UndoToken(encoded: "filled:\(bill.id.uuidString):\(record.id.uuidString)"))
        let result = await NotificationQuickActionPerformer.perform(.undo(token: token.encoded), actions: actions)
        XCTAssertEqual(result.title, "未能处理")
        XCTAssertFalse(record.isVoided)
        XCTAssertEqual(bill.paidAmount, 60)
        XCTAssertEqual(PaymentRecordCoordinator.activeTotal(for: bill), 60)
    }

    @MainActor
    func testNotificationDoesNotReportPaidAfterBillChangesOrDisappearsDuringReconciliation() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let center = PaymentNotificationCenter()
        let actions = BillQuickActions(modelContext: context, notificationScheduler: NotificationScheduler(center: center))
        let due = Date().addingTimeInterval(3 * 86_400)
        for delete in [false, true] {
            let bill = Bill(billingMonth: due, amount: 100, dueDate: due, title: "私密名称", card: nil)
            context.insert(bill)
            try context.save()
            center.onPendingRead = {
                if delete {
                    context.delete(bill)
                } else {
                    bill.amount = 150
                    bill.updatedAt = bill.updatedAt.addingTimeInterval(1)
                }
                do { try context.save() } catch { XCTFail("修改账单失败") }
            }
            let result = await NotificationQuickActionPerformer.perform(.markPaid(
                billID: bill.id, revision: NotificationQuickActionPerformer.revision(for: bill.updatedAt)
            ), actions: actions)
            XCTAssertEqual(result.title, "记录已变更，请核对")
            XCTAssertFalse(result.body.contains("已还清"))
            XCTAssertFalse(result.privateBody.contains("私密名称"))
            XCTAssertNil(result.undoToken)
        }
    }

    @MainActor
    func testNotificationUndoWarnsWhenAuthorizationPreventsReminderRestore() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let center = PaymentNotificationCenter()
        let actions = BillQuickActions(modelContext: context, notificationScheduler: NotificationScheduler(center: center))
        let due = Date().addingTimeInterval(3 * 86_400)
        let bill = Bill(billingMonth: due, amount: 100, dueDate: due, title: "私密名称", card: nil)
        context.insert(bill)
        try context.save()
        let paid = try await actions.markFullyPaid(bill)
        let token = try XCTUnwrap(paid.undo)
        center.authorization = .denied
        let result = await NotificationQuickActionPerformer.perform(.undo(token: token.encoded), actions: actions)
        XCTAssertTrue(result.body.contains("已撤销"))
        XCTAssertTrue(result.body.contains("通知权限未开启"))
        XCTAssertTrue(result.privateBody.contains("提醒未更新"))
        XCTAssertFalse(result.privateBody.contains("私密名称"))
        XCTAssertEqual(bill.paidAmount, 0)
    }

    @MainActor
    func testNotificationRevisionsSurviveDiskReloadAndReportFailedReminderAfterUndo() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("payment.store")
        func openStore() throws -> ModelContainer {
            try ModelContainer(for: Schema(versionedSchema: AppSchemaV6.self), configurations: [ModelConfiguration(url: url)])
        }
        let center = PaymentNotificationCenter()
        center.failAdds = true
        let scheduler = NotificationScheduler(center: center)
        let due = Date().addingTimeInterval(3 * 86_400)
        let billID = UUID()
        let revision: String
        do {
            let container = try openStore()
            let bill = Bill(id: billID, billingMonth: due, amount: 0, dueDate: due, title: "私密名称", amountPending: true, card: nil)
            container.mainContext.insert(bill)
            try container.mainContext.save()
            let actions = BillQuickActions(modelContext: container.mainContext, notificationScheduler: scheduler)
            let filled = await NotificationQuickActionPerformer.perform(.fillAmount(
                billID: billID, text: "￥１，２３０．５０元", revision: NotificationQuickActionPerformer.revision(for: bill.updatedAt)
            ), actions: actions)
            XCTAssertEqual(bill.amount, Decimal(string: "1230.50"))
            XCTAssertTrue(filled.body.contains("提醒未能安排"))
            XCTAssertTrue(filled.privateBody.contains("提醒未能安排"))
            XCTAssertFalse(filled.privateBody.contains("私密名称"))
            revision = NotificationQuickActionPerformer.revision(for: bill.updatedAt)
        }
        let undo: String
        do {
            let container = try openStore()
            let actions = BillQuickActions(modelContext: container.mainContext, notificationScheduler: scheduler)
            let paid = await NotificationQuickActionPerformer.perform(.markPaid(billID: billID, revision: revision), actions: actions)
            undo = try XCTUnwrap(paid.undoToken)
        }
        let reopened = try openStore()
        let actions = BillQuickActions(modelContext: reopened.mainContext, notificationScheduler: scheduler)
        let result = await NotificationQuickActionPerformer.perform(.undo(token: undo), actions: actions)
        XCTAssertTrue(result.body.contains("已撤销"))
        XCTAssertTrue(result.privateBody.contains("提醒未能安排"))
        XCTAssertFalse(result.privateBody.contains("私密名称"))
        let stored = try XCTUnwrap(actions.bill(id: billID))
        XCTAssertEqual(stored.paidAmount, 0)
        XCTAssertEqual(stored.payments.first?.isVoided, true)
    }

    @MainActor
    func testStaleFillNotificationCannotOverwriteFilledAmountAndOldDoneUndoIsRejected() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let actions = BillQuickActions(modelContext: context, notificationScheduler: NotificationScheduler(center: PaymentNotificationCenter()))
        let due = Date().addingTimeInterval(86_400 * 3)
        let bill = Bill(billingMonth: due, amount: 3_000, dueDate: due, title: "招行", card: nil)
        context.insert(bill)
        try context.save()
        do {
            _ = try await actions.fillAmount(bill, amount: 300)
            XCTFail("金额已填时旧的催填通知不能改金额")
        } catch {
            XCTAssertEqual(error as? BillQuickActions.QuickActionError, .amountAlreadyFilled)
        }
        XCTAssertEqual(bill.amount, 3_000)

        let item = Bill(billingMonth: due, amount: 0, dueDate: due, title: "年检", category: .reminder, card: nil)
        context.insert(item)
        try context.save()
        let first = try await actions.markDone(item)
        _ = try await actions.undo(try XCTUnwrap(first.undo))
        let second = try await actions.markDone(item)
        do {
            _ = try await actions.undo(try XCTUnwrap(first.undo))
            XCTFail("旧通知上的撤销不能撤掉新的「已办」")
        } catch {}
        XCTAssertNotNil(item.completedAt)
        _ = second
    }

    @MainActor
    private func makeContainer() throws -> ModelContainer {
        try ModelContainer(
            for: Schema(versionedSchema: AppSchemaV6.self),
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
        )
    }

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }
}

private enum PaymentTestError: Error, Equatable {
    case saveFailed
}

@MainActor
private final class PaymentNotificationCenter: NotificationCenterClient {
    private(set) var pending: [UNNotificationRequest] = []
    var authorization: UNAuthorizationStatus = .authorized
    var failAdds = false
    var onPendingRead: (() -> Void)?

    func authorizationStatus() async -> UNAuthorizationStatus { authorization }
    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool { true }
    func add(_ request: UNNotificationRequest) async throws {
        if failAdds { throw PaymentTestError.saveFailed }
        pending.removeAll { $0.identifier == request.identifier }
        pending.append(request)
    }
    func pendingRequests() async -> [UNNotificationRequest] {
        let callback = onPendingRead
        onPendingRead = nil
        callback?()
        return pending
    }
    func removePending(ids: [String]) { pending.removeAll { ids.contains($0.identifier) } }
    func removeDelivered(ids: [String]) {}
    func removeAllPending() { pending.removeAll() }
    func removeAllDelivered() {}
}

extension PaymentRecordTests {
    @MainActor
    func testEditingActivePaymentRepairsOnlyItsConflictingSkipAfterSuccessfulSave() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let today = Calendar.current.startOfDay(for: Date())
        let bill = Bill(billingMonth: today, amount: 100, dueDate: today, title: "房租", card: nil)
        let other = Bill(billingMonth: today, amount: 200, dueDate: today, title: "车贷", card: nil)
        context.insert(bill)
        context.insert(other)
        try context.save()
        let center = PaymentNotificationCenter()
        let scheduler = NotificationScheduler(center: center, now: { today })
        let coordinator = PaymentRecordCoordinator(modelContext: context, now: { today })
        let record = try coordinator.add(to: bill, amount: 100, paidAt: today)
        let voided = try coordinator.add(to: other, amount: 200, paidAt: today)
        try coordinator.void(voided)
        try await BillOccurrenceSkipping.skip(other, modelContext: context, notificationScheduler: scheduler)
        bill.isSkipped = true
        try context.save()

        XCTAssertThrowsError(try coordinator.update(record, amount: 40, paidAt: today, save: {
            XCTAssertFalse(bill.isSkipped)
            XCTAssertEqual(bill.paidAmount, 40)
            throw PaymentTestError.saveFailed
        })) { error in
            XCTAssertEqual(error as? PaymentTestError, .saveFailed)
        }
        XCTAssertTrue(bill.isSkipped)
        XCTAssertEqual(bill.paidAmount, 100)
        XCTAssertEqual(record.amount, 100)

        _ = try await coordinator.updateAndReconcile(record, amount: 40, paidAt: today, notificationScheduler: scheduler)
        XCTAssertFalse(bill.isSkipped)
        XCTAssertTrue(bill.isOpen)
        XCTAssertEqual(bill.paidAmount, 40)
        XCTAssertTrue(center.pending.contains { $0.identifier == NotificationScheduler.identifier(for: bill.id, suffix: "day.0") })
        XCTAssertTrue(other.isSkipped)
        XCTAssertFalse(other.isOpen)
        XCTAssertTrue(voided.isVoided)
        XCTAssertFalse(center.pending.contains { NotificationScheduler.billID(fromIdentifier: $0.identifier) == other.id })
    }

    @MainActor
    func testVoidingLastPaymentFromSkippedV5BillRestoresRemindersAndRollsBackOnFailure() async throws {
        let source = try makeContainer()
        let today = Calendar.current.startOfDay(for: Date())
        let bill = Bill(billingMonth: today, amount: 100, dueDate: today, title: "房租", card: nil)
        source.mainContext.insert(bill)
        try source.mainContext.save()
        try PaymentRecordCoordinator(modelContext: source.mainContext).add(to: bill, amount: 100, paidAt: today)
        let data = try BillBackupService.exportData(modelContext: source.mainContext, now: today)
        var document = try BillBackupService.decode(data, systemTimeZone: BeijingTime.zone)
        var legacy = try XCTUnwrap(document.looseBills.first)
        legacy.isSkipped = true
        document.version = 5
        document.looseBills = [legacy]
        let target = try makeContainer()
        let context = target.mainContext
        XCTAssertEqual(try BillBackupService.restore(document, modelContext: context), 1)
        let restored = try XCTUnwrap(try context.fetch(FetchDescriptor<Bill>()).first)
        let record = try XCTUnwrap(restored.payments.first)
        let coordinator = PaymentRecordCoordinator(modelContext: context, now: { today })
        XCTAssertTrue(restored.isSkipped)
        XCTAssertThrowsError(try coordinator.void(record, save: {
            XCTAssertFalse(restored.isSkipped)
            XCTAssertEqual(restored.paidAmount, 0)
            throw PaymentTestError.saveFailed
        })) { error in
            XCTAssertEqual(error as? PaymentTestError, .saveFailed)
        }
        XCTAssertTrue(restored.isSkipped)
        XCTAssertFalse(record.isVoided)
        XCTAssertEqual(restored.paidAmount, 100)

        let center = PaymentNotificationCenter()
        let scheduler = NotificationScheduler(center: center, now: { today })
        _ = try await coordinator.voidAndReconcile(record, notificationScheduler: scheduler)
        let identifier = NotificationScheduler.identifier(for: restored.id, suffix: "day.0")
        XCTAssertEqual(center.pending.filter { $0.identifier == identifier }.count, 1)
        let fresh = ModelContext(target)
        let reopened = try XCTUnwrap(try fresh.fetch(FetchDescriptor<Bill>()).first)
        XCTAssertFalse(reopened.isSkipped)
        XCTAssertTrue(reopened.isOpen)
        XCTAssertEqual(reopened.paidAmount, 0)
        XCTAssertEqual(reopened.payments.first?.isVoided, true)
    }

    @MainActor
    func testSkipAfterNotificationPaymentIsRejectedAndUndoRestoresDueReminder() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let center = PaymentNotificationCenter()
        let today = Calendar.current.startOfDay(for: Date())
        let scheduler = NotificationScheduler(center: center, now: { today })
        let actions = BillQuickActions(modelContext: context, notificationScheduler: scheduler, now: { today })
        let plan = BillPlan(
            title: "房租", kind: .life, category: .rent, amountMode: .fixed, fixedAmount: 100,
            startDate: today, recurrenceUnit: .month, recurrenceInterval: 1,
            reminderOffsets: [0], reminderHour: 9, reminderMinute: 0
        )
        context.insert(plan)
        try BillPlanCoordinator(modelContext: context, now: { today }).installNewPlan(plan, asOf: today)
        let bill = try XCTUnwrap(plan.bills.first { $0.occurrenceIndex == 0 })
        let identifier = NotificationScheduler.identifier(for: bill.id, suffix: "day.0")
        _ = await NotificationCoordinator(modelContext: context, scheduler: scheduler).reconcile()
        XCTAssertTrue(center.pending.contains { $0.identifier == identifier })
        let result = await NotificationQuickActionPerformer.perform(.markPaid(
            billID: bill.id, revision: NotificationQuickActionPerformer.revision(for: bill.updatedAt)
        ), actions: actions)
        let token = try XCTUnwrap(result.undoToken)
        XCTAssertEqual(bill.paidAmount, 100)
        XCTAssertFalse(center.pending.contains { $0.identifier == identifier })
        do {
            try await BillOccurrenceSkipping.skip(bill, modelContext: context, notificationScheduler: scheduler)
            XCTFail("已还清的账单不能再跳过")
        } catch BillOccurrenceSkipping.SkipError.alreadyHandled {}
        XCTAssertFalse(bill.isSkipped)
        XCTAssertEqual(bill.paidAmount, 100)
        _ = await NotificationQuickActionPerformer.perform(.undo(token: token), actions: actions)
        XCTAssertEqual(bill.paidAmount, 0)
        XCTAssertTrue(bill.isOpen)
        XCTAssertEqual(center.pending.filter { $0.identifier == identifier }.count, 1)
    }

    @MainActor
    func testPaymentDateIsValidatedAtLocalMidnightBeforeSavingOrEditing() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let due = Date()
        let bill = Bill(billingMonth: due, amount: 100, dueDate: due, title: "房租", card: nil)
        context.insert(bill)
        try context.save()
        var beijing = calendar
        beijing.timeZone = BeijingTime.zone
        let earliest = try XCTUnwrap(beijing.date(from: DateComponents(year: 1900, month: 1, day: 2)))
        let utcBoundary = date(1900, 1, 1)
        XCTAssertEqual(PaymentRecordCoordinator.earliestPaymentDay(calendar: beijing), earliest)
        XCTAssertEqual(PaymentRecordCoordinator.earliestPaymentDay(calendar: calendar), utcBoundary)
        let coordinator = PaymentRecordCoordinator(modelContext: context, calendar: beijing)
        for invalid in [date(1899, 12, 31), utcBoundary, Date(timeIntervalSince1970: .nan)] {
            XCTAssertThrowsError(try coordinator.add(to: bill, amount: 10, paidAt: invalid)) { error in
                XCTAssertEqual(error as? PaymentRecordError, .invalidPaymentDate)
            }
        }
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PaymentRecord>()), 0)
        XCTAssertEqual(bill.paidAmount, 0)
        XCTAssertFalse(bill.isEdited)
        let record = try coordinator.add(to: bill, amount: 10, paidAt: earliest)
        let savedAt = record.updatedAt
        XCTAssertThrowsError(try coordinator.update(record, amount: 50, paidAt: utcBoundary)) { error in
            XCTAssertEqual(error as? PaymentRecordError, .invalidPaymentDate)
        }
        XCTAssertEqual(record.paidAt, earliest)
        XCTAssertEqual(record.updatedAt, savedAt)
        XCTAssertEqual(record.amount, 10)
        XCTAssertEqual(bill.paidAmount, 10)
        let utc = PaymentRecordCoordinator(modelContext: context, calendar: calendar)
        let other = try utc.add(to: bill, amount: 20, paidAt: utcBoundary)
        XCTAssertEqual(other.paidAt, utcBoundary)
        let backup = try BillBackupService.exportData(modelContext: context, now: due)
        XCTAssertNoThrow(try BillBackupService.decode(backup, systemTimeZone: BeijingTime.zone))
        try coordinator.void(record)
        XCTAssertNoThrow(try BillBackupService.exportData(modelContext: context, now: due))
    }

    @MainActor
    func testLedgerFetchFailureCancelsOnlySettledBillRemindersAndPreservesUndoReceipt() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let today = Date()
        let bill = Bill(billingMonth: today, amount: 100, dueDate: today, title: "房租", card: nil)
        let other = Bill(billingMonth: today, amount: 200, dueDate: today, title: "车贷", card: nil)
        context.insert(bill)
        context.insert(other)
        try context.save()
        let center = PaymentNotificationCenter()
        let scheduler = NotificationScheduler(center: center)
        let coordinator = PaymentRecordCoordinator(modelContext: context)
        let due = NotificationScheduler.identifier(for: bill.id, suffix: "day.0")
        let snooze = NotificationScheduler.snoozeIdentifier(for: bill.id)
        let receipt = NotificationScheduler.confirmationIdentifierPrefix + UUID().uuidString
        let otherDue = NotificationScheduler.identifier(for: other.id, suffix: "day.0")
        let identifiers = [due, snooze, receipt, otherDue]
        for id in identifiers {
            let content = UNMutableNotificationContent()
            content.userInfo = [NotificationScheduler.billIDUserInfoKey: (id == otherDue ? other : bill).id.uuidString]
            try await center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
        }
        let failure = NotificationReconcileReport(failures: [
            NotificationReconcileFailure(billID: nil, identifier: nil, stage: .fetch, message: "读取账单失败")
        ])
        let record = try coordinator.add(to: bill, amount: 50, paidAt: today)
        let partial = await coordinator.reconcileAfterSave(for: bill, notificationScheduler: scheduler) { _ in failure }
        XCTAssertEqual(partial.notificationReport, failure)
        XCTAssertEqual(center.pending.map(\.identifier), identifiers)
        try coordinator.update(record, amount: 100, paidAt: today)
        let paid = await coordinator.reconcileAfterSave(for: bill, notificationScheduler: scheduler) { _ in failure }
        XCTAssertEqual(paid.notificationReport, failure)
        XCTAssertEqual(center.pending.map(\.identifier), [receipt, otherDue])
        XCTAssertEqual(bill.paidAmount, 100)
        XCTAssertFalse(record.isVoided)
    }
}
