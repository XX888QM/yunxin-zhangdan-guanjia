import Foundation

enum BillStatus: Equatable {
    case pendingAmount
    case unpaid
    case partial
    case paid
    case overdue
}

struct RecurrenceRule: Equatable, Sendable {
    let startDate: Date
    let unit: RecurrenceUnit
    let interval: Int
}

enum RecurrenceCalculator {
    static func occurrences(
        rule: RecurrenceRule,
        onOrAfter lowerBound: Date,
        through upperBound: Date,
        limit: Int,
        calendar: Calendar
    ) -> [Date] {
        guard rule.interval > 0, limit > 0 else { return [] }
        var result: [Date] = []
        var index = 0
        while result.count < limit, let date = occurrence(rule: rule, index: index, calendar: calendar) {
            if date > upperBound { break }
            if date >= lowerBound { result.append(date) }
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
        guard rule.interval > 0 else { return nil }
        var index = 0
        while index < 100_000, let date = occurrence(rule: rule, index: index, calendar: calendar) {
            if date >= lowerBound { return date }
            if rule.unit == .none { return nil }
            index += 1
        }
        return nil
    }

    private static func occurrence(rule: RecurrenceRule, index: Int, calendar: Calendar) -> Date? {
        let step = index * rule.interval
        switch rule.unit {
        case .none: return index == 0 ? rule.startDate : nil
        case .day: return calendar.date(byAdding: .day, value: step, to: rule.startDate)
        case .week: return calendar.date(byAdding: .weekOfYear, value: step, to: rule.startDate)
        case .month: return clampedDate(from: rule.startDate, addingMonths: step, calendar: calendar)
        case .year: return clampedDate(from: rule.startDate, addingYears: step, calendar: calendar)
        }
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
    ) -> Date {
        let monthStart = calendar.date(
            from: calendar.dateComponents([.year, .month], from: billingMonth)
        )!
        let offset = dueDay > statementDay ? 0 : 1
        let targetMonth = calendar.date(byAdding: .month, value: offset, to: monthStart)!
        let lastDay = calendar.range(of: .day, in: .month, for: targetMonth)!.count
        var components = calendar.dateComponents([.year, .month], from: targetMonth)
        components.day = min(dueDay, lastDay)
        return calendar.date(from: components)!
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
