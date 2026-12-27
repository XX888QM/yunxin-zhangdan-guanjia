import SwiftUI

// 1.0.12：引导页快速加卡和账单表单共用的输入控件与日期规则。

/// 「每月几号」→ 具体日期。
enum DayOfMonth {
    static let all = Array(1...31)

    static func firstDueDate(statementDay: Int, daysAfter: Int, today: Date, calendar: Calendar) -> Date? {
        // 从今天倒推最早可用的账单日，60 天可能跨过三个自然月。
        guard all.contains(statementDay), PlanRepaymentRules.dueDaysAfterStatementRange.contains(daysAfter),
              let earliest = calendar.date(byAdding: .day, value: -daysAfter, to: calendar.startOfDay(for: today))
        else { return nil }
        let statement = nextDate(day: statementDay, onOrAfter: earliest, calendar: calendar)
        return calendar.date(byAdding: .day, value: daysAfter, to: statement)
    }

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
        if parsed.hasDateConflict {
            result.skippedAmount = parsed.statementAmount != nil
            return result
        }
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

extension ParsedBillText {
    /// 单期补填或修改时，先核对当前选中的还款日，再同时更新可见字段。
    func fillAmountFields(
        for selectedDate: Date, category: BillCategory,
        statementDay: Int? = nil, dueDaysAfterStatement: Int? = nil, scheduledDay: Int? = nil,
        amount: inout String, minimum: inout String, calendar: Calendar = .current
    ) -> String? {
        if hasDateConflict {
            return "识别到的账单日期不明确，未更改原有内容。请核对日期后再填写。"
        }
        if let dueDate, !calendar.isDate(dueDate, inSameDayAs: selectedDate) {
            return "识别到的日期与本期到期日不一致，未更改原有内容。请核对后再填写。"
        }
        if !matchesStatement(
            for: selectedDate, statementDay: statementDay, dueDaysAfterStatement: dueDaysAfterStatement,
            scheduledDay: scheduledDay, calendar: calendar
        ) {
            return "识别到的账单日期与本期不一致，未更改原有内容。请核对后再填写。"
        }
        if let statementAmount { amount = NSDecimalNumber(decimal: statementAmount).stringValue }
        if category == .creditCard, let minimumPayment { minimum = NSDecimalNumber(decimal: minimumPayment).stringValue }
        return nil
    }

    private func matchesStatement(
        for selectedDate: Date, statementDay: Int?, dueDaysAfterStatement: Int?, scheduledDay: Int?, calendar: Calendar
    ) -> Bool {
        guard let statement = statementDate ?? statementMonth else { return true }
        let due = calendar.startOfDay(for: selectedDate)
        let precision: Calendar.Component = statementDate == nil ? .month : .day
        let expected: Date?
        if let days = dueDaysAfterStatement, PlanRepaymentRules.dueDaysAfterStatementRange.contains(days) {
            expected = calendar.date(byAdding: .day, value: -days, to: due)
        } else if let statementDay, DayOfMonth.all.contains(statementDay) {
            expected = BillRules.statementDate(
                forDueDate: due, statementDay: statementDay, scheduledDay: scheduledDay, calendar: calendar
            )
        } else {
            if dueDate != nil { return true }
            guard let earliest = calendar.date(byAdding: .month, value: -1, to: due) else { return false }
            return statement <= due && calendar.compare(statement, to: earliest, toGranularity: precision) != .orderedAscending
        }
        guard let expected else { return false }
        return calendar.isDate(statement, equalTo: expected, toGranularity: precision)
    }
}

@MainActor
private func hideKeyboard() {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
}

extension View {
    func stopsEditing(onChangeOf dates: [Date]) -> some View {
        id(dates)
    }
}

/// 「每月几号」选择：1–31 号，0 表示没选（显示 noneLabel）。
/// 用推入的整页列表，不用弹出菜单：32 项的菜单在大字下只露出十来项，长辈找不到后面的号。
struct DayOfMonthPicker: View {
    let title: String
    let noneLabel: String
    @Binding var day: Int
    @State private var isChoosing = false

