import Foundation

enum BillStatus: Equatable {
    case pendingAmount
    case unpaid
    case partial
    case paid
    case overdue
}

struct RecurrenceRule: Equatable, Sendable {
    /// 「账单日后第 N 天还款」：每期还款日 = 当期账单日（按月钳制）+ N 天。仅按月周期生效。
    struct StatementOffset: Equatable, Sendable {
        let statementDay: Int
        let days: Int
    }

    let startDate: Date
    let unit: RecurrenceUnit
    let interval: Int
    var statementOffset: StatementOffset? = nil
}

typealias StoppedTransition = RecurrenceOccurrence

struct RecurrenceOccurrence: Codable, Equatable, Sendable {
    let index: Int
    let scheduledDate: Date
}

enum RecurrenceCalculator {
    private static let maximumIndex = 10_000_000

    static func occurrences(
        rule: RecurrenceRule,
        onOrAfter lowerBound: Date,
        through upperBound: Date,
        limit: Int,
        calendar: Calendar
    ) -> [Date] {
        indexedOccurrences(
            rule: rule,
            onOrAfter: lowerBound,
            through: upperBound,
            limit: limit,
            calendar: calendar
        ).map(\.scheduledDate)
    }

    static func indexedOccurrences(
        rule: RecurrenceRule,
        onOrAfter lowerBound: Date,
        through upperBound: Date,
        limit: Int,
        calendar: Calendar
    ) -> [RecurrenceOccurrence] {
        guard rule.interval > 0, limit > 0, lowerBound <= upperBound,
              var index = firstOccurrenceIndex(
                rule: rule,
                onOrAfter: lowerBound,
                calendar: calendar
              ) else { return [] }

        var result: [RecurrenceOccurrence] = []
        while result.count < limit, index <= maximumIndex,
              let occurrence = occurrence(rule: rule, index: index, calendar: calendar),
              occurrence.scheduledDate <= upperBound {
            result.append(occurrence)
            if rule.unit == .none { break }
            index += 1
        }
        return result
    }

    static func nextOccurrence(
        rule: RecurrenceRule,
        onOrAfter lowerBound: Date,
        calendar: Calendar
    ) -> Date? {
        guard let index = firstOccurrenceIndex(
            rule: rule,
            onOrAfter: lowerBound,
            calendar: calendar
        ) else { return nil }
        return occurrence(rule: rule, index: index, calendar: calendar)?.scheduledDate
    }

    static func firstOccurrenceIndex(
        rule: RecurrenceRule,
        onOrAfter lowerBound: Date,
        calendar: Calendar
    ) -> Int? {
        guard rule.interval > 0 else { return nil }
        let lowerBound = calendar.startOfDay(for: lowerBound)
        if lowerBound <= rule.startDate { return 0 }
        if rule.unit == .none { return nil }

        var index = min(maximumIndex, estimatedIndex(
            rule: rule,
            near: lowerBound,
            calendar: calendar
        ))
        while index > 0,
              let previous = occurrence(rule: rule, index: index - 1, calendar: calendar),
              previous.scheduledDate >= lowerBound {
            index -= 1
        }
        while index <= maximumIndex,
              let candidate = occurrence(rule: rule, index: index, calendar: calendar) {
            if candidate.scheduledDate >= lowerBound { return index }
            index += 1
        }
        return nil
    }

    static func occurrence(
        rule: RecurrenceRule,
        index: Int,
        calendar: Calendar
    ) -> RecurrenceOccurrence? {
        guard index >= 0,
              index <= maximumIndex,
              rule.interval > 0 else { return nil }
        let (step, overflow) = index.multipliedReportingOverflow(by: rule.interval)
        guard !overflow else { return nil }
        let date: Date?
        switch rule.unit {
        case .none: date = index == 0 ? rule.startDate : nil
        case .day: date = calendar.date(byAdding: .day, value: step, to: rule.startDate)
        case .week: date = calendar.date(byAdding: .weekOfYear, value: step, to: rule.startDate)
        case .month:
            if let offset = rule.statementOffset {
                date = statementOffsetDate(rule: rule, offset: offset, monthStep: step, calendar: calendar)
            } else {
                date = clampedDate(from: rule.startDate, addingMonths: step, calendar: calendar)
            }
        case .year: date = clampedDate(from: rule.startDate, addingYears: step, calendar: calendar)
        }
        return date.map { RecurrenceOccurrence(index: index, scheduledDate: $0) }
    }

