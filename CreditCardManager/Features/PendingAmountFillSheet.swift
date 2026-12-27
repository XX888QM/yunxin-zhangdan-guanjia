import SwiftData
import SwiftUI

struct BillDraftVersion: Equatable {
    static let staleMessage = "本期账单已变更。请关闭此页面，核对最新记录后再操作。"

    let id: UUID
    let dueDate: Date
    let updatedAt: Date
    let amountPending: Bool

    init(_ bill: Bill) {
        id = bill.id
        dueDate = bill.dueDate
        updatedAt = bill.updatedAt
        amountPending = bill.amountPending
    }

    func isCurrent(_ bill: Bill) -> Bool {
        bill.modelContext != nil && !bill.isDeleted && self == Self(bill)
    }

    func canFill(_ bill: Bill, amountSaved: Bool) -> Bool {
        isCurrent(bill) && bill.isOpen && !bill.isReminderItem && amountPending == !amountSaved
    }
}

// MARK: - 金额待填：只问一个数

struct PendingAmountFillSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    let bill: Bill
    let notificationScheduler: NotificationScheduler
    /// 提供「保存并记录全额还款」时，弹层只校验本期金额和选填的最低还款并关闭，写账由调用方走
    /// `BillQuickActions.fillAmountAndMarkPaid` 一次保存完成（不能先在这里存金额再还款，否则会半成功、撤销也只能撤一半）。
    var onSaveAndPay: ((Decimal, Decimal?) -> Void)?

    @State private var amountText = ""
    @State private var minimumText = ""
    @State private var errorMessage: String?
    @State private var isSaving = false
    /// 金额已保存时隐藏组合操作，该操作只适用于尚未填写金额的账期。
    @State private var amountSaved = false
    @State private var draftVersion: BillDraftVersion?
    @FocusState private var amountFocused: Bool

    /// 只对金额稳定的分类提供沿用上期金额的选项，避免误记全额还款。
    static let sameAsLastCategories: Set<BillCategory> = [.phone, .broadband, .utilities, .rent, .property]

    /// 同一计划里序号更小、金额已填且大于 0 的最近一期金额；没有就不显示按钮。
    static func sameAsLastAmount(for bill: Bill) -> Decimal? {
        guard sameAsLastCategories.contains(bill.category), let plan = bill.plan else { return nil }
        return plan.bills
            .filter { $0.occurrenceIndex < bill.occurrenceIndex && !$0.amountPending && $0.amount > 0 }
            .max { $0.occurrenceIndex < $1.occurrenceIndex }?
            .amount
    }

    /// 长辈常输「¥3,280」、全角数字或带「元」，和通知输入框用同一套清洗。
    static func parsedAmount(_ text: String) -> Decimal? {
        BillInputRules.decimal(from: NotificationQuickActionPerformer.normalizedAmountText(text))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    BillEntrySummary(bill: bill)
                        .padding(.vertical, 4)
                    TextField("0.00", text: $amountText)
                        .focused($amountFocused)
                        .accessibilityIdentifier("bill.fill.amount")
                        .billAmountField("本期金额")
                    if let last = Self.sameAsLastAmount(for: bill) {
                        Button("沿用上期金额 \(AppFormat.currency(last))") {
                            amountText = NSDecimalNumber(decimal: last).stringValue
                            errorMessage = nil
                        }
                        .foregroundStyle(AppStyle.accent)
                        .accessibilityIdentifier("bill.fill.sameAsLast")
                    }
                    if bill.category == .creditCard {
                        MinimumPaymentField(text: $minimumText, identifier: "bill.fill.minimum")
                    }
                } footer: {
                    if onSaveAndPay != nil, !amountSaved {
                        Text("仅保存金额会保留还款提醒。记录全额还款后，本期提醒将停止，不会实际扣款。")
                    }
                }
                BillTextRecognitionSection { parsed in
                    errorMessage = parsed.fillAmountFields(
                        for: bill.dueDate, category: bill.category,
                        statementDay: bill.plan?.card?.statementDay ?? bill.card?.statementDay,
                        dueDaysAfterStatement: bill.plan?.statementOffset?.days,
                        scheduledDay: bill.scheduledDayOfMonth,
                        amount: &amountText, minimum: &minimumText
                    )
                }
                if scrollsActions {
                    bottomButtons
                        .listRowInsets(EdgeInsets())
                }
            }
            .appListStyle()
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("填写本期金额")
            .navigationBarTitleDisplayMode(.inline)
            .accessibilityIdentifier("amount.fill.sheet")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(isSaving)
                }
            }
            .safeAreaInset(edge: .bottom) {
                if !scrollsActions { bottomButtons }
            }
        }
        .onAppear {
            if draftVersion == nil { draftVersion = BillDraftVersion(bill) }
            amountFocused = true
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    // 横屏或辅助字号下，两个固定按钮与键盘可能占满屏幕。
    private var scrollsActions: Bool {
        dynamicTypeSize.isAccessibilitySize || verticalSizeClass == .compact
    }

    private var bottomButtons: some View {
        VStack(spacing: 10) {
            if let errorMessage {
                Text(errorMessage)
                    .font(.subheadline)
                    .foregroundStyle(AppStatusColor.overdue)
                    .accessibilityIdentifier("bill.fill.error")
            }
            Button("保存本期金额", action: save)
                .buttonStyle(PrimaryButtonStyle())
                .disabled(isSaving)
                .accessibilityIdentifier("bill.fill.save")
            if onSaveAndPay != nil, !amountSaved {
                Button("保存并记录全额还款", action: saveAndPay)
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(isSaving)
                    .accessibilityIdentifier("bill.fill.saveAndPay")
            }
        }
        .padding(16)
        .background(AppStyle.canvas)
    }

    private func validAmount() -> Decimal? {
        guard draftVersion?.canFill(bill, amountSaved: amountSaved) == true else {
            errorMessage = BillDraftVersion.staleMessage
            return nil
        }
        guard let amount = Self.parsedAmount(amountText), amount > 0,
              BillInputRules.isAllowedNewAmount(amount) else {
            errorMessage = "请输入大于 0 的金额，最多保留两位小数"
            return nil
        }
        return amount
    }

    private func saveAndPay() {
        errorMessage = nil
        guard let amount = validAmount(), let minimum = validMinimum(amount: amount) else { return }
        dismiss()
        onSaveAndPay?(amount, minimum)
    }

    /// 选填的最低还款：没填返回 `.some(nil)`；填了但不合法时提示并返回 nil（外层 nil）。
    private func validMinimum(amount: Decimal) -> Decimal?? {
        let minimumRaw = minimumText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !minimumRaw.isEmpty else { return .some(nil) }
        guard let value = Self.parsedAmount(minimumRaw), value >= 0, value <= amount,
              BillInputRules.isAllowedNewAmount(value) else {
            errorMessage = "最低还款额应在 0 至本期金额之间"
            return nil
        }
        return .some(value)
    }

    private func save() {
        errorMessage = nil
        guard let amount = validAmount(), let minimum = validMinimum(amount: amount) else { return }
        do {
            try BillEditTransaction.perform(bill: bill, modelContext: modelContext) {
                bill.amount = amount
                bill.amountPending = false
                bill.minimumPayment = minimum
                bill.isEdited = true
                bill.updatedAt = Date()
            }
            draftVersion = BillDraftVersion(bill)
            amountSaved = true
            isSaving = true
            Task {
                let warning = await NotificationLifecycle.reconcileAfterBillSave(
                    bill: bill,
                    modelContext: modelContext,
                    scheduler: notificationScheduler
                )
                isSaving = false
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
