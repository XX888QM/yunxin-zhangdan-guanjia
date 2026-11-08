import SwiftData
import SwiftUI

struct BillFormView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \CreditCard.nickname) private var cards: [CreditCard]

    private let bill: Bill?
    private let notificationScheduler: NotificationScheduler

    @State private var selectedCardID: UUID?
    @State private var billingMonth: Date
    @State private var amountText: String
    @State private var dueDate: Date
    @State private var note: String
    @State private var errorMessage: String?
    @State private var notificationWarning: String?
    @State private var dismissAfterWarning = false
    @State private var isSaving = false

    init(
        bill: Bill? = nil,
        notificationScheduler: NotificationScheduler
    ) {
        self.bill = bill
        self.notificationScheduler = notificationScheduler
        _selectedCardID = State(initialValue: bill?.card?.id)
        let sourceMonth = bill?.billingMonth ?? Date()
        let calendar = Calendar.current
        _billingMonth = State(initialValue: calendar.date(
            from: calendar.dateComponents([.year, .month], from: sourceMonth)
        )!)
        _amountText = State(initialValue: bill.map { String(describing: $0.amount) } ?? "")
        _dueDate = State(initialValue: bill?.dueDate ?? Date())
        _note = State(initialValue: bill?.note ?? "")
    }

    var body: some View {
        Form {
            Section("账单信息") {
                Picker("信用卡", selection: $selectedCardID) {
                    Text("请选择").tag(UUID?.none)
                    ForEach(cards) { card in
                        Text(card.nickname.nilIfEmpty ?? card.bankName)
                            .tag(Optional(card.id))
                    }
                }
                .accessibilityIdentifier("bill.form.card")

                Picker("账单年份", selection: billingYear) {
                    ForEach(billingYears, id: \.self) { year in
                        Text(verbatim: "\(year) 年").tag(year)
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("bill.form.billingYear")

                Picker("账单月份", selection: billingMonthNumber) {
                    ForEach(1...12, id: \.self) { month in
                        Text("\(month) 月").tag(month)
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("bill.form.billingMonth")

                TextField("账单金额", text: $amountText)
                    .keyboardType(.decimalPad)
                    .accessibilityIdentifier("bill.form.amount")

                LabeledContent("已还金额") {
                    Text(currentPaidAmount.formatted(.number.precision(.fractionLength(0...BillInputRules.displayFractionDigits(for: currentPaidAmount)))))
                        .foregroundStyle(.secondary)
                }
                .accessibilityIdentifier("bill.form.paidAmount")

                DatePicker("应还日期", selection: $dueDate, displayedComponents: .date)
                    .accessibilityIdentifier("bill.form.dueDate")

                TextField("备注（可选）", text: $note, axis: .vertical)
                    .lineLimit(1...5)
                    .accessibilityIdentifier("bill.form.note")
            }

            if isSaving {
                Section {
                    ProgressView("正在同步还款提醒…")
                        .accessibilityIdentifier("bill.form.saving")
                }
            }
        }
        .navigationTitle(bill == nil ? "添加账单" : "编辑账单")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("取消") { dismiss() }
                    .disabled(isSaving)
                    .accessibilityIdentifier("bill.form.cancel")
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") { save() }
                    .disabled(isSaving)
                    .accessibilityIdentifier("bill.form.save")
            }
        }
        .onAppear {
            guard bill == nil, selectedCardID == nil, let card = cards.first else { return }
            selectedCardID = card.id
            updateDefaultDueDate()
        }
        .onChange(of: selectedCardID) { _, _ in
            if bill == nil { updateDefaultDueDate() }
        }
        .onChange(of: billingMonth) { _, _ in
            if bill == nil { updateDefaultDueDate() }
        }
        .interactiveDismissDisabled(isSaving)
        .navigationBarBackButtonHidden(isSaving)
        .alert("提示", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("好") { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "").accessibilityIdentifier("bill.form.error")
        }
        .alert(
            "提醒未生效",
            isPresented: Binding(
                get: { notificationWarning != nil },
                set: { if !$0 { notificationWarning = nil } }
            )
        ) {
            Button("好") {
                if dismissAfterWarning { dismiss() }
            }
        } message: {
            Text(notificationWarning ?? "")
        }
    }

    private func updateDefaultDueDate() {
        guard let card = cards.first(where: { $0.id == selectedCardID }) else { return }
        guard let calculatedDueDate = BillRules.defaultDueDate(
            billingMonth: billingMonth,
            statementDay: card.statementDay,
            dueDay: card.dueDay,
            calendar: .current
        ) else {
            errorMessage = "无法生成默认还款日，请手动选择日期。"
            return
        }
        dueDate = calculatedDueDate
    }

    private var billingYears: [Int] {
        let calendar = Calendar.current
        let current = calendar.component(.year, from: Date())
        let selected = calendar.component(.year, from: billingMonth)
        return Array((min(current, selected) - 10)...(max(current, selected) + 1))
    }

    private var billingYear: Binding<Int> {
        Binding(
            get: { Calendar.current.component(.year, from: billingMonth) },
            set: { setBillingMonth(year: $0) }
        )
    }

    private var billingMonthNumber: Binding<Int> {
        Binding(
            get: { Calendar.current.component(.month, from: billingMonth) },
            set: { setBillingMonth(month: $0) }
        )
    }

    private func setBillingMonth(year: Int? = nil, month: Int? = nil) {
        let calendar = Calendar.current
        let components = calendar.dateComponents([.year, .month], from: billingMonth)
        billingMonth = calendar.date(from: DateComponents(
            year: year ?? components.year,
            month: month ?? components.month,
            day: 1
        ))!
    }

    private func save() {
        errorMessage = nil
        notificationWarning = nil
        let card = cards.first(where: { $0.id == selectedCardID })

        do {
            let value = try BillDraft(
                amountText: amountText,
                paidAmountText: String(describing: currentPaidAmount),
                dueDate: dueDate,
                billingMonth: billingMonth,
                note: note,
                legacyAmount: bill?.amount
            ).validated(card: card)

            if let bill {
                try BillEditTransaction.perform(bill: bill, modelContext: modelContext) {
                    bill.card = card
                    bill.billingMonth = value.billingMonth
                    bill.amount = value.amount
                    bill.dueDate = value.dueDate
                    bill.note = value.note
                    bill.isEdited = true
                    bill.updatedAt = Date()
                    if bill.amountPending, value.amount > 0 { bill.amountPending = false }
                }
            } else {
                modelContext.insert(Bill(
                    billingMonth: value.billingMonth,
                    amount: value.amount,
                    dueDate: value.dueDate,
                    note: value.note,
                    card: card
                ))
                try modelContext.save()
            }
            isSaving = true
            Task {
                let reminderReport = await NotificationCoordinator(
                    modelContext: modelContext,
                    scheduler: notificationScheduler
                ).reconcile()
                isSaving = false
                if notificationScheduler.shouldPresentCapacityWarning(for: reminderReport) {
                    dismissAfterWarning = true
                    notificationWarning = "账单已保存，但\(reminderReport.capacityDescription)"
                } else if reminderReport.isSuccessful {
                    dismiss()
                } else {
                    dismissAfterWarning = true
                    notificationWarning = "账单已保存，提醒未生效"
                }
            }
        } catch let error as ValidationError {
            errorMessage = error.billMessage
        } catch let error as SensitiveReferenceError {
            errorMessage = error.errorDescription
        } catch {
            if bill == nil { modelContext.rollback() }
            errorMessage = "保存失败，输入内容仍保留，请稍后重试。"
        }
    }

    private var currentPaidAmount: Decimal {
        bill?.paidAmount ?? 0
    }
}

struct RepaymentSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    let bill: Bill
    let notificationScheduler: NotificationScheduler

    @State private var amountText = ""
    @State private var paidAt = Calendar.current.startOfDay(for: Date())
    @State private var note = ""
    @State private var errorMessage: String?
    @State private var postSaveWarning: String?
    @State private var postSaveWarningTitle = ""
    @State private var isSaving = false
    @State private var didSave = false
    @FocusState private var amountFocused: Bool
    @State private var isFullPayment = true

    var body: some View {
        Form {
            Section("本期账单") {
                LabeledContent("账单", value: bill.displayName)
                LabeledContent(
                    "到期日",
                    value: bill.dueDate.formatted(.dateTime.year().month().day().locale(Locale(identifier: "zh-Hans-CN")))
                )
                LabeledContent("本期金额", value: "¥\(bill.amount)")
                LabeledContent("已还金额", value: "¥\(bill.paidAmount)")
            }
            Section("还款信息") {
                LabeledContent("待还金额", value: "¥\(remaining)")
                    .accessibilityLabel("待还金额，\(spokenCurrency(remaining))")
                    .accessibilityIdentifier("bill.repayment.remaining")
                Picker("还款方式", selection: $isFullPayment) {
                    Text("全部还清").tag(true)
                    Text("部分还款").tag(false)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("bill.repayment.mode")
                if isFullPayment {
                    LabeledContent("本次还款金额", value: "¥\(remaining)")
                        .accessibilityLabel("本次还款金额，\(spokenCurrency(remaining))")
                        .accessibilityIdentifier("bill.repayment.fullAmount")
                } else {
                    TextField("本次还款金额", text: $amountText)
                        .keyboardType(.decimalPad)
                        .focused($amountFocused)
                        .accessibilityIdentifier("bill.repayment.amount")
                }
                DatePicker(
                    "还款日期",
                    selection: $paidAt,
                    in: ...Calendar.current.startOfDay(for: Date()),
                    displayedComponents: .date
                )
                .accessibilityIdentifier("bill.repayment.date")
                TextField("备注（可选）", text: $note, axis: .vertical)
                    .accessibilityIdentifier("bill.repayment.note")
                if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .accessibilityIdentifier("bill.repayment.error")
                }
            }
#if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-ui-testing"),
               ProcessInfo.processInfo.arguments.contains("-ui-enable-window-shield-test-trigger")
                || ProcessInfo.processInfo.arguments.contains("-ui-show-privacy-shield") {
                Section {
                    Button("测试：显示窗口隐私遮罩") {
                        NotificationCenter.default.post(
                            name: PrivacyShieldTestTrigger.showNotification,
                            object: nil
                        )
                    }
                    .accessibilityIdentifier("ui.trigger.windowShield")
                }
            }
#endif
            if isSaving {
                Section {
                    ProgressView("正在同步还款提醒…")
                        .accessibilityIdentifier("bill.repayment.saving")
                }
            }
        }
        .navigationTitle("记录还款")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("repayment.sheet")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("取消") { dismiss() }
                    .disabled(isSaving)
                    .accessibilityIdentifier("bill.repayment.cancel")
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") { save() }
                    .disabled(isSaving || didSave)
                    .accessibilityIdentifier("bill.repayment.save")
            }
        }
        .alert(
            postSaveWarningTitle,
            isPresented: Binding(
                get: { postSaveWarning != nil },
                set: {
                    if !$0 {
                        postSaveWarning = nil
                        postSaveWarningTitle = ""
                    }
                }
            )
        ) {
            Button("好") { dismiss() }
        } message: {
            Text(postSaveWarning ?? "")
        }
        .interactiveDismissDisabled(isSaving)
        .onAppear {
            amountText = String(describing: remaining)
            amountFocused = false
        }
        .onChange(of: isFullPayment) { _, full in
            amountText = full ? String(describing: remaining) : ""
            amountFocused = !full
        }
    }

    private var remaining: Decimal {
        BillRules.remaining(amount: bill.amount, paid: bill.paidAmount)
    }

    private func save() {
        guard !isSaving, !didSave else { return }
        errorMessage = nil
        let payment: Decimal
        if isFullPayment {
            payment = remaining
        } else if let partial = BillInputRules.decimal(from: amountText), partial > 0,
                  (BillInputRules.isAllowedNewAmount(partial) || partial == remaining) {
            payment = partial
        } else {
            errorMessage = "请输入大于 0 的还款金额，最多保留两位小数"
            return
        }
        guard payment <= remaining else {
            errorMessage = "还款金额不能超过待还金额"
            return
        }

        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                let result = try await PaymentRecordCoordinator(modelContext: modelContext)
                    .addAndReconcile(
                        to: bill,
                        amount: payment,
                        paidAt: paidAt,
                        note: note,
                        notificationScheduler: notificationScheduler
                    )
                didSave = true
                if result.postSaveReport.scheduleErrorMessage != nil {
                    postSaveWarningTitle = "账单更新失败"
                    postSaveWarning = "还款已记录，但下一期生成失败，重开 App 会自动补上。"
                } else if notificationScheduler.shouldPresentCapacityWarning(for: result.postSaveReport.notificationReport) {
                    postSaveWarningTitle = "部分提醒未安排"
                    postSaveWarning = "还款已记录，但\(result.postSaveReport.notificationReport.capacityDescription)"
                } else if !result.postSaveReport.notificationReport.isSuccessful {
                    postSaveWarningTitle = "提醒未生效"
                    postSaveWarning = "还款已记录，提醒未生效"
                } else {
                    dismiss()
                }
            } catch let error as PaymentRecordError {
                errorMessage = error.errorDescription ?? "还款未保存，请稍后重试。"
            } catch let error as SensitiveReferenceError {
                errorMessage = error.errorDescription
            } catch {
                errorMessage = "还款未保存，请稍后重试。"
            }
        }
    }
}

