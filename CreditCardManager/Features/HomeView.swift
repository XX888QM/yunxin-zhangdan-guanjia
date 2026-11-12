import Accessibility
import Charts
import StoreKit
import SwiftData
import SwiftUI
import UIKit
import UserNotifications

/// 首页一次刷新所需的全部派生数据：账单只遍历一遍，分好区、算好合计。
/// 「待办」只展示逾期和本月账期；未来月份仍保留在账单页供提醒与后续处理。
private struct HomeDashboard {
    struct Item: Identifiable {
        /// 合并的逾期卡片里是最早的一期（点开、我已还款都作用于它）。
        let bill: Bill
        /// 同一计划合并的逾期期数；1 = 未合并。
        let mergedCount: Int
        /// 剩余待还；合并时为各期合计。
        let amount: Decimal
        var id: UUID { bill.id }
        var isMerged: Bool { mergedCount > 1 }
    }

    var today: [Item] = []
    var week: [Item] = []
    var later: [Item] = []
    /// 本月及逾期、金额已填的剩余待还合计。
    var outstanding: Decimal = 0
    var overdueOutstanding: Decimal = 0
    var monthTotalCount = 0
    var monthPaidCount = 0
    /// 与「7天内待还」明细同口径：含今天与第 7 天，跨月也算，金额待填不计入。
    var nextSevenDaysBills: [Bill] = []
    var nextSevenDaysOutstanding: Decimal = 0
    /// 今天及以后最早的一笔未结清账单（可能在下个月）。
    var nextOpenBill: Bill?

    var hasOpenItems: Bool { !(today.isEmpty && week.isEmpty && later.isEmpty) }
    var openItemCount: Int { today.count + week.count + later.count }

