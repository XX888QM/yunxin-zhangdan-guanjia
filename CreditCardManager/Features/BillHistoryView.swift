import StoreKit
import SwiftData
import SwiftUI
import UserNotifications

struct BillHistoryView: View {
    @Environment(AppNavigationModel.self) private var navigation
    @Query(sort: \Bill.dueDate, order: .reverse) private var bills: [Bill]
    @Query(sort: \BillPlan.title) private var plans: [BillPlan]
    let notificationScheduler: NotificationScheduler

    @State private var searchText = ""
    @State private var filter: BillHistoryFilter = .all
    @State private var categoryFilter: BillHistoryCategoryFilter = .all
    @State private var showsAddBill = false
    @State private var displayMode: BillHistoryDisplayMode = .plans
    @State private var calendarMonth = Date()
    @State private var selectedBill: Bill?
    @State private var selectedDay: SelectedCalendarDay?
    @State private var routedRepaymentBill: Bill?
    @State private var routeMessage: String?

    private var isFiltering: Bool {
        filter != .all || categoryFilter != .all
    }

    private var filteredBills: [Bill] {
        let calendar = Calendar.current
        let now = Date()
        return bills.compactMap { bill -> (bill: Bill, priority: Int)? in
            let matchesSearch = searchText.isEmpty
                || bill.displayName.localizedCaseInsensitiveContains(searchText)
                || (bill.note?.localizedCaseInsensitiveContains(searchText) == true)
            guard matchesSearch && filter.matches(bill) && categoryFilter.matches(bill) else {
                return nil
            }
            return (
                bill,
                BillRules.historySortPriority(
                    amount: bill.amount,
                    paid: bill.paidAmount,
                    dueDate: bill.dueDate,
                    // 到期事项金额为 0：按「是否已办」排，未办的当作待处理。
                    amountPending: bill.amountPending || (bill.isReminderItem && bill.isOpen),
                    skipped: bill.isSkipped || (bill.isReminderItem && !bill.isOpen),
                    now: now,
                    calendar: calendar
                )
            )
        }
        .sorted { lhs, rhs in
            if lhs.priority != rhs.priority { return lhs.priority < rhs.priority }
            if lhs.bill.dueDate != rhs.bill.dueDate {
                return lhs.priority < 2 ? lhs.bill.dueDate < rhs.bill.dueDate : lhs.bill.dueDate > rhs.bill.dueDate
            }
            return lhs.bill.id.uuidString < rhs.bill.id.uuidString
        }
        .map(\.bill)
    }

    /// 「按账单」：每个计划一行（下一笔从计划自己的全部账期算），没有计划的旧账单直接各占一行。
    /// 有要处理的排前面（还款日从早到晚），其余按最近一期从新到旧。
    private var overviewItems: [OverviewItem] {
        let planItems = plans.map { plan in
            OverviewItem.plan(plan, next: plan.bills.filter(\.isOpen).min { $0.dueDate < $1.dueDate })
        }
        let legacyItems = bills.filter { $0.plan == nil }.map(OverviewItem.legacy)
        return (planItems + legacyItems).sorted { lhs, rhs in
            switch (lhs.openDueDate, rhs.openDueDate) {
            case let (l?, r?) where l != r: return l < r
            case (.some, nil): return true
            case (nil, .some): return false
            case (nil, nil) where lhs.latestDate != rhs.latestDate: return lhs.latestDate > rhs.latestDate
            default: return lhs.id.uuidString < rhs.id.uuidString
            }
        }
    }

    var body: some View {
        // 每次刷新只筛选排序一次；以前列表/月历每格都重新算全部账单，数据多了会卡。
        let visibleBills = filteredBills
        let showsFoundList = isFiltering || !searchText.isEmpty
        let overview = displayMode == .plans && !showsFoundList ? overviewItems : []
        NavigationStack {
            List {
                Section {
                    Picker("显示方式", selection: $displayMode) {
                        ForEach(BillHistoryDisplayMode.allCases) { mode in
                            Label(mode.title, systemImage: mode.symbol).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("bills.displayMode")

                    if isFiltering, !visibleBills.isEmpty {
                        filterSummary
                    }
                }

                if displayMode == .calendar {
                    if visibleBills.isEmpty {
                        Section { emptyState }
                    } else {
                        calendarSection(visibleBills)
                    }
                } else if showsFoundList {
                    if visibleBills.isEmpty {
                        Section { emptyState }
                    } else {
                        Section("找到 \(visibleBills.count) 笔") {
                            ForEach(visibleBills) { bill in
                                billLink(bill, identifier: "bills.row")
                            }
                        }
                    }
                } else if overview.isEmpty {
                    Section { emptyState }
                } else {
                    Section {
                        ForEach(overview) { item in
                            switch item {
                            case let .plan(plan, next):
                                NavigationLink {
                                    BillPlanDetailView(plan: plan, notificationScheduler: notificationScheduler)
                                } label: {
                                    PlanOverviewRow(plan: plan, next: next)
                                }
                                .accessibilityIdentifier("bills.plan.row")
                            case let .legacy(bill):
                                billLink(bill, identifier: "bills.row")
                            }
                        }
                    }
                }
            }
            .contentMargins(.bottom, 88, for: .scrollContent)
            .navigationTitle("账单")
            .searchable(
                text: $searchText,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "搜索账单名称或备注"
            )
            .navigationDestination(item: $selectedBill) { bill in
                BillOccurrenceDetailView(bill: bill, notificationScheduler: notificationScheduler)
            }
            .sheet(item: $selectedDay) { selection in
                NavigationStack {
                    // 每次按日期现算：从这里进详情删掉账单/计划后，列表不能再引用已删除的对象。
                    List(bills(on: selection.date)) { bill in
                        billLink(bill, identifier: "bills.calendar.day.row")
                    }
                    .navigationTitle(selection.date.formatted(.dateTime.month().day()))
                    .navigationBarTitleDisplayMode(.inline)
                }
            }
            .sheet(item: $routedRepaymentBill) { bill in
                NavigationStack {
                    RepaymentSheet(bill: bill, notificationScheduler: notificationScheduler)
                }
            }
            .accessibilityIdentifier("bills.history")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    filterMenu
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showsAddBill = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("添加账单")
                    .accessibilityIdentifier("bill.add")
                }
            }
            .fullScreenCover(isPresented: $showsAddBill) {
                NavigationStack {
                    AddBillFlowView(notificationScheduler: notificationScheduler) {
                        showsAddBill = false
                    }
                }
            }
            .alert(
                "无法打开账单",
                isPresented: Binding(
                    get: { routeMessage != nil },
                    set: { if !$0 { routeMessage = nil } }
                )
            ) {
                Button("好", role: .cancel) {}
            } message: {
                Text(routeMessage ?? "")
            }
            .onChange(of: navigation.route, initial: true) { _, _ in
                consumeNavigationRoute()
            }
            .onChange(of: bills.map(\.id)) { _, _ in
                consumeNavigationRoute()
            }
        }
    }

