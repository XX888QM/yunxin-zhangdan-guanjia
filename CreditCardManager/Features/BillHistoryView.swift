import SwiftData
import SwiftUI

struct BillHistoryView: View {
    @Environment(AppNavigationModel.self) private var navigation
    @Query(sort: \Bill.dueDate, order: .reverse) private var bills: [Bill]
    let notificationScheduler: NotificationScheduler

    @State private var searchText = ""
    @State private var filter: BillHistoryFilter = .all
    @State private var categoryFilter: BillHistoryCategoryFilter = .all
    /// 给谁记：nil = 全部。
    @State private var ownerFilter: String?
    @Query(sort: \BillPlan.title) private var plans: [BillPlan]
    @State private var showsAddBill = false
    @State private var displayMode: BillHistoryDisplayMode = .list
    @State private var calendarMonth = Date()
    @State private var selectedBill: Bill?
    @State private var selectedDay: SelectedCalendarDay?
    @State private var routedRepaymentBill: Bill?
    @State private var routeMessage: String?

    private var filteredBills: [Bill] {
        let calendar = Calendar.current
        let now = Date()
        return bills.compactMap { bill -> (bill: Bill, priority: Int)? in
            let matchesSearch = searchText.isEmpty
                || bill.displayName.localizedCaseInsensitiveContains(searchText)
                || (bill.note?.localizedCaseInsensitiveContains(searchText) == true)
            let matchesOwner = ownerFilter == nil || bill.plan?.ownerName == ownerFilter
            guard matchesSearch && matchesOwner && filter.matches(bill) && categoryFilter.matches(bill) else {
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

    var body: some View {
        // 每次刷新只筛选排序一次；以前列表/月历每格都重新算全部账单，数据多了会卡。
        let visibleBills = filteredBills
        NavigationStack {
            List {
                Section {
                    Picker("账单状态", selection: $filter) {
                        ForEach(BillHistoryFilter.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("bills.filter")

                    Picker("账单分类", selection: $categoryFilter) {
                        ForEach(BillHistoryCategoryFilter.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("bills.categoryFilter")

                    if !owners.isEmpty {
                        Picker("给谁记", selection: $ownerFilter) {
                            Text("所有人").tag(String?.none)
                            ForEach(owners, id: \.self) { Text($0).tag(String?.some($0)) }
                        }
                        .pickerStyle(.menu)
                        .accessibilityIdentifier("bills.ownerFilter")
                    }

                    Picker("显示方式", selection: $displayMode) {
                        ForEach(BillHistoryDisplayMode.allCases) { mode in
                            Label(mode.title, systemImage: mode.symbol).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("bills.displayMode")
                }

                if visibleBills.isEmpty {
                    Section {
                        emptyState
                    }
                } else if displayMode == .calendar {
                    calendarSection(visibleBills)
                } else if displayMode == .plans {
                    plansSection(visibleBills)
                } else {
                    Section("共 \(visibleBills.count) 个账期") {
                        ForEach(visibleBills) { bill in
                            NavigationLink {
                                BillOccurrenceDetailView(
                                    bill: bill,
                                    notificationScheduler: notificationScheduler
                                )
                            } label: {
                                BillHistoryRow(bill: bill)
                            }
                            .accessibilityIdentifier("bills.row")
                        }
                    }
                }
            }
            .contentMargins(.bottom, 88, for: .scrollContent)
            .navigationTitle("账单")
            .searchable(text: $searchText, prompt: "搜索账单名称或备注")
            .navigationDestination(item: $selectedBill) { bill in
                BillOccurrenceDetailView(bill: bill, notificationScheduler: notificationScheduler)
            }
            .sheet(item: $selectedDay) { selection in
                NavigationStack {
                    // 每次按日期现算：从这里进详情删掉账单/计划后，列表不能再引用已删除的对象。
                    List(bills(on: selection.date)) { bill in
                        NavigationLink {
                            BillOccurrenceDetailView(
                                bill: bill,
                                notificationScheduler: notificationScheduler
                            )
                        } label: {
                            BillHistoryRow(bill: bill)
                        }
                        .accessibilityIdentifier("bills.calendar.day.row")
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
                ToolbarItemGroup(placement: .topBarTrailing) {
                    NavigationLink {
                        BillPlanListView(notificationScheduler: notificationScheduler)
                    } label: {
                        Image(systemName: "rectangle.stack")
                    }
                    .accessibilityLabel("账单计划")
                    .accessibilityIdentifier("bills.plans")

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

    private var emptyState: some View {
        let isTrulyEmpty = searchText.isEmpty && filter == .all && categoryFilter == .all
        return VStack(spacing: 12) {
            ContentUnavailableView(
                isTrulyEmpty ? "还没有账单" : "没有符合条件的账单",
                systemImage: "doc.text.magnifyingglass",
                description: Text(isTrulyEmpty
                    ? "添加账单后，可在这里查看全部历史账期"
                    : "换个关键词或筛选条件试试")
            )
            .accessibilityIdentifier("bills.empty")

            if !isTrulyEmpty {
                Button("显示全部账单") {
                    filter = .all
                    categoryFilter = .all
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

    private var owners: [String] {
        Array(Set(plans.compactMap(\.ownerName))).sorted()
    }

    /// 按账单（计划）汇总：每个计划一行，显示下一笔要处理的账期；点进去是计划详情。
    private func plansSection(_ visibleBills: [Bill]) -> some View {
        let byPlan = Dictionary(grouping: visibleBills.filter { $0.plan != nil }) { $0.plan!.id }
        let rows = plans.filter { byPlan[$0.id] != nil }
        let looseCount = visibleBills.filter { $0.plan == nil }.count
        return Section("共 \(rows.count) 个账单") {
            ForEach(rows) { plan in
                let bills = byPlan[plan.id] ?? []
                let next = bills.filter(\.isOpen).min { $0.dueDate < $1.dueDate }
                NavigationLink {
                    BillPlanDetailView(plan: plan, notificationScheduler: notificationScheduler)
                } label: {
                    HStack(spacing: 12) {
                        BillCategoryIcon(category: plan.category, size: 36)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(plan.title).font(.headline).lineLimit(1)
                            Text(planSubtitle(plan, next: next))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        Text(next.map(\.historyStatusTitle) ?? (plan.isActive ? "已结清" : "已停止"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(next == nil ? Color.secondary : Color.orange)
                    }
                }
                .accessibilityIdentifier("bills.plan.row")
            }
            if looseCount > 0 {
                Text("另有 \(looseCount) 笔单独账单，可在「全部」里查看")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func planSubtitle(_ plan: BillPlan, next: Bill?) -> String {
        var parts: [String] = []
        if let next {
            parts.append("下次 " + next.dueDate.formatted(.dateTime.month().day().locale(Locale(identifier: "zh-Hans-CN"))))
            if !next.isReminderItem, !next.amountPending {
                parts.append(historyCurrency(BillRules.remaining(amount: next.amount, paid: next.paidAmount)))
            }
        }
        if plan.category == .creditCard, let reference = plan.bankCardNumber, !reference.isEmpty {
            parts.append("尾号 " + SensitiveReferenceFormatter.lastFourDigits(from: reference))
        }
        if let owner = plan.ownerName { parts.append(owner) }
        return parts.isEmpty ? "暂无待处理" : parts.joined(separator: " · ")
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
                }
                Spacer()
                Text(calendarMonth.formatted(.dateTime.year().month().locale(Locale(identifier: "zh-Hans-CN"))))
                    .font(.headline)
                Spacer()
                Button { calendarMonth = Calendar.current.date(byAdding: .month, value: 1, to: calendarMonth) ?? calendarMonth } label: {
                    Image(systemName: "chevron.right")
                }
            }
            .accessibilityIdentifier("bills.calendar.month")
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7), spacing: 8) {
                ForEach(["日", "一", "二", "三", "四", "五", "六"], id: \.self) {
                    Text($0).font(.caption).foregroundStyle(.secondary)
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
                Circle().fill(dotColor).frame(width: 5, height: 5)
            }
            .frame(maxWidth: .infinity, minHeight: 34)
            .background(bills.isEmpty ? Color.clear : dotColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
            .overlay {
                if isToday {
                    RoundedRectangle(cornerRadius: 7).stroke(Color.accentColor, lineWidth: 1.5)
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(bills.isEmpty)
        .accessibilityLabel("\(date.formatted(.dateTime.month().day()))，\(bills.isEmpty ? "无账单" : "\(bills.count) 笔账单")")
        .accessibilityIdentifier(bills.isEmpty ? "bills.calendar.emptyDay" : "bills.calendar.day")
    }

    /// 有未还且已过期的账期 → 红；全部已还/跳过 → 灰；其余 → 蓝。
    private func calendarDotColor(_ bills: [Bill], on date: Date) -> Color {
        guard !bills.isEmpty else { return .clear }
        let open = bills.filter {
            $0.isOpen
        }
        if open.isEmpty { return .gray }
        if Calendar.current.startOfDay(for: date) < Calendar.current.startOfDay(for: Date()) { return .red }
        return .blue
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

private enum BillHistoryDisplayMode: String, CaseIterable, Identifiable {
    case list, plans, calendar
    var id: Self { self }
    var title: String {
        switch self {
        case .list: "全部"
        case .plans: "按账单"
        case .calendar: "月历"
        }
    }
    var symbol: String {
        switch self {
        case .list: "list.bullet"
        case .plans: "rectangle.stack"
        case .calendar: "calendar"
        }
    }
}

private enum BillHistoryFilter: String, CaseIterable, Identifiable {
    case all, unpaid, overdue, paid, skipped

    var id: Self { self }

    var title: String {
        return switch self {
        case .all: "全部"
        case .unpaid: "待处理"
        case .overdue: "已逾期"
        case .paid: "已还清"
        case .skipped: "已跳过"
        }
    }

    func matches(_ bill: Bill) -> Bool {
        // 到期事项没有金额：未办算待处理，已办算完成（用 isOpen 统一判断）。
        let overdue = bill.isOpen && (!bill.amountPending || bill.isReminderItem)
            && Calendar.current.startOfDay(for: bill.dueDate) < Calendar.current.startOfDay(for: Date())
        return switch self {
        case .all: true
        case .unpaid: bill.isOpen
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

private struct BillHistoryRow: View {
    let bill: Bill

    var body: some View {
        HStack(spacing: 12) {
            BillCategoryIcon(category: bill.category, size: 36)
            VStack(alignment: .leading, spacing: 4) {
                Text(bill.displayName).font(.headline)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                if !bill.isReminderItem {
                    Text(bill.amountPending ? "--" : historyCurrency(bill.amount))
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                Text(bill.historyStatusTitle)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(bill.historyStatusColor)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(bill.displayName)，\(bill.isReminderItem ? "到期事项" : bill.amountPending ? "金额待填" : "本期金额 \(historySpokenCurrency(bill.amount))")，\(bill.historyStatusTitle)，到期日 \(bill.dueDate.formatted(date: .numeric, time: .omitted))")
    }

    /// 同名账单靠「几月账单 · 尾号 · 给谁记」区分。
    private var subtitle: String {
        var parts = [bill.dueDate.formatted(.dateTime.year().month().day().locale(Locale(identifier: "zh-Hans-CN")))]
        if bill.category == .creditCard, let reference = bill.plan?.bankCardNumber, !reference.isEmpty {
            parts.append("尾号 " + SensitiveReferenceFormatter.lastFourDigits(from: reference))
        }
        if let owner = bill.plan?.ownerName { parts.append(owner) }
        return parts.joined(separator: " · ")
    }
}

struct BillOccurrenceDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query private var storedBills: [Bill]
    let bill: Bill
    let notificationScheduler: NotificationScheduler
    private let billID: UUID

    @State private var showsRepayment = false
    @State private var showsEditBill = false
    @State private var showsLegacyEdit = false
    @State private var editPayment: PaymentRecord?
    @State private var voidPayment: PaymentRecord?
    @State private var message: String?
    @State private var isUpdating = false
    @State private var toast: UndoToastItem?
    @State private var showsQuickPayAmount = false
    @Environment(\.requestReview) private var requestReview

    init(bill: Bill, notificationScheduler: NotificationScheduler) {
        self.bill = bill
        self.notificationScheduler = notificationScheduler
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

    private var quickActions: BillQuickActions {
        BillQuickActions(modelContext: modelContext, notificationScheduler: notificationScheduler)
    }

    /// 宽限期内：已过还款日但还没过银行给的容时天数。
    private var graceUntil: Date? {
        guard let days = bill.plan?.graceDays, days > 0, !bill.amountPending, remaining > 0 else { return nil }
        let calendar = Calendar.current
        guard let end = calendar.date(byAdding: .day, value: days, to: calendar.startOfDay(for: bill.dueDate)),
              calendar.startOfDay(for: Date()) > calendar.startOfDay(for: bill.dueDate),
              calendar.startOfDay(for: Date()) <= end else { return nil }
        return end
    }

    @ViewBuilder
    private var primaryActionSection: some View {
        if !bill.isSkipped && bill.isOpen {
            Section {
                Button {
                    if bill.isReminderItem {
                        run { try await quickActions.markDone(bill) }
                    } else if bill.amountPending {
                        showsQuickPayAmount = true
                    } else {
                        run { try await quickActions.markFullyPaid(bill) }
                    }
                } label: {
                    Text(bill.isReminderItem ? "已办"
                         : bill.amountPending ? "我已还款" : "我已还清 \(historyCurrency(remaining))")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isUpdating)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
                .accessibilityIdentifier("bill.occurrence.quickPay")
            }
        } else if bill.isReminderItem, let completedAt = bill.completedAt {
            Section {
                Button("撤销「已办」") {
                    run { try await quickActions.undo(.completion(billID: bill.id, at: completedAt.timeIntervalSince1970)) }
                }
                    .accessibilityIdentifier("bill.occurrence.undoDone")
            }
        }
    }

    private func run(_ operation: @escaping () async throws -> BillQuickActions.Outcome) {
        guard !isUpdating else { return }
        isUpdating = true
        Task {
            defer { isUpdating = false }
            do {
                let outcome = try await operation()
                Haptics.success()
                toast = UndoToastItem(message: outcome.message, undo: outcome.undo)
                if outcome.undo != nil, !bill.isReminderItem, RatingPromptPolicy.recordFullyPaid() {
                    requestReview()
                }
            } catch {
                Haptics.failure()
                message = (error as? LocalizedError)?.errorDescription ?? "操作失败，请稍后重试。"
            }
        }
    }

    private var occurrenceContent: some View {
        List {
            primaryActionSection
            Section {
                LabeledContent("状态", value: bill.historyStatusTitle)
                if let graceUntil {
                    LabeledContent("宽限期至", value: graceUntil.formatted(.dateTime.month().day().locale(Locale(identifier: "zh-Hans-CN"))))
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier("bill.occurrence.grace")
                }
                if !bill.isReminderItem {
                    LabeledContent("本期金额", value: bill.amountPending ? "金额待填" : historyCurrency(bill.amount))
                    if let minimum = bill.minimumPayment {
                        LabeledContent("最低还款", value: historyCurrency(minimum))
                            .accessibilityIdentifier("bill.occurrence.minimum")
                    }
                    LabeledContent("已还", value: historyCurrency(bill.paidAmount))
                    LabeledContent("待还", value: bill.amountPending ? "--" : historyCurrency(remaining))
                }
                LabeledContent("到期日", value: bill.dueDate.formatted(.dateTime.year().month().day().locale(Locale(identifier: "zh-Hans-CN"))))
                if let owner = bill.plan?.ownerName {
                    LabeledContent("给谁记", value: owner)
                }
            } header: {
                Text("本期概览")
            } footer: {
                if let minimum = bill.minimumPayment, bill.paidAmount >= minimum, remaining > 0 {
                    Text("已还够最低还款，未还部分可能按银行规则计息。")
                }
            }

            Section("本期操作") {
                if !bill.isSkipped {
                    Button {
                        showsEditBill = true
                    } label: {
                        Label("修改本期金额和日期", systemImage: "pencil")
                    }
                    .accessibilityIdentifier("bill.occurrence.edit")

                    if bill.plan == nil {
                        Button {
                            showsLegacyEdit = true
                        } label: {
                            Label("修改关联卡片和账单月份", systemImage: "creditcard")
                        }
                        .accessibilityIdentifier("bill.occurrence.editLegacy")
                    }

                    if !bill.amountPending, remaining > 0 {
                        Button {
                            showsRepayment = true
                        } label: {
                            Label("记一笔部分还款", systemImage: "yensign.circle")
                        }
                        .accessibilityIdentifier("bill.occurrence.repay")
                    }
                }

                if bill.plan != nil {
                    Button(role: bill.isSkipped ? nil : .destructive) {
                        updateSkippedState()
                    } label: {
                        Label(
                            bill.isSkipped ? "恢复本期" : "跳过本期",
                            systemImage: bill.isSkipped ? "arrow.uturn.backward.circle" : "forward.end.circle"
                        )
                    }
                    .disabled(isUpdating || (!bill.isSkipped && bill.paidAmount > 0))
                    .accessibilityIdentifier(bill.isSkipped ? "bill.occurrence.restore" : "bill.occurrence.skip")
                }
            }

            if let plan = bill.plan {
                Section("账单计划") {
                    NavigationLink {
                        BillPlanDetailView(plan: plan, notificationScheduler: notificationScheduler)
                    } label: {
                        Label("管理计划", systemImage: "rectangle.stack")
                    }
                    .accessibilityIdentifier("bill.occurrence.managePlan")
                }
            }

            if bill.plan != nil, !bill.isSkipped, bill.paidAmount > 0 {
                Section {
                    Text("本期已有还款记录，如需跳过，请先撤销本期还款。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            Section("还款流水") {
                if sortedPayments.isEmpty {
                    Text("暂无还款记录")
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("payment.empty")
                } else {
                    ForEach(sortedPayments) { payment in
                        PaymentRecordRow(payment: payment)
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
                                        Label("编辑", systemImage: "pencil")
                                    }
                                    .tint(.blue)
                                }
                            }
                            .accessibilityIdentifier("payment.row")
                    }
                }
            }
        }
        .navigationTitle(bill.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showsRepayment) {
            NavigationStack {
                RepaymentSheet(bill: bill, notificationScheduler: notificationScheduler)
            }
        }
        .sheet(isPresented: $showsQuickPayAmount) {
            QuickPayAmountSheet(billName: bill.displayName) { amount in
                showsQuickPayAmount = false
                run { try await quickActions.fillAmountAndMarkPaid(bill, amount: amount) }
            }
        }
        .undoToast($toast) { token in
            run { try await quickActions.undo(token) }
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
            "撤销还款",
            isPresented: Binding(
                get: { voidPayment != nil },
                set: { if !$0 { voidPayment = nil } }
            ),
            presenting: voidPayment
        ) { payment in
            Button("确认撤销", role: .destructive) { void(payment) }
            Button("取消", role: .cancel) {}
        } message: { payment in
            Text("将撤销这笔 \(historyCurrency(payment.amount)) 还款，账单待还金额会同步恢复。")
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

    private func updateSkippedState() {
        isUpdating = true
        Task {
            defer { isUpdating = false }
            do {
                if bill.isSkipped {
                    try await BillOccurrenceSkipping.restore(
                        bill,
                        modelContext: modelContext,
                        notificationScheduler: notificationScheduler
                    )
                    message = "本期已恢复。"
                } else {
                    try await BillOccurrenceSkipping.skip(
                        bill,
                        modelContext: modelContext,
                        notificationScheduler: notificationScheduler
                    )
                    message = "本期已跳过，不会再提醒。"
                }
            } catch {
                message = "操作失败，请稍后重试。"
            }
        }
    }


    private func void(_ payment: PaymentRecord) {
        Task {
            do {
                let result = try await PaymentRecordCoordinator(modelContext: modelContext)
                    .voidAndReconcile(payment, notificationScheduler: notificationScheduler)
                if result.postSaveReport.scheduleErrorMessage != nil {
                    message = "还款已撤销，但账期更新失败，重开 App 会自动补上。"
                } else if notificationScheduler.shouldPresentCapacityWarning(for: result.postSaveReport.notificationReport) {
                    message = "还款已撤销，但\(result.postSaveReport.notificationReport.capacityDescription)"
                } else if !result.postSaveReport.notificationReport.isSuccessful {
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
                    : (payment.paidAt?.formatted(.dateTime.year().month().day().locale(Locale(identifier: "zh-Hans-CN"))) ?? "还款"))
                    .font(.subheadline.weight(.medium))
                if let note = payment.note, !note.isEmpty {
                    Text(note).font(.caption).foregroundStyle(.secondary)
                }
                if payment.isVoided {
                    Text("已撤销").font(.caption.weight(.semibold)).foregroundStyle(.red)
                }
            }
            Spacer()
            Text(historyCurrency(payment.amount))
                .foregroundStyle(payment.isVoided ? .secondary : .primary)
                .strikethrough(payment.isVoided)
        }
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
                Section("还款信息") {
                    TextField("还款金额", text: $amountText)
                        .keyboardType(.decimalPad)
                        .accessibilityIdentifier("payment.edit.amount")
                    if payment.source == .manual {
                        DatePicker(
                            "还款日期",
                            selection: $paidAt,
                            in: ...Calendar.current.startOfDay(for: Date()),
                            displayedComponents: .date
                        )
                        .accessibilityIdentifier("payment.edit.date")
                    } else {
                        LabeledContent("还款日期", value: "旧版未记录")
                    }
                    TextField("备注（可选）", text: $note, axis: .vertical)
                        .accessibilityIdentifier("payment.edit.note")
                }
                if let errorMessage {
                    Text(errorMessage).font(.footnote).foregroundStyle(.red)
                        .accessibilityIdentifier("payment.edit.error")
                }
            }
            .navigationTitle("编辑还款")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }.disabled(isSaving)
                        .accessibilityIdentifier("payment.edit.save")
                }
            }
            .interactiveDismissDisabled(isSaving)
        }
    }

    private func save() {
        errorMessage = nil
        guard let amount = BillInputRules.decimal(from: amountText), amount > 0,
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
                    errorMessage = "还款已保存，但账期更新失败，重开 App 会自动补上。"
                } else if notificationScheduler.shouldPresentCapacityWarning(for: result.postSaveReport.notificationReport) {
                    errorMessage = "还款已保存，但\(result.postSaveReport.notificationReport.capacityDescription)"
                } else if !result.postSaveReport.notificationReport.isSuccessful {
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

extension Bill {
    var historyStatusTitle: String {
        if isSkipped { return "已跳过" }
        if isReminderItem {
            if completedAt != nil { return "已办" }
            return Calendar.current.startOfDay(for: dueDate) < Calendar.current.startOfDay(for: Date()) ? "已过期" : "待办"
        }
        return switch BillRules.status(
            amount: amount,
            paid: paidAmount,
            dueDate: dueDate,
            now: Date(),
            calendar: .current,
            amountPending: amountPending
        ) {
        case .pendingAmount: "金额待填"
        case .unpaid: "待还"
        case .partial: "部分已还"
        case .paid: "已还清"
        case .overdue: "已逾期"
        }
    }

    var historyStatusColor: Color {
        if isSkipped { return .secondary }
        return switch BillRules.status(
            amount: amount,
            paid: paidAmount,
            dueDate: dueDate,
            now: Date(),
            calendar: .current,
            amountPending: amountPending
        ) {
        case .pendingAmount, .partial: .orange
        case .paid: .green
        case .overdue: .red
        case .unpaid: .blue
        }
    }
}

private func historyCurrency(_ amount: Decimal) -> String {
    amount.formatted(
        .currency(code: "CNY")
            .precision(.fractionLength(0...BillInputRules.displayFractionDigits(for: amount)) )
            .locale(Locale(identifier: "zh_CN"))
    )
}

private func historySpokenCurrency(_ amount: Decimal) -> String {
    "人民币 \(amount.formatted(.number.precision(.fractionLength(0...BillInputRules.displayFractionDigits(for: amount))))) 元"
}

/// 金额还没填时一步记「已还」：只问一句这期还了多少，同时写入本期金额和一笔全额还款。
struct QuickPayAmountSheet: View {
    @Environment(\.dismiss) private var dismiss
    let billName: String
    let onSave: (Decimal) -> Void
    @State private var amountText = ""
    @State private var errorMessage: String?
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("这期还了多少？", text: $amountText)
                        .keyboardType(.decimalPad)
                        .focused($focused)
                        .accessibilityIdentifier("quickPay.amount")
                } header: {
                    Text(billName)
                } footer: {
                    Text(errorMessage ?? "会同时记下本期金额和一笔全额还款，之后可以撤销。")
                        .foregroundStyle(errorMessage == nil ? Color.secondary : Color.red)
                }
            }
            .navigationTitle("我已还款")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        guard let amount = BillInputRules.decimal(from: amountText), amount > 0,
                              BillInputRules.isAllowedNewAmount(amount) else {
                            errorMessage = "请输入大于 0 的金额，最多保留两位小数"
                            return
                        }
                        onSave(amount)
                    }
                    .accessibilityIdentifier("quickPay.save")
                }
            }
        }
        .onAppear { focused = true }
        .presentationDetents([.medium])
    }
}
