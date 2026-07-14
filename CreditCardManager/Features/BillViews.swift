import SwiftData
import SwiftUI

struct BillListView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \Bill.dueDate) private var bills: [Bill]

    let notificationScheduler: NotificationScheduler

    @State private var showsAddBill = false
    @State private var repaymentBill: Bill?
    @State private var billToDelete: Bill?
    @State private var message: String?

    var body: some View {
        NavigationStack {
            Group {
                if bills.isEmpty {
                    ContentUnavailableView {
                        Label("还没有账单", systemImage: "doc.text")
                    } description: {
                        Text("点右上角加号，添加信用卡或生活账单")
                    } actions: {
                        Button("添加账单") { showsAddBill = true }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.large)
                            .accessibilityIdentifier("bill.empty.add")
                    }
                    .accessibilityIdentifier("bill.empty")
                } else {
                    List {
                        ForEach(bills) { bill in
                            VStack(alignment: .leading, spacing: 10) {
                                NavigationLink {
                                    BillFormView(
                                        bill: bill,
                                        notificationScheduler: notificationScheduler
                                    )
                                } label: {
                                    BillRow(bill: bill)
                                }
                                .accessibilityIdentifier("bill.row")

                                if BillRules.remaining(
                                    amount: bill.amount,
                                    paid: bill.paidAmount
                                ) > 0 {
                                    Button("记录还款") {
                                        repaymentBill = bill
                                    }
                                    .buttonStyle(.bordered)
                                    .frame(minHeight: 44)
                                    .accessibilityIdentifier("bill.repayment.open")
                                }
                            }
                        }
                        .onDelete { offsets in
                            billToDelete = offsets.first.map { bills[$0] }
                        }
                    }
                }
            }
            .navigationTitle("账单")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("添加账单", systemImage: "plus") {
                        showsAddBill = true
                    }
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
                    RepaymentSheet(
                        bill: bill,
                        notificationScheduler: notificationScheduler
                    )
                }
            }
            .confirmationDialog(
                "删除这笔账单？",
                isPresented: Binding(
                    get: { billToDelete != nil },
                    set: { if !$0 { billToDelete = nil } }
                ),
                presenting: billToDelete
            ) { bill in
                Button("删除账单", role: .destructive) {
                    delete(bill)
                }
                .accessibilityIdentifier("bill.delete.confirm")
                Button("取消", role: .cancel) {}
            } message: { _ in
                Text("此操作无法撤销。")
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
                Text(message ?? "请稍后重试")
            }
        }
    }

    private func delete(_ bill: Bill) {
        Task {
            do {
                try await BillDeletion.delete(
                    bill,
                    modelContext: modelContext,
                    notificationScheduler: notificationScheduler
                )
                billToDelete = nil
            } catch {
                message = "账单未删除，请稍后重试。"
            }
        }
    }
}

private struct BillRow: View {
    let bill: Bill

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
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(bill.displayName)
                    .font(.headline)
                Spacer()
                Text(status.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(status.color)
                    .accessibilityLabel("账单状态，\(status.title)")
                    .accessibilityIdentifier("bill.status")
            }

