import SwiftData

@MainActor
enum BillPlanDeletion {
    /// 删除整个账单计划及其全部账单实例。硬约束：先存库成功，再取消通知。
    /// 存库失败会回滚并抛错，提醒不动；成功后返回后台清理提醒的任务，调用方可以不等它（详情页立即关闭）。
    @discardableResult
    static func delete(
        _ plan: BillPlan,
        modelContext: ModelContext,
        notificationScheduler: NotificationScheduler,
        save: (() throws -> Void)? = nil
    ) throws -> Task<Void, Never> {
        let billIDs = plan.bills.map(\.id)
        // 计划自带的出账日卡片（卡名即计划名）在没有其他计划或账单使用时一并删除，避免残留。
        // 卡片对账单是级联删除，因此只在它的账单全部属于本计划时才删。
        let orphanCard: CreditCard? = plan.card.flatMap { card in
            // 查询失败时按「仍在使用」处理，宁可留下卡片也不误删（卡片对账单是级联删除）。
            guard let allPlans = try? modelContext.fetch(FetchDescriptor<BillPlan>()) else { return nil }
            let otherPlansUseCard = allPlans.contains { $0.id != plan.id && $0.card?.id == card.id }
            let ownBillIDs = Set(billIDs)
            let cardOnlyHasOwnBills = card.bills.allSatisfy { ownBillIDs.contains($0.id) }
            return !otherPlansUseCard && cardOnlyHasOwnBills ? card : nil
        }
        plan.bills.forEach(modelContext.delete)
        modelContext.delete(plan)
        if let orphanCard { modelContext.delete(orphanCard) }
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
        return Task {
            await notificationScheduler.cancel(billIDs: billIDs).value
            _ = await NotificationCoordinator(
                modelContext: modelContext,
                scheduler: notificationScheduler
            ).reconcile()
        }
    }
}
