import Accessibility
import Charts
import SwiftData
import SwiftUI

enum BudgetPreference {
    static let key = "monthlyBudget"

    static func amount(from storedValue: Double) -> Decimal {
        guard storedValue.isFinite, storedValue >= 0 else { return 0 }
        // 保留既有 Double 偏好，通过十进制文本转换，避免把浮点尾数带入金额计算。
        return Decimal(string: String(storedValue), locale: Locale(identifier: "en_US_POSIX")) ?? 0
    }
}

/// 本月明细（原「统计」Tab）：由待办页状态卡的「本月明细 ›」push 进来，自己不包 NavigationStack。
struct StatisticsView: View {
    let notificationScheduler: NotificationScheduler
    @Query(sort: \Bill.dueDate) private var bills: [Bill]
    @AppStorage(BudgetPreference.key) private var monthlyBudget = 0.0
    @FocusState private var budgetFocused: Bool
    @State private var showsAddBill = false
    @ScaledMetric(relativeTo: .body) private var iconSize: CGFloat = 36

    private var budgetAmount: Decimal { BudgetPreference.amount(from: monthlyBudget) }

    var body: some View {
        // 每次刷新只把全部账单统计一遍；以前每个数字各算一遍，账单多了打开统计页会顿。
        let stats = StatisticsData(bills: bills)
        List {
            if bills.isEmpty {
                ContentUnavailableView {
                    Label("还没有账单", systemImage: "chart.bar")
                } description: {
                    Text("添加账单后，这里会显示本月还款情况")
                } actions: {
                    Button("添加账单") { showsAddBill = true }
                }
                .accessibilityIdentifier("statistics.empty")
            } else {
                Section {
                    monthCard(stats)
                    budgetInput
                    if budgetAmount > 0 {
                        budgetResult(stats)
                    }
                }
                if let review = Self.reviewLine(bills: bills, now: Date(), calendar: .current) {
                    Section {
                        Text(review)
                            .font(.subheadline)
                            .accessibilityIdentifier("statistics.review")
                    }
                }
                if !stats.categoryTotals.isEmpty {
                    Section("本月按分类") {
                        let total = stats.categoryTotals.reduce(Decimal.zero) { $0 + $1.amount }
                        ForEach(stats.categoryTotals, id: \.category) { item in
                            categoryRow(item.category, amount: item.amount, total: total)
                        }
                    }
                }
                if stats.recentMonths.filter({ $0.due > 0 || $0.paid > 0 }).count >= 2 {
                    Section("近半年") { recentChart(stats) }
                }
            }
        }
        .navigationTitle("本月明细")
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                if budgetFocused {
                    Spacer()
                    Button("完成") { budgetFocused = false }
                        .accessibilityIdentifier("settings.budget.done")
                }
            }
        }
        .fullScreenCover(isPresented: $showsAddBill) {
            NavigationStack {
                AddBillFlowView(notificationScheduler: notificationScheduler) {
                    showsAddBill = false
                }
            }
        }
    }

    // MARK: - 本月卡

    private func monthCard(_ stats: StatisticsData) -> some View {
        let totals = stats.currentTotals
        return VStack(alignment: .leading, spacing: 10) {
            Text(headline(stats))
                .font(.title2.bold())
            if totals.due > 0 {
                ProgressView(value: min(amountDouble(totals.paid) / amountDouble(totals.due), 1))
                    .tint(AppStatusColor.paid)
                Text("已还 \(AppFormat.currency(totals.paid)) / 共 \(AppFormat.currency(totals.due))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if stats.overdueCount > 0 {
                Label(
                    "已逾期 \(stats.overdueCount) 笔 \(AppFormat.currency(stats.overdueOutstanding))",
                    systemImage: "exclamationmark.circle.fill"
                )
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppStatusColor.overdue)
            }
            if totals.pendingAmountCount > 0 {
                Label("\(totals.pendingAmountCount) 笔金额待填", systemImage: "square.and.pencil")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppStatusColor.soon)
            }
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("statistics.conclusion")
    }

    /// 和首页状态卡同一口径：本月剩下的加上以前月份逾期没还的。
    private func headline(_ stats: StatisticsData) -> String {
        if stats.outstandingNow > 0 { return "本月还要还 \(AppFormat.currency(stats.outstandingNow))" }
        return stats.currentTotals.due == 0 ? "本月还没有要还的账单" : "本月账单都还清了"
    }

    private var budgetInput: some View {
        LabeledContent("本月准备还款") {
            HStack(spacing: 2) {
                Text("¥").foregroundStyle(.secondary)
                // 0 表示没填：显示占位「选填」而不是「0」。
                TextField("选填", value: Binding<Double?>(
                    get: { monthlyBudget > 0 ? monthlyBudget : nil },
                    set: { monthlyBudget = $0 ?? 0 }
                ), format: .number)
                    .keyboardType(.decimalPad)
                    .focused($budgetFocused)
                    .multilineTextAlignment(.trailing)
                    .frame(minWidth: 60, maxWidth: 140)
                    .accessibilityIdentifier("settings.budget")
            }
        }
    }

    /// 口径沿用 1.0.11「还款目标」：本月应还和填的金额比，只换了叫法。
    private func budgetResult(_ stats: StatisticsData) -> some View {
        let due = stats.currentTotals.due
        let over = due > budgetAmount
        return VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    Text("本月应还 \(AppFormat.currency(due))")
                    Spacer()
                    Text("准备还款 \(AppFormat.currency(budgetAmount))").foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("本月应还 \(AppFormat.currency(due))")
                    Text("准备还款 \(AppFormat.currency(budgetAmount))").foregroundStyle(.secondary)
                }
            }
            .font(.subheadline)
            ProgressView(value: min(amountDouble(due / budgetAmount), 1))
                .tint(over ? AppStatusColor.overdue : .accentColor)
            if over {
                Text("本月应还比准备还款多 \(AppFormat.currency(due - budgetAmount))")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppStatusColor.overdue)
            } else {
                Text("本月应还没超过准备还款")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("statistics.budget")
    }

    // MARK: - 分类与近半年

    private func categoryRow(_ category: BillCategory, amount: Decimal, total: Decimal) -> some View {
        let share = total > 0 ? amountDouble(amount / total) : 0
        return HStack(spacing: 12) {
            BillCategoryIcon(category: category, size: iconSize)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(category.title)
                    Spacer()
                    Text(AppFormat.currency(amount))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
                ProgressView(value: share)
                    .tint(.accentColor)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(category.title)，\(spokenCurrency(amount))，占 \(Int((share * 100).rounded()))%")
    }

    private func recentChart(_ stats: StatisticsData) -> some View {
        Chart {
            ForEach(stats.recentMonths) { totals in
                BarMark(
                    x: .value("月份", monthLabel(totals.month)),
                    y: .value("金额", amountDouble(totals.due))
                )
                .position(by: .value("类型", "应还"))
                .foregroundStyle(by: .value("类型", "应还"))
                .accessibilityLabel("\(monthLabel(totals.month))应还")
                .accessibilityValue(spokenCurrency(totals.due))
                BarMark(
                    x: .value("月份", monthLabel(totals.month)),
                    y: .value("金额", amountDouble(totals.paid))
                )
                .position(by: .value("类型", "已还"))
                .foregroundStyle(by: .value("类型", "已还"))
                .accessibilityLabel("\(monthLabel(totals.month))已还")
                .accessibilityValue(spokenCurrency(totals.paid))
            }
        }
        .frame(height: 220)
        .accessibilityLabel("近半年应还与已还，\(stats.recentMonths.map { "\(monthLabel($0.month))应还\(AppFormat.currency($0.due))，已还\(AppFormat.currency($0.paid))" }.joined(separator: "；"))")
        .accessibilityChartDescriptor(MonthlyChartAudioDescriptor(
            values: stats.recentMonths.map {
                MonthlyChartAudioValue(
                    month: monthLabel($0.month),
                    due: amountDouble($0.due),
                    paid: amountDouble($0.paid)
                )
            }
        ))
        .accessibilityIdentifier("statistics.chart")
    }

    private func monthLabel(_ date: Date) -> String {
        "\(Calendar.current.component(.month, from: date))月"
    }

    private func amountDouble(_ amount: Decimal) -> Double {
        (amount as NSDecimalNumber).doubleValue
    }

    /// 「上月 N 笔按期还清 · 已连续 M 个月无逾期」；上月没有账单时返回 nil。
    static func reviewLine(bills: [Bill], now: Date, calendar: Calendar) -> String? {
        guard let monthStart = calendar.dateInterval(of: .month, for: now)?.start,
              let lastMonth = calendar.date(byAdding: .month, value: -1, to: monthStart) else { return nil }
        // 复盘只看已结束的月份，本月及未来账期（每个计划预排 12 期）不必映射。
        let inputs = bills
            .filter { !$0.isReminderItem && !$0.isSkipped && $0.dueDate < monthStart }
            .map { bill in
                ReviewBillInput(
                    dueDate: bill.dueDate,
                    amount: bill.amount,
                    isSkipped: bill.isSkipped,
                    amountPending: bill.amountPending,
                    graceDays: 0,
                    payments: bill.payments
                        .filter { !$0.isVoided }
                        .map { ReviewPaymentInput(amount: $0.amount, paidAt: $0.paidAt) }
                )
            }
        let review = RepaymentReview.review(month: lastMonth, bills: inputs, now: now, calendar: calendar)
        guard review.totalCount > 0 else { return nil }
        let streak = RepaymentReview.onTimeStreakMonths(bills: inputs, now: now, calendar: calendar)
        var text = "上月 \(review.onTimeCount) 笔按期还清"
        if streak > 0 { text += " · 已连续 \(streak) 个月无逾期" }
        return text
    }
}

