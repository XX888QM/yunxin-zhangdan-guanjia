import SwiftData
import SwiftUI

// MARK: - 金额待填：只问一个数

struct PendingAmountFillSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let bill: Bill
    let notificationScheduler: NotificationScheduler
    /// 传入时多一个「保存并记为已还清」：弹层只校验本期金额和选填的最低还款并关闭，写账由调用方走
    /// `BillQuickActions.fillAmountAndMarkPaid` 一次保存完成（不能先在这里存金额再还款，否则会半成功、撤销也只能撤一半）。
    var onSaveAndPay: ((Decimal, Decimal?) -> Void)?

    @State private var amountText = ""
    @State private var minimumText = ""
    @State private var errorMessage: String?
    @State private var isSaving = false
    /// 金额已经存进去了（弹层因提示没关）：不能再点「保存并记为已还清」，那条路径要求金额还没填，必然失败。
    @State private var amountSaved = false
    @FocusState private var amountFocused: Bool

    /// 每期金额基本不变的分类才给「同上期」。信用卡、先享后付每期差得多，
    /// 顺手点了再点「保存并记为已还清」会按错金额记成还清，这期提醒也停了。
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
                    TextField("本期应还金额", text: $amountText)
                        .keyboardType(.decimalPad)
                        .font(.title2)
                        .focused($amountFocused)
                        .accessibilityIdentifier("bill.fill.amount")
                    if let last = Self.sameAsLastAmount(for: bill) {
                        Button("同上期 \(AppFormat.currency(last))") {
                            amountText = NSDecimalNumber(decimal: last).stringValue
                            errorMessage = nil
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.roundedRectangle(radius: 10))
                        .accessibilityIdentifier("bill.fill.sameAsLast")
                    }
                    if bill.category == .creditCard {
                        TextField("最低还款（选填）", text: $minimumText)
                            .keyboardType(.decimalPad)
                            .accessibilityIdentifier("bill.fill.minimum")
                    }
                } header: {
                    Text("\(bill.displayName) · 还款日 \(AppFormat.dueDate(bill.dueDate))")
                }
                BillTextRecognitionSection { parsed in
                    if let amount = parsed.statementAmount { amountText = NSDecimalNumber(decimal: amount).stringValue }
                    if let minimum = parsed.minimumPayment { minimumText = NSDecimalNumber(decimal: minimum).stringValue }
                }
                if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(AppStatusColor.overdue)
                        .accessibilityIdentifier("bill.fill.error")
                }
            }
            .navigationTitle("填写本期金额")
            .navigationBarTitleDisplayMode(.inline)
            .accessibilityIdentifier("amount.fill.sheet")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(isSaving)
                }
            }
            .safeAreaInset(edge: .bottom) { bottomButtons }
        }
        .onAppear { amountFocused = true }
        // 辅助大字号时半屏放不下输入框和两个按钮，直接全屏。
        .presentationDetents(dynamicTypeSize.isAccessibilitySize ? [.large] : [.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var bottomButtons: some View {
        VStack(spacing: 10) {
            Text(onSaveAndPay == nil
                 ? "保存后将按还款日提醒还款。"
                 : "仅保存金额将继续按还款日提醒；如已还款，请选择「保存并记为已还清」。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("保存金额", action: save)
                .buttonStyle(PrimaryButtonStyle())
                .disabled(isSaving)
                .accessibilityIdentifier("bill.fill.save")
            if onSaveAndPay != nil, !amountSaved {
                Button(action: saveAndPay) {
                    Text("保存并记为已还清")
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .disabled(isSaving)
                .accessibilityIdentifier("bill.fill.saveAndPay")
            }
        }
        .padding(16)
        .background(.bar)
    }

    private func validAmount() -> Decimal? {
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
            errorMessage = "最低还款应在 0 至本期金额之间"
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
            amountSaved = true
            isSaving = true
            Task {
                let warning = await NotificationLifecycle.reconcileAfterBillSave(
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