            Text(verbatim: "账单¥\(bill.amount) · 剩余¥\(remaining)")
                .font(.subheadline)
                .accessibilityLabel(
                    "账单金额，\(spokenCurrency(bill.amount))，剩余金额，\(spokenCurrency(remaining))"
                )
                .accessibilityIdentifier("bill.remaining")
            Text("应还日 \(bill.dueDate.formatted(.dateTime.year().month().day().locale(Locale(identifier: "zh-Hans-CN"))))")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

struct BillFormView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \CreditCard.nickname) private var cards: [CreditCard]

    private let bill: Bill?
    private let notificationScheduler: NotificationScheduler

    @State private var selectedCardID: UUID?
    @State private var billingMonth: Date
    @State private var amountText: String
    @State private var paidAmountText: String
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
        _paidAmountText = State(initialValue: bill.map { String(describing: $0.paidAmount) } ?? "")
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

                TextField("已还金额", text: $paidAmountText)
                    .keyboardType(.decimalPad)
                    .accessibilityIdentifier("bill.form.paidAmount")

                DatePicker("应还日期", selection: $dueDate, displayedComponents: .date)
                    .accessibilityIdentifier("bill.form.dueDate")

                TextField("备注（可选）", text: $note, axis: .vertical)
                    .accessibilityIdentifier("bill.form.note")
            }

            if let errorMessage {
                Section {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .accessibilityIdentifier("bill.form.error")
                }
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
        dueDate = BillRules.defaultDueDate(
            billingMonth: billingMonth,
            statementDay: card.statementDay,
            dueDay: card.dueDay,
            calendar: .current
        )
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
                paidAmountText: paidAmountText,
                dueDate: dueDate,
                billingMonth: billingMonth,
                note: note
            ).validated(card: card)

            if let bill {
                bill.card = card
                bill.billingMonth = value.billingMonth
                bill.amount = value.amount
                bill.paidAmount = value.paidAmount
                bill.dueDate = value.dueDate
                bill.note = value.note
                bill.isEdited = true
                if bill.amountPending, value.amount > 0 { bill.amountPending = false }
            } else {
                modelContext.insert(Bill(
                    billingMonth: value.billingMonth,
                    amount: value.amount,
                    paidAmount: value.paidAmount,
                    dueDate: value.dueDate,
                    note: value.note,
                    card: card
                ))
            }
            try modelContext.save()
            isSaving = true
            Task {
                let reminderSucceeded = await NotificationCoordinator(
                    modelContext: modelContext,
                    scheduler: notificationScheduler
                ).reconcile().isEmpty
                isSaving = false
                if reminderSucceeded {
                    dismiss()
                } else {
                    dismissAfterWarning = true
                    notificationWarning = "账单已保存，提醒未生效"
                }
            }
        } catch let error as ValidationError {
            errorMessage = error.billMessage
        } catch {
            modelContext.rollback()
            errorMessage = "保存失败，输入内容仍保留，请稍后重试。"
        }
    }
}

struct RepaymentSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    let bill: Bill
    let notificationScheduler: NotificationScheduler

    @State private var amountText = ""
    @State private var errorMessage: String?
    @State private var notificationWarning: String?
    @State private var isSaving = false

    var body: some View {
        Form {
            Section("还款信息") {
                LabeledContent("待还金额", value: "¥\(remaining)")
                    .accessibilityLabel("待还金额，\(spokenCurrency(remaining))")
                TextField("本次还款金额", text: $amountText)
                    .keyboardType(.decimalPad)
                    .accessibilityIdentifier("bill.repayment.amount")
                if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .accessibilityIdentifier("bill.repayment.error")
                }
            }
            if isSaving {
                Section {
                    ProgressView("正在同步还款提醒…")
                        .accessibilityIdentifier("bill.repayment.saving")
                }
            }
        }
        .navigationTitle("记录还款")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("取消") { dismiss() }
                    .disabled(isSaving)
                    .accessibilityIdentifier("bill.repayment.cancel")
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") { save() }
                    .disabled(isSaving)
                    .accessibilityIdentifier("bill.repayment.save")
            }
        }
        .alert(
            "提醒未生效",
            isPresented: Binding(
                get: { notificationWarning != nil },
                set: { if !$0 { notificationWarning = nil } }
            )
        ) {
            Button("好") { dismiss() }
        } message: {
            Text(notificationWarning ?? "")
        }
        .interactiveDismissDisabled(isSaving)
    }

    private var remaining: Decimal {
        BillRules.remaining(amount: bill.amount, paid: bill.paidAmount)
    }

    private func save() {
        errorMessage = nil
        guard let payment = strictDecimal(amountText), payment > 0 else {
            errorMessage = "请输入大于 0 的还款金额"
            return
        }
        guard payment <= remaining else {
            errorMessage = "还款金额不能超过待还金额"
            return
        }

        bill.paidAmount += payment
        do {
            try modelContext.save()
            isSaving = true
            Task {
                let reminderSucceeded = await NotificationCoordinator(
                    modelContext: modelContext,
                    scheduler: notificationScheduler
                ).reconcile().isEmpty
                isSaving = false
                if reminderSucceeded {
                    dismiss()
                } else {
                    notificationWarning = "还款已记录，提醒未生效"
                }
            }
        } catch {
            modelContext.rollback()
            errorMessage = "还款未保存，请稍后重试。"
        }
    }
}