private func spokenCurrency(_ amount: Decimal) -> String {
    "人民币 \(amount.formatted(.number.precision(.fractionLength(0...BillInputRules.displayFractionDigits(for: amount))))) 元"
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
}

private extension ValidationError {
    var billMessage: String {
        switch self {
        case .invalidAmount:
            "请输入有效金额，最多保留两位小数"
        case .negativeAmount:
            "金额不能小于 0"
        case .paidAmountExceedsAmount:
            "已还金额不能超过账单金额"
        case .invalidDate:
            "日期无效，请重新选择"
        default:
            "请检查输入内容"
        }
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}

// MARK: - 添加账单流程（分段选择 → 图标网格 → 计划表单）

struct AddBillFlowView: View {
    @Environment(\.dismiss) private var dismiss
    let notificationScheduler: NotificationScheduler
    var onFinish: () -> Void

    @State private var destination: BillEntry?

    private let columns = [GridItem(.adaptive(minimum: 140), spacing: 12)]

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
            VStack(alignment: .leading, spacing: 16) {
                Text("选择账单类型")
                    .font(.title3.bold())
                    .padding(.horizontal)
                    .padding(.top, 24)

                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(entries) { entry in
                        Button {
                            destination = entry
                        } label: {
                            entryCell(entry)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("bill.category.\(entry.category.rawValue)")
                    }
                }
                .padding(.horizontal)

                Button {
                    destination = customEntry
                } label: {
                    HStack(spacing: 12) {
                        BillCategoryIcon(category: .custom)
                        Text(customEntry.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(12)
                    .background(
                        Color(.secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 16)
                    )
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity)
                .padding(.horizontal)
                .accessibilityIdentifier("bill.category.custom")

                Spacer(minLength: 0)
            }
        }
        .contentMargins(.bottom, 24, for: .scrollContent)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func entryCell(_ entry: BillEntry) -> some View {
        HStack(spacing: 12) {
            BillCategoryIcon(category: entry.category)
            Text(entry.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private var entries: [BillEntry] {
        [
            BillEntry(title: "信用卡", kind: .creditCard, category: .creditCard),
            BillEntry(title: "手机话费", kind: .life, category: .phone),
            BillEntry(title: "宽带费", kind: .life, category: .broadband),
            BillEntry(title: "房租", kind: .life, category: .rent),
            BillEntry(title: "房贷", kind: .life, category: .mortgage),
            BillEntry(title: "车贷", kind: .life, category: .carLoan),
            BillEntry(title: "物业费", kind: .life, category: .property),
            BillEntry(title: "保险费", kind: .life, category: .insurance)
        ]
    }

    private var customEntry: BillEntry {
        BillEntry(title: "自定义账单", kind: .life, category: .custom)
    }
}

struct BillEntry: Identifiable, Hashable {
    let title: String
    let kind: BillKind
    let category: BillCategory

    var id: String { "\(kind.rawValue).\(category.rawValue)" }

    static func == (lhs: BillEntry, rhs: BillEntry) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

// MARK: - 账单计划表单（新建 / 编辑）

struct BillPlanFormView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \CreditCard.nickname) private var cards: [CreditCard]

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
    @State private var showDatePicker = false
    @State private var recurrenceUnit: RecurrenceUnit
    @State private var recurrenceInterval: Int
    @State private var reminderOffset: Int
    @State private var reminderTime: Date
    @State private var bankCardNumber: String
    @State private var payeeName: String
    @State private var note: String
    @State private var errorMessage: String?
    @State private var postSaveWarning: String?
    @State private var isSaving = false
    /// 信用卡账单日；0 表示未设置，不催填。
    @State private var statementDay: Int
    @State private var showsMoreInfo: Bool
    /// 总期数；空 = 不限期。
    @State private var occurrenceLimitText: String
    @FocusState private var isOccurrenceLimitFocused: Bool
    @State private var showsLimitReductionConfirm = false
    @State private var futureRecalculationCount = 0
    @State private var noLongerGeneratedCount = 0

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
        _title = State(initialValue: copying ? "\(source?.title ?? config.defaultName) 副本" : (source?.title ?? config.defaultName))
        _selectedCardID = State(initialValue: copying ? nil : source?.card?.id)
        _amountText = State(initialValue: source?.fixedAmount.map { String(describing: $0) } ?? "")
        _amountMode = State(initialValue: source?.amountMode ?? .perOccurrence)
        _startDate = State(initialValue: copying ? Date() : (source?.startDate ?? Date()))
        _recurrenceUnit = State(initialValue: source?.recurrenceUnit ?? config.recurrence)
        _recurrenceInterval = State(initialValue: source.map { max(1, $0.recurrenceInterval) } ?? 1)
        _occurrenceLimitText = State(initialValue: source?.occurrenceLimit.map(String.init) ?? "")
        _reminderOffset = State(initialValue: source?.reminderOffsets.first ?? ReminderDefaults.offset)
        let calendar = Calendar.current
        _reminderTime = State(initialValue: calendar.date(
            from: DateComponents(
                hour: source?.reminderHour ?? ReminderDefaults.hour,
                minute: source?.reminderMinute ?? ReminderDefaults.minute
            )
        ) ?? Date())
        _bankCardNumber = State(initialValue: source?.bankCardNumber ?? "")
        _payeeName = State(initialValue: source?.payeeName ?? "")
        _note = State(initialValue: source?.note ?? "")
        _showsMoreInfo = State(initialValue:
            !(source?.bankCardNumber ?? "").isEmpty
                || !(source?.payeeName ?? "").isEmpty
                || !(source?.note ?? "").isEmpty
        )
        let existingDay = source?.card?.statementDay
        if let existingDay, PlanStatementCard.validDays.contains(existingDay) {
            _statementDay = State(initialValue: existingDay)
        } else {
            _statementDay = State(initialValue: 0)
        }
    }

    var body: some View {
        Form {
            mainSection
            reminderSection
            advancedSection
            if let errorMessage {
                Section {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .accessibilityIdentifier("plan.form.error")
                }
            }
        }
        .navigationTitle(navigationTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("完成") {
                    isOccurrenceLimitFocused = false
                }
            }
        }
        .safeAreaInset(edge: .bottom) { saveButton }
        .alert(
            "保存未完全生效",
            isPresented: Binding(
                get: { postSaveWarning != nil },
                set: { if !$0 { postSaveWarning = nil } }
            )
        ) {
            Button("好") { finish() }
        } message: {
            Text(postSaveWarning ?? "")
        }
        .alert("调整总期数？", isPresented: $showsLimitReductionConfirm) {
            Button("继续保存", role: .destructive) { save(skipLimitReductionWarning: true) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将重新计算 \(futureRecalculationCount) 笔尚未操作的未来账期，其中 \(noLongerGeneratedCount) 笔超出新总期数，不再生成。已到期、已编辑、已跳过或已有还款记录的账期会保留。")
        }
        .interactiveDismissDisabled(isSaving)
    }

    private var navigationTitle: String {
        if plan != nil { return "编辑计划规则" }
        if isCopy { return "复制账单计划" }
        return category == .custom ? "自定义账单" : category.title
    }

    private var mainSection: some View {
        Section {
            fieldRow("账单名称") {
                TextField("请输入账单名称", text: $title)
                    .multilineTextAlignment(.trailing)
                    .accessibilityIdentifier("plan.form.title")
            }
            if kind == .creditCard {
                Picker("金额规则", selection: $amountMode) {
                    Text("每期单独填写").tag(AmountMode.perOccurrence)
                    Text("每期固定金额").tag(AmountMode.fixed)
                }
                .accessibilityIdentifier("plan.form.amountMode")
            }
            if kind != .creditCard || plan == nil || amountMode == .fixed {
                fieldRow(kind == .creditCard
                         ? (amountMode == .fixed ? "每期固定金额" : "首期金额（选填）")
                         : "每期金额") {
                    TextField("请输入金额", text: $amountText)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                        .accessibilityIdentifier("plan.form.amount")
                }
            }
            Button {
                withAnimation { showDatePicker.toggle() }
            } label: {
                HStack {
                    Text(kind == .creditCard ? "首次还款日" : "首次到期日").foregroundStyle(.primary)
                    Spacer()
                    Text(dateText(startDate)).foregroundStyle(.secondary)
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("plan.form.startDate")
            if showDatePicker {
                DatePicker("", selection: $startDate, displayedComponents: .date)
                    .datePickerStyle(.wheel)
                    .labelsHidden()
                    .environment(\.locale, Locale(identifier: "zh-Hans-CN"))
            }
            recurrenceRow
            if recurrenceUnit != .none {
                fieldRow("总期数（选填）") {
                    TextField("不限期", text: $occurrenceLimitText)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .focused($isOccurrenceLimitFocused)
                        .accessibilityIdentifier("plan.form.occurrenceLimit")
                }
                if let expectedLastOccurrenceDate {
                    Text("共 \(occurrenceLimitText.trimmingCharacters(in: .whitespacesAndNewlines)) 期，预计最后一期：\(dateText(expectedLastOccurrenceDate))")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("plan.form.expectedFinalDate")
                }
            }
            if kind == .creditCard {
                statementDayRow
            }
        } footer: {
            if kind == .creditCard {
                if amountMode == .fixed {
                    Text("以后每期自动使用这个金额。每月金额不同时，请选「每期单独填写」。修改计划规则不会改动已有的历史账期。")
                } else if plan == nil {
                    Text("首期金额只用于首次还款日对应的账期，以后每期单独补填。留空可稍后填写；设置账单日后，出账当天和第 1、3 天会催填，补完自动停止。")
                } else {
                    Text("请到各期账单详情填写金额；这里仅修改以后账期的规则。设置账单日后，出账当天和第 1、3 天会催填，补完自动停止。")
                }
            } else {
                Text("「每期金额」留空 = 每期到期时再填（账单会显示为「待补金额」），适合每月金额不固定的账单。")
            }
        }
    }

    private func dateText(_ date: Date) -> String {
        date.formatted(
            .dateTime.year().month(.twoDigits).day(.twoDigits)
                .locale(Locale(identifier: "zh-Hans-CN"))
        )
    }

    private var recurrenceOptions: [(label: String, unit: RecurrenceUnit, interval: Int)] {
        var options: [(String, RecurrenceUnit, Int)] = [("仅一次", .none, 1)]
        for n in 1...11 {
            options.append((n == 1 ? "每月" : "每\(n)月", .month, n))
        }
        options.append(("每年", .year, 1))
        return options
    }

    private var currentRecurrenceLabel: String {
        switch recurrenceUnit {
        case .none: "仅一次"
        case .month: recurrenceInterval == 1 ? "每月" : "每\(recurrenceInterval)月"
        case .year: "每年"
        default: recurrenceInterval == 1 ? "每\(recurrenceUnit.unitName)" : "每\(recurrenceInterval)\(recurrenceUnit.unitName)"
        }
    }

    private var statementDayRow: some View {
        HStack {
            Text("账单日")
            Spacer()
            Picker("账单日", selection: $statementDay) {
                Text("未设置").tag(0)
                ForEach(Array(PlanStatementCard.validDays), id: \.self) { day in
                    Text("每月\(day)日").tag(day)
                }
            }
            .labelsHidden()
            .accessibilityIdentifier("plan.form.statementDay")
        }
    }

    private var recurrenceRow: some View {
        HStack {
            Text("还款周期")
            Spacer()
            Menu {
                ForEach(recurrenceOptions.indices, id: \.self) { index in
                    let option = recurrenceOptions[index]
                    Button(option.label) {
                        recurrenceUnit = option.unit
                        recurrenceInterval = option.interval
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(currentRecurrenceLabel)
                    Image(systemName: "chevron.right").font(.caption2)
                }
            }
            .accessibilityIdentifier("plan.form.recurrence")
        }
    }

    private var reminderSection: some View {
        Section("提醒设置") {
            HStack {
                Text("提醒时间")
                Spacer()
                Menu {
                    ForEach(0...10, id: \.self) { offset in
                        Button(reminderOffsetLabel(offset)) { reminderOffset = offset }
                    }
                } label: {
                    Text(reminderOffsetLabel(reminderOffset))
                }
                .accessibilityIdentifier("plan.form.reminderOffset")
                DatePicker("", selection: $reminderTime, displayedComponents: .hourAndMinute)
                    .labelsHidden()
                    .accessibilityIdentifier("plan.form.reminderTime")
            }
        }
    }

    private var advancedSection: some View {
        Section {
            DisclosureGroup("更多信息（选填）", isExpanded: $showsMoreInfo) {
                if let field1 = category.formConfig.field1 {
                    fieldRow("\(field1.label)（选填）") {
                        TextField(field1.placeholder, text: $bankCardNumber)
                            .keyboardType(field1.numeric ? .numberPad : .default)
                            .multilineTextAlignment(.trailing)
                            .accessibilityIdentifier("plan.form.bankCard")
                            .onChange(of: bankCardNumber) { _, newValue in
                                // 仅数字字段实时剥除非 ASCII 数字；宽带/保险/自定义保留中间空格
                                let sanitized = SensitiveReferenceFormatter.sanitizeLiveInput(
                                    newValue,
                                    category: category
                                )
                                if sanitized != newValue {
                                    bankCardNumber = sanitized
                                }
                            }
                    }
                }
                if let field2 = category.formConfig.field2 {
                    fieldRow("\(field2.label)（选填）") {
                        TextField(field2.placeholder, text: $payeeName)
                            .multilineTextAlignment(.trailing)
                            .accessibilityIdentifier("plan.form.payee")
                    }
                }
                fieldRow("备注（选填）") {
                    TextField(
                        "备注不超过\(SensitiveReferenceFormatter.noteMaxLength)个字",
                        text: $note
                    )
                    .multilineTextAlignment(.trailing)
                    .accessibilityIdentifier("plan.form.note")
                }
            }
        }
    }

    private func fieldRow<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack {
            Text(label)
            Spacer()
            content()
        }
    }

    private var saveButton: some View {
        Button(action: { save() }) {
            Text(isSaving ? "正在保存…" : "保存")
                .font(.headline)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .background(Color.blue, in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .disabled(isSaving)
        .padding(.horizontal)
        .padding(.bottom, 8)
        .accessibilityIdentifier("plan.form.save")
    }

    private func save(skipLimitReductionWarning: Bool = false) {
        errorMessage = nil
        let components = Calendar.current.dateComponents([.hour, .minute], from: reminderTime)
        let resolvedAmountMode: AmountMode = kind == .creditCard ? amountMode
            : (amountText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .perOccurrence : .fixed)
        do {
            let values = try BillPlanDraft(
                title: title,
                kind: kind,
                category: category,
                amountMode: resolvedAmountMode,
                amountText: kind == .creditCard && plan != nil && resolvedAmountMode == .perOccurrence
                    ? "" : amountText,
                startDate: startDate,
                recurrenceUnit: recurrenceUnit,
                intervalText: String(recurrenceInterval),
                reminderOffsets: [reminderOffset],
                reminderHour: components.hour ?? 9,
                reminderMinute: components.minute ?? 0,
                cardID: selectedCardID,
                note: note,
                occurrenceLimitText: occurrenceLimitText,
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
                    occurrenceLimit: values.occurrenceLimit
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
                        try coordinator.replaceFutureInstances(
                            for: editedPlan,
                            from: Date(),
                            applyFields: applyEditedFields
                        )
                    } else if let createdPlan {
                        try coordinator.installNewPlan(
                            createdPlan,
                            asOf: Date(),
                            initialAmount: resolvedAmountMode == .perOccurrence
                                ? BillInputRules.decimal(from: amountText) : nil
                        )
                    }
                } catch {
                    // 单次 save 失败：coordinator 已整体回滚，计划字段与账期都恢复；输入仍在表单里
                    isSaving = false
                    errorMessage = (error as? ScheduleIntegrityError)?.errorDescription
                        ?? "保存失败，输入内容仍保留，请稍后重试。"
                    return
                }
                let reminderErrors = await NotificationCoordinator(
                    modelContext: modelContext,
                    scheduler: notificationScheduler
                ).reconcile()
                isSaving = false
                if notificationScheduler.shouldPresentCapacityWarning(for: reminderErrors) {
                    postSaveWarning = "计划已保存，但\(reminderErrors.capacityDescription)"
                    return
                }
                guard reminderErrors.isSuccessful else {
                    postSaveWarning = "计划已保存，但提醒未生效，请稍后重试。"
                    return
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

    private func finish() {
        if let onFinish { onFinish() } else { dismiss() }
    }

    private var expectedLastOccurrenceDate: Date? {
        let trimmedLimit = occurrenceLimitText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard recurrenceUnit != .none,
              let limit = Int(trimmedLimit),
              (1...600).contains(limit) else { return nil }

        let calendar = Calendar.current
        if let plan,
           let existing = plan.bills.first(where: {
               $0.occurrenceIndex == limit - 1
                   && !isCleanFutureOccurrence($0, today: calendar.startOfDay(for: Date()), calendar: calendar)
           }) {
            return existing.scheduledDueDate
        }
        let rule = RecurrenceRule(startDate: startDate, unit: recurrenceUnit, interval: recurrenceInterval)
        let today = calendar.startOfDay(for: Date())
        let base: Int
        let effectiveDate: Date
        if let plan {
            let retained = plan.bills.filter { !isCleanFutureOccurrence($0, today: today, calendar: calendar) }
            base = (retained.map(\.occurrenceIndex).filter { $0 >= 0 }.max() ?? -1) + 1
            let latestRetainedFuture = retained
                .map { calendar.startOfDay(for: $0.scheduledDueDate) }
                .filter { $0 > today }
                .max()
            let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) ?? today
            effectiveDate = max(tomorrow, latestRetainedFuture.flatMap {
                calendar.date(byAdding: .day, value: 1, to: $0)
            } ?? tomorrow)
        } else {
            base = 0
            effectiveDate = startDate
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
        let cleanFuture = plan.bills.filter { isCleanFutureOccurrence($0, today: today, calendar: calendar) }
        return (
            recalculated: cleanFuture.count,
            noLongerGenerated: cleanFuture.filter { $0.occurrenceIndex >= newLimit }.count
        )
    }

    private func isCleanFutureOccurrence(_ bill: Bill, today: Date, calendar: Calendar) -> Bool {
        calendar.startOfDay(for: bill.scheduledDueDate) > today
            && !bill.isEdited
            && !bill.isSkipped
            && bill.paidAmount == 0
            && bill.payments.isEmpty
    }

    private func reminderOffsetLabel(_ offset: Int) -> String {
        offset == 0 ? "当天" : "提前\(offset)天"
    }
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
    static let lifeCategories: [BillCategory] = [.phone, .broadband, .rent, .property, .insurance, .mortgage, .carLoan, .custom]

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
        case .emptyBillName: "请输入账单名称"
        case .invalidRecurrenceInterval: "间隔请填 1 到 999"
        case .invalidReminderTime: "提醒时间无效"
        case .invalidAmount: "请输入有效金额，最多保留两位小数"
        case .negativeAmount: "金额不能小于 0"
        case .invalidOccurrenceLimit: "总期数请填 1 到 600，不限期请留空"
        case .invalidDate: "日期无效，请重新选择"
        default: "请检查输入内容"
        }
    }
}

// MARK: - 待补金额：只问一个数

struct PendingAmountFillSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    let bill: Bill
    let notificationScheduler: NotificationScheduler

    @State private var amountText = ""
    @State private var errorMessage: String?
    @State private var isSaving = false
    @FocusState private var amountFocused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("本期应还金额", text: $amountText)
                        .keyboardType(.decimalPad)
                        .focused($amountFocused)
                        .accessibilityIdentifier("bill.fill.amount")
                } header: {
                    Text(bill.displayName)
                } footer: {
                    Text("只填本期金额。保存后停止出账催填，还款日提醒仍按原设置。")
                }
                if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .accessibilityIdentifier("bill.fill.error")
                }
            }
            .navigationTitle("补充金额")
            .navigationBarTitleDisplayMode(.inline)
            .accessibilityIdentifier("amount.fill.sheet")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .disabled(isSaving)
                        .accessibilityIdentifier("bill.fill.save")
                }
            }
        }
        .onAppear { amountFocused = true }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }

    private func save() {
        errorMessage = nil
        guard let amount = BillInputRules.decimal(from: amountText), amount > 0,
              BillInputRules.isAllowedNewAmount(amount) else {
            errorMessage = "请输入大于 0 的金额，最多保留两位小数"
            return
        }
        do {
            try BillEditTransaction.perform(bill: bill, modelContext: modelContext) {
                bill.amount = amount
                bill.amountPending = false
                bill.isEdited = true
                bill.updatedAt = Date()
            }
            isSaving = true
            Task {
                do {
                    try BillPlanCoordinator(modelContext: modelContext).reconcile()
                } catch {
                    isSaving = false
                    errorMessage = "已保存，但账单更新失败，请重开 App 后再试。"
                    return
                }
                let report = await NotificationCoordinator(
                    modelContext: modelContext,
                    scheduler: notificationScheduler
                ).reconcile()
                isSaving = false
                if notificationScheduler.shouldPresentCapacityWarning(for: report) {
                    errorMessage = "已保存，但\(report.capacityDescription)"
                    return
                }
                guard report.isSuccessful else {
                    errorMessage = "已保存，但提醒未生效，请稍后重试。"
                    return
                }
                dismiss()
            }
        } catch let error as ValidationError {
            errorMessage = error.billMessage
        } catch let error as SensitiveReferenceError {
            errorMessage = error.errorDescription
        } catch {
            errorMessage = "保存失败，请稍后重试。"
        }
    }
}

