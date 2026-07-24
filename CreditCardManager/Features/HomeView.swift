import Charts
import SwiftData
import SwiftUI
import UIKit
import UserNotifications

struct HomeView: View {
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \Bill.dueDate) private var bills: [Bill]

    let notificationScheduler: NotificationScheduler

    @State private var notificationStatus: UNAuthorizationStatus = .notDetermined
    @State private var showsAddBill = false
    @State private var repaymentBill: Bill?
    @State private var repayChoiceBill: Bill?
    @State private var pendingDeleteBill: Bill?
    @State private var editPlanTarget: BillPlan?
    @State private var editAmountBill: Bill?
    @State private var navigateBill: Bill?
    @State private var actionMessage: String?

    /// 每个未结清账期都是独立债务；同一计划多期未还时逐期展示。
    private var dashboardBills: [Bill] {
        bills.filter { !$0.isSkipped && isOpen($0) }
    }

    private var dashboardSummary: DashboardSummary {
        BillRules.dashboardSummary(
            snapshots: bills.map {
                DashboardBillSnapshot(
                    amount: $0.amount,
                    paid: $0.paidAmount,
                    dueDate: $0.dueDate,
                    amountPending: $0.amountPending,
                    skipped: $0.isSkipped
                )
            },
            now: Date(),
            calendar: .current
        )
    }

    /// 本月待还：本月所有未跳过账期的剩余金额。
    private var currentOutstanding: Decimal {
        dashboardSummary.currentMonthOutstanding
    }

    /// 全部待还：所有未还账期的剩余金额。
    private var allOutstanding: Decimal {
        dashboardSummary.allOutstanding
    }

    private var nextBill: Bill? {
        let today = Calendar.current.startOfDay(for: Date())
        return dashboardBills
            .filter { isOpen($0) && Calendar.current.startOfDay(for: $0.dueDate) >= today }
            .sorted { $0.dueDate < $1.dueDate }
            .first
    }

    /// 首页展示顺序：未结清在前（按逾期/到期日），已结清在后。
    private var sortedDashboardBills: [Bill] {
        dashboardBills.sorted { lhs, rhs in
            let lo = isOpen(lhs), ro = isOpen(rhs)
            if lo != ro { return lo }
            return openSort(lhs, rhs)
        }
    }

    private func isOpen(_ bill: Bill) -> Bool {
        bill.amountPending || BillRules.remaining(amount: bill.amount, paid: bill.paidAmount) > 0
    }

    private func openSort(_ lhs: Bill, _ rhs: Bill) -> Bool {
        let today = Calendar.current.startOfDay(for: Date())
        let lhsOverdue = !lhs.amountPending && Calendar.current.startOfDay(for: lhs.dueDate) < today
        let rhsOverdue = !rhs.amountPending && Calendar.current.startOfDay(for: rhs.dueDate) < today
        if lhsOverdue != rhsOverdue { return lhsOverdue }
        return lhs.dueDate < rhs.dueDate
    }

    var body: some View {
        NavigationStack {
            List {
                Group {
                    headerRow
                    DashboardSummaryHeader(
                        allOutstanding: allOutstanding,
                        currentOutstanding: currentOutstanding,
                        overdueOutstanding: dashboardSummary.overdueOutstanding,
                        pendingAmountCount: dashboardSummary.pendingAmountCount,
                        nextBill: nextBill
                    )
                    if notificationStatus == .denied {
                        notificationWarning
                    }
                }
                .listRowInsets(EdgeInsets(top: 7, leading: 16, bottom: 7, trailing: 16))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)

                if dashboardBills.isEmpty {
                    emptyState
                        .listRowInsets(EdgeInsets(top: 7, leading: 16, bottom: 7, trailing: 16))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                } else {
                    ForEach(sortedDashboardBills) { bill in
                        DashboardBillCard(bill: bill) { repayChoiceBill = bill }
                            .contentShape(Rectangle())
                            .onTapGesture { navigateBill = bill }
                        .listRowInsets(EdgeInsets(top: 7, leading: 16, bottom: 7, trailing: 16))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            // 计划账单目前没有可恢复的「跳过本期」，先只给一次性账单删除入口，
                            // 等历史/恢复功能完成后再开放跳过。
                            if bill.plan == nil {
                                Button(role: .destructive) {
                                    pendingDeleteBill = bill
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                            Button {
                                editBill(bill)
                            } label: {
                                Label("编辑", systemImage: "pencil")
                            }
                            .tint(.blue)
                        }
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Color(.systemGroupedBackground))
            .navigationDestination(item: $navigateBill) { bill in
                destination(for: bill)
            }
            .toolbar(.hidden, for: .navigationBar)
            .fullScreenCover(isPresented: $showsAddBill) {
                NavigationStack {
                    AddBillFlowView(notificationScheduler: notificationScheduler) {
                        showsAddBill = false
                    }
                }
            }
            .sheet(item: $repaymentBill) { bill in
                NavigationStack {
                    RepaymentSheet(bill: bill, notificationScheduler: notificationScheduler)
                }
                .accessibilityIdentifier("repayment.sheet")
            }
            .alert(
                "记录还款",
                isPresented: Binding(
                    get: { repayChoiceBill != nil },
                    set: { if !$0 { repayChoiceBill = nil } }
                ),
                presenting: repayChoiceBill
            ) { bill in
                Button("全部还清") { markFullyPaid(bill) }
                Button("部分还清") { repaymentBill = bill }
                Button("取消", role: .cancel) {}
            }
            .sheet(item: $editPlanTarget) { plan in
                NavigationStack {
                    BillPlanFormView(plan: plan, notificationScheduler: notificationScheduler)
                }
            }
            .sheet(item: $editAmountBill) { bill in
                BillAmountEditSheet(bill: bill, notificationScheduler: notificationScheduler)
                    .accessibilityIdentifier("amount.edit.sheet")
            }
#if DEBUG
            .onAppear {
                // UI 测试：自动弹出含金额的 Sheet，配合窗口级隐私遮罩验证覆盖
                let args = ProcessInfo.processInfo.arguments
                guard args.contains("-ui-testing") else { return }
                if args.contains("-ui-auto-present-repay-sheet"),
                   repaymentBill == nil,
                   let bill = sortedDashboardBills.first {
                    repaymentBill = bill
                }
                if args.contains("-ui-auto-present-amount-sheet"),
                   editAmountBill == nil,
                   let bill = sortedDashboardBills.first {
                    editAmountBill = bill
                }
            }
#endif
            .alert(
                "处理账单",
                isPresented: Binding(
                    get: { pendingDeleteBill != nil },
                    set: { if !$0 { pendingDeleteBill = nil } }
                ),
                presenting: pendingDeleteBill
            ) { bill in
                Button("删除", role: .destructive) {
                    deleteBill(bill)
                }
                Button("取消", role: .cancel) {}
            } message: { _ in
                Text("将删除这笔账单，无法恢复")
            }
            .alert(
                "提示",
                isPresented: Binding(
                    get: { actionMessage != nil },
                    set: { if !$0 { actionMessage = nil } }
                )
            ) {
                Button("好", role: .cancel) {}
            } message: {
                Text(actionMessage ?? "")
            }
            .onAppear { refreshNotificationStatus() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { refreshNotificationStatus() }
            }
        }
    }

    private var headerRow: some View {
        HStack {
            Text("账单")
                .font(.largeTitle.bold())
            Spacer()
            Button {
                showsAddBill = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "plus")
                    Text("账单")
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Capsule().fill(Color(.secondarySystemBackground)))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("bill.add")
        }
        .padding(.top, 8)
    }

    @ViewBuilder
    private func destination(for bill: Bill) -> some View {
        if let plan = bill.plan {
            BillPlanDetailView(plan: plan, notificationScheduler: notificationScheduler)
        } else {
            BillFormView(bill: bill, notificationScheduler: notificationScheduler)
        }
    }

    private func editBill(_ bill: Bill) {
        if let plan = bill.plan {
            editPlanTarget = plan
        } else {
            editAmountBill = bill
        }
    }

    private func deleteBill(_ bill: Bill) {
        // 只有一次性账单（plan == nil）会走到这里；计划账单的「跳过本期」入口已暂时下线。
        Task {
            do {
                try await BillDeletion.delete(
                    bill,
                    modelContext: modelContext,
                    notificationScheduler: notificationScheduler
                )
            } catch {
                actionMessage = "删除失败，请稍后重试。"
            }
        }
    }

    private func markFullyPaid(_ bill: Bill) {
        bill.amountPending = false
        bill.paidAmount = bill.amount
        bill.isEdited = true
        bill.updatedAt = Date()
        do {
            try modelContext.save()
        } catch {
            modelContext.rollback()
            actionMessage = "还款保存失败，请稍后重试。"
            return
        }
        Task {
            // 结清后按周期滚动生成下一期
            do {
                try BillPlanCoordinator(modelContext: modelContext).reconcile()
            } catch {
                actionMessage = "还款已记录，但下一期生成失败，重开 App 会自动补上。"
            }
            _ = await NotificationCoordinator(
                modelContext: modelContext,
                scheduler: notificationScheduler
            ).reconcile()
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("还没有账单", systemImage: "tray")
        } description: {
            Text("添加信用卡还款、房租、话费等账单，到期自动提醒你还款")
        } actions: {
            Button {
                showsAddBill = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "plus")
                    Text("添加第一笔账单")
                }
                .font(.body.weight(.semibold))
                .padding(.horizontal, 8)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
        }
        .padding(.top, 60)
        .accessibilityIdentifier("home.empty")
    }

    private var notificationWarning: some View {
        HStack(spacing: 12) {
            Text("通知未开启")
                .font(.subheadline.weight(.semibold))
                .accessibilityIdentifier("home.notification.denied")
            Spacer()
            Button("前往系统设置") {
                guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                openURL(url)
            }
            .accessibilityIdentifier("home.notification.openSystemSettings")
        }
        .padding()
        .background(.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
    }

    private func refreshNotificationStatus() {
        Task { notificationStatus = await notificationScheduler.authorizationStatus() }
    }
}

