import Foundation

enum BillStatus: Equatable {
    case unpaid
    case partial
    case paid
    case overdue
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
        calendar: Calendar
    ) -> BillStatus {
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
