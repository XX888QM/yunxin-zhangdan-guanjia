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

    func reconcile() throws {
        let plans = try modelContext.fetch(FetchDescriptor<BillPlan>()).filter(\.isActive)
        let existing = try modelContext.fetch(FetchDescriptor<Bill>())
        let today = calendar.startOfDay(for: now())
        let horizon = calendar.date(byAdding: .month, value: 18, to: today)!
        var inserted = false

        for plan in plans {
            var dates = RecurrenceCalculator.occurrences(
                rule: plan.recurrenceRule,
                onOrAfter: max(today, calendar.startOfDay(for: plan.startDate)),
                through: horizon,
                limit: 60,
                calendar: calendar
            )
            if dates.isEmpty, let next = RecurrenceCalculator.nextOccurrence(
                rule: plan.recurrenceRule,
                onOrAfter: today,
                calendar: calendar
            ) { dates = [next] }

            for dueDate in dates where !existing.contains(where: {
                $0.plan?.id == plan.id && calendar.isDate($0.dueDate, inSameDayAs: dueDate)
            }) {
                modelContext.insert(Bill.makeOccurrence(plan: plan, dueDate: dueDate, calendar: calendar))
                inserted = true
            }
        }
        if inserted { try modelContext.save() }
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
