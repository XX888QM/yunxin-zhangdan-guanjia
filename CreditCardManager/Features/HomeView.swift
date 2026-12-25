import StoreKit
import SwiftData
import SwiftUI
import UIKit
import UserNotifications

/// 首页一次刷新所需的全部派生数据：账单只遍历一遍，分好区、算好合计。
/// 「待办」只展示逾期、本月和 7 天内（可跨月）的账期；未来月份仍保留在账单页供提醒与后续处理。
struct HomeDashboard {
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
    /// 已过还款日、金额仍待填的期数，不计入逾期金额。
    var overduePendingCount = 0
    var overdueOutstanding: Decimal = 0
    /// 今天到期、金额已填的剩余待还合计。
    var todayDueOutstanding: Decimal = 0
    var todayDueCount = 0
    /// 月底单独列出下月初 7 天内的待还金额。
    var crossMonthWeekOutstanding: Decimal = 0
    var monthTotalCount = 0
    var monthPaidCount = 0
    /// 优先展示今天及以后最近的还款日，无待还账单时再展示到期事项。
    var nextOpenBill: Bill?

    var hasPastDue: Bool { overdueCount + overduePendingCount > 0 }
    var hasOpenItems: Bool { !(today.isEmpty && week.isEmpty && later.isEmpty) }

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
        var firstOverdue: Bill?
        var nextReminder: Bill?
        var firstPastReminder: Bill?

        for bill in bills where !bill.isSkipped {
            let due = calendar.startOfDay(for: bill.dueDate)
            let remaining = BillRules.remaining(amount: bill.amount, paid: bill.paidAmount)
            let isOpen = bill.isOpen

            if !bill.isReminderItem, bill.dueDate >= monthStart, bill.dueDate < monthEnd {
                monthTotalCount += 1
                if !isOpen { monthPaidCount += 1 }
            }
            guard isOpen else { continue }
            if bill.isReminderItem {
                if due >= todayStart {
                    if nextReminder == nil { nextReminder = bill }
                } else if firstPastReminder == nil {
                    firstPastReminder = bill
                }
            } else if due >= todayStart {
                if let next = nextOpenBill {
                    if calendar.isDate(next.dueDate, inSameDayAs: due),
                       (bill.amountPending != next.amountPending
                           ? !bill.amountPending
                           : bill.displayName.localizedStandardCompare(next.displayName) == .orderedAscending) {
                        nextOpenBill = bill
                    }
                } else {
                    nextOpenBill = bill
                }
            } else if firstOverdue == nil {
                firstOverdue = bill
            }
            // 下月初 7 天内到期的也出现在近期列表，不计入本月待还。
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
                    if due == todayStart {
                        todayDueOutstanding += remaining
                        todayDueCount += 1
                    }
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
        nextOpenBill = nextOpenBill ?? firstOverdue ?? nextReminder ?? firstPastReminder
    }
}

struct HomeView: View {
    private struct ReminderRefresh: Equatable {
        let phase: ScenePhase
        let revision: UInt
        let billID: UUID?
        let updatedAt: Date?
        let requestingPermission: Bool
    }

    private enum Destination: Hashable {
        case bill(Bill, paymentID: UUID? = nil)
        case reminders
        case statistics
    }

    private struct RepaymentDestination: Identifiable {
        let bill: Bill
        let startsWithPartial: Bool
        var id: UUID { bill.id }
    }

    // 旧版累计还款没有实际还款日，不用迁移时间冒充还款时间。
    static func recentPaymentsQuery(expanded: Bool = false) -> FetchDescriptor<PaymentRecord> {
        var query = FetchDescriptor<PaymentRecord>(
            predicate: #Predicate { $0.voidedAt == nil && $0.paidAt != nil && $0.bill != nil },
            sortBy: [
                SortDescriptor(\PaymentRecord.paidAt, order: .reverse),
                SortDescriptor(\PaymentRecord.createdAt, order: .reverse)
            ]
        )
        // 默认显示三笔，多取一笔判断是否需要展开。
        if !expanded { query.fetchLimit = 4 }
        return query
    }