    /// `bills` 须已按 dueDate 升序（@Query 保证）。
    init(bills: [Bill], now: Date, calendar: Calendar) {
        let todayStart = calendar.startOfDay(for: now)
        let month = calendar.dateInterval(of: .month, for: now)
        let monthStart = month?.start ?? .distantPast
        let monthEnd = month?.end ?? .distantFuture
        // 7 天内 = 明天到第 7 天（今天归「今天要处理」）。
        let weekEnd = calendar.date(byAdding: .day, value: 8, to: todayStart) ?? todayStart

        var overdueGroups: [UUID: [Bill]] = [:]
        var overdueSingles: [Item] = []
        var otherToday: [Item] = []

        for bill in bills where !bill.isSkipped {
            let due = calendar.startOfDay(for: bill.dueDate)
            let remaining = BillRules.remaining(amount: bill.amount, paid: bill.paidAmount)
            let isOpen = bill.isOpen

            if !bill.isReminderItem, bill.dueDate >= monthStart, bill.dueDate < monthEnd {
                monthTotalCount += 1
                if !isOpen { monthPaidCount += 1 }
            }
            if !bill.amountPending, remaining > 0,
               BillRules.isInNextSevenDays(bill.dueDate, now: now, calendar: calendar) {
                nextSevenDaysBills.append(bill)
                nextSevenDaysOutstanding += remaining
            }
            guard isOpen else { continue }
            if nextOpenBill == nil, due >= todayStart { nextOpenBill = bill }
            // 月底时下个月初 7 天内到期的也要出现在「7 天内」，但不计入「本月还要还」。
            let inThisMonth = bill.dueDate < monthEnd
            guard inThisMonth || due < weekEnd else { continue }

            let overdue = due < todayStart && !bill.amountPending
            if inThisMonth, !bill.amountPending, !bill.isReminderItem {
                outstanding += remaining
                if overdue { overdueOutstanding += remaining }
            }
            if overdue, !bill.isReminderItem, let planID = bill.plan?.id {
                overdueGroups[planID, default: []].append(bill)
                continue
            }
            let item = Item(bill: bill, mergedCount: 1, amount: remaining)
            if overdue {
                overdueSingles.append(item)
            } else if due <= todayStart || bill.amountPending {
                otherToday.append(item)
            } else if due < weekEnd {
                week.append(item)
            } else {
                later.append(item)
            }
        }

        let merged = overdueGroups.values.compactMap { group -> Item? in
            guard let first = group.first else { return nil }
            let total = group.reduce(Decimal.zero) {
                $0 + BillRules.remaining(amount: $1.amount, paid: $1.paidAmount)
            }
            return Item(bill: first, mergedCount: group.count, amount: total)
        }
        today = (merged + overdueSingles).sorted { $0.bill.dueDate < $1.bill.dueDate } + otherToday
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
                    graceDays: bill.plan?.graceDays ?? 0,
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

struct HomeView: View {
    @Environment(AppNavigationModel.self) private var navigation
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.modelContext) private var modelContext
    @Environment(\.requestReview) private var requestReview
    @Query(sort: \Bill.dueDate) private var bills: [Bill]
    @AppStorage(ElderMode.key) private var elderMode = false

    @ObservedObject var session: AppSession
    let notificationScheduler: NotificationScheduler

    @State private var notificationStatus: UNAuthorizationStatus = .notDetermined
    @State private var hasLoadedNotificationStatus = false
    @State private var showsAddBill = false
    @State private var repaymentBill: Bill?
    @State private var pendingDeleteBill: Bill?
    @State private var editAmountBill: Bill?
    @State private var fillAmountBill: Bill?
    @State private var quickPayBill: Bill?
    @State private var navigateBill: Bill?
    @State private var showsNextSevenDays = false
    @State private var showsLater = false
    @State private var isActing = false
    @State private var toast: UndoToastItem?
    @State private var actionMessage: String?

    var body: some View {
        let now = Date()
        let calendar = Calendar.current
        let dashboard = HomeDashboard(bills: bills, now: now, calendar: calendar)
        let reviewLine = elderMode ? nil : HomeDashboard.reviewLine(bills: bills, now: now, calendar: calendar)

        NavigationStack {
            List {
                Group {
                    headerRow
                    if dashboard.hasOpenItems {
                        HomeSummaryHeader(
                            dashboard: dashboard,
                            elderMode: elderMode,
                            onOpenNextSevenDays: { showsNextSevenDays = true }
                        )
                    }
                    if notificationStatus == .denied {
                        notificationWarning
                    } else if hasLoadedNotificationStatus, notificationStatus == .notDetermined {
                        // 换机恢复、重装后权限会回到「未询问」，此时一条提醒都排不上。
                        notificationPermissionPrompt
                    }
                    if !elderMode, showsBackupReminder {
                        backupReminder
                    }
                }
                .homeRow()

                if bills.isEmpty {
                    emptyState.homeRow()
                } else if !dashboard.hasOpenItems {
                    finishedState(dashboard).homeRow()
                } else {
                    billSection("今天要处理", items: dashboard.today, identifier: "home.section.today")
                    billSection("7 天内", items: dashboard.week, identifier: "home.section.week")
                    if elderMode {
                        if dashboard.today.isEmpty, dashboard.week.isEmpty {
                            Text("7 天内没有要处理的，本月稍后还有 \(dashboard.later.count) 笔")
                                .font(.title3)
                                .foregroundStyle(.secondary)
                                .homeRow()
                        }
                    } else {
                        laterSection(dashboard.later)
                    }
                }

                if !elderMode, !bills.isEmpty {
                    statisticsFooter(reviewLine: reviewLine).homeRow()
                }
            }
            .listStyle(.plain)
            .contentMargins(.bottom, 88, for: .scrollContent)
            .scrollContentBackground(.hidden)
            .background(Color(.systemGroupedBackground))
            .overlay(alignment: .bottomTrailing) { floatingAddButton }
            .navigationDestination(item: $navigateBill) { bill in
                BillOccurrenceDetailView(bill: bill, notificationScheduler: notificationScheduler)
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
            .sheet(item: $quickPayBill) { bill in
                HomeQuickPaySheet(billName: bill.displayName) { amount in
                    run(recordsFullPayment: true, amountSuffix: currency(amount)) {
                        try await $0.fillAmountAndMarkPaid(bill, amount: amount)
                    }
                }
                .presentationDetents([.medium, .large])
            }
            .sheet(isPresented: $showsNextSevenDays) {
                NextSevenDaysBillsView(
                    bills: dashboard.nextSevenDaysBills,
                    notificationScheduler: notificationScheduler
                )
            }
#if DEBUG
            .onAppear {
                // UI 测试：自动弹出含金额的 Sheet，配合窗口级隐私遮罩验证覆盖
                let args = ProcessInfo.processInfo.arguments
                guard args.contains("-ui-testing") else { return }
                let first = (dashboard.today + dashboard.week + dashboard.later).first?.bill
                if args.contains("-ui-auto-present-repay-sheet"), repaymentBill == nil, let first {
                    repaymentBill = first
                }
                if args.contains("-ui-auto-present-amount-sheet"), editAmountBill == nil, let first {
                    editAmountBill = first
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
        .undoToast($toast) { token in
            run(recordsFullPayment: false) { try await $0.undo(token) }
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

    /// 单手可达的右下角添加按钮；与右上角「+ 账单」走同一添加流程。
    private var floatingAddButton: some View {
        Button {
            showsAddBill = true
        } label: {
            Image(systemName: "plus")
                .font(.title2.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 56, height: 56)
                .background(Circle().fill(Color.accentColor))
                .shadow(color: .black.opacity(0.2), radius: 6, y: 3)
        }
        .buttonStyle(.plain)
        .padding(.trailing, 20)
        .padding(.bottom, 20)
        .accessibilityLabel("添加账单")
        .accessibilityIdentifier("home.addFloating")
    }

    @ViewBuilder
    private func billSection(_ title: String, items: [HomeDashboard.Item], identifier: String) -> some View {
        if !items.isEmpty {
            Section {
                ForEach(items) { item in
                    card(item)
                }
            } header: {
                Text(title)
                    .font(elderMode ? .title2.bold() : .headline)
                    .foregroundStyle(.primary)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier(identifier)
            }
        }
    }

    @ViewBuilder
    private func laterSection(_ items: [HomeDashboard.Item]) -> some View {
        if !items.isEmpty {
            Section {
                if showsLater {
                    ForEach(items) { item in
                        card(item)
                    }
                }
            } header: {
                Button {
                    withAnimation { showsLater.toggle() }
                } label: {
                    HStack {
                        Text("本月稍后")
                            .font(.headline)
                            .foregroundStyle(.primary)
                        Text("\(items.count) 笔")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(showsLater ? 90 : 0))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("本月稍后，\(items.count) 笔")
                .accessibilityValue(showsLater ? "已展开" : "已收起")
                .accessibilityHint(showsLater ? "双击收起" : "双击展开")
                .accessibilityIdentifier("home.section.later")
            }
        }
    }

    private func card(_ item: HomeDashboard.Item) -> some View {
        let bill = item.bill
        return HomeBillCard(
            item: item,
            elderMode: elderMode,
            isBusy: isActing,
            onOpen: { navigateBill = bill },
            onPrimary: { primaryAction(bill) },
            onFillAmount: { fillAmountBill = bill }
        )
        .homeRow()
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if bill.plan == nil {
                Button(role: .destructive) {
                    pendingDeleteBill = bill
                } label: {
                    Label("删除", systemImage: "trash")
                }
            }
            Button {
                editAmountBill = bill
            } label: {
                Label("编辑", systemImage: "pencil")
            }
            .tint(.blue)
        }
    }

    private func statisticsFooter(reviewLine: String?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                navigation.selectedTab = .statistics
            } label: {
                HStack {
                    Label("本月统计", systemImage: "chart.bar")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 12)
                .padding(.horizontal, 14)
                .background(.background, in: RoundedRectangle(cornerRadius: 14))
            }
            .buttonStyle(.plain)
            .accessibilityHint("打开统计页")
            .accessibilityIdentifier("home.statistics")
            if let reviewLine {
                Text(reviewLine)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
                    .accessibilityIdentifier("home.review")
            }
        }
        .padding(.top, 8)
    }

    // MARK: - 一键操作

    private func primaryAction(_ bill: Bill) {
        if bill.isReminderItem {
            run(recordsFullPayment: false) { try await $0.markDone(bill) }
        } else if bill.amountPending {
            quickPayBill = bill
        } else {
            let amount = currency(BillRules.remaining(amount: bill.amount, paid: bill.paidAmount))
            run(recordsFullPayment: true, amountSuffix: amount) { try await $0.markFullyPaid(bill) }
        }
    }

    /// 执行一步操作（还清 / 已办 / 撤销），成功给撤销条，失败沿用提示弹窗。
    private func run(
        recordsFullPayment: Bool,
        amountSuffix: String? = nil,
        _ work: @escaping (BillQuickActions) async throws -> BillQuickActions.Outcome
    ) {
        guard !isActing else { return }
        isActing = true
        Task {
            defer { isActing = false }
            do {
                let outcome = try await work(
                    BillQuickActions(modelContext: modelContext, notificationScheduler: notificationScheduler)
                )
                Haptics.success()
                toast = UndoToastItem(
                    message: [outcome.message, amountSuffix].compactMap { $0 }.joined(separator: " "),
                    undo: outcome.undo
                )
                let warned = presentPostSaveWarning(outcome.report)
                if recordsFullPayment, RatingPromptPolicy.recordFullyPaid(), !warned {
                    requestReview()
                }
            } catch {
                Haptics.failure()
                actionMessage = (error as? LocalizedError)?.errorDescription ?? "没有保存成功，请稍后重试。"
            }
        }
    }

    /// 与还款 Sheet 相同的保存后提示：下一期生成失败、近期提醒容量不足、提醒未生效。
    private func presentPostSaveWarning(_ report: PaymentRecordPostSaveReport?) -> Bool {
        guard let report else { return false }
        if report.scheduleErrorMessage != nil {
            actionMessage = "已记录，但下一期生成失败，重开 App 会自动补上。"
        } else if notificationScheduler.shouldPresentCapacityWarning(for: report.notificationReport) {
            actionMessage = "已记录，但\(report.notificationReport.capacityDescription)"
        } else if !report.notificationReport.isSuccessful {
            actionMessage = "已记录，提醒未生效"
        } else {
            return false
        }
        return true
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

    // MARK: - 空状态

    private var emptyState: some View {
        ContentUnavailableView {
            Label("还没有账单", systemImage: "tray")
        } description: {
            Text("添加信用卡还款、房租、话费等账单，到期自动提醒你还款")
        } actions: {
            Button("添加第一笔账单") { navigation.showAddBill() }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
        }
        .padding(.top, 60)
        .accessibilityIdentifier("home.empty")
    }

    /// 本月没有要处理的了：已全部还清，或本月本来就没有账单。
    private func finishedState(_ dashboard: HomeDashboard) -> some View {
        let allPaid = dashboard.monthTotalCount > 0
        return ContentUnavailableView {
            Label(allPaid ? "这个月都还完了 🎉" : "本月暂无待办",
                  systemImage: allPaid ? "checkmark.seal" : "tray")
        } description: {
            if let next = dashboard.nextOpenBill {
                Text("下次：\(monthDayText(next.dueDate)) \(next.displayName)")
            } else {
                Text("后面暂时没有要还的账单")
            }
        } actions: {
            Button("查看全部账单") { navigation.showBills() }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
        }
        .padding(.top, 40)
        .accessibilityIdentifier("home.empty")
    }

    // MARK: - 通知与备份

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

    private var notificationPermissionPrompt: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("还没开启通知")
                    .font(.subheadline.weight(.semibold))
                Text("不开启就收不到还款提醒")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("开启通知") {
                Task {
                    _ = try? await notificationScheduler.requestPermission()
                    notificationStatus = await notificationScheduler.authorizationStatus()
                    _ = await NotificationCoordinator(
                        modelContext: modelContext,
                        scheduler: notificationScheduler
                    ).reconcile()
                }
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("home.notification.enable")
        }
        .padding()
        .background(.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityIdentifier("home.notification.notDetermined")
    }

    private func refreshNotificationStatus() {
        Task {
            notificationStatus = await notificationScheduler.authorizationStatus()
            hasLoadedNotificationStatus = true
        }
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

private extension View {
    func homeRow() -> some View {
        listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }
}

private struct HomeSummaryHeader: View {
    let dashboard: HomeDashboard
    let elderMode: Bool
    let onOpenNextSevenDays: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if dashboard.outstanding > 0 {
                VStack(alignment: .leading, spacing: 4) {
                    Text("本月还要还")
                        .font(elderMode ? .title3 : .subheadline)
                        .foregroundStyle(.white.opacity(0.75))
                    Text(currency(dashboard.outstanding))
                        .font(.system(.largeTitle, design: .rounded).bold())
                        .lineLimit(1)
                        .minimumScaleFactor(0.4)
                        .accessibilityLabel("本月还要还，\(spokenCurrency(dashboard.outstanding))")
                        .accessibilityIdentifier("dashboard.outstanding")
                }
            } else {
                // 只剩金额待填或到期事项：不显示「¥0」。
                Text("本月还有 \(dashboard.openItemCount) 笔要处理")
                    .font(.title2.bold())
                    .accessibilityIdentifier("dashboard.openCount")
            }

            if dashboard.monthTotalCount > 0 {
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(
                        value: Double(dashboard.monthPaidCount),
                        total: Double(dashboard.monthTotalCount)
                    )
                    .tint(.green)
                    Text("已还 \(dashboard.monthPaidCount) 笔 / 共 \(dashboard.monthTotalCount) 笔")
                        .font(elderMode ? .body : .footnote)
                        .foregroundStyle(.white.opacity(0.8))
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("本月已还 \(dashboard.monthPaidCount) 笔，共 \(dashboard.monthTotalCount) 笔")
                .accessibilityIdentifier("dashboard.progress")
            }

            if !elderMode {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 16) { secondaryItems }
                    VStack(alignment: .leading, spacing: 8) { secondaryItems }
                }
            }
        }
        .foregroundStyle(.white)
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
    private var secondaryItems: some View {
        if dashboard.overdueOutstanding > 0 {
            Text("含逾期 \(currency(dashboard.overdueOutstanding))")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color(red: 1, green: 0.55, blue: 0.55))
                .lineLimit(1)
                .accessibilityLabel("已逾期，\(spokenCurrency(dashboard.overdueOutstanding))")
                .accessibilityIdentifier("dashboard.overdue")
        }
        if !dashboard.nextSevenDaysBills.isEmpty {
            Button(action: onOpenNextSevenDays) {
                HStack(spacing: 4) {
                    Text("7 天内要还")
                    Text(currency(dashboard.nextSevenDaysOutstanding))
                        .fontWeight(.semibold)
                        .accessibilityLabel("7天内待还，\(spokenCurrency(dashboard.nextSevenDaysOutstanding))")
                        .accessibilityIdentifier("dashboard.nextSevenDays")
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.bold))
                }
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(1)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("dashboard.nextSevenDays.open")
            .accessibilityHint("查看未来 7 天内待还账单")
        }
    }
}

private struct HomeBillCard: View {
    let item: HomeDashboard.Item
    let elderMode: Bool
    let isBusy: Bool
    let onOpen: () -> Void
    let onPrimary: () -> Void
    let onFillAmount: () -> Void

    private var bill: Bill { item.bill }

    var body: some View {
        let days = Calendar.current.dateComponents(
            [.day],
            from: Calendar.current.startOfDay(for: Date()),
            to: Calendar.current.startOfDay(for: bill.dueDate)
        ).day ?? 0

        Group {
            if elderMode {
                elderLayout(days: days)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        Button(action: onOpen) { compactInfo(days: days) }
                            .buttonStyle(.plain)
                            .modifier(CardOpenAccessibility(label: accessibilityText(days: days)))
                        actionButtons(fullWidth: false)
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        Button(action: onOpen) { stackedInfo(days: days) }
                            .buttonStyle(.plain)
                            .modifier(CardOpenAccessibility(label: accessibilityText(days: days)))
                        HStack { actionButtons(fullWidth: false) }
                    }
                }
            }
        }
        .padding(14)
        .background(.background, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.primary.opacity(0.05), lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home.bill.card")
    }

    // MARK: 布局

    private func compactInfo(days: Int) -> some View {
        HStack(spacing: 10) {
            BillCategoryIcon(category: bill.category, size: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(bill.displayName)
                    .font(.headline)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .layoutPriority(1)
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 2) {
                amountView(font: .headline)
                dueView(days: days, font: .caption.weight(.semibold))
            }
            .fixedSize()
        }
        .contentShape(Rectangle())
    }

    /// 大字号时：名称、副标题、金额各占一行，金额不在数字中间折行。
    private func stackedInfo(days: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                BillCategoryIcon(category: bill.category, size: 34)
                Text(bill.displayName)
                    .font(.headline)
                    .lineLimit(2)
            }
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            amountView(font: .headline)
            dueView(days: days, font: .caption.weight(.semibold))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func elderLayout(days: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: onOpen) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(bill.displayName)
                        .font(.title2.bold())
                        .lineLimit(2)
                    amountView(font: .title2.bold())
                    dueView(days: days, font: .title3.weight(.semibold))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .modifier(CardOpenAccessibility(label: accessibilityText(days: days)))
            actionButtons(fullWidth: true)
        }
    }