// MARK: - 单期金额编辑（详情页「修改」）

struct BillAmountEditSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    let bill: Bill
    let notificationScheduler: NotificationScheduler

    @State private var amountText: String
    @State private var dueDate: Date
    @State private var note: String
    @State private var errorMessage: String?
    @State private var isSaving = false

    init(bill: Bill, notificationScheduler: NotificationScheduler) {
        self.bill = bill
        self.notificationScheduler = notificationScheduler
        _amountText = State(initialValue: bill.amountPending ? "" : String(describing: bill.amount))
        _dueDate = State(initialValue: bill.dueDate)
        _note = State(initialValue: bill.note ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("本期金额") {
                    TextField("本期金额", text: $amountText)
                        .keyboardType(.decimalPad)
                        .accessibilityIdentifier("bill.edit.amount")
                    LabeledContent("已还金额") {
                        Text(bill.paidAmount.formatted(.number.precision(.fractionLength(0...BillInputRules.displayFractionDigits(for: bill.paidAmount)))))
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityIdentifier("bill.edit.paid")
                }
                Section("本期日期") {
                    DatePicker("到期日", selection: $dueDate, displayedComponents: .date)
                        .accessibilityIdentifier("bill.edit.dueDate")
                }
                Section("备注") {
                    TextField("备注（可选）", text: $note, axis: .vertical)
                        .lineLimit(1...5)
                        .accessibilityIdentifier("bill.edit.note")
                }
#if DEBUG
                if ProcessInfo.processInfo.arguments.contains("-ui-testing"),
                   ProcessInfo.processInfo.arguments.contains("-ui-enable-window-shield-test-trigger")
                    || ProcessInfo.processInfo.arguments.contains("-ui-show-privacy-shield") {
                    Section {
                        Button("测试：显示窗口隐私遮罩") {
                            NotificationCenter.default.post(
                                name: PrivacyShieldTestTrigger.showNotification,
                                object: nil
                            )
                        }
                        .accessibilityIdentifier("ui.trigger.windowShield")
                    }
                }
#endif
            }
            .navigationTitle("修改本期账单")
            .navigationBarTitleDisplayMode(.inline)
            .accessibilityIdentifier("amount.edit.sheet")
            .interactiveDismissDisabled(isSaving)
            .alert("提示", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("好") { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "").accessibilityIdentifier("bill.edit.error")
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .disabled(isSaving)
                }
            }
        }
    }

    private func save() {
        errorMessage = nil
        guard let amount = BillInputRules.decimal(from: amountText), amount >= 0,
              (BillInputRules.isAllowedNewAmount(amount) || amount == bill.amount) else {
            errorMessage = "请输入有效金额，最多保留两位小数"
            return
        }
        guard amount >= bill.paidAmount else {
            errorMessage = "账单金额不能低于已还金额"
            return
        }

        do {
            try BillEditTransaction.perform(bill: bill, modelContext: modelContext) {
                bill.amount = amount
                bill.amountPending = false
                bill.dueDate = Calendar.current.startOfDay(for: dueDate)
                bill.isEdited = true
                bill.note = note
                bill.updatedAt = Date()
            }
            isSaving = true
            Task {
                defer { isSaving = false }
                do {
                    try BillPlanCoordinator(modelContext: modelContext).reconcile()
                } catch {
                    errorMessage = "已保存，但账单更新失败，请重开 App 后再试。"
                    return
                }
                let reminderErrors = await NotificationCoordinator(
                    modelContext: modelContext,
                    scheduler: notificationScheduler
                ).reconcile()
                if notificationScheduler.shouldPresentCapacityWarning(for: reminderErrors) {
                    errorMessage = "已保存，但\(reminderErrors.capacityDescription)"
                    return
                }
                guard reminderErrors.isSuccessful else {
                    errorMessage = "已保存，但提醒未生效，请稍后重试。"
                    return
                }
                dismiss()
            }
        } catch let error as ValidationError {
            errorMessage = error.billMessage
        } catch let error as SensitiveReferenceError {
            errorMessage = error.errorDescription
        } catch {
            errorMessage = "保存失败，请稍后重试。"
        }
    }
}