private struct DashboardSummaryHeader: View {
    let allOutstanding: Decimal
    let currentOutstanding: Decimal
    let overdueOutstanding: Decimal
    let pendingAmountCount: Int
    let nextBill: Bill?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 16) { amounts }
            } else {
                HStack(alignment: .top, spacing: 16) { amounts }
            }
            HStack(spacing: 20) {
                compactSummary(
                    "已逾期",
                    value: currency(overdueOutstanding),
                    identifier: "dashboard.overdue"
                )
                compactSummary(
                    "待补金额",
                    value: "\(pendingAmountCount) 笔",
                    identifier: "dashboard.pending"
                )
            }
            if let nextBill {
                Label(nextDueText(nextBill), systemImage: "calendar.badge.clock")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.92))
                    .accessibilityIdentifier("dashboard.nextDue")
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(
                colors: [
                    Color(red: 0.11, green: 0.13, blue: 0.26),
                    Color(red: 0.20, green: 0.22, blue: 0.42)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
        .clipShape(RoundedRectangle(cornerRadius: 20))
    }

    @ViewBuilder
    private var amounts: some View {
        amountBlock("全部待还", allOutstanding, "dashboard.outstanding")
        amountBlock("本月待还", currentOutstanding, "dashboard.current")
    }

    private func amountBlock(_ title: String, _ amount: Decimal, _ identifier: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.75))
            Text(currency(amount))
                .font(.title.bold())
                .foregroundStyle(.white)
                .minimumScaleFactor(0.6)
                .lineLimit(2)
                .accessibilityLabel("\(title)，\(spokenCurrency(amount))")
                .accessibilityIdentifier(identifier)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func compactSummary(_ title: String, value: String, identifier: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.72))
            Text(value)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .accessibilityLabel("\(title)，\(value)")
                .accessibilityIdentifier(identifier)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func nextDueText(_ bill: Bill) -> String {
        let days = Calendar.current.dateComponents(
            [.day],
            from: Calendar.current.startOfDay(for: Date()),
            to: Calendar.current.startOfDay(for: bill.dueDate)
        ).day ?? 0
        let countdown = days <= 0 ? "今天还款" : "还有 \(days) 天还款"
        return "最近到期 · \(bill.displayName) \(countdown)"
    }
}

