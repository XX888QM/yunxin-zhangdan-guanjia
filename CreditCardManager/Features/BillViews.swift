import PhotosUI
import SwiftData
import SwiftUI

extension View {
    /// 金额输入后仍保留字段名，把焦点和自动化标识留在输入框上。
    func billAmountField(_ title: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(AppStyle.secondary)
                .accessibilityHidden(true)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("¥")
                    .foregroundStyle(AppStyle.accent)
                    .accessibilityHidden(true)
                self
                    .keyboardType(.decimalPad)
                    .accessibilityLabel("\(title)，单位元")
            }
            .font(.title2.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(AppStyle.ink)
        }
        .padding(.vertical, 5)
    }
}

struct MinimumPaymentField: View {
    @Binding var text: String
    let identifier: String

    var body: some View {
        LabeledContent("最低还款额") {
            TextField("选填", text: $text)
                .multilineTextAlignment(.trailing)
                .keyboardType(.decimalPad)
                .monospacedDigit()
                .accessibilityLabel("最低还款额，选填，单位元")
                .accessibilityIdentifier(identifier)
        }
    }
}

struct BillEntrySummary: View {
    let bill: Bill

    var body: some View {
        HStack(spacing: 10) {
            BillCategoryIcon(category: bill.category, size: 40)
            VStack(alignment: .leading, spacing: 4) {
                Text(bill.homeName).font(.headline)
                Text((bill.isReminderItem ? "到期日 " : "还款日 ") + AppFormat.dueDate(bill.dueDate))
                    .font(.subheadline)
                    .foregroundStyle(AppStyle.secondary)
            }
        }
    }
}

/// 粘贴银行短信 / 选一张账单截图，在手机本地识别出应还、最低还款和到期日；结果只用于预填，用户确认后才保存。
struct BillTextRecognitionSection: View {
    var prefillNote: Binding<String?> = .constant(nil)
    let onResult: (ParsedBillText) -> Void
    @State private var photoItem: PhotosPickerItem?
    @State private var isRecognizing = false
    @State private var hint: String?

    var body: some View {
        let recognizing = isRecognizing
        let icon = AppIcon("scan-text", size: 20)
        let photoTitle = recognizing ? "正在识别截图…" : "识别账单截图"
        Section {
            LabeledContent("银行短信") {
                PasteButton(payloadType: String.self) { strings in
                    Task { @MainActor in apply(BillTextParser.parse(strings.joined(separator: "\n"), now: Date(), calendar: .current)) }
                }
                .tint(AppStyle.buttonFill)
                .accessibilityLabel("粘贴银行短信")
                .accessibilityIdentifier("bill.recognize.paste")
            }
            PhotosPicker(selection: $photoItem, matching: .images) {
                HStack(spacing: 10) {
                    if recognizing {
                        ProgressView()
                    } else {
                        icon
                    }
                    Text(photoTitle)
                }
                .foregroundStyle(AppStyle.accent)
            }
            .disabled(isRecognizing)
            .accessibilityIdentifier("bill.recognize.photo")
            if let hint {
                Text(hint)
                    .font(.footnote)
                    .foregroundStyle(AppStyle.secondary)
                    .accessibilityIdentifier("bill.recognize.hint")
                if let note = prefillNote.wrappedValue {
                    Text(note)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(AppStatusColor.soon)
                        .accessibilityIdentifier("plan.form.prefillNote")
                }
            }
        } header: {
            Text("账单识别（可选）")
        } footer: {
            Text("仅在本机识别，不上传或保存截图。请核对识别结果后再保存。")
        }
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            isRecognizing = true
            hint = nil
            prefillNote.wrappedValue = nil
            Task { @MainActor in
                defer { isRecognizing = false; photoItem = nil }
                guard let data = try? await item.loadTransferable(type: Data.self),
                      let text = try? await BillImageTextRecognizer.recognizeText(in: data) else {
                    hint = "无法识别文字，请选择清晰的账单截图或手动填写。"
                    return
                }
                apply(BillTextParser.parse(text, now: Date(), calendar: .current))
            }
        }
    }

    private func apply(_ parsed: ParsedBillText) {
        prefillNote.wrappedValue = nil
        guard !parsed.isEmpty else {
            hint = parsed.hasDateConflict ? "账单日期不明确，未使用识别结果。请核对日期。" : "未识别到账单信息，请手动填写。"
            return
        }
        var parts: [String] = []
        if let amount = parsed.statementAmount { parts.append("应还 \(AppFormat.currency(amount))") }
        if let minimum = parsed.minimumPayment { parts.append("最低还款额 \(AppFormat.currency(minimum))") }
        if let due = parsed.dueDate {
            parts.append("还款日 \(AppFormat.dueDate(due))")
        }
        hint = parts.isEmpty ? "未识别到金额，请手动填写。" : "识别结果  " + parts.joined(separator: " · ")
        onResult(parsed)
    }
}

