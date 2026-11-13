import SwiftUI

// 1.0.12：引导页快速加卡和账单表单共用的输入控件与日期规则。

/// 「每月几号」→ 具体日期。
enum DayOfMonth {
    static let all = Array(1...31)

    /// 今天或以后第一期的还款日：本月没有「day 号」（11 月选 31 号）就是本月最后一天，不整月跳过；
    /// 这时规则锚点要放到更早的月份（见 `ruleAnchor`），以后每月才仍按 31 号生成。
    static func nextDate(day: Int, onOrAfter today: Date, calendar: Calendar) -> Date {
        let today = calendar.startOfDay(for: today)
        for monthOffset in 0...1 {
            guard let month = calendar.date(byAdding: .month, value: monthOffset, to: today),
                  let start = calendar.date(from: calendar.dateComponents([.year, .month], from: month)),
                  let length = calendar.range(of: .day, in: .month, for: start)?.count,
                  let date = calendar.date(byAdding: .day, value: min(day, length) - 1, to: start),
                  date >= today else { continue }
            return date
        }
        return today
    }

    /// 首期被钳到月末（选 31 号、首期 11月30日）时的规则锚点：往前推整数个周期、真有「day 号」的那天（10月31日），
    /// 以及锚点到首期之间要跳过的期数。保存时用锚点作首次日期并 `installNewPlan(skipPastPeriods: true)`，
    /// 分期总期数要加上跳过的期数。首期本来就是「day 号」时返回 nil。
    static func ruleAnchor(
        day: Int,
        firstDue: Date,
        intervalMonths: Int,
        calendar: Calendar
    ) -> (date: Date, skipped: Int)? {
        guard calendar.component(.day, from: firstDue) != day,
              let firstMonth = calendar.date(from: calendar.dateComponents([.year, .month], from: firstDue)) else {
            return nil
        }
        let step = max(1, intervalMonths)
        for skipped in 1...12 {
            guard let start = calendar.date(byAdding: .month, value: -step * skipped, to: firstMonth),
                  let length = calendar.range(of: .day, in: .month, for: start)?.count,
                  day <= length,
                  let date = calendar.date(byAdding: .day, value: day - 1, to: start) else { continue }
            return (date, skipped)
        }
        return nil
    }

    /// 表单保存时用的首次日期：新建并按「每月几号」填时，按选的号推算（没选返回 nil）；
    /// 编辑老计划、或用户填了精确日期时，原样用表单里的日期，不重新推算，避免已有账期序号漂移。
    static func resolvedStartDate(
        usesDueDay: Bool,
        dueDay: Int,
        isExact: Bool,
        startDate: Date,
        today: Date,
        calendar: Calendar
    ) -> Date? {
        guard usesDueDay, !isExact else { return startDate }
        guard DayOfMonth.all.contains(dueDay) else { return nil }
        return nextDate(day: dueDay, onOrAfter: today, calendar: calendar)
    }
}

/// 信用卡「粘贴短信 / 截图识别」结果怎么填进新建表单。
struct CardPrefill: Equatable {
    var title: String?
    var bankCardNumber: String?
    var amountText: String?
    var dueDay: Int?
    /// 识别出的还款日在今天或以后：直接当首次还款日。
    var exactStartDate: Date?
    var statementDay: Int?
    /// 识别出了金额，但还款日已过或没认出还款日，所以金额没填。
    var skippedAmount = false

    /// 只有还款日不早于今天时才填金额：过期短信的金额填进去会变成下一期的金额，出账那天也不会再提醒填。
    static func make(from parsed: ParsedBillText, currentTitle: String, today: Date, calendar: Calendar) -> CardPrefill {
        var result = CardPrefill()
        if currentTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let bank = parsed.bankName {
            result.title = bank + "信用卡"
        }
        result.bankCardNumber = parsed.cardLastFour
        if let statement = parsed.statementDate {
            result.statementDay = calendar.component(.day, from: statement)
        }
        if let due = parsed.dueDate {
            result.dueDay = calendar.component(.day, from: due)
            let dueDay = calendar.startOfDay(for: due)
            if dueDay >= calendar.startOfDay(for: today) {
                result.exactStartDate = dueDay
                result.amountText = parsed.statementAmount.map { NSDecimalNumber(decimal: $0).stringValue }
            }
        }
        result.skippedAmount = parsed.statementAmount != nil && result.amountText == nil
        return result
    }
}

/// 「每月几号」选择：1–31 号，0 表示没选（显示 noneLabel）。
/// 用推入的整页列表，不用弹出菜单：32 项的菜单在大字下只露出十来项，长辈找不到后面的号。
struct DayOfMonthPicker: View {
    let title: String
    let noneLabel: String
    @Binding var day: Int

    var body: some View {
        Picker(title, selection: $day) {
            Text(noneLabel).tag(0)
            ForEach(DayOfMonth.all, id: \.self) { Text("\($0) 号").tag($0) }
        }
        .pickerStyle(.navigationLink)
    }
}

/// 3 列大格子单选（银行、到期事项常用名称）；选中打勾并加主色描边。放在 Form 行里时每格可单独点。
struct QuickChoiceGrid: View {
    static let banks = [
        "招商银行", "工商银行", "建设银行", "农业银行", "中国银行", "交通银行",
        "中信银行", "浦发银行", "平安银行", "广发银行", "兴业银行", "民生银行"
    ]

    let options: [String]
    let selected: String?
    let onSelect: (String) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let columns = Array(
            repeating: GridItem(.flexible(), spacing: 8),
            count: dynamicTypeSize.isAccessibilitySize ? 2 : 3
        )
        LazyVGrid(columns: columns, spacing: 8) {
            ForEach(options, id: \.self) { option in
                let isSelected = option == selected
                Button { onSelect(option) } label: {
                    HStack(spacing: 4) {
                        if isSelected { Image(systemName: "checkmark.circle.fill") }
                        Text(option)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    .font(.subheadline.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? Color.accentColor : .primary)
                    .padding(.horizontal, 4)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(isSelected ? Color.accentColor : .clear, lineWidth: 2)
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .accessibilityIdentifier("quickChoice.option")
            }
        }
        .padding(.vertical, 4)
    }
}

extension NotificationScheduler {
    /// 新加的账单第一次会在什么时候提醒：所有未结清期数里、还没过的最早一条；按提醒规则推算，
    /// 不读系统待发列表，也不保证系统一定送达。没有要发的提醒（如逾期提醒设为「关闭」）返回 nil。
    func firstReminderDate(for plan: BillPlan, after now: Date = Date()) -> Date? {
        plan.bills.filter(\.isOpen)
            .compactMap { firstReminderDate(for: BillReminderSnapshot(bill: $0), after: now) }
            .min()
    }

    func firstReminderDate(for snapshot: BillReminderSnapshot, after now: Date = Date()) -> Date? {
        plans(for: snapshot).map(\.fireDate).filter { $0 > now }.min()
    }

    /// 「第一次提醒 11月13日 周五 09:00」；还款日就是今天、今天的提醒已过时，第一条其实是明天的逾期提醒，要说清楚。
    static func firstReminderText(_ first: Date, due: Date, calendar: Calendar = .current) -> String {
        let time = ReminderSettingsView.timeText(first, calendar: calendar)
        guard calendar.isDateInToday(due), calendar.startOfDay(for: first) > calendar.startOfDay(for: due) else {
            return "首次提醒 \(time)"
        }
        return "还款日为今天，今日提醒时间已过；如未还款，将于 \(time) 发送逾期提醒"
    }
}