    @ViewBuilder
    private func amountView(font: Font) -> some View {
        if bill.isReminderItem {
            EmptyView()
        } else if bill.amountPending {
            Text("金额待填")
                .font(font)
                .foregroundStyle(.orange)
                .lineLimit(1)
        } else {
            Text(currency(item.amount))
                .font(font)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.5)
        }
    }

    private func dueView(days: Int, font: Font) -> some View {
        Text(elderMode ? elderDueText(days) : dueText(days))
            .font(font)
            .foregroundStyle(days < 0 ? Color.red : (days <= 3 ? Color.orange : Color.secondary))
            .lineLimit(1)
    }

    @ViewBuilder
    private func actionButtons(fullWidth: Bool) -> some View {
        let name = bill.displayName
        if bill.isReminderItem {
            actionButton("已办", label: "\(name)，已办", id: "dashboard.bill.done", fullWidth: fullWidth, action: onPrimary)
        } else if bill.amountPending {
            if !fullWidth {
                Button("填金额", action: onFillAmount)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                    .disabled(isBusy)
                    .accessibilityLabel("\(name)，填金额")
                    .accessibilityIdentifier("dashboard.bill.completeAmount")
            }
            actionButton("我已还款", label: "\(name)，我已还款", id: "dashboard.bill.fillAndPay", fullWidth: fullWidth, action: onPrimary)
        } else {
            actionButton(
                "我已还款",
                label: item.isMerged ? "\(name)，最早一期我已还款" : "\(name)，我已还款",
                id: "dashboard.bill.repay",
                fullWidth: fullWidth,
                action: onPrimary
            )
        }
    }

    private func actionButton(
        _ title: String,
        label: String,
        id: String,
        fullWidth: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .lineLimit(1)
                .frame(maxWidth: fullWidth ? .infinity : nil)
        }
        .font(fullWidth ? .title3.bold() : .subheadline.weight(.semibold))
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(fullWidth ? .roundedRectangle(radius: 14) : .capsule)
        .controlSize(fullWidth ? .large : .small)
        .disabled(isBusy)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    // MARK: 文案

    private var subtitle: String {
        if item.isMerged {
            return "逾期 \(item.mergedCount) 期 共 \(currency(item.amount))"
        }
        let calendar = Calendar.current
        var parts: [String] = []
        let month = calendar.component(.month, from: bill.billingMonth)
        switch bill.category {
        case .creditCard:
            parts.append("\(month)月账单")
            let reference = [bill.plan?.bankCardNumber, bill.card?.lastFour]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty }
            if let reference {
                parts.append("尾号\(SensitiveReferenceFormatter.lastFourDigits(from: reference))")
            }
        case .reminder:
            parts.append("到期事项")
        default:
            parts.append("\(month)月")
        }
        if let owner = bill.plan?.ownerName?.trimmingCharacters(in: .whitespacesAndNewlines), !owner.isEmpty {
            parts.append(owner)
        }
        if !bill.amountPending, !bill.isReminderItem, bill.paidAmount > 0 {
            parts.append("已还\(currency(bill.paidAmount))")
        }
        return parts.joined(separator: " · ")
    }

    private func dueText(_ days: Int) -> String {
        switch days {
        case 0: "今天"
        case 1: "明天"
        case let d where d > 1: "\(d)天后"
        default: "逾期\(-days)天"
        }
    }

    private func elderDueText(_ days: Int) -> String {
        switch days {
        case 0: "今天到期"
        case let d where d > 0: "还剩\(d)天"
        default: "逾期\(-days)天"
        }
    }

    private func accessibilityText(days: Int) -> String {
        let name = bill.displayName
        if item.isMerged {
            return "\(name)，逾期\(item.mergedCount)期，共\(spokenCurrency(item.amount))"
        }
        var text = "\(name)，\(monthDayText(bill.dueDate))到期"
        if days < 0 { text += "，已逾期\(-days)天" }
        if bill.isReminderItem {
            text += "，到期事项"
        } else if bill.amountPending {
            text += "，金额待填"
        } else if bill.paidAmount > 0 {
            text += "，已还部分，待还\(spokenCurrency(item.amount))"
        } else {
            text += "，待还\(spokenCurrency(item.amount))"
        }
        return text
    }
}

