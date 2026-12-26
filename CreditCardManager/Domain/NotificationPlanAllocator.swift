import Foundation

enum ReminderKind: String, Sendable, Equatable {
    case preDue
    case fillAmount
    case overdue
}

/// 单条可排提醒计划。
struct ReminderPlan: Sendable, Equatable {
    let billID: UUID
    let kind: ReminderKind
    var identifier: String
    var fireDate: Date
    let title: String
    let body: String
    /// 该通知送达时应显示的桌面角标；由 reconcile 按全部账期统一计算。
    var badge: Int? = nil
    /// 到期事项（无金额）：通知按钮是「已办」而不是「已还清」。
    var isReminderItem: Bool = false
    /// 金额待填：所有提醒都用「填写金额」按钮，「已还清」对它没意义。
    var isAmountPending: Bool = false
    var revision: String?

    var isDueDay: Bool { kind == .preDue && identifier.hasSuffix(".day.0") }
}

/// 桌面角标 = 某时刻「已逾期 + 当天到期」且仍需处理的账期数。
enum BadgeCounter {
    static func count(at date: Date, dueDates: [Date], calendar: Calendar) -> Int {
        let day = calendar.startOfDay(for: date)
        return dueDates.filter { calendar.startOfDay(for: $0) <= day }.count
    }
}

/// 60 条待发通知的公平分配（纯逻辑、确定性）。
enum NotificationPlanAllocator {
    static let defaultLimit = 60

    /// 先保近期到期当天，再给每笔当前账单保留到期提醒或首次催还。催填不能替代还款提醒。
    static func select(
        plans: [ReminderPlan],
        limit: Int = defaultLimit,
        nearTermCutoff: Date?,
        deferredBillIDs: Set<UUID> = [],
        nextBillIDs: Set<UUID> = [],
        futureDueRanks: [UUID: Int] = [:],
        nextPeriodCutoff: Date? = nil
    ) -> [ReminderPlan] {
        guard let nearTermCutoff else { return select(plans: plans, limit: limit) }
        guard limit > 0, !plans.isEmpty else { return [] }

        let current = Dictionary(grouping: plans.filter {
            !deferredBillIDs.contains($0.billID) || $0.fireDate < nearTermCutoff
        }, by: \.billID)
        func earlier(_ a: ReminderPlan, _ b: ReminderPlan) -> Bool {
            (a.fireDate, kindPriority(a.kind), a.identifier) < (b.fireDate, kindPriority(b.kind), b.identifier)
        }
        let first = current.values.compactMap { group in
            group.first(where: \.isDueDay) ?? group.min(by: earlier)
        }
        let guaranteed = Array(first.sorted { a, b in
            let aUrgent = a.isDueDay && a.fireDate < nearTermCutoff
            let bUrgent = b.isDueDay && b.fireDate < nearTermCutoff
            return aUrgent != bUrgent ? aUrgent : earlier(a, b)
        }.prefix(limit))
        guard guaranteed.count < limit else { return guaranteed }

        // 给本期再保留一次提前提醒，避免重复逾期把还款日前的预警全部挤掉。
        let advance = guaranteed.filter(\.isDueDay).compactMap { due in
            current[due.billID]?.filter { $0.kind == .preDue && $0.fireDate < due.fireDate }.min(by: earlier)
        }.sorted(by: earlier).prefix(limit - guaranteed.count)
        let nearIDs = Set((guaranteed + advance).filter { $0.fireDate < nearTermCutoff }.map(\.billID))
        let nearest = current.filter { !nearIDs.contains($0.key) }.values.compactMap { group in
            group.filter { $0.fireDate < nearTermCutoff }.min(by: earlier)
        }.sorted(by: earlier).prefix(limit - guaranteed.count - advance.count)
        var reserved = guaranteed + advance + nearest
        var reservedIDs = Set(reserved.map(\.identifier))
        func reserve(_ ordered: [ReminderPlan]) {
            for plan in ordered {
                guard reserved.count < limit else { return }
                append(plan, to: &reserved, ids: &reservedIDs)
            }
        }
        reserve(plans.filter { $0.isDueDay && nextBillIDs.contains($0.billID) }.sorted(by: earlier))
        if reserved.count < limit, !futureDueRanks.isEmpty {
            var essential: [ReminderPlan] = []
            for (id, group) in current where !deferredBillIDs.contains(id) {
                if let due = group.first(where: \.isDueDay) {
                    guard due.fireDate < (nextPeriodCutoff ?? .distantFuture) else { continue }
                    for kind in [ReminderKind.fillAmount, .overdue] {
                        if let first = group.filter({ $0.kind == kind }).min(by: earlier) {
                            essential.append(first)
                        }
                    }
                } else {
                    essential += group.filter { $0.kind == .overdue && $0.fireDate < nearTermCutoff }
                }
            }
            reserve(essential.sorted(by: earlier))
            reserve(plans.filter { $0.isDueDay && futureDueRanks[$0.billID] != nil }.sorted {
                let lhs = futureDueRanks[$0.billID] ?? Int.max
                let rhs = futureDueRanks[$1.billID] ?? Int.max
                return lhs == rhs ? earlier($0, $1) : lhs < rhs
            })
        }
        guard reserved.count < limit else { return reserved }
        let remaining = plans.filter { !reservedIDs.contains($0.identifier) }
        let nearTerm = select(
            plans: remaining.filter { $0.fireDate < nearTermCutoff },
            limit: limit - reserved.count
        )
        let laterPlans = remaining.filter { $0.fireDate >= nearTermCutoff }
        let laterCurrent = select(
            plans: laterPlans.filter { !deferredBillIDs.contains($0.billID) },
            limit: limit - reserved.count - nearTerm.count
        )
        let laterDeferred = select(
            plans: laterPlans.filter { deferredBillIDs.contains($0.billID) },
            limit: limit - reserved.count - nearTerm.count - laterCurrent.count
        )
        return reserved + nearTerm + laterCurrent + laterDeferred
    }