    @Environment(AppNavigationModel.self) private var navigation
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.modelContext) private var modelContext
    @Environment(\.requestReview) private var requestReview
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Query(sort: \Bill.dueDate) private var bills: [Bill]
    @AppStorage(ElderMode.key) private var elderMode = false

    @ObservedObject var session: AppSession
    @ObservedObject var notificationScheduler: NotificationScheduler

    @State private var notificationStatus: UNAuthorizationStatus = .notDetermined
    @State private var hasLoadedNotificationStatus = false
    @State private var requestingPermission = false
    @State private var alertSetting: UNNotificationSetting = .notSupported
    @State private var upcoming: [UpcomingBillReminder]?
    @State private var loadedReminderKey: ReminderRefresh?
    @State private var showsAddBill = false
    @State private var exportsBackup = false
    @State private var repayment: RepaymentDestination?
    @State private var pendingDeleteBill: Bill?
    @State private var editAmountBill: Bill?
    @State private var fillAmountBill: Bill?
    @State private var destination: Destination?
    @State private var showsAllPayments = false
    @State private var showsLater = false
    @State private var isActing = false
    @State private var toast: UndoToastItem?
    @State private var actionMessage: String?

    var body: some View {
        let dashboard = HomeDashboard(bills: bills, now: Date(), calendar: .current)
        let reminderKey = ReminderRefresh(
            phase: scenePhase, revision: notificationScheduler.queueRevision,
            billID: dashboard.nextOpenBill?.id, updatedAt: dashboard.nextOpenBill?.updatedAt,
            requestingPermission: requestingPermission
        )

        NavigationStack {
            List {
                if !bills.isEmpty {
                    summary(dashboard, isCurrent: loadedReminderKey == reminderKey).homeRow()
                }
                tipBanner.homeRow()
                if let failure = autoBackup.lastFailureMessage {
                    autoBackupFailureBanner(failure).homeRow()
                }
                if !notificationScheduler.missingDueDays.isEmpty,
                   notificationStatus != .denied, notificationStatus != .notDetermined {
                    let deadlines = notificationScheduler.missingDueDays.values.sorted()
                    TimelineView(.explicit([Date.distantPast] + deadlines)) { _ in
                        let count = deadlines.filter { $0 > Date() }.count
                        if count > 0 { missingDueDayLink(count: count) }
                    }
                    .homeRow()
                }

                if bills.isEmpty {
                    emptyState.homeRow()
                } else if !dashboard.hasOpenItems {
                    finishedState(dashboard).homeRow()
                } else {
                    billSection("优先处理", items: dashboard.today, identifier: "home.section.today")
                    billSection("7 天内到期", items: dashboard.week, identifier: "home.section.week")
                    laterSection(dashboard.later)
                }
                RecentPaymentsSection(expanded: $showsAllPayments, stackedCards: stackedCards) { bill, paymentID in
                    toast = nil
                    destination = .bill(bill, paymentID: paymentID)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(AppStyle.canvas)
            .undoToast($toast, isBusy: isActing, onViewBill: { id in
                if let bill = bills.first(where: { $0.id == id }) {
                    destination = .bill(bill)
                }
            }) { token in
                run { try await $0.undo(token) }
            }
            .navigationTitle("待办")
            .solidTopEdge()
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showsAddBill = true
                    } label: {
                        // 文字按钮「＋ 添加」：Label 在导航栏里会被系统收成只剩图标。
                        HStack(spacing: 4) {
                        AppIcon("plus", size: 18)
                            Text("添加")
                        }
                        .fontWeight(.semibold)
                    }
                    .accessibilityLabel("添加账单")
                    .accessibilityIdentifier("bill.add")
                }
            }
            .navigationDestination(item: $destination) { destination in
                switch destination {
                case let .bill(bill, paymentID):
                    BillOccurrenceDetailView(
                        bill: bill,
                        notificationScheduler: notificationScheduler,
                        targetPaymentID: paymentID
                    )
                case .reminders:
                    ReminderSettingsPage(notificationScheduler: notificationScheduler)
                case .statistics:
                    StatisticsPage(notificationScheduler: notificationScheduler)
                }
            }
            .fullScreenCover(isPresented: $showsAddBill) {
                NavigationStack {
                    AddBillFlowView(notificationScheduler: notificationScheduler) {
                        showsAddBill = false
                    }
                }
            }
            .sheet(item: $repayment) { destination in
                NavigationStack {
                    RepaymentSheet(
                        bill: destination.bill,
                        notificationScheduler: notificationScheduler,
                        startsWithPartial: destination.startsWithPartial
                    )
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
                    let remaining = BillRules.remaining(amount: amount, paid: bill.paidAmount)
                    run(paidBill: bill, amount: remaining) {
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
                if args.contains("-ui-auto-present-repay-sheet"), repayment == nil, let first {
                    repayment = RepaymentDestination(bill: first, startsWithPartial: false)
                }
                if args.contains("-ui-auto-present-amount-sheet"), editAmountBill == nil, let first {
                    editAmountBill = first
                }
            }
#endif
            .alert(
                "删除账单？",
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
            } message: { bill in
                Text("「\(bill.homeName)」（\(paymentDateText(bill.dueDate))到期）及相关还款记录将永久删除，相关提醒将取消。此操作无法撤销。")
            }
            .alert(
                "提示",
                isPresented: Binding(
                    get: { actionMessage != nil },
                    set: { if !$0 { actionMessage = nil } }
                )
            ) {
                Button("确定", role: .cancel) {}
            } message: {
                Text(actionMessage ?? "")
            }
            .task(id: reminderKey) {
                guard scenePhase == .active, !requestingPermission else {
                    loadedReminderKey = nil
                    return
                }
                let status = await notificationScheduler.authorizationStatus()
                let alerts = await notificationScheduler.alertSetting()
                let reminders = await notificationScheduler.upcomingBillReminders(limit: .max)
                guard !Task.isCancelled else { return }
                notificationStatus = status
                hasLoadedNotificationStatus = true
                alertSetting = alerts
                upcoming = reminders.filter { $0.billID == reminderKey.billID }
                loadedReminderKey = reminderKey
            }
        }
    }

    /// 大字模式或系统辅助大字号：整列卡片统一竖排，按钮占满一行。
    private var stackedCards: Bool { elderMode || dynamicTypeSize >= .xxLarge }

    @ViewBuilder
    private func billSection(_ title: String, items: [HomeDashboard.Item], identifier: String) -> some View {
        if !items.isEmpty {
            Text("\(title) · \(items.count) 笔")
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier(identifier)
                .homeTitle()
            ForEach(items) { item in
                card(item)
            }
        }
    }

    @ViewBuilder
    private func laterSection(_ items: [HomeDashboard.Item]) -> some View {
        if !items.isEmpty {
            Button {
                withAnimation { showsLater.toggle() }
            } label: {
                HStack {
                    Text("本月稍后 · \(items.count) 笔")
                    Spacer()
                    AppIcon("chevron-right", size: 17)
                        .foregroundStyle(AppStyle.secondary)
                        .rotationEffect(.degrees(showsLater ? 90 : 0))
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("本月稍后，\(items.count) 笔")
            .accessibilityValue(showsLater ? "已展开" : "已收起")
            .accessibilityHint(showsLater ? "收起" : "展开")
            .accessibilityIdentifier("home.section.later")
            .homeTitle()
            if showsLater {
                ForEach(items) { item in
                    card(item)
                }
            }
        }
    }

    private func card(_ item: HomeDashboard.Item) -> some View {
        let bill = item.bill
        return HomeBillCard(
            item: item,
            stacked: stackedCards,
            isBusy: isActing,
            onOpen: {
                toast = nil
                destination = .bill(bill)
            },
            onPrimary: { primaryAction(bill) },
            onPartial: {
                toast = nil
                repayment = RepaymentDestination(bill: bill, startsWithPartial: true)
            }
        )
        .homeRow()
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if bill.plan == nil {
                Button(role: .destructive) {
                    pendingDeleteBill = bill
                } label: {
                    Label { Text("删除") } icon: { AppIcon("trash-2", size: 18) }
                }
            }
            Button {
                editAmountBill = bill
            } label: {
                Label { Text("修改本期") } icon: { AppIcon("pencil", size: 18) }
            }
            .tint(AppStyle.buttonFill)
        }
    }

    private func missingDueDayLink(count: Int) -> some View {
        Button {
            toast = nil
            destination = .reminders
        } label: {
            HStack {
                AppIcon("circle-alert", size: 18).foregroundStyle(AppStatusColor.soon)
                Text("\(count) 笔账单未安排到期当天的提醒")
                    .font(.subheadline.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                AppIcon("chevron-right", size: 16).foregroundStyle(AppStyle.secondary)
            }
            .padding(16)
            .background(AppStatusColor.soon.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("查看通知设置和提醒安排")
        .accessibilityIdentifier("home.notification.missingDueDays")
    }

    // MARK: - 一键操作

    private func primaryAction(_ bill: Bill) {
        if bill.isReminderItem {
            run { try await $0.markDone(bill) }
        } else if bill.amountPending {
            fillAmountBill = bill
        } else {
            let amount = BillRules.remaining(amount: bill.amount, paid: bill.paidAmount)
            run(paidBill: bill, amount: amount) { try await $0.markFullyPaid(bill) }
        }
    }

    /// 执行一步操作（还清 / 已办 / 撤销），成功给撤销条，失败沿用提示弹窗。
    private func run(
        paidBill: Bill? = nil,
        amount: Decimal? = nil,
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
                if !outcome.recordChanged { Haptics.success() }
                var message = outcome.message
                if outcome.isCurrentFullPayment, let paidBill, let amount {
                    message = "已记录 \(AppFormat.currency(amount))\n\(paidBill.homeName) · \(paymentDateText(paidBill.dueDate))到期"
                }
                toast = UndoToastItem(
                    message: message, undo: outcome.undo,
                    billID: outcome.isCurrentFullPayment ? paidBill?.id : nil,
                    needsReview: outcome.recordChanged
                )
                let warned = presentPostSaveWarning(outcome.report)
                if outcome.isCurrentFullPayment, !warned, RatingPromptPolicy.recordFullyPaid() {
                    requestReview()
                }
            } catch {
                Haptics.failure()
                actionMessage = (error as? LocalizedError)?.errorDescription ?? "保存失败，请稍后重试。"
            }
        }
    }

    /// 与还款 Sheet 相同的保存后提示：下一期生成失败、近期提醒容量不足、提醒未生效。
    private func presentPostSaveWarning(_ report: PaymentRecordPostSaveReport?) -> Bool {
        guard let report else { return false }
        if report.scheduleErrorMessage != nil {
            actionMessage = "已保存，但以后各期未能更新，请稍后重新打开应用。"
        } else if notificationScheduler.shouldPresentCapacityWarning(for: report.notificationReport) {
            actionMessage = "已保存，但\(report.notificationReport.capacityDescription)"
        } else if !report.notificationReport.isSuccessful, !report.notificationReport.failedOnlyForAuthorization {
            actionMessage = "已保存，提醒未生效"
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

    private func summary(_ dashboard: HomeDashboard, isCurrent: Bool) -> some View {
        VStack(spacing: 0) {
            if let bill = dashboard.nextOpenBill {
                NextBillHeader(
                    bill: bill,
                    authorization: hasLoadedNotificationStatus ? notificationStatus : nil,
                    alerts: alertSetting,
                    upcoming: isCurrent && !isActing ? upcoming : nil,
                    frequency: notificationScheduler.currentPreferences().overdueFrequency,
                    openBill: { destination = .bill(bill) },
                    openReminders: { destination = .reminders }
                )
            }
            HomeSummaryHeader(dashboard: dashboard) { destination = .statistics }
        }
        .background(AppStyle.surface)
        .clipShape(RoundedRectangle(cornerRadius: AppStyle.radius, style: .continuous))
    }

    // MARK: - 空状态

    private var emptyState: some View {
        ContentUnavailableView {
            // 标识挂在标题文字上：挂在 ContentUnavailableView 外层会落到它内部的 ScrollView 上。
            VStack(spacing: 12) {
                AppIconTile("receipt-text", size: 48)
                Text("暂无账单").font(.headline).accessibilityIdentifier("home.empty")
            }
        } description: {
            Text("添加信用卡、房租或话费账单，设置到期提醒。")
        } actions: {
            Button("添加第一笔账单") { showsAddBill = true }
                .buttonStyle(PrimaryButtonStyle())
                .frame(maxWidth: 200)
        }
        .padding(.top, 40)
    }

    private func finishedState(_ dashboard: HomeDashboard) -> some View {
        let content = Group {
            Label {
                Text(dashboard.monthTotalCount > 0 ? "本月账单已还清" : "本月暂无待办")
            } icon: {
                AppIcon("circle-check", size: 20).foregroundStyle(AppStatusColor.paid)
            }
            .font(.subheadline.weight(.medium))
            .accessibilityIdentifier("home.empty")
            Button("查看全部账单") { navigation.showBills() }
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.borderless)
                .frame(minHeight: 44)
        }
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) { content }
            VStack(spacing: 4) { content }
        }
        .frame(maxWidth: .infinity)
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
                Button("前往设置") {
                    guard let url = URL(string: UIApplication.openNotificationSettingsURLString) else { return }
                    openURL(url)
                }
                .buttonStyle(.borderedProminent)
                .tint(AppStyle.buttonFill)
                .accessibilityIdentifier("home.notification.openSystemSettings")
            }
        } else if hasLoadedNotificationStatus, notificationStatus == .notDetermined {
            // 换机恢复、重装后权限会回到「未询问」，此时一条提醒都排不上。
            tip(
                "通知未开启",
                detail: "开启通知后可接收到期提醒。",
                background: AppStatusColor.soon.opacity(0.14)
            ) {
                Button("开启通知") {
                    requestingPermission = true
                    Task {
                        defer { requestingPermission = false }
                        _ = try? await notificationScheduler.requestPermission()
                        _ = await NotificationCoordinator(
                            modelContext: modelContext,
                            scheduler: notificationScheduler
                        ).reconcile()
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(AppStyle.buttonFill)
                .disabled(requestingPermission)
                .accessibilityIdentifier("home.notification.enable")
            }
            .accessibilityIdentifier("home.notification.notDetermined")
        } else if autoBackup.lastFailureMessage == nil, showsBackupReminder {
            let days = BackupReminderPolicy.daysSinceBackup(session.lastSuccessfulBackupAt, now: Date())
            tip(
                days.map { "已 \($0) 天未备份。更换设备前，请先导出备份。" } ?? "尚未备份。更换设备前，请先导出备份。",
                background: AppStyle.surface
            ) {
                Button("导出备份") { exportsBackup = true }
                    .buttonStyle(.borderedProminent)
                    .tint(AppStyle.buttonFill)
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

    private func autoBackupFailureBanner(_ message: String) -> some View {
        tip("自动备份失败", detail: message, background: AppStatusColor.soon.opacity(0.14)) {
            NavigationLink("前往处理") {
                BackupSettingsView(session: session, notificationScheduler: notificationScheduler)
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(AppStyle.accent)
            .accessibilityIdentifier("home.autoBackupFailure.open")
        }
        .accessibilityIdentifier("home.autoBackupFailure")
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
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) { actions() }
                VStack(alignment: .leading, spacing: 10) { actions() }
            }
            .controlSize(elderMode ? .large : .regular)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(background, in: RoundedRectangle(cornerRadius: AppStyle.radius))
        .accessibilityElement(children: .contain)
    }

    @EnvironmentObject private var autoBackup: AutoBackupService

    private var showsBackupReminder: Bool {
        BackupReminderPolicy.shouldRemind(
            lastBackupAt: session.lastSuccessfulBackupAt,
            earliestDataAt: bills.map(\.createdAt).min(),
            snoozedUntil: session.backupReminderSnoozedUntil,
            now: Date()
        )
    }
}

private struct RecentPaymentsSection: View {
    @Query private var recentPayments: [PaymentRecord]
    @Binding var showsAllPayments: Bool
    let stackedCards: Bool
    let openPayment: (Bill, UUID) -> Void

    init(expanded: Binding<Bool>, stackedCards: Bool, openPayment: @escaping (Bill, UUID) -> Void) {
        _recentPayments = Query(HomeView.recentPaymentsQuery(expanded: expanded.wrappedValue))
        _showsAllPayments = expanded
        self.stackedCards = stackedCards
        self.openPayment = openPayment
    }

    var body: some View {
        if !recentPayments.isEmpty {
            Text("最近还款")
                .accessibilityAddTraits(.isHeader)
                .homeTitle()
            ForEach(recentPayments.prefix(showsAllPayments ? recentPayments.count : 3)) { record in
                if let bill = record.bill, let paidAt = record.paidAt {
                    let remaining = BillRules.remaining(amount: bill.amount, paid: bill.paidAmount)
                    let status = remaining > 0 ? "本期待还 \(AppFormat.currency(remaining))" : "本期已还清"
                    Button {
                        openPayment(bill, record.id)
                    } label: {
                        HStack(spacing: 12) {
                            if !stackedCards {
                                BillCategoryIcon(category: bill.category, size: 36)
                            }
                            VStack(alignment: .leading, spacing: 5) {
                                let labels = Group {
                                    Text(bill.homeName).font(.headline)
                                    Text(AppFormat.currency(record.amount)).font(.headline.monospacedDigit())
                                }
                                ViewThatFits(in: .horizontal) {
                                    HStack { labels }.frame(maxWidth: .infinity, alignment: .leading)
                                    VStack(alignment: .leading, spacing: 3) { labels }
                                }
                                Text("\(paymentDateText(paidAt))还款 · \(paymentDateText(bill.dueDate))到期")
                                    .font(.subheadline)
                                    .foregroundStyle(AppStyle.secondary)
                                Text(status)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(remaining > 0 ? AppStyle.secondary : AppStatusColor.paid)
                            }
                            .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 4)
                            AppIcon("chevron-right", size: 16).foregroundStyle(AppStyle.secondary)
                        }
                        .foregroundStyle(AppStyle.ink)
                        .appPanel(16)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("查看或修改本期记录")
                    .accessibilityIdentifier("home.recentPayment")
                    .homeRow()
                }
            }
            if recentPayments.count > 3 {
                Button(showsAllPayments ? "收起还款记录" : "查看全部还款记录") {
                    showsAllPayments.toggle()
                }
                .homeRow()
            }
        }
    }
}

private func paymentDateText(_ date: Date) -> String {
    Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year)
        ? monthDayText(date) : AppFormat.dueDate(date)
}

private extension View {
    func homeRow(top: CGFloat = 6, bottom: CGFloat = 6) -> some View {
        listRowInsets(EdgeInsets(top: top, leading: 16, bottom: bottom, trailing: 16))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }

    func homeTitle() -> some View {
        font(.headline)
            .foregroundStyle(AppStyle.ink)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .homeRow(top: 12, bottom: 0)
    }
}

/// 只展示当前账期待发队列里的真实时间。时间已过并不代表通知已送达。
@MainActor
struct HomeReminderLine {
    let text: String
    let warning: Bool

    init?(
        snapshot: BillReminderSnapshot,
        authorization: UNAuthorizationStatus?,
        alerts: UNNotificationSetting,
        upcoming: [UpcomingBillReminder]?,
        frequency: OverdueReminderFrequency,
        now: Date = Date(),
        calendar: Calendar = .current
    ) {
        guard authorization != .denied, authorization != .notDetermined else { return nil }
        guard let upcoming else {
            text = "正在核对提醒安排"
            warning = false
            return
        }
        let status = OccurrenceReminderStatus(
            snapshot: snapshot, upcoming: upcoming, overdueFrequency: frequency, now: now, calendar: calendar
        )
        let prefix = alerts == .disabled ? "通知横幅已关闭 · " : ""
        switch status.due {
        case .scheduled(let date):
            let time = String(format: "%02d:%02d", calendar.component(.hour, from: date), calendar.component(.minute, from: date))
            text = prefix + "到期当天 \(time) 已安排提醒"
            warning = alerts == .disabled
        case .passed:
            let detail: String
            if let next = status.next {
                let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now),
                                                   to: calendar.startOfDay(for: next.fireDate)).day
                if days == 0 || days == 1 {
                    let time = String(format: "%02d:%02d", calendar.component(.hour, from: next.fireDate),
                                      calendar.component(.minute, from: next.fireDate))
                    detail = "\(days == 0 ? "今日" : "明日") \(time) \(next.kind.title)"
                } else {
                    detail = "\(next.kind.title) \(ReminderSettingsView.timeText(next.fireDate, calendar: calendar))"
                }
            } else {
                detail = status.overdueRemindersOff ? "逾期提醒已关闭" : "无后续提醒"
            }
            text = prefix + "当天提醒时间已过 · " + detail
            warning = alerts == .disabled || (status.next == nil && !status.overdueRemindersOff)
        case .missing:
            let pending = upcoming.filter { $0.billID == snapshot.billID && $0.fireDate > now }
            let onlyEarly = !pending.isEmpty && pending.allSatisfy { $0.kind == .preDue }
            text = prefix + (onlyEarly ? "仅有提前提醒，到期当天未安排提醒" : "到期当天提醒暂未安排")
            warning = true
        }
    }
}