private struct DashboardBillCard: View {
    let bill: Bill
    let onRepay: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var remaining: Decimal {
        BillRules.remaining(amount: bill.amount, paid: bill.paidAmount)
    }

    private var status: BillStatus {
        BillRules.status(
            amount: bill.amount,
            paid: bill.paidAmount,
            dueDate: bill.dueDate,
            now: Date(),
            calendar: .current,
            amountPending: bill.amountPending
        )
    }

    /// 本期已结清（已还清）。已结清与未结清用同一张卡、两种外观，杜绝分类不一致。
    private var isSettled: Bool { status == .paid }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                reminderIcon
                Text(bill.displayName)
                    .font(.headline)
                    .foregroundStyle(isSettled ? .secondary : .primary)
                    .lineLimit(1)
                Spacer()
                statusPill
            }
            amountRow
            metaRow
        }
        .padding(16)
        .background(.background, in: RoundedRectangle(cornerRadius: 18))
        .overlay(
            RoundedRectangle(cornerRadius: 18)
                .stroke(Color.primary.opacity(0.05), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.05), radius: 8, x: 0, y: 2)
    }

    private var reminderIcon: some View {
        Circle()
            .fill(isSettled ? Color(.systemGray3).gradient : bill.categoryColor.gradient)
            .frame(width: 30, height: 30)
            .overlay(
                Image(systemName: "bell.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
            )
    }

    private var statusPill: some View {
        let pillColor: Color = isSettled ? .green : status.color
        return Text(isSettled ? "本期已还清" : status.title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(pillColor)
            .padding(.horizontal, isSettled ? 10 : 8)
            .padding(.vertical, isSettled ? 4 : 3)
            .background(pillColor.opacity(0.15), in: Capsule())
            .accessibilityLabel("账单状态，\(isSettled ? "本期已还清" : status.title)")
            .accessibilityIdentifier(isSettled ? "dashboard.completed.card" : status.identifier)
    }

    @ViewBuilder
    private var amountRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(bill.amountPending ? "待补金额" : currency(isSettled ? bill.amount : remaining))
                .font(.title2.bold())
                .foregroundStyle(isSettled ? .secondary : .primary)
                .accessibilityLabel(bill.amountPending ? "待补金额" : "剩余金额，\(spokenCurrency(remaining))")
                .accessibilityIdentifier("dashboard.bill.amount")
            if !bill.amountPending && !isSettled {
                Text(countdownText)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(countdownColor)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(countdownColor.opacity(0.15), in: Capsule())
            }
        }
    }

    @ViewBuilder
    private var metaRow: some View {
        let meta = Label(dateText, systemImage: "calendar")
            .font(.caption)
            .foregroundStyle(.secondary)
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 8) {
                meta
                repayButton
            }
        } else {
            HStack {
                meta
                Spacer()
                repayButton
            }
        }
    }

    @ViewBuilder
    private var repayButton: some View {
        if !bill.amountPending, remaining > 0 {
            Button("记录还款", action: onRepay)
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                .accessibilityIdentifier("dashboard.bill.repay")
        }
    }

    private var dateText: String {
        bill.dueDate.formatted(.dateTime.month().day().locale(Locale(identifier: "zh-Hans-CN")))
    }

    private var daysToDue: Int {
        Calendar.current.dateComponents(
            [.day],
            from: Calendar.current.startOfDay(for: Date()),
            to: Calendar.current.startOfDay(for: bill.dueDate)
        ).day ?? 0
    }

    private var countdownText: String {
        let days = daysToDue
        if days == 0 { return "今天到期" }
        return days > 0 ? "还有 \(days) 天" : "逾期 \(-days) 天"
    }

    private var countdownColor: Color {
        let days = daysToDue
        if days < 0 { return .red }
        if days <= 3 { return .orange }
        return .blue
    }

}