private struct MonthlyChartAudioValue {
    let month: String
    let due: Double
    let paid: Double
}

private struct MonthlyChartAudioDescriptor: AXChartDescriptorRepresentable {
    let values: [MonthlyChartAudioValue]

    func makeChartDescriptor() -> AXChartDescriptor {
        let labels = values.map(\.month)
        let maximum = max(values.flatMap { [$0.due, $0.paid] }.max() ?? 0, 1)
        let xAxis = AXCategoricalDataAxisDescriptor(title: "月份", categoryOrder: labels)
        let yAxis = AXNumericDataAxisDescriptor(
            title: "金额",
            range: 0...maximum,
            gridlinePositions: [],
            valueDescriptionProvider: chartCurrency
        )
        let dueSeries = AXDataSeriesDescriptor(
            name: "应还",
            isContinuous: false,
            dataPoints: values.map { AXDataPoint(x: $0.month, y: $0.due) }
        )
        let paidSeries = AXDataSeriesDescriptor(
            name: "已还",
            isContinuous: false,
            dataPoints: values.map { AXDataPoint(x: $0.month, y: $0.paid) }
        )
        return AXChartDescriptor(
            title: "最近六个月应还与已还",
            summary: values.map {
                "\($0.month)应还\(chartCurrency($0.due))，已还\(chartCurrency($0.paid))"
            }.joined(separator: "；"),
            xAxis: xAxis,
            yAxis: yAxis,
            series: [dueSeries, paidSeries]
        )
    }
}

