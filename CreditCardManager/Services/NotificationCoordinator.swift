import SwiftData
import SwiftUI

@MainActor
struct NotificationCoordinator {
    let modelContext: ModelContext
    let scheduler: NotificationScheduler

    func reconcile() async -> [Error] {
        do {
            let snapshots = try modelContext.fetch(FetchDescriptor<Bill>())
                .filter { !$0.isSkipped && ($0.amountPending || BillRules.remaining(amount: $0.amount, paid: $0.paidAmount) > 0) }
                .map(BillReminderSnapshot.init(bill:))
            return await scheduler.reconcile(snapshots)
        } catch {
            return [error]
        }
    }
}

@MainActor
struct BillPlanCoordinator {
    let modelContext: ModelContext
    var calendar: Calendar = .current
    var now: () -> Date = Date.init

    /// 自愈式对账：每次都重新定位每个计划的「当前期」，并保证只有这一期的实例存在。
    /// 当前期 = 从计划开始日起、跳过「已结清且已过去」的期后的第一期：
    /// - 过去且未结清 → 显示逾期（不会被跳过）；
    /// - 当期已结清（含提前还清） → 保留显示「本期已还清」，不提前滚到下一期；
    /// - 已结清且已过期 → 跳过，滚动到下一期。
    /// 非当前期的「未编辑、未还」自动实例一律删除（自动纠正错期/提前生成）；已结清历史保留。
    func reconcile() throws {
        let plans = try modelContext.fetch(FetchDescriptor<BillPlan>()).filter(\.isActive)
        let existing = try modelContext.fetch(FetchDescriptor<Bill>())
        let today = calendar.startOfDay(for: now())
        var changed = false

        func isSettled(_ bill: Bill) -> Bool {
            !bill.amountPending && BillRules.remaining(amount: bill.amount, paid: bill.paidAmount) == 0
        }

        for plan in plans {
            var planBills = existing.filter { $0.plan?.id == plan.id && !$0.isSkipped }
            let settledDues = Set(planBills.filter(isSettled).map { calendar.startOfDay(for: $0.dueDate) })

            // 定位当前期
            let start = calendar.startOfDay(for: plan.startDate)
            let upper = calendar.date(byAdding: .year, value: 5, to: max(today, start))!
            let occurrences = RecurrenceCalculator.occurrences(
                rule: plan.recurrenceRule,
                onOrAfter: start,
                through: upper,
                limit: 1000,
                calendar: calendar
            )
            var currentDue: Date?
            for date in occurrences {
                let day = calendar.startOfDay(for: date)
                if settledDues.contains(day) && day < today { continue }
                currentDue = day
                break
            }

            // 删除「未来多生成」的自动实例（纠正提前生成）；已结清历史、已编辑、以及今天及以前的
            // 任何账单一律保留——过去的未还就是逾期欠款，绝不能因为对账把它删掉。
            for bill in planBills where !calendar.isDate(bill.dueDate, inSameDayAs: currentDue ?? .distantPast) {
                let billDay = calendar.startOfDay(for: bill.dueDate)
                if billDay > today, !isSettled(bill), !bill.isEdited, bill.paidAmount == 0 {
                    modelContext.delete(bill)
                    planBills.removeAll { $0.id == bill.id }
                    changed = true
                }
            }

            // 当前期缺失则生成
            if let currentDue,
               !planBills.contains(where: { calendar.isDate($0.dueDate, inSameDayAs: currentDue) }) {
                modelContext.insert(Bill.makeOccurrence(plan: plan, dueDate: currentDue, calendar: calendar))
                changed = true
            }
        }
        if changed { try modelContext.save() }
    }

    func replaceFutureInstances(for plan: BillPlan, from effectiveDate: Date) throws {
        let start = calendar.startOfDay(for: effectiveDate)
        let bills = try modelContext.fetch(FetchDescriptor<Bill>()).filter {
            $0.plan?.id == plan.id
                && calendar.startOfDay(for: $0.dueDate) >= start
                && !$0.isEdited
                && $0.paidAmount == 0
        }
        bills.forEach(modelContext.delete)
        try modelContext.save()
        try reconcile()
    }
}

@MainActor
enum NotificationLifecycle {
    static func reconcileIfActive(
        _ scenePhase: ScenePhase,
        modelContext: ModelContext,
        scheduler: NotificationScheduler
    ) async {
        guard scenePhase == .active else { return }
        try? BillPlanCoordinator(modelContext: modelContext).reconcile()
        _ = await NotificationCoordinator(
            modelContext: modelContext,
            scheduler: scheduler
        ).reconcile()
    }
}

@MainActor
enum BillDeletion {
    static func delete(
        _ bill: Bill,
        modelContext: ModelContext,
        notificationScheduler: NotificationScheduler,
        save: (() throws -> Void)? = nil
    ) async throws {
        let billID = bill.id
        modelContext.delete(bill)
        do {
            if let save {
                try save()
            } else {
                try modelContext.save()
            }
        } catch {
            modelContext.rollback()
            throw error
        }

        await notificationScheduler.cancel(billIDs: [billID]).value
        _ = await NotificationCoordinator(
            modelContext: modelContext,
            scheduler: notificationScheduler
        ).reconcile()
    }
}
