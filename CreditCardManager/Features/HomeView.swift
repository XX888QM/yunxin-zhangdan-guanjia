import StoreKit
import SwiftData
import SwiftUI
import UIKit
import UserNotifications

/// 首页一次刷新所需的全部派生数据：账单只遍历一遍，分好区、算好合计。
/// 「待办」只展示逾期、本月和 7 天内（可跨月）的账期；未来月份仍保留在账单页供提醒与后续处理。
private struct HomeDashboard {
    struct Item: Identifiable {
        /// 合并的逾期卡片里是最早的一期（点开、还最早一期都作用于它）。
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
    /// 已逾期期数（`Bill.isOverdue` 口径，与本月明细一致：金额已填、不含到期事项）。
    var overdueCount = 0
    /// 已过还款日但金额待填的期数：不算逾期，但状态卡同样变红提示。
    var overduePendingCount = 0
    var overdueOutstanding: Decimal = 0
    /// 今天到期、金额已填的剩余待还合计。
    var todayDueOutstanding: Decimal = 0
    /// 下个月初 7 天内到期、金额已填的剩余待还：本月都还清时状态卡改显示「7 天内要还」，不落到「有 N 笔要处理」。
    var crossMonthWeekOutstanding: Decimal = 0
    var monthTotalCount = 0
    var monthPaidCount = 0
    /// 今天及以后最早的一笔未结清账单（可能在下个月）。
    var nextOpenBill: Bill?

    var hasPastDue: Bool { overdueCount + overduePendingCount > 0 }
    var hasOpenItems: Bool { !(today.isEmpty && week.isEmpty && later.isEmpty) }
    var openItemCount: Int { today.count + week.count + later.count }

    /// `bills` 须已按 dueDate 升序（@Query 保证）。
    init(bills: [Bill], now: Date, calendar: Calendar) {
        let todayStart = calendar.startOfDay(for: now)
        let month = calendar.dateInterval(of: .month, for: now)
        let monthStart = month?.start ?? .distantPast
        let monthEnd = month?.end ?? .distantFuture
        // 7 天内 = 明天到第 7 天（今天归「需要处理」）。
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
            guard isOpen else { continue }
            if nextOpenBill == nil, due >= todayStart { nextOpenBill = bill }
            // 月底时下个月初 7 天内到期的也要出现在「7 天内」，但不计入「本月还要还」。
            let inThisMonth = bill.dueDate < monthEnd
            guard inThisMonth || due < weekEnd else { continue }

            if !bill.isReminderItem {
                if bill.isOverdue(now: now, calendar: calendar) {
                    overdueCount += 1
                } else if due < todayStart {
                    // 金额待填但已过还款日：单独计数，不混进「已逾期 N 笔 ¥X」。
                    overduePendingCount += 1
                }
                if !bill.amountPending {
                    if inThisMonth { outstanding += remaining } else { crossMonthWeekOutstanding += remaining }
                    if due < todayStart { overdueOutstanding += remaining }
                    if due == todayStart { todayDueOutstanding += remaining }
                }
            }
            let overdue = due < todayStart && !bill.amountPending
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
}

struct HomeView: View {
    @Environment(AppNavigationModel.self) private var navigation
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.modelContext) private var modelContext
    @Environment(\.requestReview) private var requestReview
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Query(sort: \Bill.dueDate) private var bills: [Bill]
    @AppStorage(ElderMode.key) private var elderMode = false

    @ObservedObject var session: AppSession
    let notificationScheduler: NotificationScheduler

    @State private var notificationStatus: UNAuthorizationStatus = .notDetermined
    @State private var hasLoadedNotificationStatus = false
    @State private var showsAddBill = false
    @State private var showsStatistics = false
    @State private var exportsBackup = false
    @State private var repaymentBill: Bill?
    @State private var pendingDeleteBill: Bill?
    @State private var editAmountBill: Bill?
    @State private var fillAmountBill: Bill?
    @State private var navigateBill: Bill?
    @State private var showsLater = false
    @State private var isActing = false
    @State private var toast: UndoToastItem?
    @State private var actionMessage: String?

