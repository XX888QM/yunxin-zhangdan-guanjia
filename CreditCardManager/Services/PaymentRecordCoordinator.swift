import Foundation
import SwiftData

enum PaymentRecordError: Error, Equatable, LocalizedError {
    case invalidAmount
    case exceedsRemaining
    case amountPending
    case skippedBill
    case missingPaymentDate
    case invalidPaymentDate
    case futurePaymentDate
    case missingBill
    case alreadyVoided
    case ledgerMismatch(expected: Decimal, actual: Decimal)

    var errorDescription: String? {
        switch self {
        case .invalidAmount:
            "请输入大于 0 的金额"
        case .exceedsRemaining:
            "金额不能超过本期剩余金额"
        case .amountPending:
            "请先填写本期金额"
        case .skippedBill:
            "本期已跳过，恢复后才能记录"
        case .missingPaymentDate:
            "请选择日期"
        case .invalidPaymentDate:
            "还款日期超出可选范围，请重新选择"
        case .futurePaymentDate:
            "日期不能晚于今天"
        case .missingBill:
            "未找到对应的账单"
        case .alreadyVoided:
            "该笔记录已撤销"
        case .ledgerMismatch:
            "各笔记录的合计与本期已记金额不一致，无法保存"
        }
    }
}

struct PaymentRecordPostSaveReport: Equatable {
    let scheduleErrorMessage: String?
    let notificationReport: NotificationReconcileReport

    var isSuccessful: Bool {
        scheduleErrorMessage == nil && notificationReport.isSuccessful
    }
}

@MainActor
struct PaymentRecordMutationResult {
    let record: PaymentRecord
    let postSaveReport: PaymentRecordPostSaveReport
}

/// 还款流水的唯一写入边界。每次都在同一次 save 中同步流水和 `Bill.paidAmount`，
/// 保存成功后再单独做账期补齐和通知差量对账；后两者失败不回滚已保存的还款。
@MainActor
struct PaymentRecordCoordinator {
    let modelContext: ModelContext
    var calendar: Calendar = .current
    var now: () -> Date = Date.init

    static func earliestPaymentDay(calendar: Calendar = .current) -> Date {
        let lowerBound = BillBackupService.earliestAllowedDate
        let start = calendar.startOfDay(for: lowerBound)
        guard start < lowerBound else { return start }
        return calendar.dateInterval(of: .day, for: lowerBound)?.end ?? lowerBound.addingTimeInterval(86_400)
    }

    static func activeTotal(for bill: Bill) -> Decimal {
        bill.payments.reduce(into: Decimal.zero) { total, record in
            if !record.isVoided { total += record.amount }
        }
    }

    @discardableResult
    func add(
        to bill: Bill,
        amount: Decimal,
        paidAt: Date,
        note: String? = nil,
        save: (() throws -> Void)? = nil
    ) throws -> PaymentRecord {
        try validateBillForNewPayment(bill)
        try validateLedger(for: bill)
        try validatePositiveAmount(amount)
        let paymentDay = try validatedPaymentDay(paidAt)
        guard amount <= BillRules.remaining(amount: bill.amount, paid: bill.paidAmount) else {
            throw PaymentRecordError.exceedsRemaining
        }

        let timestamp = now()
        let cleanNote = try normalizedNote(note)
        let billSnapshot = BillPaymentSnapshot(bill)
        let record = PaymentRecord(
            amount: amount,
            paidAt: paymentDay,
            note: cleanNote,
            source: .manual,
            createdAt: timestamp,
            updatedAt: timestamp,
            bill: bill
        )
        modelContext.insert(record)
        bill.paidAmount += amount
        // 记过还款的账期不再是「纯净未来账期」，即使日后撤销到 0 也不得被计划编辑删掉。
        bill.isEdited = true
        bill.updatedAt = timestamp

        do {
            try persist(using: save)
            return record
        } catch {
            modelContext.rollback()
            billSnapshot.restore(to: bill)
            bill.payments.removeAll { $0.id == record.id }
            throw error
        }
    }