struct BillFormView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \CreditCard.nickname) private var cards: [CreditCard]

    private let bill: Bill?
    private let notificationScheduler: NotificationScheduler

    @State private var selectedCardID: UUID?
    @State private var draftVersion: BillDraftVersion?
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
        _draftVersion = State(initialValue: bill.map(BillDraftVersion.init))
        let sourceMonth = bill?.billingMonth ?? Date()
        let calendar = Calendar.current
        _billingMonth = State(initialValue: calendar.date(
            from: calendar.dateComponents([.year, .month], from: sourceMonth)
        )!)
        _amountText = State(initialValue: bill.map { $0.amountPending ? "" : String(describing: $0.amount) } ?? "")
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

                if bill?.isReminderItem != true {
                    TextField("0.00", text: $amountText)
                        .accessibilityIdentifier("bill.form.amount")
                        .billAmountField("账单金额")
                    LabeledContent("已还金额") {
                        Text(AppFormat.currency(currentPaidAmount))
                            .monospacedDigit()
                            .foregroundStyle(AppStyle.secondary)
                    }
                    .accessibilityIdentifier("bill.form.paidAmount")
                }

                DatePicker(bill?.isReminderItem == true ? "到期日" : "还款日", selection: $dueDate, displayedComponents: .date)
                    .accessibilityIdentifier("bill.form.dueDate")

                LabeledContent("备注") {
                    TextField("选填", text: $note, axis: .vertical)
                        .lineLimit(1...5)
                        .multilineTextAlignment(.trailing)
                        .accessibilityIdentifier("bill.form.note")
                }
            }

            if isSaving {
                Section {
                    ProgressView("正在更新提醒…")
                        .accessibilityIdentifier("bill.form.saving")
                }
            }
        }
        .appListStyle()
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(bill == nil ? "添加账单" : "修改账单")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("取消") { dismiss() }
                    .disabled(isSaving)
                    .accessibilityIdentifier("bill.form.cancel")
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("保存", action: save)
                    .disabled(isSaving)
                    .accessibilityLabel("保存账单")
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
            Button("确定") { errorMessage = nil }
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
            Button("确定") {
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
            errorMessage = "无法自动填写还款日，请手动选择日期。"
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
        guard !isSaving else { return }
        errorMessage = nil
        notificationWarning = nil
        if let bill, draftVersion?.isCurrent(bill) != true {
            errorMessage = BillDraftVersion.staleMessage
            return
        }
        let card = cards.first(where: { $0.id == selectedCardID })
        guard let edited = BillInputRules.editedAmount(amountText, for: bill) else {
            errorMessage = "请输入大于 0 的账单金额，最多保留两位小数"
            return
        }

        do {
            let value = try BillDraft(
                amountText: String(describing: edited.amount),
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
                    bill.amountPending = edited.pending
                }
                draftVersion = BillDraftVersion(bill)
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
                ).reconcile(afterSaving: bill)
                isSaving = false
                if notificationScheduler.shouldPresentCapacityWarning(for: reminderReport) {
                    dismissAfterWarning = true
                    notificationWarning = "账单已保存，但\(reminderReport.capacityDescription)"
                } else if reminderReport.isSuccessful || reminderReport.failedOnlyForAuthorization {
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
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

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
    @State private var isFullPayment: Bool

    init(bill: Bill, notificationScheduler: NotificationScheduler, startsWithPartial: Bool = false) {
        self.bill = bill
        self.notificationScheduler = notificationScheduler
        _isFullPayment = State(initialValue: !startsWithPartial)
    }

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    BillEntrySummary(bill: bill)
                    LabeledContent("本期剩余应还") {
                        Text(AppFormat.currency(remaining))
                            .font(.title2.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(AppStyle.ink)
                    }
                }
                .padding(.vertical, 6)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(bill.homeName)，还款日 \(AppFormat.dueDate(bill.dueDate))，本期剩余应还 \(spokenCurrency(remaining))")
                .accessibilityIdentifier("bill.repayment.remaining")
            }
            Section {
                if dynamicTypeSize.isAccessibilitySize {
                    paymentMode.pickerStyle(.inline)
                } else {
                    paymentMode.pickerStyle(.segmented)
                }
                if !isFullPayment {
                    TextField("0.00", text: $amountText)
                        .focused($amountFocused)
                        .accessibilityIdentifier("bill.repayment.amount")
                        .billAmountField("本次还款金额")
                }
                DatePicker(
                    "还款日期",
                    selection: $paidAt,
                    in: PaymentRecordCoordinator.earliestPaymentDay()...Calendar.current.startOfDay(for: Date()),
                    displayedComponents: .date
                )
                .accessibilityIdentifier("bill.repayment.date")
                LabeledContent("备注") {
                    TextField("选填，最多 \(SensitiveReferenceFormatter.noteMaxLength) 字", text: $note, axis: .vertical)
                        .lineLimit(1...4)
                        .multilineTextAlignment(.trailing)
                        .accessibilityIdentifier("bill.repayment.note")
                }
            } footer: {
                Text("仅记录已完成的还款，不会实际扣款。")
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
                    ProgressView("正在更新提醒…")
                        .accessibilityIdentifier("bill.repayment.saving")
                }
            }
        }
        .appListStyle()
        .scrollDismissesKeyboard(.interactively)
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
                Button("保存", action: save)
                    .disabled(isSaving || didSave)
                    .accessibilityLabel("保存还款记录")
                    .accessibilityIdentifier("bill.repayment.save")
            }
        }
        .safeAreaInset(edge: .top) {
            if let errorMessage {
                Text(errorMessage)
                    .font(.subheadline)
                    .foregroundStyle(AppStatusColor.overdue)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(AppStyle.canvas)
                    .accessibilityIdentifier("bill.repayment.error")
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
            Button("确定") { dismiss() }
        } message: {
            Text(postSaveWarning ?? "")
        }
        .interactiveDismissDisabled(isSaving)
        .onAppear {
            amountText = isFullPayment ? String(describing: remaining) : ""
            amountFocused = !isFullPayment
        }
        .onChange(of: isFullPayment) { _, full in
            amountText = full ? String(describing: remaining) : ""
            amountFocused = !full
        }
    }

    private var paymentMode: some View {
        Picker("还款方式", selection: $isFullPayment) {
            Text("全额还款").tag(true)
            Text("部分还款").tag(false)
        }
        .accessibilityIdentifier("bill.repayment.mode")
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
        } else if let partial = PendingAmountFillSheet.parsedAmount(amountText), partial > 0,
                  (BillInputRules.isAllowedNewAmount(partial) || partial == remaining) {
            payment = partial
        } else {
            errorMessage = "请输入大于 0 的金额，最多保留两位小数"
            return
        }
        guard payment <= remaining else {
            errorMessage = "金额不能超过本期剩余金额 \(AppFormat.currency(remaining))"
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
                    postSaveWarningTitle = "以后各期未更新"
                    postSaveWarning = "已记录，但以后各期未能更新，请稍后重新打开应用。"
                } else if notificationScheduler.shouldPresentCapacityWarning(for: result.postSaveReport.notificationReport) {
                    postSaveWarningTitle = "部分提醒未安排"
                    postSaveWarning = "已记录，但\(result.postSaveReport.notificationReport.capacityDescription)"
                } else if !result.postSaveReport.notificationReport.isSuccessful,
                          !result.postSaveReport.notificationReport.failedOnlyForAuthorization {
                    postSaveWarningTitle = "提醒未生效"
                    postSaveWarning = "已记录，提醒未生效"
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

private func spokenCurrency(_ amount: Decimal) -> String {
    "人民币 \(amount.formatted(.number.precision(.fractionLength(0...BillInputRules.displayFractionDigits(for: amount))))) 元"
}

private extension BillStatus {
    var title: String {
        switch self {
        case .pendingAmount: "金额待填"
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

// 单期账单与待补金额弹层（PendingAmountFillSheet.swift）共用。
extension ValidationError {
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

// MARK: - 修改本期账单

extension BillInputRules {
    @MainActor
    static func editedAmount(_ text: String, for bill: Bill?) -> (amount: Decimal, pending: Bool)? {
        if bill?.isReminderItem == true { return (0, false) }
        if let bill, bill.amountPending, text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return (bill.amount, true)
        }
        guard let amount = PendingAmountFillSheet.parsedAmount(text),
              amount > 0 || (amount == 0 && bill?.amount == 0 && bill?.amountPending == false),
              isAllowedNewAmount(amount) || amount == bill?.amount else { return nil }
        return (amount, false)
    }
}

struct BillAmountEditSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    let bill: Bill
    let notificationScheduler: NotificationScheduler

    @State private var draftVersion: BillDraftVersion
    @State private var amountText: String
    @State private var dueDate: Date
    @State private var note: String
    @State private var minimumText: String
    @State private var errorMessage: String?
    @State private var isSaving = false

    init(bill: Bill, notificationScheduler: NotificationScheduler) {
        self.bill = bill
        self.notificationScheduler = notificationScheduler
        _draftVersion = State(initialValue: BillDraftVersion(bill))
        _amountText = State(initialValue: bill.amountPending ? "" : String(describing: bill.amount))
        _dueDate = State(initialValue: bill.dueDate)
        _note = State(initialValue: bill.note ?? "")
        _minimumText = State(initialValue: bill.minimumPayment.map { NSDecimalNumber(decimal: $0).stringValue } ?? "")
    }

    /// 金额不能改到比已还的还少：直接告诉人去哪改那笔还款，而不是只说「不能低于」。
    private var paidHint: String {
        "本期金额不能低于已还金额 \(AppFormat.currency(bill.paidAmount))。如需调整已还金额，请修改对应的还款记录。"
    }

    var body: some View {
        NavigationStack {
            Form {
                if !bill.isReminderItem {
                    Section {
                        TextField("0.00", text: $amountText)
                            .accessibilityIdentifier("bill.edit.amount")
                            .billAmountField(bill.amountPending ? "本期金额（选填）" : "本期金额")
                        if bill.category == .creditCard {
                            MinimumPaymentField(text: $minimumText, identifier: "bill.edit.minimum")
                        }
                        LabeledContent("已还金额", value: AppFormat.currency(bill.paidAmount))
                            .monospacedDigit()
                            .foregroundStyle(AppStyle.secondary)
                            .accessibilityIdentifier("bill.edit.paid")
                    } header: {
                        Text(bill.displayName)
                    } footer: {
                        if bill.paidAmount > 0 {
                            Text(paidHint)
                                .accessibilityIdentifier("bill.edit.paidHint")
                        } else if bill.amountPending {
                            Text("金额留空时，本期仍显示为金额待填。")
                        }
                    }
                }
                Section {
                    DatePicker(bill.isReminderItem ? "到期日" : "还款日", selection: $dueDate, displayedComponents: .date)
                        .accessibilityIdentifier("bill.edit.dueDate")
                    LabeledContent("备注") {
                        TextField("选填", text: $note, axis: .vertical)
                            .multilineTextAlignment(.trailing)
                            .lineLimit(1...5)
                            .accessibilityIdentifier("bill.edit.note")
                    }
                } header: {
                    if bill.isReminderItem { Text(bill.displayName) }
                }
                if !bill.isReminderItem {
                    BillTextRecognitionSection { parsed in
                        errorMessage = parsed.fillAmountFields(
                            for: dueDate, category: bill.category,
                            statementDay: bill.plan?.card?.statementDay ?? bill.card?.statementDay,
                            dueDaysAfterStatement: bill.plan?.statementOffset?.days,
                            scheduledDay: Calendar.current.isDate(dueDate, inSameDayAs: bill.dueDate) ? bill.scheduledDayOfMonth : nil,
                            amount: &amountText, minimum: &minimumText
                        )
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
            }
            .appListStyle()
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(bill.isReminderItem ? "修改本期事项" : "修改本期账单")
            .navigationBarTitleDisplayMode(.inline)
            .accessibilityIdentifier("amount.edit.sheet")
            .interactiveDismissDisabled(isSaving)
            .alert("提示", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("确定") { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "").accessibilityIdentifier("bill.edit.error")
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: save)
                        .disabled(isSaving)
                        .accessibilityLabel(bill.isReminderItem ? "保存事项" : "保存本期修改")
                        .accessibilityIdentifier("bill.edit.save")
                }
            }
        }
    }

    private func save() {
        guard !isSaving else { return }
        errorMessage = nil
        guard draftVersion.isCurrent(bill) else {
            errorMessage = BillDraftVersion.staleMessage
            return
        }
        guard let edited = BillInputRules.editedAmount(amountText, for: bill) else {
            errorMessage = "请输入大于 0 的账单金额，最多保留两位小数"
            return
        }
        let amount = edited.amount
        let minimumRaw = minimumText.trimmingCharacters(in: .whitespacesAndNewlines)
        var minimum: Decimal?
        if !minimumRaw.isEmpty {
            guard !edited.pending || PendingAmountFillSheet.parsedAmount(minimumRaw) == bill.minimumPayment else {
                errorMessage = "填写最低还款额前，请先填写本期金额"
                return
            }
            guard let value = PendingAmountFillSheet.parsedAmount(minimumRaw), value >= 0, value <= amount,
                  BillInputRules.isAllowedNewAmount(value) || value == bill.minimumPayment else {
                errorMessage = "最低还款额应在 0 至本期金额之间"
                return
            }
            minimum = value
        }
        guard amount >= bill.paidAmount else {
            errorMessage = paidHint
            return
        }

        do {
            try BillEditTransaction.perform(bill: bill, modelContext: modelContext) {
                bill.amount = amount
                bill.amountPending = edited.pending
                bill.minimumPayment = minimum
                bill.dueDate = Calendar.current.startOfDay(for: dueDate)
                bill.isEdited = true
                bill.note = note
                bill.updatedAt = Date()
            }
            draftVersion = BillDraftVersion(bill)
            isSaving = true
            Task {
                defer { isSaving = false }
                let warning = await NotificationLifecycle.reconcileAfterBillSave(
                    bill: bill,
                    modelContext: modelContext,
                    scheduler: notificationScheduler
                )
                guard let warning else { return dismiss() }
                errorMessage = warning
            }
        } catch let error as ScheduleIntegrityError {
            errorMessage = error.localizedDescription
        } catch let error as ValidationError {
            errorMessage = error.billMessage
        } catch let error as SensitiveReferenceError {
            errorMessage = error.errorDescription
        } catch {
            errorMessage = "保存失败，请稍后重试。"
        }
    }
}
