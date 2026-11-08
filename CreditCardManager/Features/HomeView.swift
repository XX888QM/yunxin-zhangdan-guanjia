import Accessibility
import Charts
import SwiftData
import SwiftUI
import UIKit
import UserNotifications

struct HomeView: View {
    @Environment(AppNavigationModel.self) private var navigation
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \Bill.dueDate) private var bills: [Bill]

    @ObservedObject var session: AppSession
    let notificationScheduler: NotificationScheduler

    @State private var notificationStatus: UNAuthorizationStatus = .notDetermined
    @State private var showsAddBill = false
    @State private var repaymentBill: Bill?
    @State private var pendingDeleteBill: Bill?
    @State private var editAmountBill: Bill?
    @State private var fillAmountBill: Bill?
    @State private var navigateBill: Bill?
    @State private var showsNextSevenDays = false
    @State private var actionMessage: String?

    /// 待办只展示逾期和本月账期；未来月份仍保留在账单详情中供提醒与后续处理。
    private var dashboardBills: [Bill] {
        let nextMonth = Calendar.current.dateInterval(of: .month, for: Date())?.end ?? .distantFuture
        return bills.filter { !$0.isSkipped && isOpen($0) && $0.dueDate < nextMonth }
    }

    private var dashboardSummary: DashboardSummary {
        BillRules.dashboardSummary(
            snapshots: dashboardBills.map {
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

    /// 本月及逾期待还：待办范围内所有未还账期的剩余金额。
    private var allOutstanding: Decimal {
        dashboardSummary.allOutstanding
    }

    /// 与首页「7天内待还」相同的统计范围：含今天与第 7 天，跨月也算，待补不计入。
    private var nextSevenDaysBills: [Bill] {
        let calendar = Calendar.current
        let now = Date()
        return bills.filter {
            !$0.isSkipped
                && !$0.amountPending
                && BillRules.remaining(amount: $0.amount, paid: $0.paidAmount) > 0
                && BillRules.isInNextSevenDays($0.dueDate, now: now, calendar: calendar)
        }
        .sorted { $0.dueDate < $1.dueDate }
    }

    private var nextSevenDaysOutstanding: Decimal {
        nextSevenDaysBills.reduce(0) {
            $0 + BillRules.remaining(amount: $1.amount, paid: $1.paidAmount)
        }
    }

    private var nextBill: Bill? {
        let today = Calendar.current.startOfDay(for: Date())
        return dashboardBills
            .filter { isOpen($0) && Calendar.current.startOfDay(for: $0.dueDate) >= today }
            .sorted { $0.dueDate < $1.dueDate }
            .first
    }

    private var sortedDashboardBills: [Bill] {
        dashboardBills.sorted(by: openSort)
    }

    private var pendingAmountBills: [Bill] {
        dashboardBills.filter(\.amountPending).sorted { $0.dueDate < $1.dueDate }
    }

    private var overdueBills: [Bill] {
        let today = Calendar.current.startOfDay(for: Date())
        return dashboardBills.filter {
            !$0.amountPending && Calendar.current.startOfDay(for: $0.dueDate) < today
        }.sorted { $0.dueDate < $1.dueDate }
    }

    private var upcomingBills: [Bill] {
        let today = Calendar.current.startOfDay(for: Date())
        return dashboardBills.filter {
            !$0.amountPending && Calendar.current.startOfDay(for: $0.dueDate) >= today
        }.sorted { $0.dueDate < $1.dueDate }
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
                        nextSevenDaysOutstanding: nextSevenDaysOutstanding,
                        pendingAmountCount: dashboardSummary.pendingAmountCount,
                        nextBill: nextBill,
                        onOpenNextSevenDays: { showsNextSevenDays = true }
                    )
                    if notificationStatus == .denied {
                        notificationWarning
                    }
                    if showsBackupReminder {
                        backupReminder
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
                    billSection("待补金额", bills: pendingAmountBills)
                    billSection("已逾期", bills: overdueBills)
                    billSection("即将到期", bills: upcomingBills)
                }
            }
            .listStyle(.plain)
            .contentMargins(.bottom, 88, for: .scrollContent)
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
            .sheet(item: $editAmountBill) { bill in
                BillAmountEditSheet(bill: bill, notificationScheduler: notificationScheduler)
                    .accessibilityIdentifier("amount.edit.sheet")
            }
            .sheet(item: $fillAmountBill) { bill in
                PendingAmountFillSheet(bill: bill, notificationScheduler: notificationScheduler)
            }
            .sheet(isPresented: $showsNextSevenDays) {
                NextSevenDaysBillsView(
                    bills: nextSevenDaysBills,
                    notificationScheduler: notificationScheduler
                )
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
            Text("待办")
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
    private func billSection(_ title: String, bills: [Bill]) -> some View {
        if !bills.isEmpty {
            Section {
                ForEach(bills) { bill in
                    DashboardBillCard(bill: bill, onOpen: { navigateBill = bill }) {
                        if bill.amountPending {
                            fillAmountBill = bill
                        } else {
                            repaymentBill = bill
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { navigateBill = bill }
                    .listRowInsets(EdgeInsets(top: 7, leading: 16, bottom: 7, trailing: 16))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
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
            } header: {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(.primary)
            }
        }
    }

    @ViewBuilder
    private func destination(for bill: Bill) -> some View {
        BillOccurrenceDetailView(bill: bill, notificationScheduler: notificationScheduler)
    }

    private func editBill(_ bill: Bill) {
        editAmountBill = bill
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

    private var emptyState: some View {
        ContentUnavailableView {
            Label(bills.isEmpty ? "还没有账单" : "本月暂无待办", systemImage: "tray")
        } description: {
            Text(bills.isEmpty
                ? "添加信用卡还款、房租、话费等账单，到期自动提醒你还款"
                : "未来月份账单已保留，进入对应月份后会自动出现在这里")
        } actions: {
            Button(bills.isEmpty ? "添加第一笔账单" : "查看全部账单") {
                if bills.isEmpty { navigation.showAddBill() } else { navigation.showBills() }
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

    private var showsBackupReminder: Bool {
        BackupReminderPolicy.shouldRemind(
            lastBackupAt: session.lastSuccessfulBackupAt,
            earliestDataAt: bills.map(\.createdAt).min(),
            snoozedUntil: session.backupReminderSnoozedUntil,
            now: Date()
        )
    }

    private var backupReminder: some View {
        let days = BackupReminderPolicy.daysSinceBackup(session.lastSuccessfulBackupAt, now: Date())
        return VStack(alignment: .leading, spacing: 8) {
            Text(days.map { "已 \($0) 天没有备份" } ?? "还没有备份过数据")
                .font(.subheadline.weight(.semibold))
            Text("账单只保存在这台手机上，换机、丢失或卸载前请导出备份。")
                .font(.footnote)
                .foregroundStyle(.secondary)
            HStack {
                Button("去备份") { navigation.selectedTab = .profile }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("home.backupReminder.go")
                Button("稍后提醒") {
                    let until = Calendar.current.date(
                        byAdding: .day, value: BackupReminderPolicy.snoozeDays, to: Date()
                    ) ?? Date()
                    session.snoozeBackupReminder(until: until)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("home.backupReminder.snooze")
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.blue.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home.backupReminder")
    }
}

private struct DashboardSummaryHeader: View {
    let allOutstanding: Decimal
    let currentOutstanding: Decimal
    let overdueOutstanding: Decimal
    let nextSevenDaysOutstanding: Decimal
    let pendingAmountCount: Int
    let nextBill: Bill?
    let onOpenNextSevenDays: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 16) { amounts }
            } else {
                HStack(alignment: .top, spacing: 16) { amounts }
            }
            HStack(spacing: 16) {
                compactSummary(
                    "已逾期",
                    value: currency(overdueOutstanding),
                    identifier: "dashboard.overdue"
                )
                compactSummary(
                    "本月待还",
                    value: currency(currentOutstanding),
                    identifier: "dashboard.current"
                )
                compactSummary(
                    "待补金额",
                    value: "\(pendingAmountCount) 笔",
                    identifier: "dashboard.pending"
                )
            }
            if let nextBill {
                HStack(spacing: 10) {
                    Image(systemName: "calendar.badge.clock")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(width: 32, height: 32)
                        .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("最近到期")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.7))
                        Text(nextDueText(nextBill))
                            .font(.subheadline.weight(.semibold))
                    }
                }
                .foregroundStyle(.white)
                .accessibilityElement(children: .combine)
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
        amountBlock("本月及逾期", allOutstanding, "dashboard.outstanding")
        Button(action: onOpenNextSevenDays) {
            amountBlock("7天内待还", nextSevenDaysOutstanding, "dashboard.nextSevenDays")
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("dashboard.nextSevenDays.open")
        .accessibilityHint("查看未来 7 天内待还账期")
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
        let countdown = switch days {
        case 0: "今天到期"
        case 1: "明天到期"
        default: "\(days) 天后到期"
        }
        return "\(bill.displayName) · \(countdown)"
    }
}

private struct NextSevenDaysBillsView: View {
    let bills: [Bill]
    let notificationScheduler: NotificationScheduler
    @Environment(\.dismiss) private var dismiss

    private var dateRangeText: String {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let end = calendar.date(byAdding: .day, value: 7, to: today) ?? today
        return "\(today.formatted(.dateTime.month().day())) 至 \(end.formatted(.dateTime.month().day()))"
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("含今天和第 7 天，跨月账期也会显示；待补金额不计入。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text(dateRangeText)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("home.nextSevenDays.range")
                }

                Section("共 \(bills.count) 笔") {
                    ForEach(bills) { bill in
                        NavigationLink {
                            BillOccurrenceDetailView(
                                bill: bill,
                                notificationScheduler: notificationScheduler
                            )
                        } label: {
                            HStack(spacing: 12) {
                                BillCategoryIcon(category: bill.category, size: 40)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(bill.displayName)
                                        .foregroundStyle(.primary)
                                    Text(bill.dueDate.formatted(.dateTime.month().day().weekday()))
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                VStack(alignment: .trailing, spacing: 4) {
                                    Text(currency(BillRules.remaining(amount: bill.amount, paid: bill.paidAmount)))
                                        .foregroundStyle(.primary)
                                    Text(BillRules.status(
                                        amount: bill.amount,
                                        paid: bill.paidAmount,
                                        dueDate: bill.dueDate,
                                        now: Date(),
                                        calendar: .current
                                    ).title)
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .accessibilityIdentifier("home.nextSevenDays.row")
                    }
                }
            }
            .navigationTitle("7天内待还")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                        .accessibilityIdentifier("home.nextSevenDays.close")
                }
            }
        }
    }
}

private struct DashboardBillCard: View {
    let bill: Bill
    let onOpen: () -> Void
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
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(bill.displayName)，\(bill.amountPending ? "待补金额" : "待还 \(spokenCurrency(remaining))")，\(countdownText)")
        .accessibilityHint("双击查看账单详情")
        .accessibilityIdentifier("home.bill.card")
        .accessibilityAction(named: "查看详情", onOpen)
    }

    private var reminderIcon: some View {
        BillCategoryIcon(category: bill.category, size: 38)
            .saturation(isSettled ? 0 : 1)
            .opacity(isSettled ? 0.6 : 1)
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
                .layoutPriority(1)
                .accessibilityLabel(bill.amountPending ? "待补金额" : "剩余金额，\(spokenCurrency(remaining))")
                .accessibilityIdentifier("dashboard.bill.amount")
            if !bill.amountPending && !isSettled {
                HStack(spacing: 4) {
                    Image(systemName: countdownIcon)
                    Text(countdownText)
                        .lineLimit(1)
                }
                    .font(.caption.weight(.bold))
                    .foregroundStyle(countdownColor)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(countdownColor.opacity(0.12), in: Capsule())
                    .overlay(Capsule().stroke(countdownColor.opacity(0.18), lineWidth: 1))
                    .fixedSize(horizontal: true, vertical: false)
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
        if bill.amountPending {
            Button("补充金额", action: onRepay)
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                .accessibilityIdentifier("dashboard.bill.completeAmount")
        } else if remaining > 0 {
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
        if days == 1 { return "明天到期" }
        return days > 0 ? "\(days) 天后到期" : "已逾期 \(-days) 天"
    }

    private var countdownIcon: String {
        daysToDue < 0 ? "exclamationmark.clock.fill" : "clock.fill"
    }

    private var countdownColor: Color {
        let days = daysToDue
        if days < 0 { return .red }
        if days <= 3 { return .orange }
        return .blue
    }

}

enum BudgetPreference {
    static let key = "monthlyBudget"

    static func amount(from storedValue: Double) -> Decimal {
        guard storedValue.isFinite, storedValue >= 0 else { return 0 }
        // 保留既有 Double 偏好，通过十进制文本转换，避免把浮点尾数带入金额计算。
        return Decimal(string: String(storedValue), locale: Locale(identifier: "en_US_POSIX")) ?? 0
    }
}

struct StatisticsView: View {
    @Environment(AppNavigationModel.self) private var navigation
    @Query(sort: \Bill.dueDate) private var bills: [Bill]
    @AppStorage(BudgetPreference.key) private var monthlyBudget = 0.0

    private var budgetAmount: Decimal { BudgetPreference.amount(from: monthlyBudget) }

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
                if bills.isEmpty {
                    ContentUnavailableView {
                        Label("还没有统计数据", systemImage: "chart.bar")
                    } description: {
                        Text("添加账单后，这里会显示还款情况")
                    } actions: {
                        Button("添加账单") { navigation.showAddBill() }
                    }
                    .accessibilityIdentifier("statistics.empty")
                } else {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("本月结论", systemImage: "sparkles")
                            .font(.headline)
                            .foregroundStyle(.blue)
                        Text(monthlyConclusion)
                            .font(.title3.weight(.semibold))
                        Text(monthlyConclusionDetail)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 8)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("statistics.conclusion")
                }
                Section("本月") {
                    summaryRow("应还", currentTotals.due, "statistics.due")
                    summaryRow("已还", currentTotals.paid, "statistics.paid")
                    summaryRow("待还", currentTotals.outstanding, "statistics.outstanding")
                    LabeledContent("待补金额", value: "\(currentTotals.pendingAmountCount) 笔")
                        .accessibilityIdentifier("statistics.pending")
                }
                if budgetAmount > 0 {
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
                            .accessibilityLabel(statCategoryName(item.category))
                            .accessibilityValue(spokenCurrency(item.amount))
                        }
                    .frame(height: 240)
                    .accessibilityLabel("本月分类占比")
                    .accessibilityChartDescriptor(CategoryChartAudioDescriptor(
                        values: categoryTotals.map {
                            CategoryChartAudioValue(
                                label: statCategoryName($0.category),
                                amount: amountDouble($0.amount)
                            )
                        }
                    ))
                    .accessibilityIdentifier("statistics.categoryChart")
                    ForEach(categoryTotals, id: \.category) { item in
                        let ratio = currentTotals.due > 0 ? amountDouble(item.amount) / amountDouble(currentTotals.due) * 100 : 0
                        LabeledContent(statCategoryName(item.category), value: "\(currency(item.amount))，\(ratio.formatted(.number.precision(.fractionLength(0))))%")
                    }
                    }
                }
                if recentMonths.filter({ $0.due > 0 || $0.paid > 0 }).count >= 2 {
                Section("最近六个月应还与已还") {
                    Chart {
                        ForEach(recentMonths) { totals in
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
                    .accessibilityLabel("最近六个月应还与已还趋势，\(recentMonths.map { "\(monthLabel($0.month))应还\(currency($0.due))，已还\(currency($0.paid))" }.joined(separator: "；"))")
                    .accessibilityChartDescriptor(MonthlyChartAudioDescriptor(
                        values: recentMonths.map {
                            MonthlyChartAudioValue(
                                month: monthLabel($0.month),
                                due: amountDouble($0.due),
                                paid: amountDouble($0.paid)
                            )
                        }
                    ))
                    .accessibilityIdentifier("statistics.chart")
                }
                }
                }
            }
            .contentMargins(.bottom, 88, for: .scrollContent)
            .navigationTitle("统计")
        }
    }

    private var monthlyConclusion: String {
        if currentTotals.pendingAmountCount > 0 {
            return "还有 \(currentTotals.pendingAmountCount) 笔账单待补金额"
        }
        if currentTotals.outstanding == 0 {
            return currentTotals.due == 0 ? "本月还没有应还账单" : "本月账单已全部还清"
        }
        return "本月还需准备 \(currency(currentTotals.outstanding))"
    }

    private var monthlyConclusionDetail: String {
        let progress = currentTotals.due > 0
            ? (amountDouble(currentTotals.paid) / amountDouble(currentTotals.due) * 100).rounded()
            : 0
        return "本月应还 \(currency(currentTotals.due))，已完成 \(Int(progress))%"
    }

    private func summaryRow(_ title: String, _ amount: Decimal, _ identifier: String) -> some View {
        LabeledContent(title, value: currency(amount))
            .accessibilityLabel("\(title)，\(spokenCurrency(amount))")
            .accessibilityIdentifier(identifier)
    }

    @ViewBuilder
    private var budgetSection: some View {
        let due = currentTotals.due
        let ratio = budgetAmount > 0 ? amountDouble(due / budgetAmount) : 0
        let over = due > budgetAmount
        Section("本月还款目标") {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("本月应还 \(currency(currentTotals.due))")
                        .font(.subheadline)
                    Spacer()
                    Text("目标 \(currency(budgetAmount))")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                ProgressView(value: min(ratio, 1))
                    .tint(over ? .red : .accentColor)
                if over {
                    Text("已超出目标 \(currency(due - budgetAmount))")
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
        case .mortgage: "房贷"
        case .carLoan: "车贷"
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

private struct CategoryChartAudioValue {
    let label: String
    let amount: Double
}

private struct CategoryChartAudioDescriptor: AXChartDescriptorRepresentable {
    let values: [CategoryChartAudioValue]

    func makeChartDescriptor() -> AXChartDescriptor {
        let labels = values.map(\.label)
        let maximum = max(values.map(\.amount).max() ?? 0, 1)
        let xAxis = AXCategoricalDataAxisDescriptor(title: "账单分类", categoryOrder: labels)
        let yAxis = AXNumericDataAxisDescriptor(
            title: "应还金额",
            range: 0...maximum,
            gridlinePositions: [],
            valueDescriptionProvider: chartCurrency
        )
        let series = AXDataSeriesDescriptor(
            name: "本月分类应还",
            isContinuous: false,
            dataPoints: values.map {
                AXDataPoint(x: $0.label, y: $0.amount, label: $0.label)
            }
        )
        let descriptor = AXChartDescriptor(
            title: "本月分类占比",
            summary: values.map { "\($0.label) \(chartCurrency($0.amount))" }.joined(separator: "，"),
            xAxis: xAxis,
            yAxis: yAxis,
            series: [series]
        )
        descriptor.contentDirection = .radialClockwise
        return descriptor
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

private func currency(_ amount: Decimal) -> String {
    amount.formatted(
        .currency(code: "CNY")
            .precision(.fractionLength(0...BillInputRules.displayFractionDigits(for: amount)))
            .locale(Locale(identifier: "zh_CN"))
    )
}

private func spokenCurrency(_ amount: Decimal) -> String {
    "人民币 \(amount.formatted(.number.precision(.fractionLength(0...BillInputRules.displayFractionDigits(for: amount))))) 元"
}

private extension BillStatus {
    var title: String {
        switch self {
        case .pendingAmount: "待补金额"
        case .unpaid: "待还"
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