    static func select(plans: [ReminderPlan], limit: Int = defaultLimit) -> [ReminderPlan] {
        guard limit > 0, !plans.isEmpty else { return [] }

        let byBill = Dictionary(grouping: plans, by: \.billID)
        let billIDs = byBill.keys.sorted { a, b in
            let aEarliest = byBill[a]!.map(\.fireDate).min()!
            let bEarliest = byBill[b]!.map(\.fireDate).min()!
            if aEarliest != bEarliest { return aEarliest < bEarliest }
            return a.uuidString < b.uuidString
        }

        var selected: [ReminderPlan] = []
        var selectedIDs = Set<String>()
        var remainingByBill: [UUID: (preDue: [ReminderPlan], overdue: [ReminderPlan])] = [:]

        for billID in billIDs {
            let all = byBill[billID]!
            let preDue = all.filter { $0.kind == .preDue || $0.kind == .fillAmount }
                .sorted {
                    let lhsPriority = $0.isDueDay ? 0 : ($0.kind == .preDue ? 1 : 2)
                    let rhsPriority = $1.isDueDay ? 0 : ($1.kind == .preDue ? 1 : 2)
                    return (lhsPriority, $0.fireDate, $0.identifier)
                        < (rhsPriority, $1.fireDate, $1.identifier)
                }
            let overdue = all.filter { $0.kind == .overdue }
                .sorted { ($0.fireDate, $0.identifier) < ($1.fireDate, $1.identifier) }
            remainingByBill[billID] = (preDue, overdue)
        }

        // 第一轮：每笔一条「首选」
        var firstPicks: [(billID: UUID, plan: ReminderPlan)] = []
        for billID in billIDs {
            guard var buckets = remainingByBill[billID] else { continue }
            let pick: ReminderPlan?
            if let first = buckets.preDue.first {
                pick = first
                buckets.preDue.removeFirst()
            } else if let first = buckets.overdue.first {
                pick = first
                buckets.overdue.removeFirst()
            } else {
                pick = nil
            }
            remainingByBill[billID] = buckets
            if let pick {
                firstPicks.append((billID, pick))
            }
        }

        // 账单数 > limit：按首选 fireDate 取最早 limit 笔
        let orderedFirst = firstPicks.sorted {
            if $0.plan.fireDate != $1.plan.fireDate {
                return $0.plan.fireDate < $1.plan.fireDate
            }
            return $0.plan.identifier < $1.plan.identifier
        }
        for item in orderedFirst.prefix(limit) {
            append(item.plan, to: &selected, ids: &selectedIDs)
        }
        if selected.count >= limit { return selected }

        // 第二轮及以后：轮询到期前提醒
        roundRobin(
            billOrder: billIDs,
            remainingByBill: &remainingByBill,
            pickPreDue: true,
            selected: &selected,
            selectedIDs: &selectedIDs,
            limit: limit
        )
        if selected.count >= limit { return selected }

        // 最后：轮询逾期
        roundRobin(
            billOrder: billIDs,
            remainingByBill: &remainingByBill,
            pickPreDue: false,
            selected: &selected,
            selectedIDs: &selectedIDs,
            limit: limit
        )
        return selected
    }

    private static func append(
        _ plan: ReminderPlan,
        to selected: inout [ReminderPlan],
        ids: inout Set<String>
    ) {
        guard !ids.contains(plan.identifier) else { return }
        selected.append(plan)
        ids.insert(plan.identifier)
    }

    private static func kindPriority(_ kind: ReminderKind) -> Int {
        switch kind {
        case .preDue: 0
        case .fillAmount: 1
        case .overdue: 2
        }
    }

    private static func roundRobin(
        billOrder: [UUID],
        remainingByBill: inout [UUID: (preDue: [ReminderPlan], overdue: [ReminderPlan])],
        pickPreDue: Bool,
        selected: inout [ReminderPlan],
        selectedIDs: inout Set<String>,
        limit: Int
    ) {
        var progressed = true
        while selected.count < limit, progressed {
            progressed = false
            for billID in billOrder {
                guard selected.count < limit else { break }
                guard var buckets = remainingByBill[billID] else { continue }
                let next: ReminderPlan?
                if pickPreDue {
                    next = buckets.preDue.isEmpty ? nil : buckets.preDue.removeFirst()
                } else {
                    next = buckets.overdue.isEmpty ? nil : buckets.overdue.removeFirst()
                }
                remainingByBill[billID] = buckets
                if let next {
                    append(next, to: &selected, ids: &selectedIDs)
                    progressed = true
                }
            }
        }
    }
}
