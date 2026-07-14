import Charts
import SwiftData
import SwiftUI
import UIKit
import UserNotifications

enum BillDashboardFilter: String, CaseIterable {
    case all, creditCard, life

    var title: String {
        switch self {
        case .all: "全部"
        case .creditCard: "信用卡"
        case .life: "生活"
        }
    }
}

struct HomeView: View {
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Query(sort: \Bill.dueDate) private var bills: [Bill]

    let notificationScheduler: NotificationScheduler

    @State private var notificationStatus: UNAuthorizationStatus = .notDetermined
    @State private var filter: BillDashboardFilter = .all
    @State private var showsAddBill = false
    @State private var repaymentBill: Bill?

    private var currentMonthBills: [Bill] {
        bills.filter {
            !$0.isSkipped
                && Calendar.current.isDate($0.dueDate, equalTo: Date(), toGranularity: .month)
        }
    }

    private var outstandingTotal: Decimal {
        currentMonthBills.reduce(Decimal.zero) { total, bill in
            guard !bill.amountPending else { return total }
            return total + BillRules.remaining(amount: bill.amount, paid: bill.paidAmount)
        }
    }

    private var paidTotal: Decimal {
        currentMonthBills.reduce(Decimal.zero) { $0 + $1.paidAmount }
    }

    private var nextBill: Bill? {
        let today = Calendar.current.startOfDay(for: Date())
        return bills.first {
            !$0.isSkipped
                && isOpen($0)
                && Calendar.current.startOfDay(for: $0.dueDate) >= today
        }
    }

    private var filteredOpenBills: [Bill] {
        bills
            .filter { !$0.isSkipped && isOpen($0) && matchesFilter($0) }
            .sorted(by: openSort)
    }

    private var completedBills: [Bill] {
        bills.filter { !$0.isSkipped && !isOpen($0) && matchesFilter($0) }
    }

    private func isOpen(_ bill: Bill) -> Bool {
        bill.amountPending || BillRules.remaining(amount: bill.amount, paid: bill.paidAmount) > 0
    }

    private func matchesFilter(_ bill: Bill) -> Bool {
        switch filter {
        case .all: true
        case .creditCard: bill.kind == .creditCard
        case .life: bill.kind == .life
        }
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
            ScrollView {
                LazyVStack(spacing: 14) {
                    DashboardSummaryHeader(
                        outstanding: outstandingTotal,
                        paid: paidTotal,
                        nextBill: nextBill
                    )
                    if notificationStatus == .denied {
                        notificationWarning
                    }
                    BillFilterBar(selection: $filter)
                    if filteredOpenBills.isEmpty && completedBills.isEmpty {
                        emptyState
                    } else {
                        ForEach(filteredOpenBills) { bill in
                            NavigationLink {
                                destination(for: bill)
                            } label: {
                                DashboardBillCard(bill: bill) { repaymentBill = bill }
                            }
                            .buttonStyle(.plain)
                        }
                        CompletedBillsDisclosure(bills: completedBills)
                    }
                }
                .padding()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("账单")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("添加账单", systemImage: "plus") { showsAddBill = true }
                        .accessibilityIdentifier("bill.add")
                }
            }
            .sheet(isPresented: $showsAddBill) {
                NavigationStack {
                    AddBillFlowView(notificationScheduler: notificationScheduler)
                }
            }
            .sheet(item: $repaymentBill) { bill in
                NavigationStack {
                    RepaymentSheet(bill: bill, notificationScheduler: notificationScheduler)
                }
            }
            .onAppear { refreshNotificationStatus() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { refreshNotificationStatus() }
            }
        }
    }

    @ViewBuilder
    private func destination(for bill: Bill) -> some View {
        if let plan = bill.plan {
            BillPlanDetailView(plan: plan, notificationScheduler: notificationScheduler)
        } else {
            BillFormView(bill: bill, notificationScheduler: notificationScheduler)
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("还没有账单", systemImage: "chart.pie")
        } description: {
            Text("点右上角加号，添加信用卡或生活账单")
        }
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
    let outstanding: Decimal
    let paid: Decimal
    let nextBill: Bill?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 16) { amounts }
            } else {
                HStack(alignment: .top, spacing: 16) { amounts }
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
        amountBlock("本期待还", outstanding, "dashboard.outstanding")
        amountBlock("已还", paid, "dashboard.paid")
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

    private func nextDueText(_ bill: Bill) -> String {
        let days = Calendar.current.dateComponents(
            [.day],
            from: Calendar.current.startOfDay(for: Date()),
            to: Calendar.current.startOfDay(for: bill.dueDate)
        ).day ?? 0
        let countdown = days <= 0 ? "今天还款" : "还有 \(days) 天还款"
        return "下一笔 · \(bill.displayName) \(countdown)"
    }
}

private struct BillFilterBar: View {
    @Binding var selection: BillDashboardFilter

    var body: some View {
        HStack(spacing: 8) {
            ForEach(BillDashboardFilter.allCases, id: \.self) { option in
                Button {
                    selection = option
                } label: {
                    Text(option.title)
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.plain)
                .background(selection == option ? Color.accentColor : Color(.secondarySystemBackground))
                .foregroundStyle(selection == option ? Color.white : Color.primary)
                .clipShape(Capsule())
                .accessibilityIdentifier("dashboard.filter.\(option.rawValue)")
            }
        }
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

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(bill.displayName)
                    .font(.headline)
                Spacer()
                Text(status.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(status.color)
                    .accessibilityLabel("账单状态，\(status.title)")
                    .accessibilityIdentifier(status.identifier)
            }
            Text(bill.amountPending ? "待补金额" : currency(remaining))
                .font(.title3.bold())
                .accessibilityLabel(bill.amountPending ? "待补金额" : "剩余金额，\(spokenCurrency(remaining))")
                .accessibilityIdentifier("dashboard.bill.amount")
            metaRow
        }
        .padding()
        .background(.background, in: RoundedRectangle(cornerRadius: 16))
    }

    @ViewBuilder
    private var metaRow: some View {
        let meta = Text("\(dateText) · \(countdownText)")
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
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityIdentifier("dashboard.bill.repay")
        }
    }

    private var dateText: String {
        bill.dueDate.formatted(.dateTime.month().day().locale(Locale(identifier: "zh-Hans-CN")))
    }

    private var countdownText: String {
        let days = Calendar.current.dateComponents(
            [.day],
            from: Calendar.current.startOfDay(for: Date()),
            to: Calendar.current.startOfDay(for: bill.dueDate)
        ).day ?? 0
        if days == 0 { return "今天到期" }
        return days > 0 ? "还有 \(days) 天" : "逾期 \(-days) 天"
    }
}

private struct CompletedBillsDisclosure: View {
    let bills: [Bill]

    var body: some View {
        if !bills.isEmpty {
            DisclosureGroup("已完成（\(bills.count)）") {
                ForEach(bills) { bill in
                    HStack {
                        Text(bill.displayName)
                            .font(.subheadline)
                        Spacer()
                        Text("已还清")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.green)
                    }
                    .padding(.vertical, 2)
                }
            }
            .padding()
            .background(.background, in: RoundedRectangle(cornerRadius: 12))
            .accessibilityIdentifier("dashboard.completed")
        }
    }
}

struct StatisticsView: View {
    @Query(sort: \Bill.dueDate) private var bills: [Bill]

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