private extension Bill {
    var categoryColor: Color {
        switch category {
        case .creditCard: .blue
        case .phone: .green
        case .broadband: .orange
        case .rent: .purple
        case .property: .teal
        case .insurance: .pink
        case .custom: .gray
        }
    }
}

enum BudgetPreference {
    static let key = "monthlyBudget"
}

struct StatisticsView: View {
    @Query(sort: \Bill.dueDate) private var bills: [Bill]
    @AppStorage(BudgetPreference.key) private var monthlyBudget = 0.0

    private var snapshots: [BillStatisticsSnapshot] {
        bills.map {
            BillStatisticsSnapshot(
                amount: $0.amount,
                paid: $0.paidAmount,
                dueDate: $0.dueDate,
                amountPending: $0.amountPending,
                skipped: $0.isSkipped
            )
        }
    }

    private var currentTotals: MonthlyBillTotals {
        BillRules.monthlyTotals(
            snapshots: snapshots,
            monthContaining: Date(),
            now: Date(),
            calendar: .current
        )
    }

    private var recentMonths: [MonthlyBillTotals] {
        let calendar = Calendar.current
        return (0..<6).reversed().compactMap { offset in
            calendar.date(byAdding: .month, value: -offset, to: Date()).map { month in
                BillRules.monthlyTotals(
                    snapshots: snapshots,
                    monthContaining: month,
                    now: Date(),
                    calendar: calendar
                )
            }
        }
    }

    /// 本月各分类应还金额（用于分类占比饼图）
    private var categoryTotals: [(category: BillCategory, amount: Decimal)] {
        let monthBills = bills.filter {
            !$0.isSkipped && !$0.amountPending
                && Calendar.current.isDate($0.dueDate, equalTo: Date(), toGranularity: .month)
        }
        return Dictionary(grouping: monthBills, by: \.category)
            .map { (category: $0.key, amount: $0.value.reduce(Decimal.zero) { $0 + $1.amount }) }
            .filter { $0.amount > 0 }
            .sorted { $0.amount > $1.amount }
    }