    private static func estimatedIndex(
        rule: RecurrenceRule,
        near date: Date,
        calendar: Calendar
    ) -> Int {
        let distance: Int
        switch rule.unit {
        case .none:
            return 0
        case .day:
            distance = calendar.dateComponents(
                [.day],
                from: calendar.startOfDay(for: rule.startDate),
                to: calendar.startOfDay(for: date)
            ).day ?? 0
        case .week:
            let days = calendar.dateComponents(
                [.day],
                from: calendar.startOfDay(for: rule.startDate),
                to: calendar.startOfDay(for: date)
            ).day ?? 0
            distance = days / 7
        case .month:
            distance = calendar.dateComponents(
                [.month],
                from: monthStart(rule.startDate, calendar: calendar),
                to: monthStart(date, calendar: calendar)
            ).month ?? 0
        case .year:
            distance = calendar.dateComponents(
                [.year],
                from: rule.startDate,
                to: date
            ).year ?? 0
        }
        return min(maximumIndex, max(0, distance / rule.interval))
    }

    /// 首期账单月 = 首次还款日往前推 N 天所在的月；第 k 期 = 该月后第 k 个月的账单日（钳到月末）+ N 天。
    private static func statementOffsetDate(
        rule: RecurrenceRule,
        offset: RecurrenceRule.StatementOffset,
        monthStep: Int,
        calendar: Calendar
    ) -> Date? {
        guard (1...31).contains(offset.statementDay), (1...60).contains(offset.days),
              let anchor = calendar.date(byAdding: .day, value: -offset.days, to: rule.startDate),
              let month = calendar.date(byAdding: .month, value: monthStep, to: monthStart(anchor, calendar: calendar)),
              let days = calendar.range(of: .day, in: .month, for: month),
              let statement = calendar.date(
                byAdding: .day, value: min(offset.statementDay, days.count) - 1, to: month
              ) else { return nil }
        let time = calendar.dateComponents([.hour, .minute, .second], from: rule.startDate)
        guard let due = calendar.date(byAdding: .day, value: offset.days, to: statement) else { return nil }
        return calendar.date(
            bySettingHour: time.hour ?? 0, minute: time.minute ?? 0, second: time.second ?? 0, of: due
        )
    }

    private static func monthStart(_ date: Date, calendar: Calendar) -> Date {
        calendar.date(from: calendar.dateComponents([.era, .year, .month], from: date)) ?? date
    }

    private static func clampedDate(
        from anchor: Date,
        addingMonths months: Int,
        calendar: Calendar
    ) -> Date? {
        let anchorParts = calendar.dateComponents(
            [.year, .month, .day, .hour, .minute, .second],
            from: anchor
        )
        guard let year = anchorParts.year,
              let month = anchorParts.month,
              let day = anchorParts.day,
              let anchorMonth = calendar.date(from: DateComponents(year: year, month: month, day: 1)),
              let targetMonth = calendar.date(byAdding: .month, value: months, to: anchorMonth),
              let range = calendar.range(of: .day, in: .month, for: targetMonth) else { return nil }
        var target = calendar.dateComponents([.year, .month], from: targetMonth)
        target.day = min(day, range.count)
        target.hour = anchorParts.hour
        target.minute = anchorParts.minute
        target.second = anchorParts.second
        return calendar.date(from: target)
    }

    private static func clampedDate(
        from anchor: Date,
        addingYears years: Int,
        calendar: Calendar
    ) -> Date? {
        calendar.date(byAdding: .year, value: years, to: anchor)
    }
}