// MARK: - 计划详情与单期操作

private func installmentProgressText(
    _ plan: BillPlan,
    now: Date = Date(),
    calendar: Calendar = .current
) -> String? {
    guard plan.recurrenceUnit != .none, let limit = plan.occurrenceLimit else { return nil }
    let inRange = plan.bills.filter { (0..<limit).contains($0.occurrenceIndex) }
    let open = plan.bills
        .filter { !$0.isSkipped && ($0.amountPending || BillRules.remaining(amount: $0.amount, paid: $0.paidAmount) > 0) }
        .min { $0.dueDate < $1.dueDate }

    if let open {
        guard (0..<limit).contains(open.occurrenceIndex) else {
            return "有保留账期待处理"
        }
        let number = min(limit, max(1, open.occurrenceIndex + 1))
        return number == limit
            ? "第 \(number)/\(limit) 期 · 最后一期待处理"
            : "第 \(number)/\(limit) 期 · 进行中"
    }
    let expectedIndexes = Set(0..<limit)
    let generatedIndexes = Set(inRange.map(\.occurrenceIndex))
    guard plan.hasGeneratedLastOccurrence, generatedIndexes == expectedIndexes else {
        return "进行中 · 共 \(limit) 期"
    }
    return inRange.contains(where: \.isSkipped)
        ? "共 \(limit) 期 · 账期已结束（含跳过）"
        : "共 \(limit) 期 · 已全部结清"
}