    var body: some View {
        NavigationStack {
            List {
                Section("本月") {
                    summaryRow("应还", currentTotals.due, "statistics.due")
                    summaryRow("已还", currentTotals.paid, "statistics.paid")
                    summaryRow("待还", currentTotals.outstanding, "statistics.outstanding")
                    LabeledContent("待补金额", value: "\(currentTotals.pendingAmountCount) 笔")
                        .accessibilityIdentifier("statistics.pending")
                }
                if monthlyBudget > 0 {
                    budgetSection
                }
                if !categoryTotals.isEmpty {
                    Section("本月分类占比") {
                        Chart(categoryTotals, id: \.category) { item in
                            SectorMark(
                                angle: .value("金额", amountDouble(item.amount)),
                                innerRadius: .ratio(0.6),
                                angularInset: 1.5
                            )
                            .foregroundStyle(by: .value("分类", statCategoryName(item.category)))
                            .cornerRadius(4)
                        }
                        .frame(height: 240)
                        .accessibilityIdentifier("statistics.categoryChart")
                    }
                }
                Section("最近六个月应还与已还") {
                    Chart {
                        ForEach(recentMonths) { totals in
                            BarMark(
                                x: .value("月份", monthLabel(totals.month)),
                                y: .value("金额", amountDouble(totals.due))
                            )
                            .position(by: .value("类型", "应还"))
                            .foregroundStyle(by: .value("类型", "应还"))
                            BarMark(
                                x: .value("月份", monthLabel(totals.month)),
                                y: .value("金额", amountDouble(totals.paid))
                            )
                            .position(by: .value("类型", "已还"))
                            .foregroundStyle(by: .value("类型", "已还"))
                        }
                    }
                    .frame(height: 220)
                    .accessibilityIdentifier("statistics.chart")
                }
            }
            .navigationTitle("统计")
        }
    }

    private func summaryRow(_ title: String, _ amount: Decimal, _ identifier: String) -> some View {
        LabeledContent(title, value: currency(amount))
            .accessibilityLabel("\(title)，\(spokenCurrency(amount))")
            .accessibilityIdentifier(identifier)
    }

    @ViewBuilder
    private var budgetSection: some View {
        let due = amountDouble(currentTotals.due)
        let ratio = monthlyBudget > 0 ? due / monthlyBudget : 0
        let over = due > monthlyBudget
        Section("本月还款目标") {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("本月应还 \(currency(currentTotals.due))")
                        .font(.subheadline)
                    Spacer()
                    Text("目标 ¥\(monthlyBudget, specifier: "%.0f")")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                ProgressView(value: min(ratio, 1))
                    .tint(over ? .red : .accentColor)
                if over {
                    Text("已超出目标 \(currency(Decimal(due - monthlyBudget)))")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.red)
                } else {
                    Text("本月应还未超过目标")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
            .accessibilityIdentifier("statistics.budget")
        }
    }

    private func statCategoryName(_ category: BillCategory) -> String {
        switch category {
        case .creditCard: "信用卡"
        case .phone: "手机话费"
        case .broadband: "宽带费"
        case .rent: "房租"
        case .property: "物业费"
        case .insurance: "保险费"
        case .custom: "自定义"
        }
    }

    private func monthLabel(_ date: Date) -> String {
        "\(Calendar.current.component(.month, from: date))月"
    }

    private func amountDouble(_ amount: Decimal) -> Double {
        (amount as NSDecimalNumber).doubleValue
    }
}

private func currency(_ amount: Decimal) -> String {
    amount.formatted(
        .currency(code: "CNY")
            .precision(.fractionLength(0...2))
            .locale(Locale(identifier: "zh_CN"))
    )
}

private func spokenCurrency(_ amount: Decimal) -> String {
    "人民币 \(amount.formatted(.number.precision(.fractionLength(0...2)))) 元"
}

private extension BillStatus {
    var title: String {
        switch self {
        case .pendingAmount: "待补金额"
        case .unpaid: "未还"
        case .partial: "部分已还"
        case .paid: "已还清"
        case .overdue: "已逾期"
        }
    }

    var color: Color {
        switch self {
        case .pendingAmount: .orange
        case .paid: .green
        case .overdue: .red
        case .partial: .orange
        case .unpaid: .secondary
        }
    }

    var identifier: String {
        switch self {
        case .pendingAmount: "home.status.pendingAmount"
        case .unpaid: "home.status.unpaid"
        case .partial: "home.status.partial"
        case .paid: "home.status.paid"
        case .overdue: "home.status.overdue"
        }
    }
}