    @discardableResult
    func update(
        _ record: PaymentRecord,
        amount: Decimal,
        paidAt: Date?,
        note: String? = nil,
        save: (() throws -> Void)? = nil
    ) throws -> PaymentRecord {
        guard let bill = record.bill else { throw PaymentRecordError.missingBill }
        guard !record.isVoided else { throw PaymentRecordError.alreadyVoided }
        try validateLedger(for: bill)
        try validatePositiveAmount(amount)
        if record.source == .manual, paidAt == nil {
            throw PaymentRecordError.missingPaymentDate
        }
        if record.source == .migratedAggregate, paidAt != nil {
            throw PaymentRecordError.invalidPaymentDate
        }
        let paymentDay = try paidAt.map { try validatedPaymentDay($0) }

        let newPaidAmount = bill.paidAmount - record.amount + amount
        guard newPaidAmount <= bill.amount else { throw PaymentRecordError.exceedsRemaining }

        // 即使时钟回拨或两次写入同一时刻，也不能复用旧撤销凭据的版本。
        let timestamp = max(now(), Date(timeIntervalSinceReferenceDate: record.updatedAt.timeIntervalSinceReferenceDate.nextUp))
        let cleanNote = try normalizedNote(note)
        let billSnapshot = BillPaymentSnapshot(bill)
        let recordSnapshot = PaymentRecordSnapshot(record)
        if bill.isSkipped, bill.paidAmount > 0 { bill.isSkipped = false }
        record.amount = amount
        record.paidAt = paymentDay
        record.note = cleanNote
        record.updatedAt = timestamp
        bill.paidAmount = newPaidAmount
        bill.isEdited = true
        bill.updatedAt = timestamp

        do {
            try persist(using: save)
            return record
        } catch {
            modelContext.rollback()
            billSnapshot.restore(to: bill)
            recordSnapshot.restore(to: record)
            throw error
        }
    }

    @discardableResult
    func void(
        _ record: PaymentRecord,
        at voidedAt: Date? = nil,
        save: (() throws -> Void)? = nil
    ) throws -> PaymentRecord {
        guard let bill = record.bill else { throw PaymentRecordError.missingBill }
        guard !record.isVoided else { throw PaymentRecordError.alreadyVoided }
        try validateLedger(for: bill)

        let timestamp = voidedAt ?? now()
        let billSnapshot = BillPaymentSnapshot(bill)
        let recordSnapshot = PaymentRecordSnapshot(record)
        if bill.isSkipped, bill.paidAmount > 0 { bill.isSkipped = false }
        record.voidedAt = timestamp
        record.updatedAt = timestamp
        bill.paidAmount -= record.amount
        bill.isEdited = true
        bill.updatedAt = timestamp

        do {
            try persist(using: save)
            return record
        } catch {
            modelContext.rollback()
            billSnapshot.restore(to: bill)
            recordSnapshot.restore(to: record)
            throw error
        }
    }

    func reconcileAfterSave(
        for bill: Bill?,
        notificationScheduler: NotificationScheduler,
        reconcileNotifications: @MainActor (NotificationCoordinator) async -> NotificationReconcileReport = { await $0.reconcile() }
    ) async -> PaymentRecordPostSaveReport {
        var scheduleErrorMessage: String?
        do {
            try BillPlanCoordinator(
                modelContext: modelContext,
                calendar: calendar,
                now: now
            ).reconcile()
        } catch {
            scheduleErrorMessage = error.localizedDescription
        }
        let coordinator = NotificationCoordinator(
            modelContext: modelContext,
            scheduler: notificationScheduler
        )
        let notificationReport = await coordinator.reconcile(afterSaving: bill, using: reconcileNotifications)
        return PaymentRecordPostSaveReport(
            scheduleErrorMessage: scheduleErrorMessage,
            notificationReport: notificationReport
        )
    }