    var body: some View {
        let dashboard = HomeDashboard(bills: bills, now: Date(), calendar: .current)

        NavigationStack {
            List {
                tipBanner.homeRow()

                if bills.isEmpty {
                    emptyState.homeRow()
                } else if !dashboard.hasOpenItems {
                    finishedState(dashboard).homeRow()
                    statisticsLink.homeRow()
                } else {
                    HomeSummaryHeader(dashboard: dashboard) { showsStatistics = true }
                        .homeRow()
                    billSection("需要处理", items: dashboard.today, identifier: "home.section.today")
                    billSection("7 天内", items: dashboard.week, identifier: "home.section.week")
                    laterSection(dashboard.later)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Color(.systemGroupedBackground))
            .navigationTitle("待办")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showsAddBill = true
                    } label: {
                        // 文字按钮「＋ 添加」：Label 在导航栏里会被系统收成只剩图标。
                        HStack(spacing: 4) {
                            Image(systemName: "plus")
                            Text("添加")
                        }
                        .fontWeight(.semibold)
                    }
                    .accessibilityLabel("添加账单")
                    .accessibilityIdentifier("bill.add")
                }
            }
            .navigationDestination(item: $navigateBill) { bill in
                BillOccurrenceDetailView(bill: bill, notificationScheduler: notificationScheduler)
            }
            .navigationDestination(isPresented: $showsStatistics) {
                StatisticsView(notificationScheduler: notificationScheduler)
            }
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
                PendingAmountFillSheet(bill: bill, notificationScheduler: notificationScheduler) { amount, minimum in
                    // 唯一写账路径：填金额 + 还清在 BillQuickActions 里完成，撤销只撤还款、金额保留。
                    run(recordsFullPayment: true, amountSuffix: AppFormat.currency(amount)) {
                        try await $0.fillAmountAndMarkPaid(bill, amount: amount, minimumPayment: minimum)
                    }
                }
            }
            .backupExporter(isPresented: $exportsBackup, session: session) { message in
                if let message { actionMessage = message }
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
                "删除这笔账单？",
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
                Text("删除后无法恢复，相关提醒也会取消")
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

    /// 大字模式或系统辅助大字号：整列卡片统一竖排，按钮占满一行。
    /// 系统字号 xxLarge 起横排就放不下「逾期 2 期 · 最早 10月15日」和按钮，按钮会被挤成省略号。
    private var stackedCards: Bool { elderMode || dynamicTypeSize >= .xxLarge }

    @ViewBuilder
    private func billSection(_ title: String, items: [HomeDashboard.Item], identifier: String) -> some View {
        if !items.isEmpty {
            Section {
                ForEach(items) { item in
                    card(item)
                }
            } header: {
                Text("\(title) · \(items.count) 笔")
                    .font(.headline)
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
                        Text("本月稍后 · \(items.count) 笔")
                            .font(.headline)
                            .foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(showsLater ? 90 : 0))
                    }
                    .frame(minHeight: 44)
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
            stacked: stackedCards,
            largeButton: elderMode,
            isBusy: isActing,
            onOpen: { navigateBill = bill },
            onPrimary: { primaryAction(bill) }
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
            .tint(.accentColor)
        }
    }

