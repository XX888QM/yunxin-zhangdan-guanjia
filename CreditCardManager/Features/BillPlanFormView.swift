import SwiftData
import SwiftUI

// MARK: - 添加账单流程（选类型 → 账单表单）

struct AddBillFlowView: View {
    @Environment(\.dismiss) private var dismiss
    let notificationScheduler: NotificationScheduler
    var onFinish: () -> Void

    @State private var destination: BillEntry?
    @ScaledMetric(relativeTo: .body) private var commonWidth: CGFloat = 102
    @ScaledMetric(relativeTo: .body) private var moreWidth: CGFloat = 136
    @ScaledMetric(relativeTo: .body) private var iconSize: CGFloat = 44

    var body: some View {
        grid
        .navigationTitle("添加账单")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("取消") { dismiss() }
                    .accessibilityIdentifier("bill.add.cancel")
            }
        }
        .navigationDestination(item: $destination) { entry in
            BillPlanFormView(
                kind: entry.kind,
                category: entry.category,
                notificationScheduler: notificationScheduler,
                onFinish: onFinish
            )
        }
    }

    private var grid: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                sectionTitle("常用")
                LazyVGrid(columns: [GridItem(.adaptive(minimum: commonWidth), spacing: 10)], spacing: 10) {
                    ForEach(Self.commonEntries) { entry in
                        entryButton(entry) {
                            VStack(spacing: 10) {
                                BillCategoryIcon(category: entry.category, size: min(iconSize, 54))
                                Text(entry.title)
                                    .font(.headline)
                            }
                            .frame(maxWidth: .infinity)
                            .appPanel(14)
                        }
                    }
                }
                sectionTitle("更多类型")
                    .padding(.top, 12)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: moreWidth), spacing: 10)], spacing: 10) {
                    ForEach(Self.moreEntries) { entry in
                        entryButton(entry) {
                            HStack(spacing: 10) {
                                BillCategoryIcon(category: entry.category, size: min(iconSize, 36))
                                Text(entry.title)
                                    .font(.body.weight(.medium))
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .appPanel(12)
                        }
                    }
                }
            }
            .padding(16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(AppStyle.canvas)
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.title3.bold())
            .foregroundStyle(AppStyle.ink)
            .accessibilityAddTraits(.isHeader)
    }

    private func entryButton<Content: View>(_ entry: BillEntry, @ViewBuilder label: () -> Content) -> some View {
        Button {
            destination = entry
        } label: {
            label()
                .foregroundStyle(AppStyle.ink)
                .contentShape(RoundedRectangle(cornerRadius: AppStyle.radius))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(entry.title)
        .accessibilityIdentifier("bill.category.\(entry.category.rawValue)")
    }

    private static let commonEntries: [BillEntry] = [
        BillEntry(title: "信用卡", kind: .creditCard, category: .creditCard),
        BillEntry(title: "房贷", kind: .life, category: .mortgage),
        BillEntry(title: "车贷", kind: .life, category: .carLoan),
        BillEntry(title: "房租", kind: .life, category: .rent),
        BillEntry(title: "手机话费", kind: .life, category: .phone),
        BillEntry(title: "到期事项", kind: .life, category: .reminder)
    ]

    private static let moreEntries: [BillEntry] = [
        BillEntry(title: "宽带费", kind: .life, category: .broadband),
        BillEntry(title: "物业费", kind: .life, category: .property),
        BillEntry(title: "保险费", kind: .life, category: .insurance),
        BillEntry(title: "水电燃气", kind: .life, category: .utilities),
        BillEntry(title: "先享后付", kind: .life, category: .buyNowPayLater),
        BillEntry(title: "社保医保", kind: .life, category: .socialInsurance),
        BillEntry(title: "学费", kind: .life, category: .tuition),
        BillEntry(title: "自定义", kind: .life, category: .custom)
    ]
}

struct BillEntry: Identifiable, Hashable {
    let title: String
    let kind: BillKind
    let category: BillCategory

    var id: String { "\(kind.rawValue).\(category.rawValue)" }

    static func == (lhs: BillEntry, rhs: BillEntry) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

// MARK: - 账单表单（新建 / 修改设置 / 复制）

/// 一套表单，按类型调主区字段：信用卡、每月缴费、分期、按日期；其余收进「更多设置」。
/// 只改界面，保存路径不变：BillPlanDraft.validated() → installNewPlan / replaceFutureInstances。
struct BillPlanFormView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private enum Field: Hashable {
        case title, amount, occurrenceLimit, dueDays, grace, reference, payee, owner, note
    }

    private let plan: BillPlan?
    private let kind: BillKind
    private let category: BillCategory
    private let isCopy: Bool
    private let notificationScheduler: NotificationScheduler
    private let onFinish: (() -> Void)?

    @State private var title: String
    @State private var selectedCardID: UUID?
    @State private var amountText: String
    @State private var amountMode: AmountMode
    @State private var startDate: Date
    /// 新建时按「每月几号」推算首次日期；0 = 还没选。编辑老计划不用它，直接改完整日期。
    @State private var dueDay: Int
    /// 用户在日期控件里选了确切日期（或识别出的还款日），保存时不再按「每月几号」重新推算。
    @State private var exactStartDate = false
    @State private var confirmedTodayDate = false
    @State private var showsTodayConfirm = false
    @State private var recurrenceUnit: RecurrenceUnit
    @State private var recurrenceInterval: Int
    @State private var choseRecurrence: Bool
    @State private var reminderOffset: Int
    /// 编辑老计划时保留比「最早提醒」更晚的其余提前天数（如 7,3,1,0 里的 3,1,0），避免改个名字就被删成一次提醒。
    @State private var laterReminderOffsets: Set<Int>
    @State private var reminderTime: Date
    @State private var bankCardNumber: String
    @State private var payeeName: String
    @State private var note: String
    @State private var errorMessage: String?
    @State private var postSaveWarning: String?
    @State private var savedMessage: String?
    @State private var prefillNote: String?
    @State private var isSaving = false
    /// 信用卡账单日；0 表示没填，不提醒填金额。
    @State private var statementDay: Int
    @State private var showsMore: Bool
    /// 总期数；空 = 不限期。
    @State private var occurrenceLimitText: String
    /// 编辑时预填的期数文本；保存时没改就原样存回。
    private let initialOccurrenceLimitText: String
    @FocusState private var focusedField: Field?
    @State private var showsLimitReductionConfirm = false
    @State private var showsPastPeriodConfirm = false
    @State private var pastPeriodCount = 0
    @State private var pastPeriodsCoverAll = false
    @State private var futureRecalculationCount = 0
    @State private var noLongerGeneratedCount = 0
    /// 信用卡还款日规则：每月固定日期，或账单日后第 N 天（需先设账单日）。
    @State private var dueAfterStatement: Bool
    @State private var dueDaysAfterStatementText: String
    @State private var graceDaysText: String
    @State private var ownerName: String