    private func billLink(_ bill: Bill, identifier: String) -> some View {
        NavigationLink {
            BillOccurrenceDetailView(bill: bill, notificationScheduler: notificationScheduler)
        } label: {
            BillHistoryRow(bill: bill)
        }
        .accessibilityIdentifier(identifier)
    }

    /// 状态、分类都收在这一个菜单里；有筛选生效时图标变实心。
    private var filterMenu: some View {
        Menu {
            Picker("状态", selection: $filter) {
                ForEach(BillHistoryFilter.allCases) { item in
                    Text(item.title).tag(item)
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("bills.filter")

            Picker("分类", selection: $categoryFilter) {
                ForEach(BillHistoryCategoryFilter.allCases) { item in
                    Text(item.title).tag(item)
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("bills.categoryFilter")


            if isFiltering {
                Button("清除筛选", systemImage: "xmark.circle", action: clearFilters)
            }
        } label: {
            Image(systemName: isFiltering
                  ? "line.3.horizontal.decrease.circle.fill"
                  : "line.3.horizontal.decrease.circle")
        }
        .accessibilityLabel(isFiltering ? "筛选，已筛选" : "筛选")
        .accessibilityIdentifier("bills.filterMenu")
    }

    private var filterSummary: some View {
        let names = [
            filter == .all ? nil : filter.title,
            categoryFilter == .all ? nil : categoryFilter.title
        ].compactMap { $0 }
        return HStack {
            Text("已筛选：" + names.joined(separator: " · "))
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer()
            Button("清除", action: clearFilters)
                .buttonStyle(.borderless)
                .accessibilityIdentifier("bills.clearFilters")
        }
    }

    private func clearFilters() {
        filter = .all
        categoryFilter = .all
    }

    private var emptyState: some View {
        let isTrulyEmpty = searchText.isEmpty && !isFiltering
        return VStack(spacing: 12) {
            ContentUnavailableView(
                isTrulyEmpty ? "还没有账单" : "没有符合条件的账单",
                systemImage: "doc.text.magnifyingglass",
                description: Text(isTrulyEmpty
                    ? "添加后，每期账单和还款记录都在这里"
                    : "换个关键词或筛选条件试试")
            )
            .accessibilityIdentifier("bills.empty")

            if isTrulyEmpty {
                Button("添加第一笔账单") { showsAddBill = true }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .accessibilityIdentifier("bills.empty.add")
            } else {
                Button("显示全部账单") {
                    clearFilters()
                    searchText = ""
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("bills.clearFilters")
            }
        }
    }

    private func consumeNavigationRoute() {
        guard let route = navigation.route else { return }
        switch route {
        case .addBill:
            _ = navigation.consumeRoute()
            showsAddBill = true
        case let .bill(id, intent):
            guard let bill = bills.first(where: { $0.id == id }) else {
                _ = navigation.consumeRoute()
                routeMessage = "这笔账单不存在或已被删除。"
                return
            }
            _ = navigation.consumeRoute()
            selectedBill = bill
            if intent == .confirmPaid {
                routedRepaymentBill = bill
            }
        }
    }


    private func bills(on date: Date) -> [Bill] {
        let calendar = gridCalendar
        return filteredBills.filter { !$0.isDeleted && calendar.isDate($0.dueDate, inSameDayAs: date) }
    }

    private func calendarSection(_ visibleBills: [Bill]) -> some View {
        let calendar = gridCalendar
        let billsByDay = Dictionary(grouping: visibleBills) { calendar.startOfDay(for: $0.dueDate) }
        return Section {
            HStack {
                Button { calendarMonth = Calendar.current.date(byAdding: .month, value: -1, to: calendarMonth) ?? calendarMonth } label: {
                    Image(systemName: "chevron.left")
                        .frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel("上个月")
                Spacer()
                Text(calendarMonth.formatted(.dateTime.year().month().locale(Locale(identifier: "zh-Hans-CN"))))
                    .font(.headline)
                Spacer()
                Button { calendarMonth = Calendar.current.date(byAdding: .month, value: 1, to: calendarMonth) ?? calendarMonth } label: {
                    Image(systemName: "chevron.right")
                        .frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel("下个月")
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("bills.calendar.month")
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7), spacing: 6) {
                ForEach(["日", "一", "二", "三", "四", "五", "六"], id: \.self) {
                    Text($0).font(.subheadline).foregroundStyle(.secondary)
                }
                ForEach(calendarDays, id: \.self) { date in
                    calendarDay(date, bills: billsByDay[calendar.startOfDay(for: date)] ?? [])
                }
            }
        } header: {
            Text("月历（点日期查看账单）")
        }
    }

    private var calendarDays: [Date] {
        let calendar = gridCalendar
        guard let interval = calendar.dateInterval(of: .month, for: calendarMonth),
              let days = calendar.range(of: .day, in: .month, for: calendarMonth) else {
            return []
        }
        let weekday = calendar.component(.weekday, from: interval.start)
        let leading = (weekday - calendar.firstWeekday + 7) % 7
        return (0..<(leading + days.count)).compactMap {
            calendar.date(byAdding: .day, value: $0 - leading, to: interval.start)
        }
    }

    private func calendarDay(_ date: Date, bills: [Bill]) -> some View {
        let calendar = gridCalendar
        let isToday = calendar.isDateInToday(date)
        let dotColor = calendarDotColor(bills, on: date)
        return Button {
            selectedDay = SelectedCalendarDay(date: date)
        } label: {
            VStack(spacing: 2) {
                Text("\(calendar.component(.day, from: date))")
                    .font(.subheadline.weight(bills.isEmpty && !isToday ? .regular : .bold))
                Circle().fill(dotColor).frame(width: 6, height: 6)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(bills.isEmpty ? Color.clear : dotColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                if isToday {
                    RoundedRectangle(cornerRadius: 8).stroke(Color.accentColor, lineWidth: 1.5)
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(bills.isEmpty)
        .accessibilityLabel("\(date.formatted(.dateTime.month().day()))，\(bills.isEmpty ? "无账单" : "\(bills.count) 笔账单")")
        .accessibilityIdentifier(bills.isEmpty ? "bills.calendar.emptyDay" : "bills.calendar.day")
    }

    /// 有没还的且已过期 → 红；全部已还/跳过 → 灰；其余 → 主题色。
    private func calendarDotColor(_ bills: [Bill], on date: Date) -> Color {
        guard !bills.isEmpty else { return .clear }
        if !bills.contains(where: \.isOpen) { return .gray }
        if Calendar.current.startOfDay(for: date) < Calendar.current.startOfDay(for: Date()) {
            return AppStatusColor.overdue
        }
        return .accentColor
    }

    private var gridCalendar: Calendar {
        var calendar = Calendar.current
        calendar.firstWeekday = 1 // 表头固定为“日、一、二…”
        return calendar
    }
}

private struct SelectedCalendarDay: Identifiable {
    let date: Date
    var id: Date { date }
}

private enum OverviewItem: Identifiable {
    case plan(BillPlan, next: Bill?)
    case legacy(Bill)

    var id: UUID {
        switch self {
        case let .plan(plan, _): plan.id
        case let .legacy(bill): bill.id
        }
    }

    /// 还有要处理的那一期的还款日；没有返回 nil。
    var openDueDate: Date? {
        switch self {
        case let .plan(_, next): next?.dueDate
        case let .legacy(bill): bill.isOpen ? bill.dueDate : nil
        }
    }

    var latestDate: Date {
        switch self {
        case let .plan(plan, _): plan.bills.map(\.dueDate).max() ?? .distantPast
        case let .legacy(bill): bill.dueDate
        }
    }
}

private enum BillHistoryDisplayMode: String, CaseIterable, Identifiable {
    case plans, calendar
    var id: Self { self }
    var title: String {
        switch self {
        case .plans: "按账单"
        case .calendar: "月历"
        }
    }
    var symbol: String {
        switch self {
        case .plans: "rectangle.stack"
        case .calendar: "calendar"
        }
    }
}

/// 不提供「待还」：它会把每个计划提前排好的十几期都列出来，要还的看待办页。
private enum BillHistoryFilter: String, CaseIterable, Identifiable {
    case all, overdue, paid, skipped

    var id: Self { self }

    var title: String {
        return switch self {
        case .all: "全部"
        case .overdue: "已逾期"
        case .paid: "已还清"
        case .skipped: "已跳过"
        }
    }

    func matches(_ bill: Bill) -> Bool {
        // 到期事项没有金额：未办算待处理，已办算完成（用 isOpen 统一判断）。
        let overdue = bill.isOverdue()
        return switch self {
        case .all: true
        case .overdue: overdue
        case .paid: !bill.isSkipped && !bill.isOpen
        case .skipped: bill.isSkipped
        }
    }
}

private enum BillHistoryCategoryFilter: String, CaseIterable, Identifiable {
    case all, creditCard, phone, broadband, rent, property, insurance, mortgage, carLoan
    case utilities, buyNowPayLater, socialInsurance, tuition, reminder, custom

    var id: Self { self }

    var title: String {
        category?.title ?? "全部分类"
    }

    func matches(_ bill: Bill) -> Bool {
        category == nil || bill.category == category
    }

    private var category: BillCategory? {
        BillCategory(rawValue: rawValue)
    }
}

/// 「按账单」里的一行：下一笔什么时候、多少钱；有逾期标红，金额没填标橙。
private struct PlanOverviewRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let plan: BillPlan
    let next: Bill?

    var body: some View {
        let status = status
        let statusLabel = StatusTag(style: status).font(.subheadline.weight(.semibold))
        // 辅助大字号放不下左右两栏：状态挪到名字下面，名字和日期不被挤成一字一行。
        let stacked = dynamicTypeSize.isAccessibilitySize
        HStack(alignment: stacked ? .top : .center, spacing: 12) {
            BillCategoryIcon(category: plan.category, size: 36)
            VStack(alignment: .leading, spacing: 3) {
                Text(plan.title).font(.headline).lineLimit(2)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(stacked ? nil : 2)
                if stacked { statusLabel }
            }
            Spacer(minLength: 8)
            if !stacked { statusLabel.fixedSize() }
        }
        .accessibilityElement(children: .combine)
    }

    private var status: BillStatusStyle {
        let overdue = plan.bills.filter { BillHistoryFilter.overdue.matches($0) }.count
        if overdue > 0 {
            return BillStatusStyle(title: "已逾期 \(overdue) 期", tint: AppStatusColor.overdue, symbol: "exclamationmark.circle.fill")
        }
        if let next { return next.statusStyle() }
        if !plan.isActive {
            return BillStatusStyle(title: "已不再继续", tint: .secondary, symbol: "pause.circle")
        }
        return plan.bills.isEmpty
            ? BillStatusStyle(title: "暂无待还", tint: .secondary, symbol: "circle")
            : BillStatus.paid.statusStyle
    }

    private var subtitle: String {
        var parts: [String] = []
        if let next {
            parts.append("下次 " + AppFormat.dueDate(next.dueDate))
            if !next.isReminderItem, !next.amountPending {
                parts.append(AppFormat.currency(BillRules.remaining(amount: next.amount, paid: next.paidAmount)))
            }
        }
        if plan.category == .creditCard, let reference = plan.bankCardNumber, !reference.isEmpty {
            parts.append("尾号 " + SensitiveReferenceFormatter.lastFourDigits(from: reference))
        }
        return parts.isEmpty ? "没有要还的" : parts.joined(separator: " · ")
    }
}

/// 列表行右侧的状态：图标 + 文字。不用 Label：List 行里给 Label 定宽会把文字丢掉。
private struct StatusTag: View {
    let style: BillStatusStyle

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: style.symbol)
            Text(style.title)
        }
        .foregroundStyle(style.tint)
    }
}

private struct BillHistoryRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let bill: Bill

    var body: some View {
        let status = bill.statusStyle()
        let amount = bill.isReminderItem || bill.amountPending ? nil : AppFormat.currency(bill.amount)
        let statusLabel = StatusTag(style: status).font(.subheadline.weight(.medium))
        // 辅助大字号时金额和状态挪到名字下面一行。
        let stacked = dynamicTypeSize.isAccessibilitySize
        HStack(alignment: stacked ? .top : .center, spacing: 12) {
            BillCategoryIcon(category: bill.category, size: 36)
            VStack(alignment: .leading, spacing: 4) {
                Text(bill.displayName).font(.headline)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(stacked ? nil : 2)
                if stacked {
                    if let amount { Text(amount).font(.headline.monospacedDigit()) }
                    statusLabel
                }
            }
            Spacer(minLength: 8)
            if !stacked {
                VStack(alignment: .trailing, spacing: 4) {
                    if let amount {
                        Text(amount)
                            .font(.headline.monospacedDigit())
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    statusLabel
                }
                .fixedSize()
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(bill.displayName)，\(bill.isReminderItem ? "到期事项" : bill.amountPending ? "金额待填" : "本期金额 \(historySpokenCurrency(bill.amount))")，\(status.title)，\(bill.isReminderItem ? "到期日" : "还款日") \(AppFormat.dueDate(bill.dueDate))")
    }

    /// 同名账单靠「还款日 · 尾号」区分。
    private var subtitle: String {
        var parts = [AppFormat.dueDate(bill.dueDate)]
        if bill.category == .creditCard, let reference = bill.plan?.bankCardNumber, !reference.isEmpty {
            parts.append("尾号 " + SensitiveReferenceFormatter.lastFourDigits(from: reference))
        }
        return parts.joined(separator: " · ")
    }
}

/// 详情页一步操作（还清 / 已办 / 撤销）保存后要告诉用户的事；没有返回 nil。
/// 首页 HomeView.presentPostSaveWarning 是同样的说法。
@MainActor
func quickActionWarning(_ report: PaymentRecordPostSaveReport?, scheduler: NotificationScheduler) -> String? {
    guard let report else { return nil }
    if report.scheduleErrorMessage != nil {
        return "已记录，但下一期生成失败，重开 App 会自动补上。"
    }
    if scheduler.shouldPresentCapacityWarning(for: report.notificationReport) {
        return "已记录，但\(report.notificationReport.capacityDescription)"
    }
    if !report.notificationReport.isSuccessful, !report.notificationReport.failedOnlyForAuthorization {
        return "已记录，提醒未生效"
    }
    return nil
}

struct BillOccurrenceDetailView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.requestReview) private var requestReview
    @Environment(\.dismiss) private var dismiss
    @Query private var storedBills: [Bill]
    let bill: Bill
    let notificationScheduler: NotificationScheduler
    /// 从账单详情点进来时不再显示「全部期数和设置」，避免一层套一层。
    let showsPlanLink: Bool
    private let billID: UUID

    @State private var showsRepayment = false
    @State private var showsEditBill = false
    @State private var showsLegacyEdit = false
    @State private var showsFillAmount = false
    @State private var showsSkipConfirm = false
    @State private var showsDeleteConfirm = false
    @State private var selectedPayment: PaymentRecord?
    @State private var editPayment: PaymentRecord?
    @State private var voidPayment: PaymentRecord?
    @State private var message: String?
    @State private var isUpdating = false
    @State private var toast: UndoToastItem?
    @State private var nextReminder: UpcomingBillReminder?
    @State private var didLoadReminder = false
    @State private var overdueRemindersOff = false
    /// 通知没开（未询问/被拒）或横幅被关：系统里留着的待发提醒不会弹出，不能再说「下次提醒」。
    @State private var notificationsOffText: String?

    init(bill: Bill, notificationScheduler: NotificationScheduler, showsPlanLink: Bool = true) {
        self.bill = bill
        self.notificationScheduler = notificationScheduler
        self.showsPlanLink = showsPlanLink
        billID = bill.id
    }

    // ponytail: 与计划详情共用稳定查询方式；账期数量显著增大后再提供稳定 ID 索引。
    // 避免嵌套导航重建动态 Query，同时保留删除后退出详情的存活检查。
    private var isBillAvailable: Bool {
        storedBills.contains { $0.id == billID }
    }

    private var remaining: Decimal {
        BillRules.remaining(amount: bill.amount, paid: bill.paidAmount)
    }

    private var sortedPayments: [PaymentRecord] {
        bill.payments.sorted { $0.createdAt > $1.createdAt }
    }

    /// 旧的单独账单，或整笔账单只有这一期，才能在这里删；多期的只能到账单详情删。
    private var canDelete: Bool {
        bill.plan.map { $0.bills.count == 1 } ?? true
    }

    var body: some View {
        Group {
            if isBillAvailable {
                occurrenceContent
            } else {
                Color.clear
            }
        }
        .onChange(of: isBillAvailable) { _, available in
            if !available { dismiss() }
        }
    }


    private var daysUntilDue: Int {
        let calendar = Calendar.current
        return calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: Date()),
            to: calendar.startOfDay(for: bill.dueDate)
        ).day ?? 0
    }

    private var headline: String {
        if bill.isSkipped { return "本期已跳过" }
        if bill.isReminderItem {
            return bill.completedAt.map { "已办 · " + AppFormat.dueDate($0) } ?? "到期事项"
        }
        if bill.amountPending { return "本期金额待填写" }
        if remaining > 0 { return "还需还 " + AppFormat.currency(remaining) }
        let lastPaidAt = bill.payments.filter { !$0.isVoided }.compactMap(\.paidAt).max()
        return "已还清 " + AppFormat.currency(bill.amount) + (lastPaidAt.map { " · \(AppFormat.dueDate($0))还的" } ?? "")
    }

    private var dueLine: String {
        let date = (bill.isReminderItem ? "到期日 " : "还款日 ") + AppFormat.dueDate(bill.dueDate)
        guard bill.isOpen else { return date }
        let days = daysUntilDue
        return date + " · " + (days > 0 ? "还有 \(days) 天" : days == 0 ? "就是今天" : "已逾期 \(-days) 天")
    }

    private var summaryCard: some View {
        let status = bill.statusStyle()
        let isOverdue = bill.isOpen && daysUntilDue < 0
        return VStack(alignment: .leading, spacing: 8) {
            Label(status.title, systemImage: status.symbol)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(status.tint)
            Text(headline)
                .font(.system(.title2, design: .rounded).weight(.bold).monospacedDigit())
            Text(dueLine)
                .font(.subheadline)
                .foregroundStyle(isOverdue ? AppStatusColor.overdue : .secondary)
            if !bill.isReminderItem, !bill.amountPending, bill.paidAmount > 0, remaining > 0 {
                Text("本期 \(AppFormat.currency(bill.amount)) · 已还 \(AppFormat.currency(bill.paidAmount))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("bill.occurrence.summary")
    }

    private var primaryTitle: String {
        if bill.isReminderItem { return "已办" }
        if bill.amountPending { return "填金额" }
        return "我已还清 " + AppFormat.currency(remaining)
    }

    private func primaryAction() {
        if bill.isReminderItem {
            run(recordsFullPayment: false) { try await $0.markDone(bill) }
        } else if bill.amountPending {
            showsFillAmount = true
        } else {
            run(recordsFullPayment: true) { try await $0.markFullyPaid(bill) }
        }
    }

    /// 主按钮和三个辅按钮放在概要卡同一组里、留默认边距：贴边放会被列表圆角裁掉按钮的角。
    private var actionRow: some View {
        VStack(spacing: 10) {
            if bill.isSkipped {
                Button("恢复本期") { setSkipped(false) }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(isUpdating)
                    .accessibilityIdentifier("bill.occurrence.restore")
            } else {
                if bill.isOpen {
                    Button(primaryTitle, action: primaryAction)
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(isUpdating)
                        .accessibilityIdentifier("bill.occurrence.quickPay")
                } else if bill.isReminderItem, let completedAt = bill.completedAt {
                    Button {
                        run(recordsFullPayment: false) {
                            try await $0.undo(.completion(billID: bill.id, at: completedAt.timeIntervalSince1970))
                        }
                    } label: {
                        Text("撤销已办").lineLimit(1).minimumScaleFactor(0.5).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .disabled(isUpdating)
                    .accessibilityIdentifier("bill.occurrence.undoDone")
                }
                // 辅按钮一行等宽排开；只有辅助大字号下一行放不下时才改成每个按钮占一行，按钮里的字始终一行。
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { secondaryButtons }
                    VStack(spacing: 8) { secondaryButtons }
                }
                if bill.plan != nil, bill.isOpen, bill.paidAmount > 0 {
                    Text("本期已有还款记录，不能跳过")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(.vertical, 4)
        .listRowSeparator(.hidden)
    }

    @ViewBuilder
    private var secondaryButtons: some View {
        if !bill.isReminderItem, !bill.amountPending, remaining > 0 {
            secondaryButton("部分还款", id: "bill.occurrence.repay") {
                showsRepayment = true
            }
        }
        secondaryButton(bill.isReminderItem ? "修改日期" : "修改", id: "bill.occurrence.edit") {
            showsEditBill = true
        }
        // 读屏区分还款记录左滑出来的「修改」。
        .accessibilityLabel(bill.isReminderItem ? "修改日期" : "修改本期")
        if bill.plan != nil, bill.isOpen {
            secondaryButton("跳过本期", id: "bill.occurrence.skip") {
                showsSkipConfirm = true
            }
            .disabled(isUpdating || bill.paidAmount > 0)
        }
    }

    /// 纯文字、一行：图标在上文字在下看着像两行，去掉图标。
    private func secondaryButton(_ title: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier(id)
    }

    private var occurrenceContent: some View {
        List {
            Section {
                summaryCard
                if let minimum = bill.minimumPayment, !bill.isReminderItem {
                    LabeledContent("最低还款", value: AppFormat.currency(minimum))
                        .accessibilityIdentifier("bill.occurrence.minimum")
                }
                if bill.isOpen, didLoadReminder {
                    Group {
                        if let notificationsOffText {
                            NavigationLink {
                                ReminderSettingsView(notificationScheduler: notificationScheduler)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(notificationsOffText)
                                        .foregroundStyle(AppStatusColor.overdue)
                                    Text("去「我的」→「通知」打开")
                                        .foregroundStyle(.secondary)
                                }
                            }
                        } else if let nextReminder {
                            LabeledContent(
                                "下次提醒",
                                value: ReminderSettingsView.timeText(nextReminder.fireDate) + " · " + nextReminder.kind.title
                            )
                        } else if overdueRemindersOff {
                            // 按设置本来就不再提醒，用中性灰字，不用橙色提示。
                            NavigationLink {
                                ReminderSettingsView(notificationScheduler: notificationScheduler)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("逾期提醒已关闭，本笔账单不再提醒")
                                    Text("可在「我的」→「通知」中开启")
                                }
                                .foregroundStyle(.secondary)
                            }
                        } else if isFarFutureOccurrence {
                            // 60 条名额最后才给远期账期：没排上是正常的，不用橙色吓人。
                            Text("离还款日还早，快到时会自动排上提醒")
                                .foregroundStyle(.secondary)
                        } else {
                            Text("这笔暂时没排上提醒，打开「我的」→「通知」看看")
                                .foregroundStyle(AppStatusColor.soon)
                        }
                    }
                    .font(.subheadline)
                    .accessibilityIdentifier("bill.occurrence.nextReminder")
                }
                actionRow
            } footer: {
                if let minimum = bill.minimumPayment, bill.paidAmount >= minimum, remaining > 0 {
                    Text("已还够最低还款，没还的部分可能按银行规则计息。")
                }
            }


            if !sortedPayments.isEmpty {
                Section("还款记录") {
                    ForEach(sortedPayments) { payment in
                        Button {
                            if !payment.isVoided { selectedPayment = payment }
                        } label: {
                            PaymentRecordRow(payment: payment)
                        }
                        .buttonStyle(.plain)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            if !payment.isVoided {
                                Button(role: .destructive) {
                                    voidPayment = payment
                                } label: {
                                    Label("撤销", systemImage: "arrow.uturn.backward")
                                }
                                Button {
                                    editPayment = payment
                                } label: {
                                    Label("修改", systemImage: "pencil")
                                }
                                .tint(.accentColor)
                            }
                        }
                        .accessibilityIdentifier("payment.row")
                    }
                }
            }

            if bill.plan == nil, !bill.isSkipped {
                Section {
                    Button {
                        showsLegacyEdit = true
                    } label: {
                        Label("修改关联卡片和账单月份", systemImage: "creditcard")
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .accessibilityIdentifier("bill.occurrence.editLegacy")
                }
            }

            if showsPlanLink, let plan = bill.plan {
                Section {
                    NavigationLink {
                        BillPlanDetailView(plan: plan, notificationScheduler: notificationScheduler)
                    } label: {
                        Label("全部期数与设置", systemImage: "rectangle.stack")
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .accessibilityIdentifier("bill.occurrence.managePlan")
                }
            }

            if canDelete {
                Section {
                    Button(role: .destructive) {
                        showsDeleteConfirm = true
                    } label: {
                        Label("删除这笔账单", systemImage: "trash")
                    }
                    .disabled(isUpdating)
                    .accessibilityIdentifier("bill.occurrence.delete")
                }
            }
        }
        .navigationTitle(bill.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: reminderRefreshKey) {
            guard bill.isOpen else { return }
            let status = await notificationScheduler.authorizationStatus()
            notificationsOffText = switch status {
            case .denied: "通知已关闭，本笔账单不会提醒"
            case .notDetermined: "通知未开启，本笔账单不会提醒"
            default: await notificationScheduler.alertSetting() == .disabled ? "横幅已关，提醒不会弹出" : nil
            }
            let upcoming = await notificationScheduler.upcomingBillReminders(limit: 200)
            nextReminder = upcoming.first { $0.billID == billID }
            overdueRemindersOff = notificationScheduler.currentPreferences().overdueFrequency
                .expectsNoReminder(
                    dueDate: bill.dueDate,
                    reminderHour: bill.plan?.reminderHour ?? ReminderDefaults.hour,
                    reminderMinute: bill.plan?.reminderMinute ?? ReminderDefaults.minute
                )
            didLoadReminder = true
        }
        .sheet(isPresented: $showsRepayment) {
            NavigationStack {
                RepaymentSheet(bill: bill, notificationScheduler: notificationScheduler, startsWithPartial: true)
            }
        }
        .sheet(isPresented: $showsFillAmount) {
            PendingAmountFillSheet(bill: bill, notificationScheduler: notificationScheduler) { amount, minimum in
                run(recordsFullPayment: true) { try await $0.fillAmountAndMarkPaid(bill, amount: amount, minimumPayment: minimum) }
            }
        }
        .undoToast($toast) { token in
            run(recordsFullPayment: false) { try await $0.undo(token) }
        }
        .sheet(isPresented: $showsEditBill) {
            BillAmountEditSheet(bill: bill, notificationScheduler: notificationScheduler)
        }
        .sheet(isPresented: $showsLegacyEdit) {
            NavigationStack {
                BillFormView(bill: bill, notificationScheduler: notificationScheduler)
            }
        }
        .sheet(item: $editPayment) { payment in
            PaymentRecordEditSheet(payment: payment, notificationScheduler: notificationScheduler)
        }
        .confirmationDialog(
            "这笔还款",
            isPresented: Binding(
                get: { selectedPayment != nil },
                set: { if !$0 { selectedPayment = nil } }
            ),
            titleVisibility: .hidden,
            presenting: selectedPayment
        ) { payment in
            Button("修改这笔") { editPayment = payment }
            Button("撤销这笔", role: .destructive) { voidPayment = payment }
            Button("取消", role: .cancel) {}
        }
        .alert(
            "撤销这笔还款？",
            isPresented: Binding(
                get: { voidPayment != nil },
                set: { if !$0 { voidPayment = nil } }
            ),
            presenting: voidPayment
        ) { payment in
            Button("撤销这笔", role: .destructive) { void(payment) }
            Button("取消", role: .cancel) {}
        } message: { payment in
            Text("将撤销 \(AppFormat.currency(payment.amount)) 的还款记录，本期待还金额相应增加。")
        }
        .alert("跳过本期？", isPresented: $showsSkipConfirm) {
            Button("跳过本期", role: .destructive) { setSkipped(true) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("跳过后本期不再提醒，可在账单详情中恢复。")
        }
        .alert("删除这笔账单？", isPresented: $showsDeleteConfirm) {
            Button("删除", role: .destructive) { deleteBill() }
            Button("取消", role: .cancel) {}
        } message: {
            Text(bill.plan == nil
                 ? "删除后不能恢复，相关提醒也会取消。"
                 : "「\(bill.displayName)」和它的还款记录都会删掉，不能恢复。")
        }
        .alert(
            "提示",
            isPresented: Binding(
                get: { message != nil },
                set: { if !$0 { message = nil } }
            )
        ) {
            Button("好", role: .cancel) {}
        } message: {
            Text(message ?? "")
        }
    }

    /// 改了金额、还款或弹层关上后重新读一次这笔的下一条提醒（对账在串行队列里，弹层关上时已完成）。
    /// 不是计划里最早一期没还的、离还款日还有 7 天以上：提醒名额最后才分给它，暂时没排上属正常。
    private var isFarFutureOccurrence: Bool {
        let calendar = Calendar.current
        guard let plan = bill.plan,
              let cutoff = calendar.date(
                byAdding: .day, value: NotificationReconcileReport.nearTermDays, to: calendar.startOfDay(for: Date())
              ),
              calendar.startOfDay(for: bill.dueDate) > cutoff else { return false }
        let earliestOpen = plan.bills.filter(\.isOpen).min { $0.dueDate < $1.dueDate }
        return earliestOpen?.id != bill.id
    }

    private var reminderRefreshKey: String {
        "\(bill.updatedAt.timeIntervalSince1970)|\(bill.paidAmount)|\(bill.isSkipped)|\(isUpdating)|\(showsRepayment)|\(showsEditBill)|\(showsFillAmount)"
    }

    /// 一步操作（还清 / 已办 / 撤销）：成功给撤销条；保存后有问题就弹提示，并且不请求评分。
    private func run(
        recordsFullPayment: Bool,
        _ operation: @escaping (BillQuickActions) async throws -> BillQuickActions.Outcome
    ) {
        guard !isUpdating else { return }
        isUpdating = true
        Task {
            defer { isUpdating = false }
            do {
                let outcome = try await operation(
                    BillQuickActions(modelContext: modelContext, notificationScheduler: notificationScheduler)
                )
                Haptics.success()
                toast = UndoToastItem(message: outcome.message, undo: outcome.undo)
                let warning = quickActionWarning(outcome.report, scheduler: notificationScheduler)
                if let warning { message = warning }
                if recordsFullPayment, RatingPromptPolicy.recordFullyPaid(), warning == nil {
                    requestReview()
                }
            } catch {
                Haptics.failure()
                message = (error as? LocalizedError)?.errorDescription ?? "没有保存成功，请稍后重试。"
            }
        }
    }

    /// 跳过前已经确认过；恢复不用确认。两者都没有撤销凭据，撤销条只报结果。
    private func setSkipped(_ skipped: Bool) {
        guard !isUpdating else { return }
        isUpdating = true
        Task {
            defer { isUpdating = false }
            do {
                if skipped {
                    try await BillOccurrenceSkipping.skip(
                        bill,
                        modelContext: modelContext,
                        notificationScheduler: notificationScheduler
                    )
                    toast = UndoToastItem(message: "已跳过本期，不再提醒", undo: nil)
                } else {
                    try await BillOccurrenceSkipping.restore(
                        bill,
                        modelContext: modelContext,
                        notificationScheduler: notificationScheduler
                    )
                    toast = UndoToastItem(message: "已恢复本期，将照常提醒", undo: nil)
                }
            } catch {
                message = "没有保存成功，请稍后重试。"
            }
        }
    }

    /// 先存库成功再取消提醒（BillDeletion / BillPlanDeletion 里保证）；删掉后由 isBillAvailable 自动退出详情。
    private func deleteBill() {
        if let plan = bill.plan {
            do {
                try BillPlanDeletion.delete(plan, modelContext: modelContext, notificationScheduler: notificationScheduler)
            } catch {
                message = "删除失败，请稍后重试。"
            }
        } else {
            let bill = bill
            Task {
                do {
                    try await BillDeletion.delete(bill, modelContext: modelContext, notificationScheduler: notificationScheduler)
                } catch {
                    message = "删除失败，请稍后重试。"
                }
            }
        }
    }

    private func void(_ payment: PaymentRecord) {
        Task {
            do {
                let result = try await PaymentRecordCoordinator(modelContext: modelContext)
                    .voidAndReconcile(payment, notificationScheduler: notificationScheduler)
                if result.postSaveReport.scheduleErrorMessage != nil {
                    message = "还款已撤销，但下一期生成失败，重开 App 会自动补上。"
                } else if notificationScheduler.shouldPresentCapacityWarning(for: result.postSaveReport.notificationReport) {
                    message = "还款已撤销，但\(result.postSaveReport.notificationReport.capacityDescription)"
                } else if !result.postSaveReport.notificationReport.isSuccessful,
                          !result.postSaveReport.notificationReport.failedOnlyForAuthorization {
                    message = "还款已撤销，提醒未生效。"
                }
            } catch let error as PaymentRecordError {
                message = error.errorDescription ?? "撤销失败，请稍后重试。"
            } catch {
                message = "撤销失败，请稍后重试。"
            }
        }
    }
}

private struct PaymentRecordRow: View {
    let payment: PaymentRecord

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(payment.source == .migratedAggregate
                    ? "历史累计还款"
                    : (payment.paidAt.map { AppFormat.dueDate($0) } ?? "还款"))
                    .font(.subheadline.weight(.medium))
                if let note = payment.note, !note.isEmpty {
                    Text(note).font(.subheadline).foregroundStyle(.secondary)
                }
                if payment.isVoided {
                    Text("已撤销").font(.subheadline.weight(.semibold)).foregroundStyle(AppStatusColor.overdue)
                }
            }
            Spacer()
            Text(AppFormat.currency(payment.amount))
                .font(.body.monospacedDigit())
                .foregroundStyle(payment.isVoided ? .secondary : .primary)
                .strikethrough(payment.isVoided)
            if !payment.isVoided {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

private struct PaymentRecordEditSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    let payment: PaymentRecord
    let notificationScheduler: NotificationScheduler

    @State private var amountText: String
    @State private var paidAt: Date
    @State private var note: String
    @State private var errorMessage: String?
    @State private var isSaving = false

    init(payment: PaymentRecord, notificationScheduler: NotificationScheduler) {
        self.payment = payment
        self.notificationScheduler = notificationScheduler
        _amountText = State(initialValue: String(describing: payment.amount))
        _paidAt = State(initialValue: payment.paidAt ?? Calendar.current.startOfDay(for: Date()))
        _note = State(initialValue: payment.note ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("这笔还了多少") {
                    TextField("还了多少", text: $amountText)
                        .keyboardType(.decimalPad)
                        .font(.title3)
                        .accessibilityIdentifier("payment.edit.amount")
                }
                Section {
                    if payment.source == .manual {
                        DatePicker(
                            "还款日期",
                            selection: $paidAt,
                            in: ...Calendar.current.startOfDay(for: Date()),
                            displayedComponents: .date
                        )
                        .accessibilityIdentifier("payment.edit.date")
                    } else {
                        LabeledContent("还款日期", value: "旧版没有记录")
                    }
                    TextField("备注（可选）", text: $note, axis: .vertical)
                        .accessibilityIdentifier("payment.edit.note")
                }
                if let errorMessage {
                    Text(errorMessage).font(.subheadline).foregroundStyle(AppStatusColor.overdue)
                        .accessibilityIdentifier("payment.edit.error")
                }
            }
            .navigationTitle("修改这笔还款")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(isSaving)
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button("保存", action: save)
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(isSaving)
                    .accessibilityIdentifier("payment.edit.save")
                    .padding(16)
                    .background(.bar)
            }
            .interactiveDismissDisabled(isSaving)
        }
    }

    private func save() {
        errorMessage = nil
        guard let amount = PendingAmountFillSheet.parsedAmount(amountText), amount > 0,
              (BillInputRules.isAllowedNewAmount(amount) || amount == payment.amount) else {
            errorMessage = "请输入大于 0 的还款金额，最多保留两位小数"
            return
        }
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                let result = try await PaymentRecordCoordinator(modelContext: modelContext)
                    .updateAndReconcile(
                        payment,
                        amount: amount,
                        paidAt: payment.source == .manual ? paidAt : nil,
                        note: note,
                        notificationScheduler: notificationScheduler
                    )
                if result.postSaveReport.scheduleErrorMessage != nil {
                    errorMessage = "还款已保存，但下一期生成失败，重开 App 会自动补上。"
                } else if notificationScheduler.shouldPresentCapacityWarning(for: result.postSaveReport.notificationReport) {
                    errorMessage = "还款已保存，但\(result.postSaveReport.notificationReport.capacityDescription)"
                } else if !result.postSaveReport.notificationReport.isSuccessful,
                          !result.postSaveReport.notificationReport.failedOnlyForAuthorization {
                    errorMessage = "还款已保存，提醒未生效。"
                } else {
                    dismiss()
                }
            } catch let error as PaymentRecordError {
                errorMessage = error.errorDescription ?? "保存失败，请稍后重试。"
            } catch let error as SensitiveReferenceError {
                errorMessage = error.errorDescription
            } catch {
                errorMessage = "保存失败，请稍后重试。"
            }
        }
    }
}

private func historySpokenCurrency(_ amount: Decimal) -> String {
    "人民币 \(amount.formatted(.number.precision(.fractionLength(0...BillInputRules.displayFractionDigits(for: amount))))) 元"
}