struct BillPlanDetailView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Query private var storedPlans: [BillPlan]
    let plan: BillPlan
    let notificationScheduler: NotificationScheduler
    private let planID: UUID

    private let calendar = Calendar.current
    @State private var repaymentBill: Bill?
    @State private var editPlan = false
    @State private var copyPlan = false
    @State private var showDeleteConfirm = false
    @State private var showStopConfirm = false
    @State private var isStopping = false
    @State private var message: String?

    init(plan: BillPlan, notificationScheduler: NotificationScheduler) {
        self.plan = plan
        self.notificationScheduler = notificationScheduler
        planID = plan.id
    }

    // ponytail: 存活检查线性扫描计划；数量显著增大后再提供稳定 ID 索引。
    // 不在嵌套详情初始化动态 Query：iOS 27 实测会反复刷新视图。
    private var isPlanAvailable: Bool { storedPlans.contains { $0.id == planID } }

    private var today: Date { calendar.startOfDay(for: Date()) }

    /// 当前待处理期固定在首项，剩余账期维持到期日倒序，方便查看未来安排。
    private var sortedBills: [Bill] {
        let openID = openBill?.id
        return plan.bills.sorted { lhs, rhs in
            if lhs.id == openID { return rhs.id != openID }
            if rhs.id == openID { return false }
            if lhs.dueDate != rhs.dueDate { return lhs.dueDate > rhs.dueDate }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    /// 当前未结清的那一期（最早的一期）
    private var openBill: Bill? {
        plan.bills
            .filter { !$0.isSkipped
                && ($0.amountPending || BillRules.remaining(amount: $0.amount, paid: $0.paidAmount) > 0) }
            .min { $0.dueDate < $1.dueDate }
    }

    var body: some View {
        Group {
            if isPlanAvailable {
                planContent
            } else {
                Color.clear
            }
        }
        .onChange(of: isPlanAvailable) { _, available in
            if !available { dismiss() }
        }
    }

    private var planContent: some View {
        ScrollView {
            VStack(spacing: 0) {
                header
                noteStrip
                periodList
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(plan.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("编辑计划规则") { editPlan = true }
                    Button("复制计划") { copyPlan = true }
                    if plan.isActive {
                        Button("停止计划", role: .destructive) { showStopConfirm = true }
                    }
                    Button("删除", role: .destructive) { showDeleteConfirm = true }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .accessibilityLabel("账单计划操作")
                .accessibilityIdentifier("plan.detail.menu")
                .disabled(isStopping)
            }
        }
        .navigationDestination(isPresented: $editPlan) {
            BillPlanFormView(plan: plan, notificationScheduler: notificationScheduler)
        }
        .navigationDestination(isPresented: $copyPlan) {
            BillPlanFormView(plan: plan, copying: true, notificationScheduler: notificationScheduler)
        }
        .alert("删除账单", isPresented: $showDeleteConfirm) {
            Button("删除", role: .destructive) { deletePlan() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将删除该账单及其全部记录，无法恢复")
        }
        .alert("停止计划？", isPresented: $showStopConfirm) {
            Button("停止计划", role: .destructive) { stopPlan() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("不再生成后续账单，并移除尚未操作的未来账期及其提醒。已到期账单、修改或跳过的记录、还款流水都会保留，未结清欠款仍会提醒。")
        }
        .safeAreaInset(edge: .bottom) { bottomBar }
        .sheet(item: $repaymentBill) { bill in
            NavigationStack {
                RepaymentSheet(bill: bill, notificationScheduler: notificationScheduler)
            }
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

    private var header: some View {
        VStack(alignment: .leading, spacing: 18) {
            if !plan.isActive {
                Text("计划已停止 · 历史和未结清账单保留")
                    .font(.footnote)
                    .foregroundStyle(.white)
                    .accessibilityIdentifier("plan.detail.stopped")
            }
            Button { editPlan = true } label: {
                HStack(spacing: 6) {
                    Text(
                        SensitiveReferenceFormatter.displayText(
                            plan.bankCardNumber,
                            category: plan.category
                        )
                    )
                    // 与可见文案一致（已脱敏）；避免 accessibilityLabel 与 UI 测试读到不同字符串
                    .accessibilityLabel(
                        SensitiveReferenceFormatter.displayText(
                            plan.bankCardNumber,
                            category: plan.category
                        )
                    )
                    .accessibilityIdentifier("plan.detail.reference")
                    Image(systemName: "square.and.pencil")
                }
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.85))
            }
            .disabled(isStopping)
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(headerStatusText)
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.8))
                    Text(headerAmountText)
                        .font(.system(size: 34, weight: .bold))
                        .foregroundStyle(.white)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 6) {
                    if let due = openBill?.dueDate {
                        Text("还款日: \(shortDate(due))")
                    }
                    Text("还款周期: \(recurrenceText)")
                    if plan.recurrenceUnit != .none, let limit = plan.occurrenceLimit {
                        Text("共 \(limit) 期")
                            .accessibilityIdentifier("plan.detail.occurrenceLimit")
                        if let progress = installmentProgressText(plan, now: Date(), calendar: calendar) {
                            Text(progress)
                                .accessibilityIdentifier("plan.detail.installmentProgress")
                        }
                    }
                }
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.8))
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(
                colors: [Color(red: 0.38, green: 0.44, blue: 0.52), Color(red: 0.30, green: 0.35, blue: 0.43)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
        )
    }

    private var noteStrip: some View {
        HStack {
            Text("备注信息: \(plan.note?.nilIfEmpty ?? "暂无")")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .background(Color(.secondarySystemBackground))
    }

    private var periodList: some View {
        LazyVStack(spacing: 0) {
            ForEach(sortedBills) { bill in
                NavigationLink {
                    BillOccurrenceDetailView(
                        bill: bill,
                        notificationScheduler: notificationScheduler
                    )
                } label: {
                    periodRow(bill)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("plan.detail.instance")
                Divider().padding(.leading, 20)
            }
        }
        .background(Color(.systemBackground))
    }

    @ViewBuilder
    private func periodRow(_ bill: Bill) -> some View {
        let isOpen = bill.id == openBill?.id
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(calendar.component(.month, from: bill.dueDate))月\(isOpen ? "应还" : "")")
                    .font(.title3.weight(.medium))
                Text(verbatim: "\(calendar.component(.year, from: bill.dueDate))年")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(bill.amountPending ? "待填写" : amountText(bill.amount))
                    .font(.title3.weight(.medium))
                periodStatus(bill, isOpen: isOpen)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func periodStatus(_ bill: Bill, isOpen: Bool) -> some View {
        if bill.isSkipped {
            Text("已跳过")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } else {
            let status = BillRules.status(
                amount: bill.amount,
                paid: bill.paidAmount,
                dueDate: bill.dueDate,
                now: Date(),
                calendar: calendar,
                amountPending: bill.amountPending
            )
            HStack(spacing: 4) {
                Text(periodStatusTitle(status))
                    .font(.footnote)
                    .foregroundStyle(periodStatusColor(status))
                if isOpen {
                    Text("· 查看").font(.footnote).foregroundStyle(.blue)
                }
            }
        }
    }

    private func periodStatusTitle(_ status: BillStatus) -> String {
        switch status {
        case .pendingAmount: "待补金额"
        case .unpaid: "待还"
        case .partial: "部分已还"
        case .paid: "已还清"
        case .overdue: "已逾期"
        }
    }

    private func periodStatusColor(_ status: BillStatus) -> Color {
        switch status {
        case .paid: .secondary
        case .overdue: .red
        case .partial, .pendingAmount: .orange
        case .unpaid: .primary
        }
    }

    private var bottomBar: some View {
        Button { repaymentBill = openBill } label: {
            Text("记录还款")
                .font(.headline)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .background(repaymentDisabled ? Color.gray : Color.blue, in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .disabled(repaymentDisabled)
        .accessibilityIdentifier("plan.detail.repay")
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
    }

    /// 待补金额（金额未填）时禁止还款，避免按 0 元结清，引导用户先「修改」填金额。
    private var repaymentDisabled: Bool {
        openBill == nil || openBill?.amountPending == true
    }

    private var headerStatusText: String {
        guard let bill = openBill else { return "已全部还清" }
        let days = calendar.dateComponents([.day], from: today, to: calendar.startOfDay(for: bill.dueDate)).day ?? 0
        if days > 0 { return "\(days)天后到期" }
        if days == 0 { return "今天到期" }
        return "已逾期\(-days)天"
    }

    private var headerAmountText: String {
        guard let bill = openBill else { return amountText(0) }
        if bill.amountPending { return "待填写" }
        return amountText(BillRules.remaining(amount: bill.amount, paid: bill.paidAmount))
    }

    private var recurrenceText: String {
        switch plan.recurrenceUnit {
        case .none: "仅一次"
        case .day: plan.recurrenceInterval == 1 ? "每天一次" : "每\(plan.recurrenceInterval)天一次"
        case .week: plan.recurrenceInterval == 1 ? "每周一次" : "每\(plan.recurrenceInterval)周一次"
        case .month: plan.recurrenceInterval == 1 ? "每月一次" : "每\(plan.recurrenceInterval)月一次"
        case .year: "每年一次"
        }
    }

    private func amountText(_ value: Decimal) -> String {
        value.formatted(.number.precision(.fractionLength(0...BillInputRules.displayFractionDigits(for: value))).grouping(.automatic))
    }

    private func shortDate(_ date: Date) -> String {
        let parts = calendar.dateComponents([.month, .day], from: date)
        return String(format: "%02d.%02d", parts.month ?? 0, parts.day ?? 0)
    }

    /// 停止重复计划但保留用户历史；先保存，再精确清理被移除账期的提醒。
    private func stopPlan() {
        guard !isStopping, plan.isActive else { return }
        do {
            let removedIDs = try BillPlanCoordinator(modelContext: modelContext)
                .stopPlan(plan, asOf: Date())
            isStopping = true
            Task {
                await notificationScheduler.cancel(billIDs: Array(removedIDs)).value
                let report = await NotificationCoordinator(
                    modelContext: modelContext,
                    scheduler: notificationScheduler
                ).reconcile()
                isStopping = false
                if notificationScheduler.shouldPresentCapacityWarning(for: report) {
                    message = "计划已停止，但\(report.capacityDescription)"
                } else if !report.isSuccessful {
                    message = "计划已停止，但提醒更新未完全成功，请稍后重开 App 重试。"
                }
            }
        } catch {
            message = "停止失败，计划和账单未改变，请稍后重试。"
        }
    }

    /// 删除整个账单计划及其全部账单实例。硬约束：先存库成功，再取消通知。
    private func deletePlan() {
        let billIDs = plan.bills.map(\.id)
        plan.bills.forEach(modelContext.delete)
        modelContext.delete(plan)
        do {
            try modelContext.save()
        } catch {
            modelContext.rollback()
            message = "删除失败，请稍后重试。"
            return
        }
        Task {
            await notificationScheduler.cancel(billIDs: billIDs).value
            _ = await NotificationCoordinator(
                modelContext: modelContext,
                scheduler: notificationScheduler
            ).reconcile()
        }
        dismiss()
    }

}

// MARK: - 账单计划列表（“我的”入口）

struct BillPlanListView: View {
    @Query(sort: \BillPlan.title) private var plans: [BillPlan]
    let notificationScheduler: NotificationScheduler
    @State private var showsAddPlan = false

    var body: some View {
        Group {
            if plans.isEmpty {
                ContentUnavailableView {
                    Label("还没有账单计划", systemImage: "list.bullet.rectangle")
                } description: {
                    Text("添加后会自动生成每期账单")
                } actions: {
                    Button("添加计划") { showsAddPlan = true }
                }
                .accessibilityIdentifier("plan.list.empty")
            } else {
                List {
                    ForEach(plans) { plan in
                        NavigationLink {
                            BillPlanDetailView(plan: plan, notificationScheduler: notificationScheduler)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(plan.title).font(.headline)
                                Text(!plan.isActive ? "已停止"
                                     : installmentProgressText(plan) ?? "进行中")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityIdentifier("plan.list.row")
                    }
                }
            }
        }
        .navigationTitle("账单计划")
        .fullScreenCover(isPresented: $showsAddPlan) {
            NavigationStack {
                AddBillFlowView(notificationScheduler: notificationScheduler) {
                    showsAddPlan = false
                }
            }
        }
    }
}
