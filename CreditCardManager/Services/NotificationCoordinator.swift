import SwiftData
import SwiftUI

@MainActor
struct NotificationCoordinator {
    let modelContext: ModelContext
    let scheduler: NotificationScheduler

    func reconcile() async -> [Error] {
        do {
            let snapshots = try modelContext.fetch(FetchDescriptor<Bill>())
                .filter { BillRules.remaining(amount: $0.amount, paid: $0.paidAmount) > 0 }
                .map(BillReminderSnapshot.init(bill:))
            return await scheduler.reconcile(snapshots)
        } catch {
            return [error]
        }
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
