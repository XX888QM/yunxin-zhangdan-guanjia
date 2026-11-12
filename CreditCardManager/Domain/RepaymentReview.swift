import Foundation

/// 复盘用的单期账单输入（纯值，由 App 层从 SwiftData 模型映射；`payments` 只放未作废流水）。
struct ReviewBillInput: Sendable, Equatable {
    let dueDate: Date
    let amount: Decimal
    let isSkipped: Bool
    /// 金额从未填写（待补）。
    let amountPending: Bool
    /// 宽限天数，无宽限为 0。
    let graceDays: Int
    let payments: [ReviewPaymentInput]
}

struct ReviewPaymentInput: Sendable, Equatable {
    let amount: Decimal
    /// nil = 还款日期未知（旧数据迁移而来）。
    let paidAt: Date?
}

/// 某个自然月的还款复盘。`onTimeCount + lateCount + openCount + unknownCount == totalCount`。
struct MonthlyReview: Sendable, Equatable {
    /// 当月 1 日 00:00（所用日历/时区）。
    let month: Date
    let totalCount: Int
    /// 按期还清。
    let onTimeCount: Int
    /// 已还清但晚于截止时间。
    let lateCount: Int
    /// 尚未还清（含金额待补；已过截止的即逾期）。
    let openCount: Int
    /// 已还清但无法判断是否按期（还款日期未知）。
    let unknownCount: Int
}

/// 「上月共 N 笔，N 笔按期还清，已连续 M 个月没有逾期」的纯规则。
///
/// 规则：
/// - 账单归属其 `dueDate` 所在自然月；已跳过的账单完全不计。
/// - 截止时间 = `dueDate` 当天加 `graceDays` 天的次日 00:00（开区间），即 `paidAt < 截止` 为按期。
/// - 「已还清」= 未作废流水合计 >= 应还金额；金额为 0 且非待补视为零额账单，直接按期。
/// - 金额待补（`amountPending`）一律算「未还清」，不算按期。
/// - 按期 = 累计还款首次达到应还金额的那笔日期 <= 截止。若达标要靠日期未知的流水才能成立，
///   或仅日期已知的流水已经晚了但还有未知日期流水，则归入 `unknownCount`（不判迟、不判准时，不惩罚迁移数据）。
/// - 迟还 = 已还清且（所有流水日期已知）达标日期晚于截止。
/// - 连续无逾期月数：从「截至 now 已结束的最近一个自然月」往前数；
///   当月有迟还账单或已过截止仍未还清的账单即中断；没有任何（未跳过）账单的月份既不中断也不计数；
///   只有日期未知的月份视为无逾期并计数；最多回看 `maxMonths` 个自然月，早于最早账单所在月即止。
enum RepaymentReview {
    private enum Outcome {
        case onTime, late, unknown
        case open          // 未还清，截止未到
        case openOverdue   // 未还清，已过截止
    }

    static func review(month: Date, bills: [ReviewBillInput], now: Date, calendar: Calendar) -> MonthlyReview {
        let start = monthStart(month, calendar)
        let outcomes = bills
            .filter { !$0.isSkipped && monthStart($0.dueDate, calendar) == start }
            .map { outcome($0, now: now, calendar: calendar) }
        func count(_ test: (Outcome) -> Bool) -> Int { outcomes.filter(test).count }
        return MonthlyReview(
            month: start,
            totalCount: outcomes.count,
            onTimeCount: count { $0 == .onTime },
            lateCount: count { $0 == .late },
            openCount: count { $0 == .open || $0 == .openOverdue },
            unknownCount: count { $0 == .unknown }
        )
    }

    static func onTimeStreakMonths(
        bills: [ReviewBillInput],
        now: Date,
        calendar: Calendar,
        maxMonths: Int = 36
    ) -> Int {
        let active = bills.filter { !$0.isSkipped }
        guard let earliest = active.map({ monthStart($0.dueDate, calendar) }).min() else { return 0 }
        let current = monthStart(now, calendar)
        var streak = 0
        for back in stride(from: 1, through: maxMonths, by: 1) {
            guard let month = calendar.date(byAdding: .month, value: -back, to: current), month >= earliest else { break }
            let outcomes = active
                .filter { monthStart($0.dueDate, calendar) == month }
                .map { outcome($0, now: now, calendar: calendar) }
            if outcomes.isEmpty { continue }
            if outcomes.contains(where: { $0 == .late || $0 == .openOverdue }) { break }
            streak += 1
        }
        return streak
    }

    // MARK: - 内部

    private static func monthStart(_ date: Date, _ calendar: Calendar) -> Date {
        calendar.dateInterval(of: .month, for: date)?.start ?? date
    }

    private static func outcome(_ bill: ReviewBillInput, now: Date, calendar: Calendar) -> Outcome {
        let dayStart = calendar.startOfDay(for: bill.dueDate)
        let deadline = calendar.date(byAdding: .day, value: max(0, bill.graceDays) + 1, to: dayStart) ?? dayStart
        let overdue = now >= deadline

        if bill.amountPending { return overdue ? .openOverdue : .open }
        if bill.amount <= 0 { return .onTime }

        let total = bill.payments.reduce(Decimal(0)) { $0 + $1.amount }
        guard total >= bill.amount else { return overdue ? .openOverdue : .open }

        // 仅用日期已知的流水，找累计首次达标的那天。
        var running = Decimal(0)
        var knownReached: Date?
        for payment in bill.payments.compactMap({ p in p.paidAt.map { (p.amount, $0) } }).sorted(by: { $0.1 < $1.1 }) {
            running += payment.0
            if running >= bill.amount { knownReached = payment.1; break }
        }
        if let knownReached, knownReached < deadline { return .onTime }
        // 达标要靠、或可能被日期未知的流水提前：不下结论。
        if bill.payments.contains(where: { $0.paidAt == nil }) { return .unknown }
        return .late
    }
}
