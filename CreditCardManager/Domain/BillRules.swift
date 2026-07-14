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
        let anchorParts = calendar.dateComponents(
            [.month, .day, .hour, .minute, .second],
            from: anchor
        )
        guard let month = anchorParts.month,
              let day = anchorParts.day,
              let targetYearDate = calendar.date(byAdding: .year, value: years, to: anchor) else {
            return nil
        }
        let targetYear = calendar.dateComponents([.era, .year], from: targetYearDate)
        var targetMonth = month
        var targetMonthStart: Date?
        while targetMonth > 0, targetMonthStart == nil {
            var monthStart = targetYear
            monthStart.month = targetMonth
            monthStart.day = 1
            if let candidate = calendar.date(from: monthStart) {
                let parts = calendar.dateComponents([.era, .year, .month], from: candidate)
                if parts.era == targetYear.era,
                   parts.year == targetYear.year,
                   parts.month == targetMonth {
                    targetMonthStart = candidate
                }
            }
            if targetMonthStart == nil { targetMonth -= 1 }
        }
        guard let targetMonthStart,
              let range = calendar.range(of: .day, in: .month, for: targetMonthStart) else {
            return nil
        }
        var target = targetYear
        target.month = targetMonth
        target.day = min(day, range.count)
        target.hour = anchorParts.hour
        target.minute = anchorParts.minute
        target.second = anchorParts.second
        return calendar.date(from: target)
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
}