private func strictDecimal(_ text: String) -> Decimal? {
    let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let scanner = Scanner(string: value)
    scanner.locale = Locale.current
    guard !value.isEmpty, scanner.scanDecimal() != nil, scanner.isAtEnd else { return nil }
    return Decimal(string: value, locale: .current)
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
}

private extension ValidationError {
    var billMessage: String {
        switch self {
        case .invalidAmount:
            "请输入有效金额"
        case .negativeAmount:
            "金额不能小于 0"
        case .paidAmountExceedsAmount:
            "已还金额不能超过账单金额"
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

// MARK: - 添加账单流程（类型 → 分类 → 计划表单）

struct AddBillFlowView: View {
    @Environment(\.dismiss) private var dismiss
    let notificationScheduler: NotificationScheduler

    enum Step { case type, category, form }
    @State private var step: Step = .type
    @State private var kind: BillKind = .creditCard
    @State private var category: BillCategory = .creditCard

    var body: some View {
        Group {
            switch step {
            case .type:
                typeStep
            case .category:
                categoryStep
            case .form:
                BillPlanFormView(
                    kind: kind,
                    category: category,
                    notificationScheduler: notificationScheduler
                )
            }
        }
        .navigationTitle(step == .form ? "填写账单" : "添加账单")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("取消") { dismiss() }
                    .accessibilityIdentifier("bill.add.cancel")
            }
        }
    }

    private var typeStep: some View {
        List {
            Section("这笔账单属于哪种？") {
                Button {
                    kind = .creditCard
                    category = .creditCard
                    step = .form
                } label: {
                    Label("信用卡账单", systemImage: "creditcard")
                }
                .accessibilityIdentifier("bill.type.creditCard")

                Button {
                    kind = .life
                    step = .category
                } label: {
                    Label("生活账单", systemImage: "house")
                }
                .accessibilityIdentifier("bill.type.life")
            }
        }
    }

    private var categoryStep: some View {
        List {
            Section("选择生活账单类型") {
                ForEach(BillCategory.lifeCategories, id: \.rawValue) { cat in
                    Button {
                        category = cat
                        step = .form
                    } label: {
                        Text(cat.title)
                    }
                    .accessibilityIdentifier("bill.category.\(cat.rawValue)")
                }
            }
        }
    }
}

// MARK: - 账单计划表单（新建 / 编辑）

struct BillPlanFormView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \CreditCard.nickname) private var cards: [CreditCard]

    private let plan: BillPlan?
    private let kind: BillKind
    private let notificationScheduler: NotificationScheduler

    @State private var title: String
    @State private var category: BillCategory
    @State private var selectedCardID: UUID?
    @State private var amountMode: AmountMode
    @State private var amountText: String
    @State private var startDate: Date
    @State private var recurrenceUnit: RecurrenceUnit
    @State private var intervalText: String
    @State private var reminderOffsets: Set<Int>
    @State private var reminderTime: Date
    @State private var note: String
    @State private var errorMessage: String?
    @State private var isSaving = false

    init(
        kind: BillKind = .creditCard,
        category: BillCategory = .creditCard,
        plan: BillPlan? = nil,
        notificationScheduler: NotificationScheduler
    ) {
        self.plan = plan
        let resolvedKind = plan?.kind ?? kind
        self.kind = resolvedKind
        self.notificationScheduler = notificationScheduler
        _title = State(initialValue: plan?.title ?? "")
        _category = State(initialValue: plan?.category ?? category)
        _selectedCardID = State(initialValue: plan?.card?.id)
        _amountMode = State(initialValue: plan?.amountMode ?? (resolvedKind == .creditCard ? .perOccurrence : .fixed))
        _amountText = State(initialValue: plan?.fixedAmount.map { String(describing: $0) } ?? "")
        _startDate = State(initialValue: plan?.startDate ?? Date())
        _recurrenceUnit = State(initialValue: plan?.recurrenceUnit ?? .month)
        _intervalText = State(initialValue: plan.map { String($0.recurrenceInterval) } ?? "1")
        _reminderOffsets = State(initialValue: Set(plan?.reminderOffsets ?? [7, 3, 1, 0]))
        let calendar = Calendar.current
        _reminderTime = State(initialValue: calendar.date(
            from: DateComponents(hour: plan?.reminderHour ?? 9, minute: plan?.reminderMinute ?? 0)
        ) ?? Date())
        _note = State(initialValue: plan?.note ?? "")
    }

    var body: some View {
        Form {
            nameSection
            cardSection
            amountSection
            recurrenceSection
            reminderSection
            noteSection
            if let errorMessage {
                Section {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .accessibilityIdentifier("plan.form.error")
                }
            }
            if isSaving {
                Section {
                    ProgressView("正在保存并安排提醒…")
                        .accessibilityIdentifier("plan.form.saving")
                }
            }
        }
        .navigationTitle(plan == nil ? "填写账单" : "编辑计划")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") { save() }
                    .disabled(isSaving)
                    .accessibilityIdentifier("plan.form.save")
            }
        }
        .interactiveDismissDisabled(isSaving)
    }

    private var nameSection: some View {
        Section("名称") {
            TextField("例如：办公室房租、招行信用卡", text: $title)
                .accessibilityIdentifier("plan.form.title")
        }
    }

    private var cardSection: some View {
        Section("关联信用卡（可选）") {
            Picker("信用卡", selection: $selectedCardID) {
                Text("不关联").tag(UUID?.none)
                ForEach(cards) { card in
                    Text(card.nickname.nilIfEmpty ?? card.bankName).tag(Optional(card.id))
                }
            }
            .accessibilityIdentifier("plan.form.card")
        }
    }

    private var amountSection: some View {
        Section("金额") {
            SegmentedChoice(
                options: AmountMode.allCases,
                selection: $amountMode,
                title: { $0.title },
                identifier: { "plan.form.amountMode.\($0.rawValue)" }
            )
            if amountMode == .fixed {
                TextField("固定金额", text: $amountText)
                    .keyboardType(.decimalPad)
                    .accessibilityIdentifier("plan.form.amount")
            } else {
                TextField("本期金额（可留空稍后填）", text: $amountText)
                    .keyboardType(.decimalPad)
                    .accessibilityIdentifier("plan.form.amount")
            }
        }
    }

    private var recurrenceSection: some View {
        Section("周期") {
            DatePicker("首次到期", selection: $startDate, displayedComponents: .date)
                .accessibilityIdentifier("plan.form.startDate")
            SegmentedChoice(
                options: RecurrenceUnit.allCases,
                selection: $recurrenceUnit,
                title: { $0.title },
                identifier: { "plan.form.recurrence.\($0.rawValue)" }
            )
            if recurrenceUnit != .none {
                HStack {
                    Text("每")
                    TextField("1", text: $intervalText)
                        .keyboardType(.numberPad)
                        .frame(width: 60)
                        .accessibilityIdentifier("plan.form.interval")
                    Text(recurrenceUnit.unitName)
                    Spacer()
                }
            }
        }
    }

    private var reminderSection: some View {
        Section("提醒") {
            ForEach([7, 3, 1, 0], id: \.self) { offset in
                Toggle(reminderOffsetLabel(offset), isOn: Binding(
                    get: { reminderOffsets.contains(offset) },
                    set: { on in
                        if on { reminderOffsets.insert(offset) } else { reminderOffsets.remove(offset) }
                    }
                ))
                .accessibilityIdentifier("plan.form.reminder.\(offset)")
            }
            DatePicker("提醒时间", selection: $reminderTime, displayedComponents: .hourAndMinute)
                .accessibilityIdentifier("plan.form.reminderTime")
        }
    }

    private var noteSection: some View {
        Section("备注（可选）") {
            TextField("备注", text: $note, axis: .vertical)
                .accessibilityIdentifier("plan.form.note")
        }
    }

    private func save() {
        errorMessage = nil
        let components = Calendar.current.dateComponents([.hour, .minute], from: reminderTime)
        do {
            let values = try BillPlanDraft(
                title: title,
                kind: kind,
                category: category,
                amountMode: amountMode,
                amountText: amountText,
                startDate: startDate,
                recurrenceUnit: recurrenceUnit,
                intervalText: intervalText,
                reminderOffsets: reminderOffsets,
                reminderHour: components.hour ?? 9,
                reminderMinute: components.minute ?? 0,
                cardID: selectedCardID,
                note: note
            ).validated()

            let card = values.cardID.flatMap { id in cards.first { $0.id == id } }
            if let plan {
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
                plan.card = card
            } else {
                modelContext.insert(BillPlan(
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
                    card: card
                ))
            }
            try modelContext.save()
            isSaving = true
            let editedPlan = plan
            Task {
                let coordinator = BillPlanCoordinator(modelContext: modelContext)
                if let editedPlan {
                    try? coordinator.replaceFutureInstances(for: editedPlan, from: Date())
                } else {
                    try? coordinator.reconcile()
                }
                _ = await NotificationCoordinator(
                    modelContext: modelContext,
                    scheduler: notificationScheduler
                ).reconcile()
                isSaving = false
                dismiss()
            }
        } catch let error as ValidationError {
            errorMessage = error.planMessage
        } catch {
            modelContext.rollback()
            errorMessage = "保存失败，输入内容仍保留，请稍后重试。"
        }
    }

    private func reminderOffsetLabel(_ offset: Int) -> String {
        offset == 0 ? "当天提醒" : "提前 \(offset) 天"
    }
}