    init(
        kind: BillKind = .creditCard,
        category: BillCategory = .creditCard,
        plan: BillPlan? = nil,
        copying: Bool = false,
        notificationScheduler: NotificationScheduler,
        onFinish: (() -> Void)? = nil
    ) {
        let source = plan
        self.plan = copying ? nil : plan
        self.kind = source?.kind ?? kind
        let resolvedCategory = source?.category ?? category
        self.category = resolvedCategory
        self.isCopy = copying
        self.notificationScheduler = notificationScheduler
        self.onFinish = onFinish
        let config = resolvedCategory.formConfig
        let calendar = Calendar.current
        _title = State(initialValue: copying ? "\(source?.title ?? config.defaultName) 副本" : (source?.title ?? config.defaultName))
        _selectedCardID = State(initialValue: copying ? nil : source?.card?.id)
        _amountText = State(initialValue: source?.fixedAmount.map { String(describing: $0) } ?? "")
        _amountMode = State(initialValue: source?.amountMode ?? .perOccurrence)
        _startDate = State(initialValue: copying ? Date() : (source?.startDate ?? Date()))
        // 复制时沿用原计划的「几号」，首次日期按今天以后重新推算。
        _dueDay = State(initialValue: copying ? source.map { calendar.component(.day, from: $0.startDate) } ?? 0 : 0)
        _recurrenceUnit = State(initialValue: source?.recurrenceUnit ?? config.recurrence)
        _recurrenceInterval = State(initialValue: source.map { max(1, $0.recurrenceInterval) } ?? 1)
        _choseRecurrence = State(initialValue: source != nil)
        // 跳过的前几期（「从下一期开始记」或 29–31 号锚点）从未生成，表单只显示、只接收用户看得到的期数。
        _occurrenceLimitText = State(initialValue: source?.displayedOccurrenceLimit.map(String.init) ?? "")
        initialOccurrenceLimitText = source?.displayedOccurrenceLimit.map(String.init) ?? ""
        _reminderOffset = State(initialValue: source?.reminderOffsets.first ?? ReminderDefaults.offset)
        _laterReminderOffsets = State(initialValue: Set(source?.reminderOffsets.dropFirst() ?? []))
        _reminderTime = State(initialValue: calendar.date(
            from: DateComponents(
                hour: source?.reminderHour ?? ReminderDefaults.hour,
                minute: source?.reminderMinute ?? ReminderDefaults.minute
            )
        ) ?? Date())
        _bankCardNumber = State(initialValue: source?.bankCardNumber ?? "")
        _payeeName = State(initialValue: source?.payeeName ?? "")
        _note = State(initialValue: source?.note ?? "")
        _showsMore = State(initialValue: source.map { Self.hasNonDefaultMoreSettings($0) } ?? false)
        _dueAfterStatement = State(initialValue: source?.dueDaysAfterStatement != nil)
        _dueDaysAfterStatementText = State(initialValue: source?.dueDaysAfterStatement.map(String.init) ?? "")
        _graceDaysText = State(initialValue: source?.graceDays.map(String.init) ?? "")
        _ownerName = State(initialValue: source?.ownerName ?? "")
        let existingDay = source?.card?.statementDay
        if let existingDay, PlanStatementCard.validDays.contains(existingDay) {
            _statementDay = State(initialValue: existingDay)
        } else {
            _statementDay = State(initialValue: 0)
        }
    }

    /// 编辑老计划：「更多设置」里只要有一项不是默认值就自动展开，免得用户以为设置丢了。
    private static func hasNonDefaultMoreSettings(_ plan: BillPlan) -> Bool {
        let template = plan.category.formTemplate
        let config = plan.category.formConfig
        let usualRecurrence = plan.recurrenceInterval <= 1
            && (plan.recurrenceUnit == config.recurrence || (template == .byDate && plan.recurrenceUnit == .none))
        return !usualRecurrence
            || (template != .creditCard && !(plan.bankCardNumber ?? "").isEmpty)
            || !(plan.payeeName ?? "").isEmpty
            || !(plan.note ?? "").isEmpty
            || plan.dueDaysAfterStatement != nil
            || (template != .installment && plan.occurrenceLimit != nil)
            || (plan.kind == .creditCard && plan.amountMode == .fixed)
            || plan.reminderOffsets != [ReminderDefaults.offset]
            || plan.reminderHour != ReminderDefaults.hour
            || plan.reminderMinute != ReminderDefaults.minute
    }

    var body: some View {
        Form {
            mainSections
            if plan == nil && !isCopy && template == .creditCard {
                BillTextRecognitionSection(prefillNote: $prefillNote, onResult: applyPrefill)
            }
            moreSection
        }
        .appListStyle()
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: [reminderOffset, amountMode, dueAfterStatement] as [AnyHashable]) { focusedField = nil }
        .navigationTitle(navigationTitle)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(isSaving)
        .safeAreaInset(edge: .bottom) { saveBar }
        .alert(
            "账单已保存，提醒未全部安排",
            isPresented: Binding(
                get: { postSaveWarning != nil },
                set: { if !$0 { postSaveWarning = nil } }
            )
        ) {
            Button("确定") { finish() }
        } message: {
            Text(postSaveWarning ?? "")
        }
        .confirmationDialog(
            "是否补录过往各期？",
            isPresented: $showsPastPeriodConfirm,
            titleVisibility: .visible
        ) {
            if !pastPeriodsCoverAll {
                Button("从下一期开始记录") { save(skipLimitReductionWarning: true, skipPastPeriods: true) }
                    .accessibilityIdentifier("plan.form.pastPeriods.skip")
            }
            Button("补录过往 \(pastPeriodCount) 期") {
                save(skipLimitReductionWarning: true, skipPastPeriods: false)
            }
            .accessibilityIdentifier("plan.form.pastPeriods.backfill")
            Button("取消", role: .cancel) {}
        } message: {
            Text(pastPeriodsCoverAll
                 ? "全部 \(pastPeriodCount) 期均已到期，补录后可能显示为逾期。"
                 : "已有 \(pastPeriodCount) 期到期。补录后，未结清的各期可能显示为逾期，并按设置提醒。如已结清，建议从下一期开始记录。")
        }
        .alert("确认调整总期数？", isPresented: $showsLimitReductionConfirm) {
            Button("继续保存", role: .destructive) { save(skipLimitReductionWarning: true) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("以后各期中未处理的 \(futureRecalculationCount) 期将按新设置更新，其中 \(noLongerGeneratedCount) 期将取消。已有记录或已修改的各期不受影响。")
        }
        .alert("确认\(dateNoun)为今天？", isPresented: $showsTodayConfirm) {
            Button("确认") {
                confirmedTodayDate = true
                save()
            }
            Button("修改日期", role: .cancel) {}
        } message: {
            Text("日期默认填为今天，请确认后保存。")
        }
        .interactiveDismissDisabled(isSaving)
    }

    // MARK: 模板与文案

    private var template: PlanFormTemplate { category.formTemplate }

    private var saveTitle: String {
        if isSaving { return "正在保存…" }
        if plan != nil { return "保存修改" }
        return category == .reminder ? "保存到期事项" : "保存账单"
    }

    private var navigationTitle: String {
        if plan != nil { return "修改账单" }
        if isCopy { return "复制账单" }
        return category == .custom ? "添加账单" : "添加\(category.title)"
    }

    /// 还款日 / 交费日 / 到期日：到期事项才叫「到期日」。
    private var dateNoun: String {
        if category == .reminder { return "到期日" }
        switch template {
        case .creditCard, .installment: return "还款日"
        case .monthly, .byDate: return category == .buyNowPayLater ? "还款日" : "缴费日"
        }
    }