private struct NextBillHeader: View {
    let bill: Bill
    let authorization: UNAuthorizationStatus?
    let alerts: UNNotificationSetting
    let upcoming: [UpcomingBillReminder]?
    let frequency: OverdueReminderFrequency
    let openBill: () -> Void
    let openReminders: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let calendar = Calendar.current
        let days = calendar.dateComponents(
            [.day], from: calendar.startOfDay(for: Date()), to: calendar.startOfDay(for: bill.dueDate)
        ).day ?? 0
        let title = bill.isReminderItem ? "到期事项"
            : days >= 0 ? "最近还款日" : (bill.amountPending ? "已过到期日" : "最早逾期账单")
        let amount = BillRules.remaining(amount: bill.amount, paid: bill.paidAmount)
        let value = bill.isReminderItem ? "待办理" : (bill.amountPending ? "金额待填" : AppFormat.currency(amount))
        let spoken = bill.isReminderItem || bill.amountPending ? value : "剩余应还 " + spokenCurrency(amount)
        VStack(alignment: .leading, spacing: 0) {
            Button(action: openBill) {
                VStack(alignment: .leading, spacing: 12) {
                    let status = Text(dayStatus(days))
                        .foregroundStyle(days < 0 ? Color.orange : Color.white)
                    ViewThatFits(in: .horizontal) {
                        HStack { Text(title); Spacer(minLength: 4); status }
                        VStack(alignment: .leading, spacing: 4) { Text(title); status }
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.84))
                    HStack(spacing: 15) {
                        calendarTile
                        VStack(alignment: .leading, spacing: 4) {
                            Text(bill.homeName)
                                .font(.headline)
                                .foregroundStyle(.white.opacity(0.9))
                                .fixedSize(horizontal: false, vertical: true)
                            if !typeSize.isAccessibilitySize { amountLabel(value) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        AppIcon("chevron-right", size: 18).foregroundStyle(.white.opacity(0.72))
                    }
                    if typeSize.isAccessibilitySize { amountLabel(value) }
                }
                .padding(.top, 17)
                .padding(.bottom, 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(title)，\(AppFormat.dueDate(bill.dueDate))，\(bill.homeName)，\(spoken)，\(dayStatus(days))")
            .accessibilityHint("查看本期详情")
            .accessibilityIdentifier("home.nextBill")
            reminderRow
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 18)
        .background(AppStyle.navy)
    }

    private var calendarTile: some View {
        let calendar = Calendar.current
        let parts = calendar.dateComponents([.year, .month, .day], from: bill.dueDate)
        let year = calendar.isDate(bill.dueDate, equalTo: Date(), toGranularity: .year) ? "" : "\(parts.year ?? 0)年"
        return VStack(spacing: 0) {
            Text("\(year)\(parts.month ?? 0)月")
                .font(.caption.weight(.bold))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .frame(minWidth: 62, maxWidth: .infinity)
                .background(AppStyle.navy.opacity(0.10))
            Text("\(parts.day ?? 0)")
                .font(.system(.largeTitle, design: .rounded).bold())
                .monospacedDigit()
                .padding(.bottom, 3)
        }
        .foregroundStyle(AppStyle.navy)
        .fixedSize()
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .background(.white)
        .clipShape(RoundedRectangle(cornerRadius: 11))
        .accessibilityHidden(true)
    }

    private func amountLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(bill.amountPending || bill.isReminderItem ? .title2 : .largeTitle, design: .rounded).bold())
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .fixedSize(horizontal: false, vertical: true)
            .layoutPriority(1)
    }