/// 一行分段按钮，保证每个选项都有稳定的可点击 accessibilityIdentifier。
private struct SegmentedChoice<Option: Hashable>: View {
    let options: [Option]
    @Binding var selection: Option
    let title: (Option) -> String
    let identifier: (Option) -> String

    var body: some View {
        HStack(spacing: 8) {
            ForEach(options, id: \.self) { option in
                Button {
                    selection = option
                } label: {
                    Text(title(option))
                        .font(.subheadline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                }
                .buttonStyle(.plain)
                .background(selection == option ? Color.accentColor : Color(.secondarySystemBackground))
                .foregroundStyle(selection == option ? Color.white : Color.primary)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .accessibilityIdentifier(identifier(option))
            }
        }
        .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
    }
}

private extension BillCategory {
    static let lifeCategories: [BillCategory] = [.phone, .broadband, .rent, .property, .insurance, .custom]

    var title: String {
        switch self {
        case .creditCard: "信用卡"
        case .phone: "手机话费"
        case .broadband: "宽带费"
        case .rent: "房租"
        case .property: "物业费"
        case .insurance: "保险费"
        case .custom: "自定义"
        }
    }
}

private extension AmountMode {
    var title: String {
        switch self {
        case .perOccurrence: "每期填写"
        case .fixed: "固定金额"
        }
    }
}

private extension RecurrenceUnit {
    var title: String {
        switch self {
        case .none: "不重复"
        case .day: "每天"
        case .week: "每周"
        case .month: "每月"
        case .year: "每年"
        }
    }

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
        case .invalidAmount: "请输入有效金额"
        case .negativeAmount: "金额不能小于 0"
        default: "请检查输入内容"
        }
    }
}