    private var firstDateLabel: String {
        recurrenceUnit == .none || (plan == nil && template == .byDate) ? dateNoun : "首次" + dateNoun
    }

    private var dueDayLabel: String {
        switch template {
        case .creditCard, .installment: return "还款日"
        case .monthly, .byDate: return category == .buyNowPayLater ? "还款日" : "缴费日"
        }
    }

    /// 新建、按月重复、不是「账单日后第 N 天」时，用「每月几号」代替完整日期。
    private var usesDueDayPicker: Bool {
        plan == nil && !usesStatementOffset && recurrenceUnit == .month && template != .byDate
    }

    private var usesStatementOffset: Bool {
        kind == .creditCard && statementDay > 0 && recurrenceUnit == .month && dueAfterStatement
    }

    /// 保存时真正用的首次日期；新建按「每月几号」但还没选时为 nil。
    private var effectiveStartDate: Date? {
        if usesStatementOffset {
            // 编辑老计划且账单日、天数都没变：沿用原首次日期。按今天重算会把「每两个月」的期次错开一个月，
            // 也会让以后各期的序号对不上。
            if let plan,
               plan.dueDaysAfterStatement == Int(dueDaysAfterStatementText.trimmingCharacters(in: .whitespacesAndNewlines)),
               plan.statementOffset?.statementDay == statementDay {
                return startDate
            }
            return statementOffsetFirstDueDate
        }
        return DayOfMonth.resolvedStartDate(
            usesDueDay: usesDueDayPicker,
            dueDay: dueDay,
            isExact: exactStartDate,
            startDate: startDate,
            today: Date(),
            calendar: .current
        )
    }

    /// 选 29–31 号而首期落在没有这一天的月份（11 月选 31 号、首期 11月30日）：规则锚点和要跳过的期数。
    private var clampedAnchor: (date: Date, skipped: Int)? {
        guard usesDueDayPicker, !exactStartDate, dueDay > 0, let first = effectiveStartDate else { return nil }
        return DayOfMonth.ruleAnchor(
            day: dueDay, firstDue: first, intervalMonths: recurrenceInterval, calendar: .current
        )
    }

    private var dueDayBinding: Binding<Int> {
        Binding(get: { dueDay }, set: { day in
            dueDay = day
            exactStartDate = false
        })
    }

    private var startDateBinding: Binding<Date> {
        Binding(get: { effectiveStartDate ?? startDate }, set: { date in
            startDate = date
            exactStartDate = true
            dueDay = Calendar.current.component(.day, from: date)
        })
    }

    private var amountModeBinding: Binding<Bool> {
        Binding(get: { amountMode == .fixed }, set: { amountMode = $0 ? .fixed : .perOccurrence })
    }

    // MARK: 主区

    @ViewBuilder
    private var mainSections: some View {
        switch template {
        case .creditCard:
            Section("发卡银行") {
                if plan == nil {
                    QuickChoiceGrid(options: QuickChoiceGrid.banks, selected: selectedBank) { title = $0 + "信用卡" }
                }
                fieldRow("卡片名称") {
                    TextField("选择银行或输入名称", text: $title)
                        .focused($focusedField, equals: .title)
                        .accessibilityIdentifier("plan.form.title")
                }
                referenceRow
            }
            Section {
                dateRows
                DayOfMonthPicker(title: "账单日（选填）", noneLabel: "未设置", day: Binding(
                    get: { statementDay },
                    set: { day in
                        statementDay = day
                        if day == 0 { dueAfterStatement = false }
                    }
                ))
                    .accessibilityIdentifier("plan.form.statementDay")
                amountRow
            } footer: {
                Text(mainFooter)
            }
        case .monthly, .installment, .byDate:
            Section {
                titleRow
                if category == .reminder && plan == nil {
                    QuickChoiceGrid(options: Self.reminderNames, selected: title) { name in
                        title = name
                        if !choseRecurrence {
                            recurrenceUnit = Self.oneTimeReminderNames.contains(name) ? .none : category.formConfig.recurrence
                        }
                    }
                }
                amountRow
                dateRows
                if template == .byDate { recurrenceRow }
                if template == .installment && recurrenceUnit != .none {
                    occurrenceLimitRows
                }
            } footer: {
                Text(mainFooter)
            }
        }
    }

    private static let reminderNames = ["车险", "年检", "信用卡年费", "驾照换证", "身份证到期"]
    private static let oneTimeReminderNames = ["驾照换证", "身份证到期"]

    private var selectedBank: String? {
        QuickChoiceGrid.banks.first { title == $0 + "信用卡" || title == $0 }
    }

    private var titleRow: some View {
        fieldRow(category == .reminder ? "事项名称" : "账单名称") {
            TextField("请输入名称", text: $title)
                .focused($focusedField, equals: .title)
                .accessibilityIdentifier("plan.form.title")
        }
    }

    @ViewBuilder
    private var amountRow: some View {
        if let label = amountLabel {
            TextField("0.00", text: $amountText)
                .focused($focusedField, equals: .amount)
                .accessibilityIdentifier("plan.form.amount")
                .stopsEditing(onChangeOf: [startDate, reminderTime])
                .billAmountField(label)
        }
    }

    /// nil = 不显示金额框（到期事项、改老信用卡的「每期单独填」）。
    private var amountLabel: String? {
        let monthly = recurrenceUnit == .month && recurrenceInterval == 1
        switch template {
        case .creditCard:
            if amountMode == .fixed { return monthly ? "每月金额" : "每期金额" }
            return plan == nil ? "本期金额（选填）" : nil
        case .monthly:
            return monthly ? "每月金额（选填）" : "每期金额（选填）"
        case .installment:
            return monthly ? "每月还款额（选填）" : "每期还款额（选填）"
        case .byDate:
            return category == .reminder ? nil : "金额（选填）"
        }
    }