    private var statisticsLink: some View {
        Button {
            showsStatistics = true
        } label: {
            HStack {
                Text("本月明细")
                    .font(.headline)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(16)
            .frame(minHeight: 44)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("home.statistics")
    }

    // MARK: - 一键操作

    private func primaryAction(_ bill: Bill) {
        if bill.isReminderItem {
            run(recordsFullPayment: false) { try await $0.markDone(bill) }
        } else if bill.amountPending {
            fillAmountBill = bill
        } else {
            let amount = AppFormat.currency(BillRules.remaining(amount: bill.amount, paid: bill.paidAmount))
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
        } else if !report.notificationReport.isSuccessful, !report.notificationReport.failedOnlyForAuthorization {
            actionMessage = "已记录，提醒未生效"
        } else {
            return false
        }
        return true
    }

    private func deleteBill(_ bill: Bill) {
        // 只有一次性账单（plan == nil）会走到这里；先存库成功，才取消提醒。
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
            // 标识挂在标题文字上：挂在 ContentUnavailableView 外层会落到它内部的 ScrollView 上。
            Label("还没有账单", systemImage: "tray")
                .accessibilityIdentifier("home.empty")
        } description: {
            Text("添加信用卡、房租、话费等账单，到期自动提醒")
        } actions: {
            Button("添加第一笔账单") { showsAddBill = true }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
        }
        .padding(.top, 40)
    }

    /// 本月没有要处理的了：已全部还清，或本月本来就没有账单。
    private func finishedState(_ dashboard: HomeDashboard) -> some View {
        let allPaid = dashboard.monthTotalCount > 0
        return ContentUnavailableView {
            Label(allPaid ? "这个月都还完了" : "本月暂无待办",
                  systemImage: allPaid ? "checkmark.seal" : "tray")
                .accessibilityIdentifier("home.empty")
        } description: {
            if let next = dashboard.nextOpenBill {
                Text("下次：\(monthDayText(next.dueDate)) \(next.displayName)")
            } else {
                Text("后面暂时没有要还的账单")
            }
        } actions: {
            Button("查看全部账单") { navigation.showBills() }
                .buttonStyle(.bordered)
                .controlSize(.large)
        }
        .padding(.top, 24)
    }

    // MARK: - 提示位：通知被拒 > 通知未询问 > 备份，同一时间最多一条

    @ViewBuilder
    private var tipBanner: some View {
        if notificationStatus == .denied {
            tip(
                "通知已关闭",
                titleID: "home.notification.denied",
                detail: "无法发送到期提醒，请在系统设置中开启",
                background: AppStatusColor.soon.opacity(0.14)
            ) {
                Button("去打开") {
                    guard let url = URL(string: UIApplication.openNotificationSettingsURLString) else { return }
                    openURL(url)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("home.notification.openSystemSettings")
            }
        } else if hasLoadedNotificationStatus, notificationStatus == .notDetermined {
            // 换机恢复、重装后权限会回到「未询问」，此时一条提醒都排不上。
            tip(
                "通知未开启",
                detail: "不开启就收不到还款提醒",
                background: AppStatusColor.soon.opacity(0.14)
            ) {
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
            .accessibilityIdentifier("home.notification.notDetermined")
        } else if showsBackupReminder {
            let days = BackupReminderPolicy.daysSinceBackup(session.lastSuccessfulBackupAt, now: Date())
            tip(
                days.map { "已 \($0) 天未备份。更换设备前，请先导出备份。" } ?? "尚未备份。更换设备前，请先导出备份。",
                background: Color(.secondarySystemGroupedBackground)
            ) {
                Button("立即备份") { exportsBackup = true }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("home.backupReminder.go")
                Button("稍后提醒") {
                    let until = Calendar.current.date(
                        byAdding: .day, value: BackupReminderPolicy.snoozeDays, to: Date()
                    ) ?? Date()
                    session.snoozeBackupReminder(until: until)
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("home.backupReminder.snooze")
            }
            .accessibilityIdentifier("home.backupReminder")
        }
    }

    private func tip<Actions: View>(
        _ title: String,
        titleID: String? = nil,
        detail: String? = nil,
        background: Color,
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .accessibilityIdentifier(titleID ?? "")
                if let detail {
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 16) { actions() }
                .controlSize(elderMode ? .large : .regular)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(background, in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .contain)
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
}

private extension View {
    func homeRow() -> some View {
        listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }
}

/// 状态卡：大数字永远是「本月还要还」；有逾期时整张变红并多一行「其中已逾期」；
/// 只剩金额待填或到期事项时改说「有 N 笔要处理」。
private struct HomeSummaryHeader: View {
    let dashboard: HomeDashboard
    let onOpenStatistics: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let headline {
                Text(headline.title)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.8))
                    .accessibilityHidden(true)
                Text(AppFormat.currency(headline.amount))
                    .font(.system(.largeTitle, design: .rounded).bold())
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.4)
                    .accessibilityLabel("\(headline.title)，\(spokenCurrency(headline.amount))")
                    .accessibilityIdentifier("dashboard.outstanding")
            } else {
                Text("有 \(dashboard.openItemCount) 笔要处理")
                    .font(.title2.bold())
                    .accessibilityIdentifier("dashboard.openCount")
            }

            if let progress = progressText {
                Text(progress.text)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.85))
                    .accessibilityLabel(progress.spoken)
                    .accessibilityIdentifier("dashboard.progress")
            }

            if dashboard.hasPastDue {
                // 用单个 Text（图标内嵌）而不是 Label：读屏和 UI 测试都把它当一段文字。
                Text("\(Image(systemName: "exclamationmark.circle.fill")) \(overdueText.text)")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.white.opacity(0.2), in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityLabel(overdueText.spoken)
                    .accessibilityIdentifier("dashboard.overdue")
            }