enum BillRules {
    /// 账单列表先让用户看到需要处理的最近账期，避免前瞻账期把本期挤到列表下方。
    /// 0 = 当前或逾期待处理，1 = 未来待处理，2 = 已结束（已还或跳过）。
    static func historySortPriority(
        amount: Decimal,
        paid: Decimal,
        dueDate: Date,
        amountPending: Bool,
        skipped: Bool,
        now: Date,
        calendar: Calendar
    ) -> Int {
        guard !skipped else { return 2 }
        guard amountPending || remaining(amount: amount, paid: paid) > 0 else { return 2 }
        return calendar.startOfDay(for: dueDate) <= calendar.startOfDay(for: now) ? 0 : 1
    }

    static func remaining(amount: Decimal, paid: Decimal) -> Decimal {
        max(0, amount - paid)
    }

    static func status(
        amount: Decimal,
        paid: Decimal,
        dueDate: Date,
        now: Date,
        calendar: Calendar,
        amountPending: Bool = false
    ) -> BillStatus {
        if amountPending { return .pendingAmount }
        if remaining(amount: amount, paid: paid) == 0 { return .paid }
        if calendar.startOfDay(for: now) > calendar.startOfDay(for: dueDate) { return .overdue }
        if paid > 0 { return .partial }
        return .unpaid
    }

    static func defaultDueDate(
        billingMonth: Date,
        statementDay: Int,
        dueDay: Int,
        calendar: Calendar
    ) -> Date? {
        guard let monthStart = calendar.date(
            from: calendar.dateComponents([.year, .month], from: billingMonth)
        ) else {
            return nil
        }
        let offset = dueDay > statementDay ? 0 : 1
        guard let targetMonth = calendar.date(byAdding: .month, value: offset, to: monthStart),
              let lastDay = calendar.range(of: .day, in: .month, for: targetMonth)?.count else {
            return nil
        }
        return calendar.date(
            byAdding: .day,
            value: min(max(dueDay, 1), lastDay) - 1,
            to: targetMonth
        )
    }

    /// 由还款日反推出账日：还款日大于账单日则同月，否则为上一月。
    static func statementDate(
        forDueDate dueDate: Date,
        statementDay: Int,
        scheduledDay: Int? = nil,
        calendar: Calendar
    ) -> Date? {
        var dueDay = calendar.component(.day, from: dueDate)
        if let scheduledDay, scheduledDay > dueDay, scheduledDay <= 31,
           calendar.range(of: .day, in: .month, for: dueDate)?.count == dueDay {
            dueDay = scheduledDay
        }
        guard let dueMonthStart = calendar.date(
            from: calendar.dateComponents([.year, .month], from: dueDate)
        ) else {
            return nil
        }
        let offset = dueDay > statementDay ? 0 : -1
        guard let targetMonth = calendar.date(byAdding: .month, value: offset, to: dueMonthStart),
              let lastDay = calendar.range(of: .day, in: .month, for: targetMonth)?.count else {
            return nil
        }
        return calendar.date(
            byAdding: .day,
            value: min(max(statementDay, 1), lastDay) - 1,
            to: targetMonth
        )
    }

    /// 今天起 7 个自然日内（含今天）未还金额；待补金额不计入。
    static func nextSevenDaysOutstanding(
        snapshots: [DashboardBillSnapshot],
        now: Date,
        calendar: Calendar
    ) -> Decimal {
        var total: Decimal = 0
        for snapshot in snapshots where !snapshot.skipped && !snapshot.amountPending {
            let rem = remaining(amount: snapshot.amount, paid: snapshot.paid)
            guard rem > 0 else { continue }
            if isInNextSevenDays(snapshot.dueDate, now: now, calendar: calendar) {
                total += rem
            }
        }
        return total
    }