private func chartCurrency(_ value: Double) -> String {
    "人民币 \(value.formatted(.number.grouping(.automatic).precision(.fractionLength(0...2)))) 元"
}

private func spokenCurrency(_ amount: Decimal) -> String {
    "人民币 \(amount.formatted(.number.precision(.fractionLength(0...BillInputRules.displayFractionDigits(for: amount))))) 元"
}

/// 本月明细一次刷新所需的全部汇总，只遍历账单若干次。
private struct StatisticsData {
    let currentTotals: MonthlyBillTotals
    let recentMonths: [MonthlyBillTotals]
    let categoryTotals: [(category: BillCategory, amount: Decimal)]
    let overdueCount: Int
    let overdueOutstanding: Decimal
    /// 首页「本月还要还」的口径：本月剩余 + 以前月份逾期剩余。
    var outstandingNow: Decimal {
        currentTotals.outstanding + max(0, overdueOutstanding - currentTotals.overdue)
    }

    init(bills: [Bill], now: Date = Date(), calendar: Calendar = .current) {
        let snapshots = bills.map {
            BillStatisticsSnapshot(
                amount: $0.amount,
                paid: $0.paidAmount,
                dueDate: $0.dueDate,
                amountPending: $0.amountPending,
                skipped: $0.isSkipped
            )
        }
        currentTotals = BillRules.monthlyTotals(
            snapshots: snapshots,
            monthContaining: now,
            now: now,
            calendar: calendar
        )
        recentMonths = (0..<6).reversed().compactMap { offset in
            calendar.date(byAdding: .month, value: -offset, to: now).map { month in
                BillRules.monthlyTotals(
                    snapshots: snapshots,
                    monthContaining: month,
                    now: now,
                    calendar: calendar
                )
            }
        }
        let monthBills = bills.filter {
            !$0.isSkipped && !$0.amountPending
                && calendar.isDate($0.dueDate, equalTo: now, toGranularity: .month)
        }
        categoryTotals = Dictionary(grouping: monthBills, by: \.category)
            .map { (category: $0.key, amount: $0.value.reduce(Decimal.zero) { $0 + $1.amount }) }
            .filter { $0.amount > 0 }
            .sorted { $0.amount > $1.amount }
        let today = calendar.startOfDay(for: now)
        let overdue = bills.filter {
            !$0.isSkipped && !$0.amountPending
                && calendar.startOfDay(for: $0.dueDate) < today
                && BillRules.remaining(amount: $0.amount, paid: $0.paidAmount) > 0
        }
        overdueCount = overdue.count
        overdueOutstanding = overdue.reduce(Decimal.zero) {
            $0 + BillRules.remaining(amount: $1.amount, paid: $1.paidAmount)
        }
    }
}