    private func dayStatus(_ days: Int) -> String {
        switch days {
        case 0: "今日到期"
        case 1: "明日到期"
        case 2...: "距到期 \(days) 天"
        default: bill.amountPending ? "超过 \(-days) 天" : "已逾期 \(-days) 天"
        }
    }

    private var reminderRow: some View {
        let snapshot = BillReminderSnapshot(bill: bill)
        let times = OccurrenceReminderStatus.timelineDates(snapshot: snapshot, upcoming: upcoming ?? [])
        return TimelineView(.explicit(times)) { _ in
            if let line = HomeReminderLine(
                snapshot: snapshot, authorization: authorization, alerts: alerts, upcoming: upcoming, frequency: frequency
            ) {
                VStack(spacing: 0) {
                    Rectangle().fill(.white.opacity(0.17)).frame(height: 1)
                    Button(action: openReminders) {
                        HStack(spacing: 8) {
                            AppIcon(line.warning ? "bell-off" : "bell", size: 17)
                                .foregroundStyle(line.warning ? Color.orange : .white)
                            Text(line.text)
                                .font(.subheadline.weight(.medium))
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 4)
                            AppIcon("chevron-right", size: 15).foregroundStyle(.white.opacity(0.7))
                        }
                        .padding(.vertical, 10)
                        .frame(minHeight: 47)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(line.text)
                    .accessibilityHint("查看提醒安排")
                    .accessibilityIdentifier("home.nextReminder")
                }
            }
        }
    }
}