    func addAndReconcile(
        to bill: Bill,
        amount: Decimal,
        paidAt: Date,
        note: String? = nil,
        notificationScheduler: NotificationScheduler,
        save: (() throws -> Void)? = nil
    ) async throws -> PaymentRecordMutationResult {
        let record = try add(to: bill, amount: amount, paidAt: paidAt, note: note, save: save)
        let report = await reconcileAfterSave(for: bill, notificationScheduler: notificationScheduler)
        return PaymentRecordMutationResult(record: record, postSaveReport: report)
    }

    func updateAndReconcile(
        _ record: PaymentRecord,
        amount: Decimal,
        paidAt: Date?,
        note: String? = nil,
        notificationScheduler: NotificationScheduler,
        save: (() throws -> Void)? = nil
    ) async throws -> PaymentRecordMutationResult {
        let record = try update(record, amount: amount, paidAt: paidAt, note: note, save: save)
        let report = await reconcileAfterSave(for: record.bill, notificationScheduler: notificationScheduler)
        return PaymentRecordMutationResult(record: record, postSaveReport: report)
    }

    func voidAndReconcile(
        _ record: PaymentRecord,
        at voidedAt: Date? = nil,
        notificationScheduler: NotificationScheduler,
        save: (() throws -> Void)? = nil
    ) async throws -> PaymentRecordMutationResult {
        let record = try void(record, at: voidedAt, save: save)
        let report = await reconcileAfterSave(for: record.bill, notificationScheduler: notificationScheduler)
        return PaymentRecordMutationResult(record: record, postSaveReport: report)
    }

    private func validateBillForNewPayment(_ bill: Bill) throws {
        if bill.amountPending { throw PaymentRecordError.amountPending }
        if bill.isSkipped { throw PaymentRecordError.skippedBill }
    }

    private func validateLedger(for bill: Bill) throws {
        let actual = Self.activeTotal(for: bill)
        guard actual == bill.paidAmount else {
            throw PaymentRecordError.ledgerMismatch(expected: bill.paidAmount, actual: actual)
        }
    }

    private func validatePositiveAmount(_ amount: Decimal) throws {
        guard BillInputRules.isAllowedAmount(amount), amount > 0 else {
            throw PaymentRecordError.invalidAmount
        }
    }

    private func validatedPaymentDay(_ date: Date) throws -> Date {
        guard date.timeIntervalSinceReferenceDate.isFinite else { throw PaymentRecordError.invalidPaymentDate }
        let day = calendar.startOfDay(for: date)
        guard day <= calendar.startOfDay(for: now()) else {
            throw PaymentRecordError.futurePaymentDate
        }
        guard BillBackupService.isAllowedDate(day) else { throw PaymentRecordError.invalidPaymentDate }
        return day
    }

    private func normalizedNote(_ note: String?) throws -> String? {
        try SensitiveReferenceFormatter.validateNote(note ?? "")
    }

    private func persist(using save: (() throws -> Void)?) throws {
        if let save { try save() } else { try modelContext.save() }
    }
}

@MainActor
private struct BillPaymentSnapshot {
    let paidAmount: Decimal
    let isEdited: Bool
    let isSkipped: Bool
    let updatedAt: Date

    init(_ bill: Bill) {
        paidAmount = bill.paidAmount
        isEdited = bill.isEdited
        isSkipped = bill.isSkipped
        updatedAt = bill.updatedAt
    }

    func restore(to bill: Bill) {
        bill.paidAmount = paidAmount
        bill.isEdited = isEdited
        bill.isSkipped = isSkipped
        bill.updatedAt = updatedAt
    }
}

@MainActor
private struct PaymentRecordSnapshot {
    let amount: Decimal
    let paidAt: Date?
    let note: String?
    let sourceRaw: String
    let voidedAt: Date?
    let updatedAt: Date

    init(_ record: PaymentRecord) {
        amount = record.amount
        paidAt = record.paidAt
        note = record.note
        sourceRaw = record.sourceRaw
        voidedAt = record.voidedAt
        updatedAt = record.updatedAt
    }

    func restore(to record: PaymentRecord) {
        record.amount = amount
        record.paidAt = paidAt
        record.note = note
        record.sourceRaw = sourceRaw
        record.voidedAt = voidedAt
        record.updatedAt = updatedAt
    }
}
