import Foundation

/// 还款日规则。
enum DueDayRule: Sendable, Equatable {
    /// 每月固定几号还款（1...31，超出当月天数时取当月最后一天）。
    case fixedDay(Int)
    /// 账单日后第 N 天还款（1...60）。
    case daysAfterStatement(Int)
}

struct InterestFreeCardInput: Sendable, Equatable {
    let id: UUID
    let name: String
    /// 每月账单日 1...31。
    let statementDay: Int
    let dueRule: DueDayRule
}

struct InterestFreeResult: Sendable, Equatable {
    let cardID: UUID
    let name: String
    /// 本笔消费所在账单的出账日（当天 0 点）。
    let statementDate: Date
    /// 该账单的还款日（当天 0 点）。
    let dueDate: Date
    /// 免息天数 = 还款日 − 刷卡日（自然日差，不 +1）。
    let interestFreeDays: Int
}

/// 估算「今天刷这张卡，最长免息多少天」并给多张卡排名。
///
/// 各银行规则不同，以下为统一假设，界面应标注「估算，以银行为准」：
/// - 账单日大于当月天数时取当月最后一天（31 日账单在 2 月为 28/29 日）。
/// - 账单日当天的消费计入当天出账的账单（常见做法）；账单日之后的消费计入下月账单。
/// - `fixedDay(d)`：还款日为账单日之后（严格晚于）第一个「d 号」（d 同样按当月天数钳制）。
///   例：账单日 5 号 + 固定 23 号 → 当月 23 号；账单日 25 号 + 固定 15 号 → 下月 15 号。
/// - `daysAfterStatement(n)`：还款日 = 账单日 + n 天。
/// - 免息天数 = 还款日 − 刷卡日的自然日差（不 +1，即刷卡次日起算到还款日当天）。
/// - 任何参数越界（账单日/固定还款日不在 1...31，间隔天数不在 1...60）返回 nil。
enum InterestFreeCalculator {
    static func result(
        for card: InterestFreeCardInput,
        purchaseDate: Date,
        calendar: Calendar
    ) -> InterestFreeResult? {
        guard (1...31).contains(card.statementDay) else { return nil }
        let purchaseDay = calendar.startOfDay(for: purchaseDate)
        guard let thisStatement = clamped(card.statementDay, monthOffset: 0, of: purchaseDay, calendar: calendar) else {
            return nil
        }
        let statement: Date
        if purchaseDay <= thisStatement {
            statement = thisStatement
        } else if let next = clamped(card.statementDay, monthOffset: 1, of: purchaseDay, calendar: calendar) {
            statement = next
        } else {
            return nil
        }
        guard let due = dueDate(forStatementDate: statement, rule: card.dueRule, calendar: calendar),
              let days = calendar.dateComponents([.day], from: purchaseDay, to: due).day
        else { return nil }
        return InterestFreeResult(
            cardID: card.id,
            name: card.name,
            statementDate: statement,
            dueDate: due,
            interestFreeDays: days
        )
    }

    /// 免息天数从长到短排序，相同时按名称升序；无效输入的卡片被丢弃。
    static func ranked(
        _ cards: [InterestFreeCardInput],
        purchaseDate: Date,
        calendar: Calendar
    ) -> [InterestFreeResult] {
        cards.compactMap { result(for: $0, purchaseDate: purchaseDate, calendar: calendar) }
            .sorted {
                $0.interestFreeDays != $1.interestFreeDays
                    ? $0.interestFreeDays > $1.interestFreeDays
                    : $0.name < $1.name
            }
    }

    static func dueDate(forStatementDate statementDate: Date, rule: DueDayRule, calendar: Calendar) -> Date? {
        let statement = calendar.startOfDay(for: statementDate)
        switch rule {
        case .fixedDay(let day):
            guard (1...31).contains(day) else { return nil }
            guard let sameMonth = clamped(day, monthOffset: 0, of: statement, calendar: calendar) else { return nil }
            return sameMonth > statement ? sameMonth : clamped(day, monthOffset: 1, of: statement, calendar: calendar)
        case .daysAfterStatement(let days):
            guard (1...60).contains(days) else { return nil }
            return calendar.date(byAdding: .day, value: days, to: statement)
        }
    }

    /// `date` 所在月偏移 `monthOffset` 个月后，该月的第 `day` 天（超出则取最后一天）。
    private static func clamped(_ day: Int, monthOffset: Int, of date: Date, calendar: Calendar) -> Date? {
        guard let monthStart = calendar.date(from: calendar.dateComponents([.year, .month], from: date)),
              let target = calendar.date(byAdding: .month, value: monthOffset, to: monthStart),
              let range = calendar.range(of: .day, in: .month, for: target)
        else { return nil }
        return calendar.date(byAdding: .day, value: min(day, range.count) - 1, to: target)
    }
}
