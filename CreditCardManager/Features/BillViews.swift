import SwiftData
import SwiftUI

struct BillListView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \Bill.dueDate) private var bills: [Bill]
    @Query(sort: \CreditCard.nickname) private var cards: [CreditCard]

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
                        Text(cards.isEmpty ? "请先添加信用卡" : "添加账单后即可记录还款")
                    } actions: {
                        if !cards.isEmpty {
                            Button("添加账单") { showsAddBill = true }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.large)
                                .accessibilityIdentifier("bill.add")
                        }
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
                    .disabled(cards.isEmpty)
                    .accessibilityIdentifier("bill.add")
                }
            }
            .sheet(isPresented: $showsAddBill) {
                NavigationStack {
                    BillFormView(notificationScheduler: notificationScheduler)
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
        modelContext.delete(bill)
        do {
            try modelContext.save()
            billToDelete = nil
            Task {
                if !(await reconcileNotifications(
                    modelContext: modelContext,
                    scheduler: notificationScheduler
                )) {
                    message = "账单已删除，提醒未生效"
                }
            }
        } catch {
            modelContext.rollback()
            message = "账单未删除，请稍后重试。"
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
            calendar: .current
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(bill.card?.nickname.nilIfEmpty ?? bill.card?.bankName ?? "未关联卡片")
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
            Text("应还日 \(bill.dueDate.formatted(date: .numeric, time: .omitted))")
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
        guard let card = cards.first(where: { $0.id == selectedCardID }) else {
            errorMessage = "请选择信用卡"
            return
        }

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
                let reminderSucceeded = await reconcileNotifications(
                    modelContext: modelContext,
                    scheduler: notificationScheduler
                )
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
                let reminderSucceeded = await reconcileNotifications(
                    modelContext: modelContext,
                    scheduler: notificationScheduler
                )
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

@MainActor
private func reconcileNotifications(
    modelContext: ModelContext,
    scheduler: NotificationScheduler
) async -> Bool {
    do {
        let bills = try modelContext.fetch(FetchDescriptor<Bill>())
        let snapshots = bills
            .filter { BillRules.remaining(amount: $0.amount, paid: $0.paidAmount) > 0 }
            .map(BillReminderSnapshot.init(bill:))
        return await scheduler.reconcile(snapshots).isEmpty
    } catch {
        return false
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
        case .unpaid: "未还"
        case .partial: "部分已还"
        case .paid: "已还清"
        case .overdue: "已逾期"
        }
    }

    var color: Color {
        switch self {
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