    /// 首页「7天内待还」范围：含今天与第 7 天，共 8 个自然日期。
    static func isInNextSevenDays(
        _ dueDate: Date,
        now: Date,
        calendar: Calendar
    ) -> Bool {
        let today = calendar.startOfDay(for: now)
        guard let end = calendar.date(byAdding: .day, value: 7, to: today) else { return false }
        let due = calendar.startOfDay(for: dueDate)
        return due >= today && due <= end
    }

    static func monthlyTotals(
        snapshots: [BillStatisticsSnapshot],
        monthContaining monthDate: Date,
        now: Date,
        calendar: Calendar
    ) -> MonthlyBillTotals {
        let month = calendar.date(
            from: calendar.dateComponents([.year, .month], from: monthDate)
        ) ?? monthDate
        let today = calendar.startOfDay(for: now)
        var due: Decimal = 0
        var paid: Decimal = 0
        var outstanding: Decimal = 0
        var overdue: Decimal = 0
        var pendingCount = 0
        for snapshot in snapshots where !snapshot.skipped
            && calendar.isDate(snapshot.dueDate, equalTo: monthDate, toGranularity: .month) {
            if snapshot.amountPending {
                pendingCount += 1
                continue
            }
            due += snapshot.amount
            paid += snapshot.paid
            let rem = remaining(amount: snapshot.amount, paid: snapshot.paid)
            outstanding += rem
            if rem > 0, calendar.startOfDay(for: snapshot.dueDate) < today {
                overdue += rem
            }
        }
        return MonthlyBillTotals(
            month: month,
            due: due,
            paid: paid,
            outstanding: outstanding,
            overdue: overdue,
            pendingAmountCount: pendingCount
        )
    }

    static func dashboardSummary(
        snapshots: [DashboardBillSnapshot],
        now: Date,
        calendar: Calendar
    ) -> DashboardSummary {
        let today = calendar.startOfDay(for: now)
        var currentMonthOutstanding: Decimal = 0
        var overdueOutstanding: Decimal = 0
        var allOutstanding: Decimal = 0
        var pendingAmountCount = 0
        var nextDueDate: Date?

        for snapshot in snapshots where !snapshot.skipped {
            if snapshot.amountPending {
                pendingAmountCount += 1
                if calendar.startOfDay(for: snapshot.dueDate) >= today,
                   nextDueDate.map({ snapshot.dueDate < $0 }) ?? true {
                    nextDueDate = snapshot.dueDate
                }
                continue
            }

            let remaining = remaining(amount: snapshot.amount, paid: snapshot.paid)
            guard remaining > 0 else { continue }
            allOutstanding += remaining
            if calendar.isDate(snapshot.dueDate, equalTo: now, toGranularity: .month) {
                currentMonthOutstanding += remaining
            }
            if calendar.startOfDay(for: snapshot.dueDate) < today {
                overdueOutstanding += remaining
            } else if nextDueDate.map({ snapshot.dueDate < $0 }) ?? true {
                nextDueDate = snapshot.dueDate
            }
        }

        return DashboardSummary(
            currentMonthOutstanding: currentMonthOutstanding,
            overdueOutstanding: overdueOutstanding,
            allOutstanding: allOutstanding,
            pendingAmountCount: pendingAmountCount,
            nextDueDate: nextDueDate
        )
    }
}

struct DashboardBillSnapshot: Sendable {
    let amount: Decimal
    let paid: Decimal
    let dueDate: Date
    let amountPending: Bool
    let skipped: Bool
}

struct DashboardSummary: Equatable, Sendable {
    let currentMonthOutstanding: Decimal
    let overdueOutstanding: Decimal
    let allOutstanding: Decimal
    let pendingAmountCount: Int
    let nextDueDate: Date?
}

struct BillStatisticsSnapshot: Sendable {
    let amount: Decimal
    let paid: Decimal
    let dueDate: Date
    let amountPending: Bool
    let skipped: Bool

    init(amount: Decimal, paid: Decimal, dueDate: Date, amountPending: Bool, skipped: Bool) {
        self.amount = amount
        self.paid = paid
        self.dueDate = dueDate
        self.amountPending = amountPending
        self.skipped = skipped
    }
}