    var body: some View {
        Button {
            hideKeyboard()
            isChoosing = true
        } label: {
            HStack(spacing: 8) {
                LabeledContent {
                    Text(day == 0 ? noneLabel : "\(day) 号").foregroundStyle(AppStyle.secondary)
                } label: {
                    Text(title).foregroundStyle(AppStyle.ink)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                AppIcon("chevron-right", size: 16).foregroundStyle(AppStyle.secondary)
            }
            .contentShape(Rectangle())
        }
        .sheet(isPresented: $isChoosing) {
            NavigationStack {
                List {
                    Picker(title, selection: Binding(get: { day }, set: { day = $0; isChoosing = false })) {
                        Text(noneLabel).tag(0)
                        ForEach(DayOfMonth.all, id: \.self) { Text("\($0) 号").tag($0) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
                .appListStyle()
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { isChoosing = false }
                    }
                }
            }
        }
    }
}

/// 银行、到期事项的常用名称。随字号调整列数，保留完整名称。
struct QuickChoiceGrid: View {
    static let banks = [
        "招商银行", "工商银行", "建设银行", "农业银行", "中国银行", "交通银行",
        "中信银行", "浦发银行", "平安银行", "广发银行", "兴业银行", "民生银行"
    ]

    let options: [String]
    let selected: String?
    let onSelect: (String) -> Void
    @ScaledMetric(relativeTo: .subheadline) private var minimumWidth: CGFloat = 92

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: minimumWidth), spacing: 8)], spacing: 8) {
            ForEach(options, id: \.self) { option in
                let isSelected = option == selected
                Button {
                    hideKeyboard()
                    onSelect(option)
                } label: {
                    HStack(spacing: 3) {
                        if isSelected { AppIcon("check", size: 15) }
                        Text(option)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.subheadline.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? AppStyle.accent : AppStyle.ink)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(isSelected ? AppStyle.tintSurface : AppStyle.canvas, in: RoundedRectangle(cornerRadius: 10))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(isSelected ? AppStyle.accent : AppStyle.line, lineWidth: 1)
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 10))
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
    /// 保存前只预览规则，实际排程以保存后的待发列表为准。
    func firstReminderDate(for snapshot: BillReminderSnapshot, after now: Date = Date()) -> Date? {
        plans(for: snapshot).map(\.fireDate).filter { $0 > now }.min()
    }

    /// 对账成功后只核对首期，不能拿下一期的提前提醒当作本期的逾期提醒。
    func firstReminderReceipt(
        for plan: BillPlan, report: NotificationReconcileReport,
        after now: Date = Date(), calendar: Calendar = .current
    ) async -> (text: String, scheduled: Bool) {
        guard let bill = plan.bills.min(by: { $0.occurrenceIndex < $1.occurrenceIndex }), bill.isOpen else {
            return ("暂无待提醒的首期账单", false)
        }
        let status = OccurrenceReminderStatus(
            snapshot: BillReminderSnapshot(bill: bill), upcoming: await upcomingBillReminders(limit: 200),
            overdueFrequency: currentPreferences().overdueFrequency, now: now, calendar: calendar
        )
        if let first = status.next {
            let time = ReminderSettingsView.timeText(first.fireDate, calendar: calendar)
            let text = "首次提醒 \(time) · \(first.kind.title)"
            switch status.due {
            case .scheduled: return (text, true)
            case .passed: return ("到期提醒时间已过。\(text)", true)
            case .missing: return ("\(text)。到期当天的提醒暂未安排", true)
            }
        }
        if status.overdueRemindersOff {
            return ("本期提醒时间已过，逾期提醒已关闭", false)
        }
        return (report.droppedCount > 0 ? "近期账单较多，本期暂未安排提醒" : "本期暂无提醒", false)
    }
}