private struct HomeSummaryHeader: View {
    let dashboard: HomeDashboard
    let onOpenStatistics: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack { headline; Spacer(minLength: 6); statisticsLink }
                VStack(alignment: .leading, spacing: 2) { headline; statisticsLink }
            }
            if dashboard.monthTotalCount > 0 {
                let bar = ProgressView(value: Double(dashboard.monthPaidCount), total: Double(dashboard.monthTotalCount))
                    .tint(AppStyle.accent)
                    .accessibilityHidden(true)
                let progress = Text("本月到期 \(dashboard.monthTotalCount) 笔，已还清 \(dashboard.monthPaidCount) 笔")
                    .font(.subheadline)
                    .foregroundStyle(AppStyle.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .layoutPriority(1)
                    .accessibilityIdentifier("dashboard.progress")
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { bar.frame(minWidth: 60); progress }
                    VStack(alignment: .leading, spacing: 8) { bar; progress }
                }
            }
            if dashboard.todayDueCount > 1, dashboard.todayDueOutstanding != dashboard.outstanding {
                Text("今日到期 \(dashboard.todayDueCount) 笔，共 \(AppFormat.currency(dashboard.todayDueOutstanding))")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(AppStyle.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if dashboard.outstanding > 0, dashboard.crossMonthWeekOutstanding > 0 {
                Text("另有下月账单 \(AppFormat.currency(dashboard.crossMonthWeekOutstanding)) 将在 7 天内到期")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(AppStyle.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if dashboard.hasPastDue {
                HStack(spacing: 7) {
                    AppIcon("circle-alert", size: 17)
                    Text(overdueText)
                        .font(.subheadline.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("dashboard.overdue")
                }
                .foregroundStyle(AppStatusColor.overdue)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 13)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var headline: some View {
        let isNextMonth = dashboard.outstanding == 0 && dashboard.crossMonthWeekOutstanding > 0
        let amount = isNextMonth ? dashboard.crossMonthWeekOutstanding : dashboard.outstanding
        if amount > 0 || !dashboard.today.contains(where: \.bill.amountPending) {
            let title = isNextMonth ? "7 天内待还" : "本月待还"
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline).foregroundStyle(AppStyle.secondary).accessibilityHidden(true)
                Text(AppFormat.currency(amount))
                    .font(.system(.title2, design: .rounded).bold())
                    .monospacedDigit()
                    .foregroundStyle(AppStyle.ink)
                    .lineLimit(1).minimumScaleFactor(0.55)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("\(title)，\(spokenCurrency(amount))")
                    .accessibilityIdentifier("dashboard.outstanding")
            }
        } else {
            Text("金额尚未填写")
                .font(.headline)
                .foregroundStyle(AppStyle.ink)
                .accessibilityIdentifier("dashboard.amountPending")
        }
    }

    private var statisticsLink: some View {
        Button(action: onOpenStatistics) {
            HStack(spacing: 4) {
                Text("本月明细")
                AppIcon("chevron-right", size: 15)
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(AppStyle.accent)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("home.statistics")
    }

    private var overdueText: String {
        var parts: [String] = []
        if dashboard.overdueCount > 0 {
            parts.append(dashboard.overdueOutstanding == dashboard.outstanding
                ? "待还金额均已逾期" : "含逾期 \(AppFormat.currency(dashboard.overdueOutstanding))")
        }
        if dashboard.overduePendingCount > 0 {
            parts.append("\(dashboard.overduePendingCount) 笔已过到期日，金额待填")
        }
        return parts.joined(separator: "；")
    }
}

extension Bill {
    var homeCardSuffix: String? {
        guard category == .creditCard,
              let reference = [plan?.bankCardNumber, card?.lastFour]
                .compactMap({ $0?.trimmingCharacters(in: .whitespacesAndNewlines) })
                .first(where: { !$0.isEmpty }) else { return nil }
        return "尾号\(SensitiveReferenceFormatter.lastFourDigits(from: reference))"
    }

    var homeName: String {
        [displayName, homeCardSuffix].compactMap { $0 }.joined(separator: " · ")
    }
}

/// 合并逾期时，两个还款入口都只处理最早一期。
private struct HomeBillCard: View {
    let item: HomeDashboard.Item
    /// 大字模式或系统辅助大字号：信息在上，按钮占满一行在下。
    let stacked: Bool
    let isBusy: Bool
    let onOpen: () -> Void
    let onPrimary: () -> Void
    let onPartial: () -> Void

    @ScaledMetric(relativeTo: .headline) private var iconSize: CGFloat = 36

    private var bill: Bill { item.bill }

    var body: some View {
        let days = Calendar.current.dateComponents(
            [.day],
            from: Calendar.current.startOfDay(for: Date()),
            to: Calendar.current.startOfDay(for: bill.dueDate)
        ).day ?? 0

        VStack(alignment: .leading, spacing: 13) {
            Button(action: onOpen) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 11) {
                        BillCategoryIcon(category: bill.category, size: min(iconSize, 44))
                        VStack(alignment: .leading, spacing: 4) {
                            Text(bill.displayName)
                                .font(.headline)
                                .foregroundStyle(AppStyle.ink)
                                .lineLimit(stacked ? nil : 2)
                            if !stacked { dueLine(days: days) }
                            if !stacked, let info = infoText {
                                Text(info).font(.subheadline).foregroundStyle(AppStyle.secondary)
                            }
                        }
                        Spacer(minLength: 0)
                        if !stacked { amountView.layoutPriority(1) }
                        AppIcon("chevron-right", size: 16).foregroundStyle(AppStyle.secondary)
                    }
                    if stacked {
                        amountView
                        dueLine(days: days)
                        if let info = infoText {
                            Text(info).font(.subheadline).foregroundStyle(AppStyle.secondary)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .modifier(CardOpenAccessibility(label: accessibilityText(days: days)))
            if bill.isReminderItem || bill.amountPending {
                let title = bill.isReminderItem ? "标记为已办理" : "填写本期金额"
                actionButton(title, label: "\(bill.homeName)，\(title)",
                             id: bill.isReminderItem ? "dashboard.bill.done" : "dashboard.bill.fillAndPay")
            } else if stacked {
                VStack(spacing: 8) { paymentButtons() }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { paymentButtons(partialWidth: item.isMerged ? 108 : .infinity) }
                    VStack(spacing: 8) { paymentButtons() }
                }
            }
        }
        .appPanel(16)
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
                .foregroundStyle(item.isMerged ? AppStatusColor.overdue : AppStyle.ink)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
    }

    private func dueLine(days: Int) -> some View {
        let date = monthDayText(bill.dueDate)
        let parts = item.isMerged ? ["逾期 \(item.mergedCount) 期", "最早 \(date)"] : [date, dueWord(days)]
        let color = days < 0 ? AppStatusColor.overdue : (days <= 3 ? AppStatusColor.soon : AppStyle.secondary)
        return ViewThatFits(in: .horizontal) {
            Text(parts.joined(separator: " · "))
            Text(parts.joined(separator: "\n"))
        }
        .font(.subheadline.weight(.medium))
        .foregroundStyle(color)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func dueWord(_ days: Int) -> String {
        switch days {
        case 0: "今日到期"
        case 1: "明日到期"
        case let d where d > 1: "距到期 \(d) 天"
        default: bill.amountPending ? "已过到期日" : "已逾期 \(-days) 天"
        }
    }

    private var infoText: String? {
        if item.isMerged { return bill.homeCardSuffix }
        var parts: [String] = []
        if bill.isReminderItem {
            parts.append("到期事项")
        } else if let suffix = bill.homeCardSuffix {
            parts.append(suffix)
        }
        if !bill.amountPending, !bill.isReminderItem, bill.paidAmount > 0 {
            parts.append("已还 \(AppFormat.currency(bill.paidAmount))")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func paymentButtons(partialWidth: CGFloat = .infinity) -> some View {
        let amount = BillRules.remaining(amount: bill.amount, paid: bill.paidAmount)
        let title = item.isMerged ? "记录最早一期 \(AppFormat.currency(amount))" : "记录全额还款"
        let period = "\(bill.homeName)，\(monthDayText(bill.dueDate))到期"
        let action = item.isMerged ? "记录最早一期全额还款" : "记录全额还款"
        actionButton(title, label: "\(period)，\(action) \(spokenCurrency(amount))", id: "dashboard.bill.repay")
        Button("部分还款", action: onPartial)
            .buttonStyle(SecondaryButtonStyle())
            .frame(maxWidth: partialWidth)
            .disabled(isBusy)
            .accessibilityLabel("\(period)，部分还款")
            .accessibilityIdentifier("home.bill.partial")
    }

    private func actionButton(_ title: String, label: String, id: String) -> some View {
        Button(title, action: onPrimary)
            .buttonStyle(PrimaryButtonStyle())
            .disabled(isBusy)
            .accessibilityLabel(label)
            .accessibilityIdentifier(id)
    }

    private func accessibilityText(days: Int) -> String {
        let name = bill.homeName
        if item.isMerged {
            return "\(name)，逾期\(item.mergedCount)期，最早\(monthDayText(bill.dueDate))，共\(spokenCurrency(item.amount))"
        }
        var text = "\(name)，\(monthDayText(bill.dueDate))\(bill.isReminderItem ? "到期" : "还款")"
        if days < 0 { text += "，\(dueWord(days))" }
        if bill.isReminderItem {
            text += "，到期事项"
        } else if bill.amountPending {
            text += "，金额待填"
        } else if bill.paidAmount > 0 {
            text += "，部分还款，剩余应还\(spokenCurrency(item.amount))"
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
            .accessibilityHint("查看本期详情")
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