struct MonthlyBillTotals: Equatable, Identifiable {
    let month: Date
    let due: Decimal
    let paid: Decimal
    let outstanding: Decimal
    let overdue: Decimal
    let pendingAmountCount: Int
    var id: Date { month }
}

/// V1 历史账单 →「不可变 legacy schedule segment」的统一身份规范化规则。
/// SwiftData V1→V2 迁移与 v1 JSON 备份导入共用同一入口，保证两条路径的排序、编号、
/// 日期保留和 segment 边界完全一致（不套当前规则、不改写真实日期、不撞 index）。
/// 纯值逻辑，不依赖具体 SwiftData 模型类型（迁移用 V1_5 模型、导入用 V2 模型都能调用）。
enum LegacyScheduleSegment {
    struct BillIdentity: Equatable {
        let occurrenceIndex: Int
        let occurrenceKey: String
        let scheduledDueDate: Date
    }

    struct Assignment: Equatable {
        let id: UUID
        let identity: BillIdentity
    }

    struct FreshSegment: Equatable {
        let assignments: [Assignment]
        let baseIndex: Int
        let effectiveDate: Date
    }

    static func occurrenceKey(planID: UUID, index: Int) -> String {
        "\(planID.uuidString):\(index)"
    }

    /// segment 尚未建立的计划（迁移、全新 v1 导入）：历史账单按 (dueDate, id) 稳定排序，
    /// 从 index 0 顺序编号、保留真实到期日；同时给出新规则应从哪里独立起算：
    /// baseIndex = 历史账单数，effectiveDate = max(startDate, 最后一笔历史账单次日)。
    static func freshSegment(
        planID: UUID,
        planStartDate: Date,
        bills: [(id: UUID, dueDate: Date)],
        calendar: Calendar
    ) -> FreshSegment {
        let sorted = stableSorted(bills)
        var assignments: [Assignment] = []
        var latest: Date?
        for (offset, bill) in sorted.enumerated() {
            assignments.append(Assignment(
                id: bill.id,
                identity: BillIdentity(
                    occurrenceIndex: offset,
                    occurrenceKey: occurrenceKey(planID: planID, index: offset),
                    scheduledDueDate: bill.dueDate
                )
            ))
            if latest.map({ bill.dueDate > $0 }) ?? true { latest = bill.dueDate }
        }
        let effectiveDate: Date
        if let latest {
            let nextDay = calendar.date(byAdding: .day, value: 1, to: latest) ?? planStartDate
            effectiveDate = max(planStartDate, nextDay)
        } else {
            effectiveDate = planStartDate
        }
        return FreshSegment(assignments: assignments, baseIndex: sorted.count, effectiveDate: effectiveDate)
    }

    /// 导入到**已存在 V2 计划**的历史账单：赋予稳定、唯一、且**不阻塞当前 segment**的 legacy 身份。
    /// 用负数 index 段（低于现有最小 index）——reconcile 的前向生成只产生 >= 0 的 index，
    /// 因此负 index 永不与之冲突、也不会占用其序号导致漏生成；不改动计划已有的 schedule segment。
    static func nonBlockingIdentities(
        planID: UUID,
        bills: [(id: UUID, dueDate: Date)],
        existingIndexFloor floor: Int,
        calendar: Calendar
    ) -> [Assignment] {
        let sorted = stableSorted(bills)
        let start = min(floor, 0) - 1
        return sorted.enumerated().map { offset, bill in
            let index = start - offset
            return Assignment(
                id: bill.id,
                identity: BillIdentity(
                    occurrenceIndex: index,
                    occurrenceKey: occurrenceKey(planID: planID, index: index),
                    scheduledDueDate: bill.dueDate
                )
            )
        }
    }

    private static func stableSorted(
        _ bills: [(id: UUID, dueDate: Date)]
    ) -> [(id: UUID, dueDate: Date)] {
        bills.sorted { ($0.dueDate, $0.id.uuidString) < ($1.dueDate, $1.id.uuidString) }
    }
}