    @ViewBuilder
    private var dateRows: some View {
        if usesStatementOffset {
            LabeledContent(
                plan == nil ? firstDateLabel : "下次" + dateNoun,
                value: computedDueDate.map { AppFormat.dueDate($0) } ?? "填写天数后自动计算"
            )
            .accessibilityIdentifier("plan.form.computedStartDate")
        } else if usesDueDayPicker {
            DayOfMonthPicker(title: dueDayLabel, noneLabel: "请选择", day: dueDayBinding)
                .accessibilityIdentifier("plan.form.dueDay")
        } else {
            DatePicker(firstDateLabel, selection: startDateBinding, displayedComponents: .date)
                .accessibilityIdentifier(plan == nil && template == .byDate ? "plan.form.dueDate" : "plan.form.startDate")
        }
        if let firstDueHint {
            HStack(alignment: .top, spacing: 8) {
                AppIcon("calendar-days", size: 18)
                Text(firstDueHint)
                    .font(.subheadline.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("plan.form.firstDueHint")
            }
            .foregroundStyle(AppStyle.accent)
            .listRowBackground(AppStyle.tintSurface)
        }
    }

    /// 保存前预览首期日期与规则，保存后再查系统待发记录。
    private var firstDueHint: String? {
        guard plan == nil, let due = effectiveStartDate else { return nil }
        var parts: [String] = []
        if usesDueDayPicker || usesStatementOffset {
            parts.append("\(firstDateLabel) \(AppFormat.dueDate(due))")
        }
        if let anchor = clampedAnchor,
           Int(occurrenceLimitText.trimmingCharacters(in: .whitespacesAndNewlines)) != 1,
           let next = RecurrenceCalculator.occurrence(
                rule: RecurrenceRule(startDate: anchor.date, unit: .month, interval: recurrenceInterval),
                index: anchor.skipped + 1, calendar: .current
           ) {
            parts.append("下一期 \(AppFormat.dueDate(next.scheduledDate))")
        }
        if let first = notificationScheduler.firstReminderDate(for: previewSnapshot(dueDate: due)) {
            parts.append("预计首次提醒 \(ReminderSettingsView.timeText(first))")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func previewSnapshot(dueDate: Date) -> BillReminderSnapshot {
        let components = Calendar.current.dateComponents([.hour, .minute], from: reminderTime)
        let amount = category == .reminder ? nil : BillInputRules.decimal(from: amountText)
        var snapshot = BillReminderSnapshot(
            billID: UUID(),
            cardName: title,
            dueDate: dueDate,
            remainingAmount: amount ?? 0,
            amountPending: category != .reminder && amount == nil,
            reminderOffsets: Array(reminderOffsetsForSave),
            reminderHour: components.hour ?? ReminderDefaults.hour,
            reminderMinute: components.minute ?? ReminderDefaults.minute,
            statementDay: kind == .creditCard && statementDay > 0 ? statementDay : nil,
            scheduledDay: usesDueDayPicker && !exactStartDate ? dueDay : nil
        )
        snapshot.isReminderItem = category == .reminder
        snapshot.graceDays = 0 // 1.0.12 起不再提供宽限期提醒，预览要和实际排程一致。
        snapshot.dueDaysAfterStatement = usesStatementOffset
            ? Int(dueDaysAfterStatementText.trimmingCharacters(in: .whitespacesAndNewlines)) : nil
        return snapshot
    }

    @ViewBuilder
    private var occurrenceLimitRows: some View {
        fieldRow(occurrenceLimitLabel) {
            TextField("不限期", text: $occurrenceLimitText)
                .keyboardType(.numberPad)
                .focused($focusedField, equals: .occurrenceLimit)
                .accessibilityIdentifier("plan.form.occurrenceLimit")
        }
        if let expectedLastOccurrenceDate {
            Text("预计最后一期 \(AppFormat.dueDate(expectedLastOccurrenceDate))（共 \(occurrenceLimitText.trimmingCharacters(in: .whitespacesAndNewlines)) 期）")
                .font(.subheadline)
                .foregroundStyle(AppStyle.secondary)
                .accessibilityIdentifier("plan.form.expectedFinalDate")
        }
    }

    /// 新建分期从下一次还款记起，填的就是「还剩几期」；改老计划或填了精确首次日期时，这个数是总期数。
    private var occurrenceLimitLabel: String {
        guard template == .installment else { return "总期数（选填）" }
        return plan == nil && !exactStartDate ? "剩余期数（选填）" : "总期数（选填）"
    }

    private var mainFooter: String {
        switch template {
        case .creditCard:
            if usesStatementOffset {
                return "按账单日和设定的间隔天数推算还款日，实际日期以银行账单为准。"
            }
            if amountMode == .fixed {
                return "以后各期沿用此金额。若每期金额不同，请在「更多设置」中关闭「固定金额」。"
            }
            if plan == nil {
                // 没填出账日就不会有「填金额」提醒，不能许诺出账那天提醒。
                return statementDay > 0 ? "本期金额仅用于首期。未填写金额时，按账单日安排填写提醒。" : "本期金额仅用于首期。设置账单日后，可提醒填写每期金额。"
            }
            return statementDay > 0
                ? "金额请在各期中分别填写。账单日设置适用于以后各期。"
                : "金额请在各期中分别填写。修改仅影响以后各期。"
        case .monthly:
            return "每期金额不同时可留空，之后逐期填写。"
        case .installment:
            return plan == nil ? "从下一次还款开始记录，已还的期数无需补录。" : "修改仅影响以后未处理的各期。"
        case .byDate:
            return category == .reminder
                ? "到期事项无需填写金额，完成后可标记为已办理。"
                : "按所选日期和重复周期安排每一期。"
        }
    }

    // MARK: 更多设置

    private var moreSection: some View {
        Section {
            Button {
                withAnimation { showsMore.toggle() }
            } label: {
                HStack(spacing: 10) {
                    AppIcon("sliders-horizontal", size: 20)
                        .foregroundStyle(AppStyle.accent)
                    Text("更多设置")
                        .font(.body.weight(.medium))
                        .foregroundStyle(AppStyle.ink)
                    Spacer()
                    AppIcon(showsMore ? "chevron-up" : "chevron-down", size: 18)
                        .foregroundStyle(AppStyle.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(showsMore ? "已展开" : "已收起")
            .accessibilityIdentifier("plan.form.more")

            if showsMore {
                if template != .byDate { recurrenceRow }
                if plan == nil && usesDueDayPicker {
                    DatePicker("指定\(firstDateLabel)", selection: startDateBinding, displayedComponents: .date)
                        .accessibilityIdentifier("plan.form.startDate")
                }
                if template != .installment && recurrenceUnit != .none {
                    occurrenceLimitRows
                }
                if kind == .creditCard {
                    Toggle("固定金额", isOn: amountModeBinding)
                        .accessibilityIdentifier("plan.form.amountMode")
                    if statementDay > 0 && recurrenceUnit == .month {
                        Toggle("按账单日推算还款日", isOn: $dueAfterStatement)
                            .accessibilityIdentifier("plan.form.dueRule")
                        if dueAfterStatement {
                            fieldRow("账单日后天数") {
                                TextField("例如 20", text: $dueDaysAfterStatementText)
                                    .keyboardType(.numberPad)
                                    .focused($focusedField, equals: .dueDays)
                                    .accessibilityIdentifier("plan.form.dueDaysAfterStatement")
                            }
                        }
                    }
                }
                reminderRows
                if template != .creditCard {
                    referenceRow
                }
                if let field2 = category.formConfig.field2 {
                    fieldRow("\(field2.label)（选填）") {
                        TextField(field2.placeholder, text: $payeeName)
                            .focused($focusedField, equals: .payee)
                            .accessibilityIdentifier("plan.form.payee")
                    }
                }
                fieldRow("备注（选填）") {
                    TextField("最多\(SensitiveReferenceFormatter.noteMaxLength)字", text: $note)
                        .focused($focusedField, equals: .note)
                        .accessibilityIdentifier("plan.form.note")
                }
            }
        }
    }

    @ViewBuilder
    private var referenceRow: some View {
        if let field1 = category.formConfig.field1 {
            fieldRow("\(field1.label)（选填）") {
                TextField(field1.placeholder, text: $bankCardNumber)
                    .keyboardType(field1.numeric ? .numberPad : .default)
                    .focused($focusedField, equals: .reference)
                    .accessibilityIdentifier("plan.form.bankCard")
                    .onChange(of: bankCardNumber) { _, newValue in
                        // 仅数字字段实时剥除非 ASCII 数字；宽带/保险/自定义保留中间空格
                        let sanitized = SensitiveReferenceFormatter.sanitizeLiveInput(newValue, category: category)
                        if sanitized != newValue {
                            bankCardNumber = sanitized
                        }
                    }
            }
        }
    }

    private static let recurrenceOptions: [(label: String, unit: RecurrenceUnit, interval: Int)] = [
        ("仅一次", .none, 1),
        ("每月", .month, 1),
        ("每两个月", .month, 2),
        ("每季度", .month, 3),
        ("每半年", .month, 6),
        ("每年", .year, 1)
    ]

    /// 老计划可能是「每 4 个月」「每 2 周」这类不在常用列表里的间隔：菜单里补一项显示当前值。
    private var recurrenceMenuOptions: [(label: String, unit: RecurrenceUnit, interval: Int)] {
        let isStandard = Self.recurrenceOptions.contains {
            $0.unit == recurrenceUnit && ($0.interval == recurrenceInterval || recurrenceUnit == .none)
        }
        return isStandard ? Self.recurrenceOptions
            : Self.recurrenceOptions + [(currentRecurrenceLabel, recurrenceUnit, recurrenceInterval)]
    }

    private var currentRecurrenceLabel: String {
        if let standard = Self.recurrenceOptions.first(where: {
            $0.unit == recurrenceUnit && ($0.interval == recurrenceInterval || recurrenceUnit == .none)
        }) {
            return standard.label
        }
        let unitName = recurrenceUnit == .month ? "个月" : recurrenceUnit.unitName
        return recurrenceInterval == 1 ? "每\(recurrenceUnit.unitName)" : "每\(recurrenceInterval)\(unitName)"
    }

    private var recurrenceRow: some View {
        HStack {
            Text("重复周期")
            Spacer()
            Menu {
                ForEach(recurrenceMenuOptions.indices, id: \.self) { index in
                    let option = recurrenceMenuOptions[index]
                    Button(option.label) { setRecurrence(option.unit, interval: option.interval) }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(currentRecurrenceLabel)
                    AppIcon("chevrons-up-down", size: 16)
                }
            }
            .accessibilityIdentifier("plan.form.recurrence")
        }
    }

    private func setRecurrence(_ unit: RecurrenceUnit, interval: Int) {
        // 从「每月几号」切到「仅一次 / 每年」时，把已选的号换成具体日期，别跳回今天。
        // 在「每月 / 每两个月 / 每季度…」之间切换仍按「每月几号」处理（29–31 号走锚点），不能钳成具体日期，
        // 否则选 31 号切到「每两个月」后会按 30 号生成。
        if unit != .month {
            if usesStatementOffset, let date = effectiveStartDate {
                startDateBinding.wrappedValue = date
            } else if usesDueDayPicker, dueDay > 0, let date = effectiveStartDate {
                startDate = date
            }
            dueAfterStatement = false
        }
        recurrenceUnit = unit
        recurrenceInterval = interval
        choseRecurrence = true
        focusedField = nil
    }

    @ViewBuilder
    private var reminderRows: some View {
        HStack {
            Text("提前提醒")
            Spacer()
            Menu {
                ForEach(0...10, id: \.self) { offset in
                    Button(reminderOffsetLabel(offset)) { reminderOffset = offset }
                }
            } label: {
                Text(reminderOffsetLabel(reminderOffset))
            }
            .accessibilityIdentifier("plan.form.reminderOffset")
        }
        DatePicker("提醒时间", selection: $reminderTime, displayedComponents: .hourAndMinute)
            .accessibilityIdentifier("plan.form.reminderTime")
        HStack(alignment: .top, spacing: 8) {
            AppIcon("bell", size: 16)
            Text(reminderOffset == 0
                 ? "在\(dateNoun)当天提醒。"
                 : "在\(dateNoun)前 \(reminderOffset) 天及当天提醒。")
                .font(.footnote)
                .accessibilityIdentifier("plan.form.reminderFooter")
        }
        .foregroundStyle(AppStyle.secondary)
    }

    /// 大字时标签和输入框上下排，避免标签被挤成省略号。
    @ViewBuilder
    private func fieldRow<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        let field = content().stopsEditing(onChangeOf: [startDate, reminderTime])
        if dynamicTypeSize >= .xxLarge {
            VStack(alignment: .leading, spacing: 6) {
                Text(label)
                field
            }
        } else {
            HStack {
                Text(label)
                    .layoutPriority(1)
                Spacer(minLength: 4)
                field
                    .multilineTextAlignment(.trailing)
            }
        }
    }

    private var saveBar: some View {
        VStack(spacing: 8) {
            if let errorMessage {
                Text(errorMessage)
                    .font(.subheadline)
                    .foregroundStyle(AppStatusColor.overdue)
                    .accessibilityIdentifier("plan.form.error")
            }
            if let savedMessage {
                HStack(spacing: 8) {
                    AppIcon("circle-check", size: 20)
                    Text(savedMessage)
                        .accessibilityIdentifier("plan.form.saved")
                }
                .font(.headline)
                .foregroundStyle(AppStatusColor.paid)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, minHeight: 50)
            } else {
                HStack(spacing: 12) {
                    if focusedField != nil {
                        Button("完成") { focusedField = nil }
                            .font(.headline)
                            .frame(minWidth: 56, minHeight: 44)
                            .accessibilityLabel("完成")
                    }
                    Button(saveTitle) { save() }
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(isSaving)
                        .accessibilityIdentifier("plan.form.save")
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(AppStyle.canvas)
    }

    // MARK: 识别预填

    private func applyPrefill(_ parsed: ParsedBillText) {
        let (prefill, note) = CardPrefill.forNewPlan(
            from: parsed, currentTitle: title, currentAmount: amountText,
            usesStatementOffset: usesStatementOffset, firstDueDate: effectiveStartDate,
            today: Date(), calendar: .current
        )
        prefillNote = note
        if let value = prefill.title { title = value }
        if let value = prefill.bankCardNumber, bankCardNumber.isEmpty { bankCardNumber = value }
        if let value = prefill.statementDay { statementDay = value }
        if let value = prefill.dueDay { dueDayBinding.wrappedValue = value }
        if let value = prefill.exactStartDate { startDateBinding.wrappedValue = value }
        if let value = prefill.amountText { amountText = value }
    }

    // MARK: 保存

    private struct RepaymentFieldError: LocalizedError {
        let errorDescription: String?
    }

    private func validatedRepaymentFields() throws -> (dueDays: Int?, grace: Int?, owner: String?) {
        var dueDays: Int?
        if usesStatementOffset {
            guard let days = Int(dueDaysAfterStatementText.trimmingCharacters(in: .whitespacesAndNewlines)),
                  PlanRepaymentRules.dueDaysAfterStatementRange.contains(days) else {
                throw RepaymentFieldError(errorDescription: "账单日后天数应为 1–60")
            }
            dueDays = days
        }
        // 1.0.12 起不再提供「宽限期」「帮谁记」：编辑保存时清掉宽限期；记账对象界面上不再显示，已存的值原样保留。
        let owner = ownerName.trimmingCharacters(in: .whitespacesAndNewlines)
        return (dueDays, nil, owner.isEmpty ? nil : String(owner.prefix(PlanRepaymentRules.ownerNameMaxLength)))
    }

    /// 「账单日后第 N 天」时自动算首次还款日：上一个已出账账单的还款日若还没过就用它，否则用下一个。
    private var statementOffsetFirstDueDate: Date? {
        guard usesStatementOffset,
              let days = Int(dueDaysAfterStatementText.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        return DayOfMonth.firstDueDate(statementDay: statementDay, daysAfter: days, today: Date(), calendar: .current)
    }

    private var reminderOffsetsForSave: Set<Int> {
        Set([reminderOffset]).union(laterReminderOffsets.filter { $0 < reminderOffset })
    }

    private func save(skipLimitReductionWarning: Bool = false, skipPastPeriods: Bool? = nil) {
        errorMessage = nil
        focusedField = nil
        if usesDueDayPicker && dueDay == 0 {
            errorMessage = "请选择\(dueDayLabel)"
            return
        }
        let components = Calendar.current.dateComponents([.hour, .minute], from: reminderTime)
        let resolvedAmountMode: AmountMode = category == .reminder ? .perOccurrence
            : kind == .creditCard ? amountMode
            : (amountText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .perOccurrence : .fixed)
        let repayment: (dueDays: Int?, grace: Int?, owner: String?)
        do {
            repayment = try validatedRepaymentFields()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription
            return
        }
        guard let effectiveStartDate else {
            errorMessage = usesStatementOffset ? "账单日后天数应为 1–60" : "请选择\(dueDayLabel)"
            return
        }
        // 首期被钳到月末时，规则从锚点算起、跳过锚点那几期；「还剩几期」也要加上跳过的期数。
        let anchor = clampedAnchor
        let limitText = occurrenceLimitText.trimmingCharacters(in: .whitespacesAndNewlines)
        // 先校验用户看到的期数，再加跳过期数；否则填 0 加上偏移也能通过 1–600 校验。
        let limitOffset = anchor?.skipped ?? editingLimitOffset
        var storedLimitText = occurrenceLimitText
        if let plan, anchor == nil, limitText == initialOccurrenceLimitText, let unchanged = plan.occurrenceLimit {
            // 期数没改：原样存回，不重新校验（跳过期全部已过、显示为 0 的计划也要能改其他设置）。
            storedLimitText = String(unchanged)
        } else if recurrenceUnit != .none, let shownLimit = Int(limitText) {
            guard let stored = PlanOccurrenceLimit.storedLimit(shown: shownLimit, offset: limitOffset) else {
                let upper = PlanOccurrenceLimit.allowedRange.upperBound - limitOffset
                errorMessage = upper >= 1
                    ? "总期数请填 1 到 \(upper)，不限期请留空"
                    : "此账单已跳过的期数过多，无法设置总期数，请留空"
                return
            }
            storedLimitText = String(stored)
        }
        do {
            let values = try BillPlanDraft(
                title: title,
                kind: kind,
                category: category,
                amountMode: resolvedAmountMode,
                amountText: category == .reminder
                    || (kind == .creditCard && plan != nil && resolvedAmountMode == .perOccurrence)
                    ? "" : amountText,
                startDate: anchor?.date ?? effectiveStartDate,
                recurrenceUnit: recurrenceUnit,
                intervalText: String(recurrenceInterval),
                reminderOffsets: reminderOffsetsForSave,
                reminderHour: components.hour ?? 9,
                reminderMinute: components.minute ?? 0,
                cardID: selectedCardID,
                note: note,
                occurrenceLimitText: storedLimitText,
                legacyFixedAmount: isCopy ? nil : plan?.fixedAmount
            ).validated()

            let resolvedCategory = values.category
            let cleanCard = try SensitiveReferenceFormatter.validateReference(
                bankCardNumber,
                category: resolvedCategory
            )
            let cleanPayee = try SensitiveReferenceFormatter.validatePayee(
                payeeName,
                category: resolvedCategory
            )
            if !skipLimitReductionWarning,
               let impact = limitChangeImpact(newLimit: values.occurrenceLimit) {
                futureRecalculationCount = impact.recalculated
                noLongerGeneratedCount = impact.noLongerGenerated
                showsLimitReductionConfirm = true
                return
            }
            // 新建房贷、车贷等已经还了几年的计划时，按真实首次还款日会一下补出几十期假逾期。
            // 默认按「每月几号」从下一次记起，只有在「更多设置」填了过去的精确日期才会走到这里。
            if plan == nil, skipPastPeriods == nil, anchor == nil, values.recurrenceUnit != .none {
                let past = BillPlanCoordinator.pastOccurrenceCount(
                    rule: RecurrenceRule(
                        startDate: values.startDate,
                        unit: values.recurrenceUnit,
                        interval: max(1, values.recurrenceInterval)
                    ),
                    occurrenceLimit: values.occurrenceLimit,
                    asOf: Date(),
                    calendar: .current
                )
                if past >= 2 {
                    pastPeriodCount = past
                    pastPeriodsCoverAll = values.occurrenceLimit.map { past >= $0 } ?? false
                    showsPastPeriodConfirm = true
                    return
                }
            }
            // 按日期的账单新建时日期默认是今天，多半是没改：保存前问一句。
            if plan == nil, template == .byDate, !confirmedTodayDate,
               Calendar.current.isDateInToday(values.startDate) {
                showsTodayConfirm = true
                return
            }
            // 编辑：字段改动不在这里预改，交给 coordinator 在快照之后、单次 save 之前套用；
            // 失败时整体回滚并把计划字段还原到编辑前，避免半成品状态或残留的内存改动被 autosave 写盘。
            let applyEditedFields: (BillPlan) -> Void = { plan in
                plan.title = values.title
                plan.kind = values.kind
                plan.category = values.category
                plan.amountMode = values.amountMode
                plan.fixedAmount = values.fixedAmount
                plan.startDate = values.startDate
                plan.recurrenceUnit = values.recurrenceUnit
                plan.recurrenceInterval = values.recurrenceInterval
                plan.reminderOffsetsRaw = values.reminderOffsets.sorted(by: >).map(String.init).joined(separator: ",")
                plan.reminderHour = values.reminderHour
                plan.reminderMinute = values.reminderMinute
                plan.note = values.note
                plan.bankCardNumber = cleanCard
                plan.payeeName = cleanPayee
                plan.occurrenceLimit = values.occurrenceLimit
                plan.dueDaysAfterStatement = repayment.dueDays
                plan.graceDays = repayment.grace
                plan.ownerName = repayment.owner
                PlanStatementCard.apply(
                    to: plan,
                    statementDay: kind == .creditCard && statementDay > 0 ? statementDay : nil,
                    context: modelContext
                )
            }
            let createdPlan: BillPlan?
            if plan == nil {
                let created = BillPlan(
                    title: values.title,
                    kind: values.kind,
                    category: values.category,
                    amountMode: values.amountMode,
                    fixedAmount: values.fixedAmount,
                    startDate: values.startDate,
                    recurrenceUnit: values.recurrenceUnit,
                    recurrenceInterval: values.recurrenceInterval,
                    reminderOffsets: values.reminderOffsets,
                    reminderHour: values.reminderHour,
                    reminderMinute: values.reminderMinute,
                    note: values.note,
                    bankCardNumber: cleanCard,
                    payeeName: cleanPayee,
                    card: nil,
                    occurrenceLimit: values.occurrenceLimit,
                    dueDaysAfterStatement: repayment.dueDays,
                    graceDays: repayment.grace,
                    ownerName: repayment.owner
                )
                modelContext.insert(created)
                PlanStatementCard.apply(
                    to: created,
                    statementDay: kind == .creditCard && statementDay > 0 ? statementDay : nil,
                    context: modelContext
                )
                createdPlan = created
            } else {
                createdPlan = nil
            }
            isSaving = true
            let editedPlan = plan
            Task {
                let coordinator = BillPlanCoordinator(modelContext: modelContext)
                do {
                    if let editedPlan {
                        let removed = try coordinator.replaceFutureInstances(
                            for: editedPlan,
                            from: Date(),
                            applyFields: applyEditedFields
                        )
                        if !removed.isEmpty {
                            await notificationScheduler.cancel(billIDs: Array(removed)).value
                        }
                    } else if let createdPlan {
                        try coordinator.installNewPlan(
                            createdPlan,
                            asOf: Date(),
                            initialAmount: values.initialAmount,
                            skipPastPeriods: anchor != nil || (skipPastPeriods ?? false)
                        )
                    }
                } catch {
                    // 单次 save 失败：coordinator 已整体回滚，计划字段与账期都恢复；输入仍在表单里
                    isSaving = false
                    errorMessage = (error as? ScheduleIntegrityError)?.errorDescription
                        ?? (error as? ValidationError)?.billMessage
                        ?? "保存失败，输入内容仍保留，请稍后重试。"
                    return
                }
                let reminderErrors = await NotificationCoordinator(
                    modelContext: modelContext,
                    scheduler: notificationScheduler
                ).reconcile()
                if let warning = postSaveWarningText(for: reminderErrors) {
                    isSaving = false
                    postSaveWarning = warning
                    return
                }
                // 新建：告诉用户第一次什么时候提醒（存完回首页常常看不到下个月的这笔）。不用点，一会儿自己关。
                if let createdPlan {
                    let receipt = await notificationScheduler.firstReminderReceipt(for: createdPlan, report: reminderErrors)
                    let message = "已添加，" + receipt.text
                    savedMessage = message
                    UIAccessibility.post(notification: .announcement, argument: message)
                    try? await Task.sleep(for: .seconds(1.5))
                }
                finish()
            }
        } catch let error as ValidationError {
            errorMessage = error.planMessage
        } catch let error as SensitiveReferenceError {
            errorMessage = error.errorDescription ?? "输入不符合要求"
        } catch {
            modelContext.rollback()
            errorMessage = "保存失败，输入内容仍保留，请稍后重试。"
        }
    }

    private func postSaveWarningText(for report: NotificationReconcileReport) -> String? {
        if notificationScheduler.shouldPresentCapacityWarning(for: report) {
            return "已保存，但\(report.capacityDescription)"
        }
        guard !report.isSuccessful else { return nil }
        if report.failedOnlyForAuthorization {
            return "通知未开启。请在「我的」→「通知」中开启。"
        }
        return "请稍后前往「我的」→「通知」，重新安排提醒。"
    }

    private func finish() {
        if let onFinish { onFinish() } else { dismiss() }
    }

    /// 编辑时表单里的期数不含从未生成的跳过期，存回去要加上。
    private var editingLimitOffset: Int {
        guard let plan else { return 0 }
        return min(plan.installmentCountingBase, plan.occurrenceLimit ?? .max)
    }

    // 「账单日后第 N 天」的计划按账单日推算各期，末期预览要用同一套规则。
    private func draftRule(from start: Date) -> RecurrenceRule {
        let days = Int(dueDaysAfterStatementText.trimmingCharacters(in: .whitespacesAndNewlines))
        return RecurrenceRule(
            startDate: start,
            unit: recurrenceUnit,
            interval: recurrenceInterval,
            statementOffset: usesStatementOffset
                ? days.map { RecurrenceRule.StatementOffset(statementDay: statementDay, days: $0) } : nil
        )
    }

    private var computedDueDate: Date? {
        guard let start = effectiveStartDate, let plan, plan.isActive else { return effectiveStartDate }
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let schedule = try? BillPlanCoordinator.replacementSchedule(
            for: plan, rule: draftRule(from: start), today: today, calendar: calendar
        )
        let kept = schedule?.kept.compactMap { index in plan.bills.first { $0.occurrenceIndex == index }?.dueDate }.min()
        return kept ?? schedule?.effectiveDate ?? start
    }

    private var expectedLastOccurrenceDate: Date? {
        let trimmedLimit = occurrenceLimitText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard recurrenceUnit != .none,
              let shownLimit = Int(trimmedLimit),
              (1...600).contains(shownLimit),
              let ruleStart = effectiveStartDate else { return nil }
        let limit = shownLimit + editingLimitOffset
        if plan == nil, let anchor = clampedAnchor {
            let rule = RecurrenceRule(startDate: anchor.date, unit: recurrenceUnit, interval: recurrenceInterval)
            return RecurrenceCalculator.occurrence(
                rule: rule, index: anchor.skipped + limit - 1, calendar: .current
            )?.scheduledDate
        }

        let calendar = Calendar.current
        if let plan,
           let existing = plan.bills.first(where: {
               $0.occurrenceIndex == limit - 1
                   && !BillPlanCoordinator.isCleanFutureOccurrence($0, today: calendar.startOfDay(for: Date()), calendar: calendar)
           }) {
            return existing.scheduledDueDate
        }
        let rule = draftRule(from: ruleStart)
        let today = calendar.startOfDay(for: Date())
        let base: Int
        let effectiveDate: Date
        if let plan {
            guard let schedule = plan.isActive
                ? try? BillPlanCoordinator.replacementSchedule(for: plan, rule: rule, today: today, calendar: calendar)
                : BillPlanCoordinator.resumeSchedule(for: plan, rule: rule, limit: limit, today: today, calendar: calendar)
            else { return nil }
            if schedule.kept.contains(limit - 1) {
                return plan.bills.first { $0.occurrenceIndex == limit - 1 }?.scheduledDueDate
                    ?? plan.stoppedTransitions?.first { $0.index == limit - 1 }?.scheduledDate
            }
            base = schedule.base
            effectiveDate = schedule.effectiveDate
        } else {
            base = 0
            effectiveDate = ruleStart
        }
        let target = limit - 1
        guard target >= base,
              let firstSource = RecurrenceCalculator.firstOccurrenceIndex(
                rule: rule,
                onOrAfter: max(rule.startDate, effectiveDate),
                calendar: calendar
              ) else { return nil }
        return RecurrenceCalculator.occurrence(
            rule: rule,
            index: firstSource + target - base,
            calendar: calendar
        )?.scheduledDate
    }

    private func limitChangeImpact(newLimit: Int?) -> (recalculated: Int, noLongerGenerated: Int)? {
        guard let plan, let newLimit else { return nil }
        let oldLimit = plan.occurrenceLimit
        guard oldLimit.map({ newLimit < $0 }) ?? true else { return nil }

        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let cleanFuture = plan.bills.filter { BillPlanCoordinator.isCleanFutureOccurrence($0, today: today, calendar: calendar) }
        let stopped = (plan.stoppedTransitions ?? []).filter { $0.scheduledDate >= today }
        return (
            recalculated: cleanFuture.count + stopped.count,
            noLongerGenerated: cleanFuture.filter { $0.occurrenceIndex >= newLimit }.count
                + stopped.filter { $0.index >= newLimit }.count
        )
    }

    private func reminderOffsetLabel(_ offset: Int) -> String {
        offset == 0 ? "当天" : "提前\(offset)天"
    }
}

extension CardPrefill {
    static func forNewPlan(
        from parsed: ParsedBillText, currentTitle: String, currentAmount: String,
        usesStatementOffset: Bool, firstDueDate: Date?, today: Date, calendar: Calendar
    ) -> (fields: CardPrefill, note: String?) {
        // 已有金额与原账期必须一起保留，不能单独套用另一期的还款日或账单日。
        guard currentAmount.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return (CardPrefill(), "已填写金额，本次识别结果未使用。原金额和日期均未更改。")
        }
        var fields = make(from: parsed, currentTitle: currentTitle, today: today, calendar: calendar)
        if parsed.hasDateConflict {
            return (fields, "账单日期不明确，未填入识别到的日期和金额。请核对后填写。")
        }
        if usesStatementOffset {
            // 此模式的首次还款日由账单日和间隔天数决定，不能按识别到的还款日直接写入。
            guard let firstDueDate, let due = fields.exactStartDate,
                  calendar.isDate(due, inSameDayAs: firstDueDate) else {
                return (CardPrefill(), "识别到的还款日与推算日期不符或无法确认，本次识别结果未使用。")
            }
            fields.statementDay = nil
            fields.dueDay = nil
            fields.exactStartDate = nil
        }
        if fields.dueDay != nil && fields.exactStartDate == nil {
            return (fields, "识别到的还款日已过，未填入该期日期和金额。请核对每月还款日。")
        }
        if fields.skippedAmount {
            return (fields, "未识别到有效还款日，金额未填入。")
        }
        return (fields, parsed.minimumPayment == nil ? nil : "最低还款额仅供核对，未填入新建账单。")
    }
}

/// 表单主区四种排法；只决定字段顺序和显隐，保存逻辑共用。
enum PlanFormTemplate {
    /// 银行宫格 + 每月几号还款 + 每月几号出账 + 这期金额。
    case creditCard
    /// 名称 + 每月金额（可不填）+ 每月几号交。先享后付金额不固定，也放这里。
    case monthly
    /// 每月还多少 + 每月几号还 + 还剩几期。
    case installment
    /// 名称 + 日期 + 每年都要办/交；宽带默认每年交，也放这里。
    case byDate
}

struct CategoryFormConfig {
    struct FieldSpec {
        let label: String
        let placeholder: String
        let numeric: Bool
        /// 输入框建议上限；超长不静默截断业务值，由校验报错
        var maxDigits: Int? = nil
    }
    let defaultName: String
    let recurrence: RecurrenceUnit
    let field1: FieldSpec?
    let field2: FieldSpec?
}

extension BillCategory {
    static let lifeCategories: [BillCategory] = [
        .phone, .broadband, .rent, .property, .insurance, .mortgage, .carLoan,
        .utilities, .buyNowPayLater, .socialInsurance, .tuition, .reminder, .custom
    ]

    var formTemplate: PlanFormTemplate {
        switch self {
        case .creditCard: .creditCard
        case .mortgage, .carLoan: .installment
        case .reminder, .insurance, .socialInsurance, .tuition, .broadband: .byDate
        case .phone, .rent, .property, .utilities, .buyNowPayLater, .custom: .monthly
        }
    }

    /// 各类账单点开后的专属默认值与高级字段；参考字段标题统一走 SensitiveReferenceFormatter。
    var formConfig: CategoryFormConfig {
        let refLabel = SensitiveReferenceFormatter.fieldLabel(for: self)
        let refPlaceholder = SensitiveReferenceFormatter.fieldPlaceholder(for: self)
        let refNumeric = SensitiveReferenceFormatter.isNumericInput(for: self)
        let refMax = SensitiveReferenceFormatter.maxInputLength(for: self)
        let field1 = CategoryFormConfig.FieldSpec(
            label: refLabel,
            placeholder: refPlaceholder,
            numeric: refNumeric,
            maxDigits: refMax
        )
        let payee: CategoryFormConfig.FieldSpec? = SensitiveReferenceFormatter.payeeLabel(for: self).map {
            .init(
                label: $0,
                placeholder: SensitiveReferenceFormatter.payeePlaceholder(for: self),
                numeric: false,
                maxDigits: SensitiveReferenceFormatter.payeeMaxLength
            )
        }
        switch self {
        case .creditCard:
            return CategoryFormConfig(
                defaultName: "",
                recurrence: .month,
                field1: field1,
                field2: payee
            )
        case .phone:
            return CategoryFormConfig(
                defaultName: "手机话费",
                recurrence: .month,
                field1: field1,
                field2: nil
            )
        case .broadband:
            return CategoryFormConfig(
                defaultName: "宽带费",
                recurrence: .year,
                field1: field1,
                field2: nil
            )
        case .rent:
            return CategoryFormConfig(
                defaultName: "房租",
                recurrence: .month,
                field1: field1,
                field2: payee
            )
        case .property:
            return CategoryFormConfig(
                defaultName: "物业费",
                recurrence: .month,
                field1: field1,
                field2: nil
            )
        case .insurance:
            return CategoryFormConfig(
                defaultName: "保险费",
                recurrence: .year,
                field1: field1,
                field2: nil
            )
        case .mortgage:
            return CategoryFormConfig(
                defaultName: "房贷",
                recurrence: .month,
                field1: field1,
                field2: nil
            )
        case .carLoan:
            return CategoryFormConfig(
                defaultName: "车贷",
                recurrence: .month,
                field1: field1,
                field2: nil
            )
        case .custom:
            return CategoryFormConfig(
                defaultName: "",
                recurrence: .month,
                field1: field1,
                field2: payee
            )
        case .utilities:
            return CategoryFormConfig(defaultName: "电费", recurrence: .month, field1: field1, field2: nil)
        case .buyNowPayLater:
            // 只写通用名称，不使用第三方品牌名或图标（花呗、白条等由用户自行命名）。
            return CategoryFormConfig(defaultName: "", recurrence: .month, field1: field1, field2: nil)
        case .socialInsurance:
            return CategoryFormConfig(defaultName: "社保医保", recurrence: .year, field1: field1, field2: nil)
        case .tuition:
            return CategoryFormConfig(defaultName: "学费", recurrence: .year, field1: field1, field2: nil)
        case .reminder:
            return CategoryFormConfig(defaultName: "", recurrence: .year, field1: field1, field2: nil)
        }
    }

    var title: String {
        switch self {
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
}

private extension RecurrenceUnit {
    var unitName: String {
        switch self {
        case .none: ""
        case .day: "天"
        case .week: "周"
        case .month: "月"
        case .year: "年"
        }
    }
}

private extension ValidationError {
    var planMessage: String {
        switch self {
        case .emptyBillName: "请输入名称"
        case .invalidRecurrenceInterval: "间隔请填 1 到 999"
        case .invalidReminderTime: "提醒时间无效"
        case .invalidAmount: "金额必须大于 0，最多保留两位小数"
        case .negativeAmount: "金额不能小于 0"
        case .invalidOccurrenceLimit: "总期数请填 1 到 600，不限期请留空"
        case .invalidDate: "日期无效，请重新选择"
        default: "请检查输入内容"
        }
    }
}
