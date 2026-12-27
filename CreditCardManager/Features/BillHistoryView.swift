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
                || bill.homeName.localizedCaseInsensitiveContains(searchText)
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

    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let _ = scenePhase
        // 每次刷新只筛选排序一次；以前列表/月历每格都重新算全部账单，数据多了会卡。
        let showsFoundList = isFiltering || !searchText.isEmpty
        let visibleBills = displayMode == .calendar || showsFoundList ? filteredBills : []
        let overview = displayMode == .plans && !showsFoundList ? overviewItems : []
        NavigationStack {
            List {
                if !showsFoundList {
                    Section {
                        Picker("显示方式", selection: $displayMode) {
                            ForEach(BillHistoryDisplayMode.allCases) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("bills.displayMode")
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    }
                } else if isFiltering, !visibleBills.isEmpty {
                    Section { filterSummary }
                }

                if showsFoundList {
                    if visibleBills.isEmpty {
                        Section { emptyState }
                    } else {
                        Section("找到 \(visibleBills.count) 笔") {
                            ForEach(visibleBills) { bill in
                                billLink(bill, identifier: "bills.row")
                            }
                        }
                    }
                } else if displayMode == .calendar {
                    if visibleBills.isEmpty {
                        Section { emptyState }
                    } else {
                        calendarSection(visibleBills)
                    }
                } else if overview.isEmpty {
                    Section { emptyState }
                } else {
                    let open = overview.prefix { $0.openDueDate != nil }
                    let closed = overview.dropFirst(open.count)
                    if !open.isEmpty {
                        Section("待处理 · \(open.count)") {
                            ForEach(open, content: overviewLink)
                        }
                    }
                    if !closed.isEmpty {
                        Section("其他账单 · \(closed.count)") {
                            ForEach(closed, content: overviewLink)
                        }
                    }
                }
            }
            .appListStyle()
            .contentMargins(.bottom, 88, for: .scrollContent)
            .navigationTitle("账单")
            .searchable(
                text: $searchText,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "搜索账单名称、尾号或备注"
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
                    .appListStyle()
                    .navigationTitle(AppFormat.dueDate(selection.date))
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") { selectedDay = nil }
                        }
                    }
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
                ToolbarItemGroup(placement: .topBarLeading) {
                    filterMenu
                    Button(filter == .paid ? "显示全部" : "已还清") {
                        filter = filter == .paid ? .all : .paid
                    }
                    .accessibilityIdentifier("bills.paid")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showsAddBill = true
                    } label: {
                        AppIcon("plus", size: 21)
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
                Button("确定", role: .cancel) {}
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

    @ViewBuilder
    private func overviewLink(_ item: OverviewItem) -> some View {
        switch item {
        case let .plan(plan, next):
            NavigationLink {
                BillPlanDetailPage(plan: plan, notificationScheduler: notificationScheduler)
            } label: {
                BillHistoryRow(item: .plan(plan, next: next))
            }
            .accessibilityIdentifier("bills.plan.row")
        case let .legacy(bill):
            billLink(bill, identifier: "bills.row")
        }
    }

    private func billLink(_ bill: Bill, identifier: String) -> some View {
        NavigationLink {
            BillOccurrenceDetailView(bill: bill, notificationScheduler: notificationScheduler)
        } label: {
            BillHistoryRow(item: .legacy(bill))
        }
        .accessibilityIdentifier(identifier)
    }

    /// 状态和分类可组合筛选。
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
                Button("清除筛选", action: clearFilters)
            }
        } label: {
            AppIcon("list-filter", size: 21)
                .foregroundStyle(isFiltering ? AppStyle.accent : AppStyle.ink)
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
            Button("清除筛选", action: clearFilters)
                .fixedSize(horizontal: true, vertical: false)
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
            AppIconTile(isTrulyEmpty ? "receipt-text" : "search", color: AppStyle.accent, size: 48)
            Text(isTrulyEmpty ? "暂无账单" : "未找到符合条件的账单")
                .font(.headline)
                .foregroundStyle(AppStyle.ink)
                .accessibilityIdentifier("bills.empty")
            Text(isTrulyEmpty ? "添加账单后，可在此查看各期金额和还款记录。" : "请调整搜索关键词或筛选条件。")
                .font(.subheadline)
                .foregroundStyle(AppStyle.secondary)
            if isTrulyEmpty {
                Button("添加账单") { showsAddBill = true }
                    .buttonStyle(PrimaryButtonStyle())
                    .frame(maxWidth: 200)
                    .accessibilityIdentifier("bills.empty.add")
            } else {
                Button("显示全部账单") {
                    clearFilters()
                    searchText = ""
                }
                .buttonStyle(SecondaryButtonStyle())
                .frame(maxWidth: 200)
                .accessibilityIdentifier("bills.clearFilters")
            }
        }
        .multilineTextAlignment(.center)
        .padding(.vertical, 18)
        .frame(maxWidth: .infinity)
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
                routeMessage = "账单不存在或已删除。"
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
        let monthBills = visibleBills.filter { calendar.isDate($0.dueDate, equalTo: calendarMonth, toGranularity: .month) }
        let billsByDay = Dictionary(grouping: monthBills) { calendar.startOfDay(for: $0.dueDate) }
        return Section {
            HStack {
                monthButton(offset: -1)
                Spacer(minLength: 4)
                Text(verbatim: "\(gridCalendar.component(.year, from: calendarMonth))年\(gridCalendar.component(.month, from: calendarMonth))月")
                    .font(.headline)
                    .foregroundStyle(AppStyle.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Spacer(minLength: 4)
                monthButton(offset: 1)
            }
            .buttonStyle(.borderless)
            .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
            .accessibilityIdentifier("bills.calendar.month")
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 2), count: 7), spacing: 3) {
                ForEach(["日", "一", "二", "三", "四", "五", "六"], id: \.self) {
                    Text($0).font(.footnote.weight(.medium)).foregroundStyle(AppStyle.secondary)
                }
                ForEach(calendarDays, id: \.self) { date in
                    if calendar.isDate(date, equalTo: calendarMonth, toGranularity: .month) {
                        calendarDay(date, bills: billsByDay[calendar.startOfDay(for: date)] ?? [])
                    } else {
                        Color.clear.accessibilityHidden(true)
                    }
                }
            }
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .listRowInsets(EdgeInsets(top: 10, leading: 8, bottom: 10, trailing: 8))
            LabeledContent("当月账单", value: "\(monthBills.count) 笔")
                .font(.subheadline.weight(.medium))
        } footer: {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) { calendarLegend }
                VStack(alignment: .leading, spacing: 6) { calendarLegend }
            }
        }
    }

    @ViewBuilder
    private var calendarLegend: some View {
        calendarKey("已过到期日", tint: AppStatusColor.overdue)
        calendarKey("待处理", tint: AppStyle.accent)
        calendarKey("已处理", tint: AppStyle.secondary)
    }

    private func calendarKey(_ title: String, tint: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(tint).frame(width: 6, height: 6)
            Text(title).foregroundStyle(AppStyle.secondary)
        }
    }

    private func monthButton(offset: Int) -> some View {
        Button {
            calendarMonth = gridCalendar.date(byAdding: .month, value: offset, to: calendarMonth) ?? calendarMonth
        } label: {
            AppIcon(offset < 0 ? "chevron-left" : "chevron-right", size: 20)
                .foregroundStyle(AppStyle.accent)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(offset < 0 ? "上个月" : "下个月")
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
        let isSelected = selectedDay?.date == date
        let open = bills.contains(where: \.isOpen)
        let pastDue = open && date < calendar.startOfDay(for: Date())
        let tint = pastDue ? AppStatusColor.overdue : (open ? AppStyle.accent : AppStyle.secondary)
        let state = pastDue ? "已过到期日" : (open ? "待处理" : "已处理")
        let cell = VStack(spacing: 4) {
            Text("\(calendar.component(.day, from: date))")
                .font(.subheadline.weight(bills.isEmpty && !isToday ? .regular : .semibold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .foregroundStyle(isSelected ? Color.white
                    : isToday ? AppStyle.accent : bills.isEmpty ? AppStyle.secondary : AppStyle.ink)
            Circle()
                .fill(isSelected ? Color.white : tint)
                .frame(width: 5, height: 5)
                .opacity(bills.isEmpty ? 0 : 1)
        }
        .frame(maxWidth: .infinity, minHeight: 44)
        .background(isSelected ? AppStyle.navy : isToday ? AppStyle.tintSurface : Color.clear,
                    in: RoundedRectangle(cornerRadius: 10))
        .contentShape(Rectangle())
        return Group {
            if bills.isEmpty {
                cell.accessibilityElement(children: .ignore)
            } else {
                Button { selectedDay = SelectedCalendarDay(date: date) } label: { cell }
                    .buttonStyle(.plain)
            }
        }
        .accessibilityLabel("\(isToday ? "今天，" : "")\(AppFormat.dueDate(date))，\(bills.isEmpty ? "无账单" : "\(bills.count) 笔账单，\(state)")")
        .accessibilityIdentifier(bills.isEmpty ? "bills.calendar.emptyDay" : "bills.calendar.day")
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

enum OverviewItem: Identifiable {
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

/// 账单总览、筛选结果和月历使用相同的名称、日期和金额列。
struct BillHistoryRow: View {
    let item: OverviewItem

    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let _ = scenePhase
        switch item {
        case let .legacy(bill):
            row(title: bill.displayName, category: bill.category, bill: bill, plan: bill.plan, isOverview: false)
        case let .plan(plan, next):
            row(title: plan.title, category: plan.category, bill: next, plan: plan, isOverview: true)
        }
    }

    private func row(title: String, category: BillCategory, bill: Bill?, plan: BillPlan?, isOverview: Bool) -> some View {
        let overdueBills = isOverview ? plan?.bills.filter { $0.isOverdue() } ?? [] : []
        let overdue = overdueBills.count
        let name = VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.headline)
                .foregroundStyle(AppStyle.ink)
            if let bill {
                Text((overdue > 1 ? "最早 " : "") + AppFormat.dueDate(bill.dueDate))
                    .font(.subheadline)
                    .foregroundStyle(AppStyle.secondary)
            }
            if category == .creditCard, let suffix = bill?.homeCardSuffix ?? plan?.maskedCardSuffix {
                Text(suffix)
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(AppStyle.secondary)
            }
        }
        func balance(_ alignment: HorizontalAlignment) -> some View {
            Group {
                if let bill {
                    BillAmountStatus(
                        bill: bill, overdueCount: overdue,
                        overdueTotal: overdue > 1 ? overdueBills.reduce(Decimal.zero) {
                            $0 + BillRules.remaining(amount: $1.amount, paid: $1.paidAmount)
                        } : nil,
                        alignment: alignment
                    )
                } else if let plan {
                    closedStatus(plan)
                }
            }
        }
        return HStack(alignment: .top, spacing: 12) {
            BillCategoryIcon(category: category, size: 40)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 8) {
                    name
                    Spacer(minLength: 2)
                    balance(.trailing)
                }
                VStack(alignment: .leading, spacing: 8) {
                    name
                    balance(.leading)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }

    private func closedStatus(_ plan: BillPlan) -> some View {
        let completed = plan.bills.first { !$0.isSkipped }
        let status = (completed ?? plan.bills.first)?.statusStyle()
        return Text(plan.isActive ? status?.title ?? "暂无记录" : "已停止")
            .font(.subheadline.weight(.medium))
            .foregroundStyle(plan.isActive ? status?.tint ?? AppStyle.secondary : AppStyle.secondary)
    }
}

/// 有部分还款时，金额列只显示剩余应还，避免与状态中的金额重复。
struct BillAmountStatus: View {
    let bill: Bill
    var overdueCount = 0
    var overdueTotal: Decimal?
    var alignment = HorizontalAlignment.trailing

    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let _ = scenePhase
        let status = bill.statusStyle()
        let partial = bill.isOpen && !bill.isReminderItem && !bill.amountPending && bill.paidAmount > 0
        let label = overdueCount > 0 ? "已逾期 \(overdueCount) 期"
            : partial ? (bill.isOverdue() ? "已逾期" : "部分还款") : status.title
        return VStack(alignment: alignment, spacing: 4) {
            if let overdueTotal, !bill.isReminderItem {
                Text(AppFormat.currency(overdueTotal))
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(AppStyle.ink)
                    .accessibilityLabel("逾期合计 " + historySpokenCurrency(overdueTotal))
            } else if !bill.isReminderItem, !bill.amountPending {
                let amount = partial ? BillRules.remaining(amount: bill.amount, paid: bill.paidAmount) : bill.amount
                Text((partial ? "待还 " : "") + AppFormat.currency(amount))
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(AppStyle.ink)
                    .accessibilityLabel((partial ? "剩余应还 " : "本期金额 ") + historySpokenCurrency(amount))
            }
            Text(label)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(overdueCount > 0 ? AppStatusColor.overdue : status.tint)
        }
    }
}

/// 详情页一步操作（还清 / 已办 / 撤销）保存后要告诉用户的事；没有返回 nil。
/// 首页 HomeView.presentPostSaveWarning 是同样的说法。
@MainActor
func quickActionWarning(_ report: PaymentRecordPostSaveReport?, scheduler: NotificationScheduler) -> String? {
    guard let report else { return nil }
    if report.scheduleErrorMessage != nil {
        return "已保存，但以后各期未能更新，请稍后重新打开应用。"
    }
    if scheduler.shouldPresentCapacityWarning(for: report.notificationReport) {
        return "已保存，但\(report.notificationReport.capacityDescription)"
    }
    if !report.notificationReport.isSuccessful, !report.notificationReport.failedOnlyForAuthorization {
        return "记录已保存，部分提醒更新失败。"
    }
    return nil
}

/// 到期当天的提醒必须与本期设定的时刻一致。提前、催填和逾期提醒只参与「下次提醒」。
struct OccurrenceReminderStatus {
    enum Due: Equatable {
        case scheduled(Date)
        case passed
        case missing
    }

    let next: UpcomingBillReminder?
    let due: Due
    let overdueRemindersOff: Bool

    private static func dueTime(_ snapshot: BillReminderSnapshot, calendar: Calendar) -> Date? {
        calendar.date(
            bySettingHour: snapshot.reminderHour, minute: snapshot.reminderMinute, second: 0, of: snapshot.dueDate
        )
    }

    static func timelineDates(
        snapshot: BillReminderSnapshot, upcoming: [UpcomingBillReminder], calendar: Calendar = .current
    ) -> [Date] {
        var dates: Set<Date> = [.distantPast]
        if let due = dueTime(snapshot, calendar: calendar) { dates.insert(due) }
        for reminder in upcoming where reminder.billID == snapshot.billID {
            dates.insert(reminder.fireDate)
        }
        return dates.sorted()
    }

    init(
        snapshot: BillReminderSnapshot,
        upcoming: [UpcomingBillReminder],
        overdueFrequency: OverdueReminderFrequency,
        now: Date = Date(),
        calendar: Calendar = .current
    ) {
        let pending = upcoming.filter { $0.billID == snapshot.billID && $0.fireDate > now }
        next = pending.first
        let expected = Self.dueTime(snapshot, calendar: calendar)
        if let expected, expected <= now,
           let retained = pending.first(where: {
               $0.kind == .dueToday && calendar.isDate($0.fireDate, inSameDayAs: expected)
           }) {
            due = .scheduled(retained.fireDate)
            overdueRemindersOff = false
            return
        }
        overdueRemindersOff = overdueFrequency.expectsNoReminder(
            dueDate: snapshot.dueDate, reminderHour: snapshot.reminderHour,
            reminderMinute: snapshot.reminderMinute, now: now, calendar: calendar
        )
        guard let expected else {
            due = .missing
            return
        }
        if expected <= now {
            due = .passed
        } else if pending.contains(where: { $0.coversDueDay(of: snapshot, calendar: calendar) }) {
            due = .scheduled(expected)
        } else {
            due = .missing
        }
    }
}

/// 计划详情与单期详情均读取系统待发请求，区分规则设置与实际安排。
struct OccurrenceReminderRow: View {
    @Environment(\.scenePhase) private var scenePhase
    let bill: Bill
    @ObservedObject var notificationScheduler: NotificationScheduler
    let isUpdating: Bool

    private struct LoadedReminders {
        let key: String
        let snapshot: BillReminderSnapshot
        let upcoming: [UpcomingBillReminder]
        let frequency: OverdueReminderFrequency
        let offText: String?
    }

    @State private var loaded: LoadedReminders?

    var body: some View {
        let key = refreshKey
        NavigationLink {
            ReminderSettingsPage(notificationScheduler: notificationScheduler)
        } label: {
            HStack(alignment: .top, spacing: 10) {
                AppIcon("bell", size: 18).foregroundStyle(AppStyle.secondary)
                VStack(alignment: .leading, spacing: 5) {
                    if let loaded, loaded.key == key {
                        if let offText = loaded.offText {
                            Text(offText).foregroundStyle(AppStatusColor.overdue)
                            Text("查看通知设置").foregroundStyle(AppStyle.secondary)
                        } else {
                            let dates = OccurrenceReminderStatus.timelineDates(snapshot: loaded.snapshot, upcoming: loaded.upcoming)
                            TimelineView(.explicit(dates)) { _ in
                                VStack(alignment: .leading, spacing: 5) {
                                    reminderText(OccurrenceReminderStatus(
                                        snapshot: loaded.snapshot, upcoming: loaded.upcoming, overdueFrequency: loaded.frequency
                                    ))
                                }
                            }
                        }
                    } else {
                        Text("正在查询提醒…").foregroundStyle(AppStyle.secondary)
                    }
                }
                .font(.subheadline)
            }
            .padding(.vertical, 3)
        }
        .accessibilityIdentifier("bill.occurrence.nextReminder")
        .task(id: key) {
            loaded = nil
            guard scenePhase == .active, !isUpdating, !bill.isDeleted, bill.isOpen else { return }
            let snapshot = BillReminderSnapshot(bill: bill)
            let status = await notificationScheduler.authorizationStatus()
            let offText: String? = switch status {
            case .denied: "通知已关闭，本期无法提醒"
            case .notDetermined: "通知权限未开启"
            default: await notificationScheduler.alertSetting() == .disabled ? "通知横幅已关闭" : nil
            }
            let upcoming = await notificationScheduler.upcomingBillReminders(limit: 200)
            guard !Task.isCancelled else { return }
            loaded = LoadedReminders(
                key: key, snapshot: snapshot, upcoming: upcoming.filter { $0.billID == snapshot.billID },
                frequency: notificationScheduler.currentPreferences().overdueFrequency, offText: offText
            )
        }
        .onDisappear { loaded = nil }
    }

    private var refreshKey: String {
        "\(bill.id)|\(bill.updatedAt.timeIntervalSince1970)|\(bill.dueDate.timeIntervalSince1970)|\(bill.paidAmount)|\(bill.plan?.reminderHour ?? 9)|\(bill.plan?.reminderMinute ?? 0)|\(notificationScheduler.queueRevision)|\(isUpdating)|\(scenePhase)"
    }

    @ViewBuilder
    private func reminderText(_ status: OccurrenceReminderStatus) -> some View {
        let warning = isFarFutureOccurrence ? AppStyle.secondary : AppStatusColor.soon
        if let next = status.next {
            Text("下次提醒  \(ReminderSettingsView.timeText(next.fireDate))")
                .foregroundStyle(AppStyle.ink)
            switch status.due {
            case .scheduled(let date):
                if next.fireDate == date && (next.kind == .dueToday || next.kind == .snoozed) {
                    Text("到期当天提醒已安排").foregroundStyle(AppStyle.secondary)
                } else {
                    Text("\(next.kind.title) · 到期当天 \(hourMinute(date)) 另有提醒")
                        .foregroundStyle(AppStyle.secondary)
                }
            case .passed:
                Text(next.kind.title).foregroundStyle(AppStyle.secondary)
            case .missing:
                Text(isFarFutureOccurrence ? next.kind.title : "\(next.kind.title) · 到期当天的提醒暂未安排").foregroundStyle(warning)
            }
        } else if status.overdueRemindersOff {
            Text("到期提醒时间已过，逾期提醒已关闭").foregroundStyle(AppStyle.secondary)
        } else if status.due == .passed {
            Text("到期提醒时间已过，暂无后续提醒").foregroundStyle(warning)
        } else {
            Text(isFarFutureOccurrence ? "应用将在临近到期时安排提醒" : "本期提醒尚未安排").foregroundStyle(warning)
        }
    }

    private func hourMinute(_ date: Date) -> String {
        let calendar = Calendar.current
        return String(format: "%02d:%02d", calendar.component(.hour, from: date), calendar.component(.minute, from: date))
    }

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

}

private struct BillPlanDetailPage: View {
    let plan: BillPlan
    let notificationScheduler: NotificationScheduler

    var body: some View {
        BillPlanDetailView(plan: plan, notificationScheduler: notificationScheduler)
    }
}

struct ReminderSettingsPage: View {
    let notificationScheduler: NotificationScheduler

    var body: some View {
        ReminderSettingsView(notificationScheduler: notificationScheduler)
    }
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
    private let targetPaymentID: UUID?

    @State private var showsRepayment = false
    @State private var showsEditBill = false
    @State private var showsLegacyEdit = false
    @State private var showsFillAmount = false
    @State private var showsSkipConfirm = false
    @State private var showsDeleteConfirm = false
    @State private var editPayment: PaymentRecord?
    @State private var voidPayment: PaymentRecord?
    @State private var message: String?
    @State private var isUpdating = false
    @State private var toast: UndoToastItem?

    init(
        bill: Bill,
        notificationScheduler: NotificationScheduler,
        showsPlanLink: Bool = true,
        targetPaymentID: UUID? = nil
    ) {
        self.bill = bill
        self.notificationScheduler = notificationScheduler
        self.showsPlanLink = showsPlanLink
        self.targetPaymentID = targetPaymentID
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
        bill.payments.filter { $0.id != targetPaymentID }.sorted { $0.createdAt > $1.createdAt }
    }

    /// 旧的单独账单，或整笔账单只有这一期，才能在这里删；多期的只能到账单详情删。
    private var canDelete: Bool {
        bill.plan.map { $0.bills.count == 1 } ?? true
    }

    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let _ = scenePhase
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

    static func dueLine(for bill: Bill, now: Date = Date(), calendar: Calendar = .current) -> String {
        let formatted = AppFormat.dueDate(bill.dueDate, now: now, calendar: calendar)
        let date = (bill.isReminderItem ? "到期日 " : "还款日 ") + formatted
        guard bill.isOpen else { return date }
        let days = calendar.dateComponents(
            [.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: bill.dueDate)
        ).day ?? 0
        if days < 0, bill.amountPending, !bill.isReminderItem { return "已过到期日 · " + formatted }
        let relative = days > 0 ? "距到期 \(days) 天" : days == 0 ? "今日到期" : "已逾期 \(-days) 天"
        return date + " · " + relative
    }

    private var headline: String {
        if bill.isSkipped { return "本期已跳过" }
        if bill.isReminderItem { return bill.completedAt == nil ? "待办理" : "已办理" }
        if bill.amountPending { return "本期金额待填" }
        if remaining > 0 { return "剩余应还 " + AppFormat.currency(remaining) }
        return "已还清 " + AppFormat.currency(bill.amount)
    }

    private var summaryCard: some View {
        let overdue = bill.isOverdue()
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                BillCategoryIcon(category: bill.category, size: 42)
                VStack(alignment: .leading, spacing: 6) {
                    if let suffix = bill.homeCardSuffix {
                        Text(suffix)
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(AppStyle.secondary)
                    }
                    Text(headline)
                        .font(.title2.bold().monospacedDigit())
                        .foregroundStyle(AppStyle.ink)
                    Text(Self.dueLine(for: bill))
                        .font(.subheadline)
                        .foregroundStyle(overdue ? AppStatusColor.overdue : AppStyle.secondary)
                }
            }
            if !bill.isReminderItem, !bill.amountPending, bill.paidAmount > 0, remaining > 0 {
                ProgressView(value: NSDecimalNumber(decimal: bill.paidAmount / bill.amount).doubleValue)
                    .tint(AppStyle.accent)
                    .accessibilityLabel("还款进度")
                ViewThatFits(in: .horizontal) {
                    HStack { amountBreakdown }
                    VStack(alignment: .leading, spacing: 6) { amountBreakdown }
                }
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(AppStyle.secondary)
            } else if let completed = bill.completedAt, bill.isReminderItem {
                Text("办理日期  " + AppFormat.dueDate(completed))
                    .font(.subheadline).foregroundStyle(AppStyle.secondary)
            } else if !bill.isOpen, !bill.isSkipped,
                      let paidAt = bill.payments.filter({ !$0.isVoided }).compactMap(\.paidAt).max() {
                Text("结清日期  " + AppFormat.dueDate(paidAt))
                    .font(.subheadline).foregroundStyle(AppStyle.secondary)
            }
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("bill.occurrence.summary")
    }

    @ViewBuilder
    private var amountBreakdown: some View {
        Text("本期应还 " + AppFormat.currency(bill.amount))
        Text("累计已还 " + AppFormat.currency(bill.paidAmount))
    }

    private var primaryTitle: String {
        if bill.isReminderItem { return "标记为已办理" }
        if bill.amountPending { return "填写本期金额" }
        return "记录全额还款 " + AppFormat.currency(remaining)
    }

    private func primaryAction() {
        if bill.isReminderItem {
            run { try await $0.markDone(bill) }
        } else if bill.amountPending {
            showsFillAmount = true
        } else {
            run { try await $0.markFullyPaid(bill) }
        }
    }

    /// 操作区保留系统列表边距，避免圆角裁切按钮。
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
                        run {
                            try await $0.undo(.completion(billID: bill.id, at: completedAt.timeIntervalSince1970))
                        }
                    } label: {
                        Text("撤销办理")
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(isUpdating)
                    .accessibilityIdentifier("bill.occurrence.undoDone")
                }
                // 窄屏和辅助字号下改为纵向排列。
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { secondaryButtons }
                    VStack(spacing: 10) { secondaryButtons }
                }
                if bill.plan != nil, bill.isOpen {
                    Button { showsSkipConfirm = true } label: {
                        Text("跳过本期").frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .disabled(isUpdating || bill.paidAmount > 0)
                    .accessibilityIdentifier("bill.occurrence.skip")
                }
                if bill.plan != nil, bill.isOpen, bill.paidAmount > 0 {
                    Text("本期已有还款记录，无法跳过。")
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
        secondaryButton(bill.isReminderItem ? "修改本期事项" : "修改本期账单", id: "bill.occurrence.edit") {
            showsEditBill = true
        }
    }

    private func secondaryButton(_ title: String, id: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(SecondaryButtonStyle())
            .disabled(isUpdating)
            .accessibilityIdentifier(id)
    }

    private var occurrenceContent: some View {
        List {
            Section {
                summaryCard
                if let minimum = bill.minimumPayment, !bill.isReminderItem {
                    LabeledContent("最低还款额", value: AppFormat.currency(minimum))
                        .accessibilityIdentifier("bill.occurrence.minimum")
                }
                if bill.isOpen {
                    OccurrenceReminderRow(
                        bill: bill,
                        notificationScheduler: notificationScheduler,
                        isUpdating: isUpdating || showsRepayment || showsEditBill || showsFillAmount || showsLegacyEdit || editPayment != nil
                    )
                }
                if let targetPaymentID, let payment = bill.payments.first(where: { $0.id == targetPaymentID }) {
                    paymentRow(payment)
                }
                actionRow
            } footer: {
                if let minimum = bill.minimumPayment, bill.paidAmount >= minimum, remaining > 0 {
                    Text("已达到最低还款额，剩余应还金额可能按银行规定计息。")
                }
            }

            if showsPlanLink, let plan = bill.plan {
                Section {
                    NavigationLink {
                        BillPlanDetailPage(plan: plan, notificationScheduler: notificationScheduler)
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("各期记录与账单设置").foregroundStyle(AppStyle.ink)
                                if !canDelete {
                                    Text("修改或删除账单（共 \(plan.bills.count) 期）")
                                        .font(.subheadline)
                                        .foregroundStyle(AppStyle.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        } icon: { AppIcon("layers", size: 20) }
                    }
                    .accessibilityIdentifier("bill.occurrence.managePlan")
                }
            }

            if bill.plan == nil, !bill.isSkipped {
                Section {
                    Button {
                        showsLegacyEdit = true
                    } label: {
                        Label { Text("修改关联卡片和账单月份") } icon: { AppIcon("credit-card", size: 20) }
                    }
                    .accessibilityIdentifier("bill.occurrence.editLegacy")
                }
            }

            if canDelete {
                Section {
                    Button(role: .destructive) {
                        showsDeleteConfirm = true
                    } label: {
                        Label { Text("删除账单") } icon: { AppIcon("trash-2", size: 20).foregroundStyle(.red) }
                    }
                    .disabled(isUpdating)
                    .accessibilityIdentifier("bill.occurrence.delete")
                }
            }
            if !sortedPayments.isEmpty {
                Section(targetPaymentID == nil ? "还款记录" : "其他还款记录") {
                    ForEach(sortedPayments, content: paymentRow)
                }
            }
        }
        .appListStyle()
        .navigationTitle(bill.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showsRepayment) {
            NavigationStack {
                RepaymentSheet(bill: bill, notificationScheduler: notificationScheduler, startsWithPartial: true)
            }
        }
        .sheet(isPresented: $showsFillAmount) {
            PendingAmountFillSheet(bill: bill, notificationScheduler: notificationScheduler) { amount, minimum in
                run { try await $0.fillAmountAndMarkPaid(bill, amount: amount, minimumPayment: minimum) }
            }
        }
        .undoToast($toast, isBusy: isUpdating) { token in
            run { try await $0.undo(token) }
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
        .alert(
            "撤销还款？",
            isPresented: Binding(
                get: { voidPayment != nil },
                set: { if !$0 { voidPayment = nil } }
            ),
            presenting: voidPayment
        ) { payment in
            Button("撤销还款", role: .destructive) { void(payment) }
            Button("取消", role: .cancel) {}
        } message: { payment in
            Text("撤销后，本期已还金额将减少 \(AppFormat.currency(payment.amount))，剩余应还金额将相应增加。原记录将标记为已撤销。")
        }
        .alert("跳过本期？", isPresented: $showsSkipConfirm) {
            Button("跳过本期", role: .destructive) { setSkipped(true) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("跳过后本期不再提醒，可在本期详情中恢复。")
        }
        .alert("删除账单？", isPresented: $showsDeleteConfirm) {
            Button("删除", role: .destructive) { deleteBill() }
            Button("取消", role: .cancel) {}
        } message: {
            Text(bill.plan == nil
                 ? "「\(bill.homeName)」（\(AppFormat.dueDate(bill.dueDate))到期）及相关还款记录将永久删除，相关提醒将取消。此操作无法撤销。"
                 : "「\(bill.homeName)」只有这一期，整笔账单及全部记录将永久删除，相关提醒将取消。此操作无法撤销。")
        }
        .alert(
            "提示",
            isPresented: Binding(
                get: { message != nil },
                set: { if !$0 { message = nil } }
            )
        ) {
            Button("确定", role: .cancel) {}
        } message: {
            Text(message ?? "")
        }
    }

    private func paymentRow(_ payment: PaymentRecord) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { editPayment = payment } label: {
                PaymentRecordRow(payment: payment)
            }
            .buttonStyle(.plain)
            .disabled(payment.isVoided)
            .accessibilityHint(payment.isVoided ? "" : "修改这笔记录")
            .accessibilityIdentifier("payment.row")
            if !payment.isVoided {
                HStack(spacing: 22) {
                    Button { editPayment = payment } label: {
                        Text("修改还款").frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("payment.edit")
                    Button(role: .destructive) { voidPayment = payment } label: {
                        Text("撤销还款").frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("payment.void")
                }
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.borderless)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .trailing)
            }
        }
        .disabled(isUpdating)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if !payment.isVoided {
                Button("撤销还款", role: .destructive) { voidPayment = payment }
                Button("修改还款") { editPayment = payment }
                    .accessibilityIdentifier("payment.swipeEdit")
                    .tint(AppStyle.buttonFill)
            }
        }
    }

    /// 一步操作（还清 / 已办 / 撤销）：成功给撤销条；保存后有问题就弹提示，并且不请求评分。
    private func run(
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
                if !outcome.recordChanged { Haptics.success() }
                toast = UndoToastItem(message: outcome.message, undo: outcome.undo, needsReview: outcome.recordChanged)
                let warning = quickActionWarning(outcome.report, scheduler: notificationScheduler)
                if let warning { message = warning }
                if outcome.isCurrentFullPayment, warning == nil, RatingPromptPolicy.recordFullyPaid() {
                    requestReview()
                }
            } catch {
                Haptics.failure()
                message = (error as? LocalizedError)?.errorDescription ?? "保存失败，请稍后重试。"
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
                let report: NotificationReconcileReport
                if skipped {
                    report = try await BillOccurrenceSkipping.skip(
                        bill,
                        modelContext: modelContext,
                        notificationScheduler: notificationScheduler
                    )
                } else {
                    report = try await BillOccurrenceSkipping.restore(
                        bill,
                        modelContext: modelContext,
                        notificationScheduler: notificationScheduler
                    )
                }
                let result = skipped ? "已跳过本期" : "已恢复本期"
                if notificationScheduler.shouldPresentCapacityWarning(for: report) {
                    message = "\(result)，但\(report.capacityDescription)"
                } else if !report.isSuccessful, !report.failedOnlyForAuthorization {
                    message = "\(result)，但提醒未能全部更新，请稍后重新打开应用。"
                } else {
                    toast = UndoToastItem(message: result, undo: nil)
                }
            } catch let error as BillOccurrenceSkipping.SkipError {
                message = error.localizedDescription
            } catch {
                message = "保存失败，请稍后重试。"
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
        guard !isUpdating else { return }
        isUpdating = true
        Task {
            defer { isUpdating = false }
            do {
                let result = try await PaymentRecordCoordinator(modelContext: modelContext)
                    .voidAndReconcile(payment, notificationScheduler: notificationScheduler)
                if result.postSaveReport.scheduleErrorMessage != nil {
                    message = "已撤销，但以后各期未能更新，请稍后重新打开应用。"
                } else if notificationScheduler.shouldPresentCapacityWarning(for: result.postSaveReport.notificationReport) {
                    message = "已撤销，但\(result.postSaveReport.notificationReport.capacityDescription)"
                } else if !result.postSaveReport.notificationReport.isSuccessful,
                          !result.postSaveReport.notificationReport.failedOnlyForAuthorization {
                    message = "已撤销，部分提醒更新失败。"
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
        let date = Text(payment.source == .migratedAggregate
            ? "历史累计还款"
            : (payment.paidAt.map { AppFormat.dueDate($0) } ?? "还款日期未记录"))
            .font(.subheadline.weight(.medium))
            .foregroundStyle(AppStyle.secondary)
        let amount = Text(AppFormat.currency(payment.amount))
            .font(.headline.monospacedDigit())
            .foregroundStyle(payment.isVoided ? AppStyle.secondary : AppStyle.ink)
            .strikethrough(payment.isVoided)
        VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    date
                    Spacer(minLength: 4)
                    amount
                }
                VStack(alignment: .leading, spacing: 6) {
                    date
                    amount
                }
            }
            if let note = payment.note, !note.isEmpty {
                Text(note).font(.subheadline).foregroundStyle(AppStyle.secondary)
            }
            if payment.isVoided {
                Text("已撤销").font(.subheadline.weight(.semibold)).foregroundStyle(AppStatusColor.overdue)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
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
                Section("实际还款金额") {
                    HStack(spacing: 8) {
                        Text("¥").foregroundStyle(AppStyle.secondary).accessibilityHidden(true)
                        TextField("请输入还款金额", text: $amountText)
                            .keyboardType(.decimalPad)
                            .accessibilityIdentifier("payment.edit.amount")
                    }
                    .font(.title2.weight(.semibold).monospacedDigit())
                    .padding(.vertical, 6)
                }
                Section {
                    if payment.source == .manual {
                        DatePicker(
                            "还款日期",
                            selection: $paidAt,
                            in: PaymentRecordCoordinator.earliestPaymentDay()...Calendar.current.startOfDay(for: Date()),
                            displayedComponents: .date
                        )
                        .accessibilityIdentifier("payment.edit.date")
                        if paidAt < PaymentRecordCoordinator.earliestPaymentDay() {
                            Text("原还款日期超出支持范围，请重新选择实际还款日期。")
                                .foregroundStyle(AppStatusColor.overdue)
                        }
                    } else {
                        LabeledContent("还款日期", value: "旧版未记录")
                    }
                    TextField("备注（选填）", text: $note, axis: .vertical)
                        .accessibilityIdentifier("payment.edit.note")
                }
                if let errorMessage {
                    Text(errorMessage).font(.subheadline).foregroundStyle(AppStatusColor.overdue)
                        .accessibilityIdentifier("payment.edit.error")
                }
            }
            .appListStyle()
            .navigationTitle("修改还款")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: save)
                        .disabled(isSaving)
                        .accessibilityLabel("保存还款修改")
                        .accessibilityIdentifier("payment.edit.save")
                }
            }
            .interactiveDismissDisabled(isSaving)
        }
    }

    private func save() {
        guard !isSaving else { return }
        errorMessage = nil
        guard let amount = PendingAmountFillSheet.parsedAmount(amountText), amount > 0,
              (BillInputRules.isAllowedNewAmount(amount) || amount == payment.amount) else {
            errorMessage = "请输入大于 0 的金额，最多保留两位小数"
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
                    errorMessage = "已保存，但以后各期未能更新，请稍后重新打开应用。"
                } else if notificationScheduler.shouldPresentCapacityWarning(for: result.postSaveReport.notificationReport) {
                    errorMessage = "已保存，但\(result.postSaveReport.notificationReport.capacityDescription)"
                } else if !result.postSaveReport.notificationReport.isSuccessful,
                          !result.postSaveReport.notificationReport.failedOnlyForAuthorization {
                    errorMessage = "已保存，部分提醒更新失败。"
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