private struct CardOpenAccessibility: ViewModifier {
    let label: String

    func body(content: Content) -> some View {
        content
            .accessibilityLabel(label)
            .accessibilityHint("双击查看账单详情")
            .accessibilityIdentifier("home.bill.open")
    }
}

/// 金额待填的账单点「我已还款」：只问一个数，填上即记为还清。
private struct HomeQuickPaySheet: View {
    let billName: String
    let onSave: (Decimal) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var amountText = ""
    @State private var errorMessage: String?
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("金额", text: $amountText)
                        .keyboardType(.decimalPad)
                        .font(.title2)
                        .focused($focused)
                        .accessibilityLabel("这期还了多少")
                        .accessibilityIdentifier("home.quickPay.amount")
                } header: {
                    Text(billName)
                } footer: {
                    Text("保存后这期金额按此填写，并记为已还清。")
                }
                if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .accessibilityIdentifier("home.quickPay.error")
                }
            }
            .navigationTitle("这期还了多少？")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: save)
                        .accessibilityIdentifier("home.quickPay.save")
                }
            }
            .onAppear { focused = true }
        }
        .accessibilityIdentifier("home.quickPay.sheet")
    }

    private func save() {
        let text = NotificationQuickActionPerformer.normalizedAmountText(amountText)
        guard let amount = BillInputRules.decimal(from: text),
              amount > 0,
              BillInputRules.isAllowedNewAmount(amount) else {
            errorMessage = "请输入大于 0 的金额，最多保留两位小数。"
            Haptics.failure()
            return
        }
        dismiss()
        onSave(amount)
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
                    Text("含今天和第 7 天，跨月的账单也会显示；金额待填的不计入。")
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
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.6)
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

