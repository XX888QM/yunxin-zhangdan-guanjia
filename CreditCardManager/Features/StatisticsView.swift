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

struct StatisticsPage: View {
    let notificationScheduler: NotificationScheduler

    var body: some View {
        StatisticsView(notificationScheduler: notificationScheduler)
    }
}

/// 本月明细（原「统计」Tab）：由待办页状态卡的「本月明细 ›」push 进来，自己不包 NavigationStack。
struct StatisticsView: View {
    let notificationScheduler: NotificationScheduler
    @Query(sort: \Bill.dueDate) private var bills: [Bill]
    @AppStorage(BudgetPreference.key) private var monthlyBudget = 0.0
    @FocusState private var budgetFocused: Bool
    @State private var showsAddBill = false
    @State private var review: String?
    @ScaledMetric(relativeTo: .body) private var iconSize: CGFloat = 36

    private var budgetAmount: Decimal { BudgetPreference.amount(from: monthlyBudget) }

    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let _ = scenePhase
        // 每次刷新只把全部账单统计一遍；以前每个数字各算一遍，账单多了打开统计页会顿。
        let stats = StatisticsData(bills: bills)
        List {
            if bills.isEmpty {
                ContentUnavailableView {
                    VStack(spacing: 12) {
                        AppIconTile("chart-column", size: 48)
                        Text("暂无账单").font(.headline)
                    }
                } description: {
                    Text("添加账单后可查看月度还款进度。")
                } actions: {
                    Button("添加账单") { showsAddBill = true }
                        .buttonStyle(PrimaryButtonStyle())
                        .frame(maxWidth: 200)
                }
                .accessibilityIdentifier("statistics.empty")
            } else {
                Section {
                    monthCard(stats)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(AppStyle.navy)
                }
                Section {
                    budgetInput
                    if budgetAmount > 0 {
                        budgetResult(stats)
                    }
                }
                .listRowBackground(AppStyle.surface)
                billSection("以前月份未还清", bills: stats.earlierBills)
                billSection("本月到期", bills: stats.monthBills)
                if let review {
                    HStack(spacing: 10) {
                        AppIcon("history", size: 19).foregroundStyle(AppStyle.secondary)
                        Text(review)
                            .font(.subheadline)
                            .accessibilityIdentifier("statistics.review")
                    }
                    .listRowBackground(AppStyle.surface)
                }
                if !stats.categoryTotals.isEmpty {
                    Section("本月应还构成") {
                        let total = stats.categoryTotals.reduce(Decimal.zero) { $0 + $1.amount }
                        ForEach(stats.categoryTotals, id: \.category) { item in
                            categoryRow(item.category, amount: item.amount, total: total)
                        }
                    }
                    .listRowBackground(AppStyle.surface)
                }
                if stats.recentMonths.filter({ $0.due > 0 || $0.paid > 0 }).count >= 2 {
                    Section("近六个月还款趋势") { recentChart(stats) }
                        .listRowBackground(AppStyle.surface)
                }
            }
        }
        .appListStyle()
        .solidTopEdge()
        .navigationTitle("本月明细")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: bills.map(\.updatedAt), initial: true) {
            review = Self.reviewLine(bills: bills, now: Date(), calendar: .current)
        }
        .safeAreaInset(edge: .bottom) {
            if budgetFocused {
                Button("完成") { budgetFocused = false }
                    .buttonStyle(PrimaryButtonStyle())
                    .accessibilityIdentifier("settings.budget.done")
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(AppStyle.canvas)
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
        return VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 7) {
                AppIcon("calendar-days", size: 18)
                Text("\(monthLabel(totals.month)) · \(stats.outstandingNow > 0 ? "待还金额" : "还款概况")")
                    .font(.subheadline.weight(.semibold))
            }
            .foregroundStyle(.white.opacity(0.83))
            Text(stats.outstandingNow > 0 ? AppFormat.currency(stats.outstandingNow) : stats.headline)
                .font(.system(stats.outstandingNow > 0 ? .largeTitle : .title2, design: .rounded).bold())
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
            if totals.due > 0 {
                ProgressView(value: min(amountDouble(totals.paid) / amountDouble(totals.due), 1))
                    .tint(.white)
                    .accessibilityHidden(true)
                let amounts = Group {
                    Text("本月已还 \(AppFormat.currency(totals.paid))")
                    Text("本月应还 \(AppFormat.currency(totals.due))")
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 18) { amounts }
                    VStack(alignment: .leading, spacing: 5) { amounts }
                }
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.white.opacity(0.9))
            }
            if stats.overdueCount > 0 {
                Label {
                    Text("含逾期 \(stats.overdueCount) 笔 · \(AppFormat.currency(stats.overdueOutstanding))")
                } icon: {
                    AppIcon("circle-alert", size: 18).foregroundStyle(.orange)
                }
                .font(.subheadline.weight(.semibold))
            }
            if stats.pendingCount > 0, stats.outstandingNow > 0 {
                Label { Text("另有 \(stats.pendingCount) 笔金额待填") } icon: { AppIcon("pencil", size: 17) }
                    .font(.subheadline.weight(.semibold))
            }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("statistics.conclusion")
    }

    private var budgetInput: some View {
        LabeledContent {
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
                    .accessibilityLabel("本月还款预算")
                    .accessibilityIdentifier("settings.budget")
            }
        } label: {
            Label { Text("本月还款预算") } icon: { AppIconTile("wallet", size: 32) }
        }
        .padding(.vertical, 5)
    }

    /// 口径沿用 1.0.11「还款目标」：本月应还和填的金额比，只换了叫法。
    private func budgetResult(_ stats: StatisticsData) -> some View {
        let due = stats.budgetDue
        let over = due > budgetAmount
        let title = stats.earlierDue > 0 ? "本月应还（含逾期）" : "本月应还"
        return VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    Text("\(title) \(AppFormat.currency(due))")
                    Spacer()
                    Text("预算 \(AppFormat.currency(budgetAmount))").foregroundStyle(AppStyle.secondary)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(title) \(AppFormat.currency(due))")
                    Text("预算 \(AppFormat.currency(budgetAmount))").foregroundStyle(AppStyle.secondary)
                }
            }
            .font(.subheadline)
            ProgressView(value: min(amountDouble(due / budgetAmount), 1))
                .tint(over ? AppStatusColor.overdue : AppStyle.accent)
            if over {
                Text("超出预算 \(AppFormat.currency(due - budgetAmount))")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppStatusColor.overdue)
            } else {
                Text(stats.pendingCount > 0
                     ? "仍有账单金额待填，暂按已填写金额计算。"
                     : "预算余额 \(AppFormat.currency(budgetAmount - due))")
                    .font(.subheadline)
                    .foregroundStyle(AppStyle.secondary)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("statistics.budget")
    }

    @ViewBuilder
    private func billSection(_ title: String, bills: [Bill]) -> some View {
        if !bills.isEmpty {
            Section("\(title) · \(bills.count) 笔") {
                ForEach(bills) { bill in
                    NavigationLink {
                        BillOccurrenceDetailView(bill: bill, notificationScheduler: notificationScheduler)
                    } label: {
                        BillHistoryRow(item: .legacy(bill))
                    }
                    .accessibilityIdentifier("statistics.bill")
                }
            }
            .listRowBackground(AppStyle.surface)
        }
    }

    // MARK: - 分类与近半年

    private func categoryRow(_ category: BillCategory, amount: Decimal, total: Decimal) -> some View {
        let share = total > 0 ? amountDouble(amount / total) : 0
        return HStack(spacing: 12) {
            BillCategoryIcon(category: category, size: min(iconSize, 44))
            VStack(alignment: .leading, spacing: 6) {
                let amountText = Text(AppFormat.currency(amount)).font(.body.monospacedDigit().weight(.semibold))
                ViewThatFits(in: .horizontal) {
                    HStack { Text(category.title); Spacer(); amountText }
                    VStack(alignment: .leading, spacing: 4) { Text(category.title); amountText }
                }
                ProgressView(value: share)
                    .tint(AppStyle.accent)
            }
            .padding(.vertical, 5)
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
        .chartForegroundStyleScale(["应还": AppStyle.accent, "已还": AppStatusColor.paid])
        .frame(height: 220)
        .padding(.vertical, 8)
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
        guard review.onTimeCount > 0 else { return nil }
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
struct StatisticsData {
    let currentTotals: MonthlyBillTotals
    let recentMonths: [MonthlyBillTotals]
    let categoryTotals: [(category: BillCategory, amount: Decimal)]
    let overdueCount: Int
    let overdueOutstanding: Decimal
    let pendingCount: Int
    let monthBills: [Bill]
    let earlierBills: [Bill]
    let earlierPaid: Decimal

    var headline: String {
        if outstandingNow > 0 { return "本月待还 \(AppFormat.currency(outstandingNow))" }
        if pendingCount > 0 { return "\(pendingCount) 笔金额待填" }
        return currentTotals.due == 0 ? "本月暂无应还账单" : "本月账单已还清"
    }

    /// 本月待还包括本月剩余及以前月份逾期剩余。
    var outstandingNow: Decimal { currentTotals.outstanding + earlierOutstanding }

    var earlierOutstanding: Decimal { max(0, overdueOutstanding - currentTotals.overdue) }

    var budgetDue: Decimal { currentTotals.due + earlierDue }

    var earlierDue: Decimal { earlierOutstanding + earlierPaid }

    init(bills: [Bill], now: Date = Date(), calendar: Calendar = .current) {
        let snapshots = bills.filter { !$0.isReminderItem }.map {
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
        // 和待办一致，本月之前仍待填金额的账单也需要处理。
        let monthStart = currentTotals.month
        pendingCount = currentTotals.pendingAmountCount + snapshots.filter {
            $0.amountPending && !$0.skipped && $0.dueDate < monthStart
        }.count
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
        monthBills = bills.filter {
            !$0.isReminderItem && !$0.isSkipped
                && calendar.isDate($0.dueDate, equalTo: now, toGranularity: .month)
        }
        let earlier = bills.filter { !$0.isReminderItem && $0.dueDate < monthStart }
        earlierBills = earlier.filter(\.isOpen)
        earlierPaid = earlier.filter { $0.updatedAt >= monthStart }.flatMap(\.payments)
            .filter { !$0.isVoided && ($0.paidAt ?? .distantPast) >= monthStart }
            .reduce(Decimal.zero) { $0 + $1.amount }
        categoryTotals = Dictionary(grouping: monthBills.filter { !$0.amountPending }, by: \.category)
            .map { (category: $0.key, amount: $0.value.reduce(Decimal.zero) { $0 + $1.amount }) }
            .filter { $0.amount > 0 }
            .sorted { $0.amount > $1.amount }
        // 金额口径：不含到期事项（无金额）。
        let overdue = bills.filter { !$0.isReminderItem && $0.isOverdue(now: now, calendar: calendar) }
        overdueCount = overdue.count
        overdueOutstanding = overdue.reduce(Decimal.zero) {
            $0 + BillRules.remaining(amount: $1.amount, paid: $1.paidAmount)
        }
    }
}