// MARK: - 计划详情与单期操作

struct BillPlanDetailView: View {
    @Environment(\.modelContext) private var modelContext
    let plan: BillPlan
    let notificationScheduler: NotificationScheduler

    @State private var repaymentBill: Bill?
    @State private var message: String?

    var body: some View {
        List {
            planSection
            instancesSection
        }
        .navigationTitle(plan.title)
        .navigationBarTitleDisplayMode(.inline)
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

    @ViewBuilder
    private var planSection: some View {
        Section("计划") {
            LabeledContent("名称", value: plan.title)
            LabeledContent("周期", value: recurrenceDescription)
            LabeledContent("金额", value: amountDescription)
            if let note = plan.note, !note.isEmpty {
                LabeledContent("备注", value: note)
            }
            Toggle("启用计划", isOn: Binding(
                get: { plan.isActive },
                set: { setActive($0) }
            ))
            .accessibilityIdentifier("plan.detail.active")
            NavigationLink("编辑计划") {
                BillPlanFormView(plan: plan, notificationScheduler: notificationScheduler)
            }
            .accessibilityIdentifier("plan.detail.edit")
        }
    }

    @ViewBuilder
    private var instancesSection: some View {
        Section("账单实例") {
            let instances = plan.bills.sorted { $0.dueDate > $1.dueDate }
            if instances.isEmpty {
                Text("暂无账单实例").foregroundStyle(.secondary)
            } else {
                ForEach(instances) { bill in
                    instanceRow(bill)
                }
            }
        }
    }

    @ViewBuilder
    private func instanceRow(_ bill: Bill) -> some View {
        NavigationLink {
            BillFormView(bill: bill, notificationScheduler: notificationScheduler)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(dateText(bill.dueDate)).font(.subheadline)
                Text(instanceAmountText(bill))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityIdentifier("plan.detail.instance")
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button("跳过", role: .destructive) { skip(bill) }
            Button("已还清") { markPaid(bill) }.tint(.green)
            if !bill.amountPending, BillRules.remaining(amount: bill.amount, paid: bill.paidAmount) > 0 {
                Button("还款") { repaymentBill = bill }.tint(.blue)
            }
        }
    }

    private func instanceAmountText(_ bill: Bill) -> String {
        if bill.amountPending { return "金额待填写" }
        return "应还 ¥\(BillRules.remaining(amount: bill.amount, paid: bill.paidAmount))"
    }

    private var recurrenceDescription: String {
        guard plan.recurrenceUnit != .none else { return "不重复" }
        let name = plan.recurrenceUnit.unitName
        return plan.recurrenceInterval == 1 ? "每\(name)" : "每 \(plan.recurrenceInterval) \(name)"
    }

    private var amountDescription: String {
        if plan.amountMode == .fixed, let amount = plan.fixedAmount {
            return "固定 ¥\(amount)"
        }
        return "每期填写"
    }

    private func dateText(_ date: Date) -> String {
        date.formatted(.dateTime.year().month().day().locale(Locale(identifier: "zh-Hans-CN")))
    }

    private func setActive(_ active: Bool) {
        plan.isActive = active
        do {
            try modelContext.save()
            Task {
                if active { try? BillPlanCoordinator(modelContext: modelContext).reconcile() }
                _ = await NotificationCoordinator(
                    modelContext: modelContext,
                    scheduler: notificationScheduler
                ).reconcile()
            }
        } catch {
            message = "操作失败，请稍后重试。"
        }
    }

    private func markPaid(_ bill: Bill) {
        bill.paidAmount = bill.amount
        bill.isEdited = true
        persist("标记失败，请稍后重试。")
    }

    private func skip(_ bill: Bill) {
        bill.isSkipped = true
        bill.isEdited = true
        persist("跳过失败，请稍后重试。")
    }

    private func persist(_ failMessage: String) {
        do {
            try modelContext.save()
            Task {
                _ = await NotificationCoordinator(
                    modelContext: modelContext,
                    scheduler: notificationScheduler
                ).reconcile()
            }
        } catch {
            modelContext.rollback()
            message = failMessage
        }
    }
}

// MARK: - 账单计划列表（“我的”入口）

struct BillPlanListView: View {
    @Query(sort: \BillPlan.title) private var plans: [BillPlan]
    let notificationScheduler: NotificationScheduler

    var body: some View {
        Group {
            if plans.isEmpty {
                ContentUnavailableView(
                    "还没有账单计划",
                    systemImage: "list.bullet.rectangle",
                    description: Text("在账单页添加账单后，这里会显示计划")
                )
            } else {
                List {
                    ForEach(plans) { plan in
                        NavigationLink {
                            BillPlanDetailView(plan: plan, notificationScheduler: notificationScheduler)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(plan.title).font(.headline)
                                Text(plan.isActive ? "进行中" : "已停止")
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
    }
}