/// 「12月5日」：不依赖系统地区格式。
private func monthDayText(_ date: Date) -> String {
    let parts = Calendar.current.dateComponents([.month, .day], from: date)
    return "\(parts.month ?? 0)月\(parts.day ?? 0)日"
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

    var body: some View {
        // 每次刷新只把全部账单统计一遍；以前每个数字各算一遍，账单多了打开统计页会顿。
        let stats = StatisticsData(bills: bills)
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
                        Text(monthlyConclusion(stats))
                            .font(.title3.weight(.semibold))
                        Text(monthlyConclusionDetail(stats))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 8)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("statistics.conclusion")
                }
                Section("本月") {
                    summaryRow("应还", stats.currentTotals.due, "statistics.due")
                    summaryRow("已还", stats.currentTotals.paid, "statistics.paid")
                    summaryRow("待还", stats.currentTotals.outstanding, "statistics.outstanding")
                    LabeledContent("待补金额", value: "\(stats.currentTotals.pendingAmountCount) 笔")
                        .accessibilityIdentifier("statistics.pending")
                }
                if budgetAmount > 0 {
                    budgetSection(stats)
                }
                if !stats.categoryTotals.isEmpty {
                    Section("本月分类占比") {
                    Chart(stats.categoryTotals, id: \.category) { item in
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
                        values: stats.categoryTotals.map {
                            CategoryChartAudioValue(
                                label: statCategoryName($0.category),
                                amount: amountDouble($0.amount)
                            )
                        }
                    ))
                    .accessibilityIdentifier("statistics.categoryChart")
                    ForEach(stats.categoryTotals, id: \.category) { item in
                        let ratio = stats.currentTotals.due > 0 ? amountDouble(item.amount) / amountDouble(stats.currentTotals.due) * 100 : 0
                        LabeledContent(statCategoryName(item.category), value: "\(currency(item.amount))，\(ratio.formatted(.number.precision(.fractionLength(0))))%")
                    }
                    }
                }
                if stats.recentMonths.filter({ $0.due > 0 || $0.paid > 0 }).count >= 2 {
                Section("最近六个月应还与已还") {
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
                    .accessibilityLabel("最近六个月应还与已还趋势，\(stats.recentMonths.map { "\(monthLabel($0.month))应还\(currency($0.due))，已还\(currency($0.paid))" }.joined(separator: "；"))")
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
                }
                }
            }
            .contentMargins(.bottom, 88, for: .scrollContent)
            .navigationTitle("统计")
        }
    }

    private func monthlyConclusion(_ stats: StatisticsData) -> String {
        // 逾期最要紧，优先提示；其次是待补金额。
        if stats.overdueCount > 0 {
            return "有 \(stats.overdueCount) 笔已逾期，共 \(currency(stats.overdueOutstanding))，请尽快处理"
        }
        if stats.currentTotals.pendingAmountCount > 0 {
            return "还有 \(stats.currentTotals.pendingAmountCount) 笔账单待补金额"
        }
        if stats.currentTotals.outstanding == 0 {
            return stats.currentTotals.due == 0 ? "本月还没有应还账单" : "本月账单已全部还清"
        }
        return "本月还需准备 \(currency(stats.currentTotals.outstanding))"
    }

    private func monthlyConclusionDetail(_ stats: StatisticsData) -> String {
        let progress = stats.currentTotals.due > 0
            ? (amountDouble(stats.currentTotals.paid) / amountDouble(stats.currentTotals.due) * 100).rounded()
            : 0
        return "本月应还 \(currency(stats.currentTotals.due))，已完成 \(Int(progress))%"
    }

    private func summaryRow(_ title: String, _ amount: Decimal, _ identifier: String) -> some View {
        LabeledContent(title, value: currency(amount))
            .accessibilityLabel("\(title)，\(spokenCurrency(amount))")
            .accessibilityIdentifier(identifier)
    }

    @ViewBuilder
    private func budgetSection(_ stats: StatisticsData) -> some View {
        let due = stats.currentTotals.due
        let ratio = budgetAmount > 0 ? amountDouble(due / budgetAmount) : 0
        let over = due > budgetAmount
        Section("本月还款目标") {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("本月应还 \(currency(stats.currentTotals.due))")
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
        case .utilities: "水电燃气"
        case .buyNowPayLater: "先享后付"
        case .socialInsurance: "社保医保"
        case .tuition: "学费"
        case .reminder: "到期事项"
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
        case .pendingAmount: "金额待填"
        case .unpaid: "待还"
        case .partial: "部分已还"
        case .paid: "已还清"
        case .overdue: "已逾期"
        }
    }
}

/// 统计页一次刷新所需的全部汇总，只遍历账单若干次。
private struct StatisticsData {
    let currentTotals: MonthlyBillTotals
    let recentMonths: [MonthlyBillTotals]
    let categoryTotals: [(category: BillCategory, amount: Decimal)]
    let overdueCount: Int
    let overdueOutstanding: Decimal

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
