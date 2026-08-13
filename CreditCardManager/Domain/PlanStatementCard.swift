import Foundation
import SwiftData

/// 信用卡计划把账单日落到已有 `CreditCard.statementDay`，不改 Schema。
enum PlanStatementCard {
    static let validDays = 1...28

    /// `nil` 或非法天数：断开计划与卡片（不删除卡片，避免 cascade 误删账期）。
    static func apply(
        to plan: BillPlan,
        statementDay: Int?,
        context: ModelContext
    ) {
        guard plan.category == .creditCard,
              let day = statementDay,
              validDays.contains(day) else {
            if let oldCard = plan.card {
                for bill in plan.bills where bill.card?.id == oldCard.id {
                    bill.card = nil
                }
            }
            plan.card = nil
            return
        }
        let calendar = Calendar.current
        let dueDay = min(max(calendar.component(.day, from: plan.startDate), 1), 28)
        if let card = plan.card {
            card.statementDay = day
            card.dueDay = dueDay
            card.nickname = plan.title
            card.bankName = plan.title
        } else {
            let card = CreditCard(
                bankName: plan.title,
                nickname: plan.title,
                statementDay: day,
                dueDay: dueDay
            )
            context.insert(card)
            plan.card = card
        }
        for bill in plan.bills {
            bill.card = plan.card
        }
    }
}
