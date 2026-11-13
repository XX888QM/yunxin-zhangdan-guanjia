import PhotosUI
import SwiftData
import SwiftUI

/// 粘贴银行短信 / 选一张账单截图，在手机本地识别出应还、最低还款和到期日；结果只用于预填，用户确认后才保存。
struct BillTextRecognitionSection: View {
    let onResult: (ParsedBillText) -> Void
    @State private var photoItem: PhotosPickerItem?
    @State private var isRecognizing = false
    @State private var hint: String?

    var body: some View {
        Section {
            PasteButton(payloadType: String.self) { strings in
                Task { @MainActor in apply(BillTextParser.parse(strings.joined(separator: "\n"), now: Date(), calendar: .current)) }
            }
            .accessibilityIdentifier("bill.recognize.paste")
            PhotosPicker(selection: $photoItem, matching: .images) {
                Label(isRecognizing ? "正在识别…" : "从账单截图识别", systemImage: "text.viewfinder")
            }
            .disabled(isRecognizing)
            .accessibilityIdentifier("bill.recognize.photo")
            if let hint {
                Text(hint)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("bill.recognize.hint")
            }
        } header: {
            Text("自动识别（选填）")
        } footer: {
            Text("复制银行短信后点「粘贴」，或选一张银行 App 账单截图。只在手机本地识别，不上传、不保存图片。识别结果请核对。")
        }
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            isRecognizing = true
            Task { @MainActor in
                defer { isRecognizing = false; photoItem = nil }
                guard let data = try? await item.loadTransferable(type: Data.self),
                      let image = UIImage(data: data)?.cgImage,
                      let text = try? await BillImageTextRecognizer.recognizeText(in: image) else {
                    hint = "没识别出文字，请换一张清晰的截图或手动填写。"
                    return
                }
                apply(BillTextParser.parse(text, now: Date(), calendar: .current))
            }
        }
    }

    private func apply(_ parsed: ParsedBillText) {
        guard !parsed.isEmpty else {
            hint = "没找到账单金额，请手动填写。"
            return
        }
        var parts: [String] = []
        if let amount = parsed.statementAmount { parts.append("应还 ¥\(NSDecimalNumber(decimal: amount).stringValue)") }
        if let minimum = parsed.minimumPayment { parts.append("最低 ¥\(NSDecimalNumber(decimal: minimum).stringValue)") }
        if let due = parsed.dueDate {
            parts.append("到期 \(due.formatted(.dateTime.month().day().locale(Locale(identifier: "zh-Hans-CN"))))")
        }
        hint = parts.isEmpty ? "没找到账单金额，请手动填写。" : "已识别：" + parts.joined(separator: "，") + "（请核对）"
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

                DatePicker("还款日", selection: $dueDate, displayedComponents: .date)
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

    let bill: Bill
    let notificationScheduler: NotificationScheduler
    /// 从单期详情「部分还款」进来时直接是填金额的模式；通知「确认已还清」和其他入口仍默认全额。
    private let startsWithPartial: Bool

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
        self.startsWithPartial = startsWithPartial
        _isFullPayment = State(initialValue: !startsWithPartial)
    }

    var body: some View {
        Form {
            Section {
                Text("\(bill.displayName) · 还款日 \(AppFormat.dueDate(bill.dueDate)) · 还需还 \(AppFormat.currency(remaining))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("\(bill.displayName)，还款日 \(AppFormat.dueDate(bill.dueDate))，还需还 \(spokenCurrency(remaining))")
                    .accessibilityIdentifier("bill.repayment.remaining")
                Picker("还款方式", selection: $isFullPayment) {
                    Text("全部还清").tag(true)
                    Text("部分还款").tag(false)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("bill.repayment.mode")
                if !isFullPayment {
                    TextField("这次还了多少", text: $amountText)
                        .keyboardType(.decimalPad)
                        .font(.title3)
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
                        .font(.subheadline)
                        .foregroundStyle(AppStatusColor.overdue)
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
                    ProgressView("正在更新还款提醒…")
                        .accessibilityIdentifier("bill.repayment.saving")
                }
            }
        }
        .navigationTitle(startsWithPartial ? "部分还款" : "记录还款")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("repayment.sheet")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("取消") { dismiss() }
                    .disabled(isSaving)
                    .accessibilityIdentifier("bill.repayment.cancel")
            }
        }
        .safeAreaInset(edge: .bottom) {
            Button(isFullPayment ? "还清 \(AppFormat.currency(remaining))" : "保存这笔还款", action: save)
                .buttonStyle(PrimaryButtonStyle())
                .disabled(isSaving || didSave)
                .accessibilityIdentifier("bill.repayment.save")
                .padding(16)
                .background(.bar)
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
            amountText = isFullPayment ? String(describing: remaining) : ""
            amountFocused = !isFullPayment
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
        } else if let partial = PendingAmountFillSheet.parsedAmount(amountText), partial > 0,
                  (BillInputRules.isAllowedNewAmount(partial) || partial == remaining) {
            payment = partial
        } else {
            errorMessage = "请输入大于 0 的还款金额，最多保留两位小数"
            return
        }
        guard payment <= remaining else {
            errorMessage = "还款金额不能超过还需还的 \(AppFormat.currency(remaining))"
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
                    postSaveWarningTitle = "部分提醒没排上"
                    postSaveWarning = "还款已记录，但\(result.postSaveReport.notificationReport.capacityDescription)"
                } else if !result.postSaveReport.notificationReport.isSuccessful,
                          !result.postSaveReport.notificationReport.failedOnlyForAuthorization {
                    postSaveWarningTitle = "提醒未生效"
                    postSaveWarning = "还款已记录，提醒未生效"
                } else {
                    dismiss()
                }
            } catch let error as PaymentRecordError {
                errorMessage = error.errorDescription ?? "还款没有保存，请稍后重试。"
            } catch let error as SensitiveReferenceError {
                errorMessage = error.errorDescription
            } catch {
                errorMessage = "还款没有保存，请稍后重试。"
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

// MARK: - 单期金额编辑（详情页「修改」）

struct BillAmountEditSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    let bill: Bill
    let notificationScheduler: NotificationScheduler

    @State private var amountText: String
    @State private var dueDate: Date
    @State private var note: String
    @State private var minimumText: String
    @State private var errorMessage: String?
    @State private var isSaving = false

    init(bill: Bill, notificationScheduler: NotificationScheduler) {
        self.bill = bill
        self.notificationScheduler = notificationScheduler
        _amountText = State(initialValue: bill.amountPending ? "" : String(describing: bill.amount))
        _dueDate = State(initialValue: bill.dueDate)
        _note = State(initialValue: bill.note ?? "")
        _minimumText = State(initialValue: bill.minimumPayment.map { NSDecimalNumber(decimal: $0).stringValue } ?? "")
    }

    /// 金额不能改到比已还的还少：直接告诉人去哪改那笔还款，而不是只说「不能低于」。
    private var paidHint: String {
        "本期已还 \(AppFormat.currency(bill.paidAmount))。如需修改还款金额，请在账单详情的「还款记录」中修改对应记录"
    }

    var body: some View {
        NavigationStack {
            Form {
                if !bill.isReminderItem {
                    Section {
                        TextField("本期应还金额", text: $amountText)
                            .keyboardType(.decimalPad)
                            .accessibilityIdentifier("bill.edit.amount")
                        if bill.category == .creditCard {
                            TextField("最低还款（选填）", text: $minimumText)
                                .keyboardType(.decimalPad)
                                .accessibilityIdentifier("bill.edit.minimum")
                        }
                        LabeledContent("已还", value: AppFormat.currency(bill.paidAmount))
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("bill.edit.paid")
                    } header: {
                        Text("本期金额")
                    } footer: {
                        if bill.paidAmount > 0 {
                            Text(paidHint)
                                .accessibilityIdentifier("bill.edit.paidHint")
                        }
                    }
                    BillTextRecognitionSection { parsed in
                        if let amount = parsed.statementAmount { amountText = NSDecimalNumber(decimal: amount).stringValue }
                        if let minimum = parsed.minimumPayment { minimumText = NSDecimalNumber(decimal: minimum).stringValue }
                        if let due = parsed.dueDate { dueDate = due }
                    }
                }
                Section {
                    DatePicker(bill.isReminderItem ? "到期日" : "还款日", selection: $dueDate, displayedComponents: .date)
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
            }
            .safeAreaInset(edge: .bottom) {
                Button("保存", action: save)
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(isSaving)
                    .accessibilityIdentifier("bill.edit.save")
                    .padding(16)
                    .background(.bar)
            }
        }
    }

    private func save() {
        errorMessage = nil
        let amount: Decimal
        if bill.isReminderItem {
            amount = 0
        } else {
            guard let parsed = PendingAmountFillSheet.parsedAmount(amountText), parsed >= 0,
                  (BillInputRules.isAllowedNewAmount(parsed) || parsed == bill.amount) else {
                errorMessage = "请输入有效金额，最多保留两位小数"
                return
            }
            amount = parsed
        }
        let minimumRaw = minimumText.trimmingCharacters(in: .whitespacesAndNewlines)
        var minimum: Decimal?
        if !minimumRaw.isEmpty {
            guard let value = PendingAmountFillSheet.parsedAmount(minimumRaw), value >= 0, value <= amount,
                  BillInputRules.isAllowedNewAmount(value) || value == bill.minimumPayment else {
                errorMessage = "最低还款应在 0 至本期金额之间"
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
                bill.amountPending = false
                bill.minimumPayment = minimum
                bill.dueDate = Calendar.current.startOfDay(for: dueDate)
                bill.isEdited = true
                bill.note = note
                bill.updatedAt = Date()
            }
            isSaving = true
            Task {
                defer { isSaving = false }
                let warning = await NotificationLifecycle.reconcileAfterBillSave(
                    modelContext: modelContext,
                    scheduler: notificationScheduler
                )
                guard let warning else { return dismiss() }
                errorMessage = warning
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
