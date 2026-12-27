import Foundation
import SwiftData

/// 单期字段编辑的保存边界；SwiftData rollback 后还要还原已材质化的属性。
@MainActor
enum BillEditTransaction {
    static func perform(
        bill: Bill,
        modelContext: ModelContext,
        changes: () -> Void,
        save: (() throws -> Void)? = nil
    ) throws {
        let card = bill.card
        let billingMonth = bill.billingMonth
        let amount = bill.amount
        let amountPending = bill.amountPending
        let dueDate = bill.dueDate
        let note = bill.note
        let isEdited = bill.isEdited
        let updatedAt = bill.updatedAt
        let minimumPayment = bill.minimumPayment
        let completedAt = bill.completedAt
        do {
            changes()
            let calendar = Calendar.current
            if let plan = bill.plan, !calendar.isDate(dueDate, inSameDayAs: bill.dueDate) {
                let index = BillBackupService.currentPlanOccurrenceIndex(
                    on: bill.dueDate, plan: plan, calendar: calendar, includingStopped: true
                )
                if plan.bills.contains(where: { $0.id != bill.id && calendar.isDate($0.dueDate, inSameDayAs: bill.dueDate) })
                    || plan.stoppedTransitions?.contains(where: { calendar.isDate($0.scheduledDate, inSameDayAs: bill.dueDate) }) == true
                    || (index != nil && !plan.bills.contains(where: { $0.occurrenceIndex == index })) {
                    throw ScheduleIntegrityError.conflictingSchedule
                }
            }
            guard BillInputRules.isAllowedAmount(bill.amount) else {
                throw ValidationError.invalidAmount
            }
            guard bill.amount >= bill.paidAmount else {
                throw ValidationError.paidAmountExceedsAmount
            }
            if let minimum = bill.minimumPayment {
                guard minimum >= 0, minimum <= bill.amount else { throw ValidationError.invalidAmount }
            }
            bill.note = try BillInputRules.validatedNote(bill.note ?? "")
            if let save { try save() } else { try modelContext.save() }
        } catch {
            modelContext.rollback()
            bill.card = card
            bill.billingMonth = billingMonth
            bill.amount = amount
            bill.amountPending = amountPending
            bill.dueDate = dueDate
            bill.note = note
            bill.isEdited = isEdited
            bill.updatedAt = updatedAt
            bill.minimumPayment = minimumPayment
            bill.completedAt = completedAt
            throw error
        }
    }
}