            HStack {
                Spacer()
                Button(action: onOpenStatistics) {
                    HStack(spacing: 4) {
                        Text("本月明细")
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.bold))
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("查看本月还款情况和准备还款")
                .accessibilityIdentifier("home.statistics")
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(
                colors: dashboard.hasPastDue
                    // 逾期红：#B0000F → #D70015，白字对比度 ≥ 5:1，深浅色都一样。
                    ? [Color(red: 0.69, green: 0, blue: 0.06), Color(red: 0.84, green: 0, blue: 0.08)]
                    : [Color(red: 0.11, green: 0.13, blue: 0.26), Color(red: 0.18, green: 0.21, blue: 0.40)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
        .clipShape(RoundedRectangle(cornerRadius: 20))
    }

    /// 大数字：本月还要还；本月都还清、只剩下个月初 7 天内的已知金额时改成「7 天内要还」。
    /// 都没有已知金额（只剩金额待填 / 到期事项）时为 nil，改说「有 N 笔要处理」。
    private var headline: (title: String, amount: Decimal)? {
        if dashboard.outstanding > 0 { return ("本月还要还", dashboard.outstanding) }
        if dashboard.crossMonthWeekOutstanding > 0 { return ("7 天内要还", dashboard.crossMonthWeekOutstanding) }
        return nil
    }

    /// 「今天要还 ¥X · 已还 2/5 笔」
    private var progressText: (text: String, spoken: String)? {
        var text: [String] = []
        var spoken: [String] = []
        if dashboard.todayDueOutstanding > 0 {
            text.append("今天要还 \(AppFormat.currency(dashboard.todayDueOutstanding))")
            spoken.append("今天要还，\(spokenCurrency(dashboard.todayDueOutstanding))")
        }
        if dashboard.monthTotalCount > 0 {
            text.append("已还 \(dashboard.monthPaidCount)/\(dashboard.monthTotalCount) 笔")
            spoken.append("本月已还 \(dashboard.monthPaidCount) 笔，共 \(dashboard.monthTotalCount) 笔")
        }
        guard !text.isEmpty else { return nil }
        return (text.joined(separator: " · "), spoken.joined(separator: "；"))
    }

    private var overdueText: (text: String, spoken: String) {
        let count = dashboard.overdueCount
        let pending = dashboard.overduePendingCount
        guard count > 0 else {
            let text = "其中 \(pending) 笔已过还款日，金额待填"
            return (text, text)
        }
        let suffix = pending > 0 ? "；另有 \(pending) 笔已过还款日，金额待填" : ""
        return (
            "其中已逾期 \(count) 笔 \(AppFormat.currency(dashboard.overdueOutstanding))" + suffix,
            "其中已逾期 \(count) 笔，\(spokenCurrency(dashboard.overdueOutstanding))" + suffix
        )
    }
}

/// 账单卡：两行信息 + 唯一一个按钮。
private struct HomeBillCard: View {
    let item: HomeDashboard.Item
    /// 大字模式或系统辅助大字号：信息在上，按钮占满一行在下。
    let stacked: Bool
    let largeButton: Bool
    let isBusy: Bool
    let onOpen: () -> Void
    let onPrimary: () -> Void

    @ScaledMetric(relativeTo: .headline) private var iconSize: CGFloat = 36

    private var bill: Bill { item.bill }

    var body: some View {
        let days = Calendar.current.dateComponents(
            [.day],
            from: Calendar.current.startOfDay(for: Date()),
            to: Calendar.current.startOfDay(for: bill.dueDate)
        ).day ?? 0

        Group {
            if stacked {
                VStack(alignment: .leading, spacing: 10) {
                    Button(action: onOpen) {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 10) {
                                BillCategoryIcon(category: bill.category, size: iconSize)
                                Text(bill.displayName)
                                    .font(.headline)
                                    .lineLimit(2)
                            }
                            amountView
                            dueLine(days: days)
                            if let info = infoText {
                                Text(info)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .modifier(CardOpenAccessibility(label: accessibilityText(days: days)))
                    actionButton(fullWidth: true)
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Button(action: onOpen) {
                        HStack(spacing: 10) {
                            BillCategoryIcon(category: bill.category, size: iconSize)
                            Text(bill.displayName)
                                .font(.headline)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            amountView
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .modifier(CardOpenAccessibility(label: accessibilityText(days: days)))
                    HStack(spacing: 8) {
                        // 第二行左侧也能点开详情；读屏已由上面那一行代表整张卡，这里不再重复。
                        Button(action: onOpen) {
                            HStack(spacing: 4) {
                                dueLine(days: days)
                                if let info = infoText {
                                    Text("· \(info)")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 0)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHidden(true)
                        actionButton(fullWidth: false)
                    }
                }
            }
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home.bill.card")
    }

    // MARK: 内容

    @ViewBuilder
    private var amountView: some View {
        if bill.isReminderItem {
            EmptyView()
        } else if bill.amountPending {
            Text("金额待填")
                .font(.headline)
                .foregroundStyle(AppStatusColor.soon)
                .lineLimit(1)
        } else {
            Text(AppFormat.currency(item.amount))
                .font(.system(.title3, design: .rounded).weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
    }

    /// 「12月5日 · 还剩3天」：逾期红、3 天内橙、其余灰；合并逾期写「逾期 2 期 · 最早 10月5日」。
    private func dueLine(days: Int) -> some View {
        let text: String
        if item.isMerged {
            text = "逾期 \(item.mergedCount) 期 · 最早 \(monthDayText(bill.dueDate))"
        } else {
            text = "\(monthDayText(bill.dueDate)) · \(dueWord(days))"
        }
        let color: Color = days < 0 ? AppStatusColor.overdue : (days <= 3 ? AppStatusColor.soon : .secondary)
        return Text(text)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(color)
            .lineLimit(stacked ? 2 : 1)
            .fixedSize(horizontal: !stacked, vertical: false)
    }

    private func dueWord(_ days: Int) -> String {
        switch days {
        case 0: "今天到期"
        case 1: "明天到期"
        case let d where d > 1: "还剩\(d)天"
        default: "已逾期\(-days)天"
        }
    }

    /// 最多两段副信息：「尾号1234 · 张三」；还了一部分时带上已还金额。
    private var infoText: String? {
        guard !item.isMerged else { return nil }
        var parts: [String] = []
        if bill.isReminderItem {
            parts.append("到期事项")
        } else if bill.category == .creditCard {
            let reference = [bill.plan?.bankCardNumber, bill.card?.lastFour]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty }
            if let reference {
                parts.append("尾号\(SensitiveReferenceFormatter.lastFourDigits(from: reference))")
            }
        }
        if !bill.amountPending, !bill.isReminderItem, bill.paidAmount > 0 {
            parts.append("已还\(AppFormat.currency(bill.paidAmount))")
        }
        return parts.isEmpty ? nil : parts.prefix(2).joined(separator: " · ")
    }

    @ViewBuilder
    private func actionButton(fullWidth: Bool) -> some View {
        let name = bill.displayName
        if bill.isReminderItem {
            actionButton("已办", label: "\(name)，已办", id: "dashboard.bill.done", fullWidth: fullWidth)
        } else if bill.amountPending {
            actionButton("填金额", label: "\(name)，填金额", id: "dashboard.bill.fillAndPay", fullWidth: fullWidth)
        } else if item.isMerged {
            actionButton("还最早一期", label: "\(name)，还最早一期", id: "dashboard.bill.repay", fullWidth: fullWidth)
        } else {
            actionButton("我已还款", label: "\(name)，我已还款", id: "dashboard.bill.repay", fullWidth: fullWidth)
        }
    }

    private func actionButton(_ title: String, label: String, id: String, fullWidth: Bool) -> some View {
        Button(action: onPrimary) {
            Text(title)
                .lineLimit(1)
                // regular 尺寸自带上下约 7pt 内边距，30 + 14 ≈ 44pt 触控高度。
                .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: largeButton ? nil : 30)
        }
        .font(largeButton ? .headline : .subheadline.weight(.semibold))
        .buttonStyle(.borderedProminent)
        .controlSize(largeButton ? .large : .regular)
        .disabled(isBusy)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    private func accessibilityText(days: Int) -> String {
        let name = bill.displayName
        if item.isMerged {
            return "\(name)，逾期\(item.mergedCount)期，最早\(monthDayText(bill.dueDate))，共\(spokenCurrency(item.amount))"
        }
        var text = "\(name)，\(monthDayText(bill.dueDate))\(bill.isReminderItem ? "到期" : "还款")"
        if days < 0 { text += "，已逾期\(-days)天" }
        if bill.isReminderItem {
            text += "，到期事项"
        } else if bill.amountPending {
            text += "，金额待填"
        } else if bill.paidAmount > 0 {
            text += "，还了一部分，还差\(spokenCurrency(item.amount))"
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

/// 「12月5日」：不依赖系统地区格式。
private func monthDayText(_ date: Date) -> String {
    let parts = Calendar.current.dateComponents([.month, .day], from: date)
    return "\(parts.month ?? 0)月\(parts.day ?? 0)日"
}

private func spokenCurrency(_ amount: Decimal) -> String {
    "人民币 \(amount.formatted(.number.precision(.fractionLength(0...BillInputRules.displayFractionDigits(for: amount))))) 元"
}
