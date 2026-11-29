import Foundation
import SwiftData

/// 一步完成的账单操作：首页「我已还款」、通知上的「已还清 / 填写金额 / 已办」以及对应的撤销。
/// 写账仍走 `PaymentRecordCoordinator` / `BillEditTransaction`，保存成功后统一补齐账期并差量对账提醒。
@MainActor
struct BillQuickActions {
    /// 撤销凭据：通知 userInfo 与界面撤销条都只带这个，不带金额等敏感内容。
    enum UndoToken: Equatable {
        case payment(UUID)
        /// 带上「已办」的时间：之后又重新标记已办时，旧通知上的撤销不能撤掉新的。
        case completion(billID: UUID, at: TimeInterval)
        case filledAndPaid(billID: UUID, paymentID: UUID)

        var encoded: String {
            switch self {
            case let .payment(id): "payment:\(id.uuidString)"
            case let .completion(billID, at): "completion:\(billID.uuidString):\(at)"
            case let .filledAndPaid(billID, paymentID): "filled:\(billID.uuidString):\(paymentID.uuidString)"
            }
        }

        init?(encoded: String) {
            let parts = encoded.split(separator: ":").map(String.init)
            switch parts.first {
            case "payment":
                guard parts.count == 2, let id = UUID(uuidString: parts[1]) else { return nil }
                self = .payment(id)
            case "completion":
                guard parts.count == 3, let id = UUID(uuidString: parts[1]),
                      let at = TimeInterval(parts[2]) else { return nil }
                self = .completion(billID: id, at: at)
            case "filled":
                guard parts.count == 3, let bill = UUID(uuidString: parts[1]),
                      let payment = UUID(uuidString: parts[2]) else { return nil }
                self = .filledAndPaid(billID: bill, paymentID: payment)
            default:
                return nil
            }
        }
    }

    struct Outcome {
        let message: String
        let undo: UndoToken?
        let report: PaymentRecordPostSaveReport?
    }

    enum QuickActionError: LocalizedError, Equatable {
        case billNotFound
        case nothingToPay
        case invalidAmount
        case alreadyUndone
        case amountAlreadyFilled

        var errorDescription: String? {
            switch self {
            case .billNotFound: "这笔账单不存在或已被删除。"
            case .nothingToPay: "这笔账单已经还清了。"
            case .invalidAmount: "请输入大于 0 的金额，最多保留两位小数。"
            case .alreadyUndone: "已经撤销过了。"
            case .amountAlreadyFilled: "本期金额已经填过了，如需修改请打开 App。"
            }
        }
    }

    let modelContext: ModelContext
    let notificationScheduler: NotificationScheduler
    var now: () -> Date = Date.init

    func bill(id: UUID) -> Bill? {
        try? modelContext.fetch(FetchDescriptor<Bill>(predicate: #Predicate { $0.id == id })).first
    }

    /// 把剩余金额一次记成已还。金额未填的账单需先给出本期金额（`fillAmountAndMarkPaid`）。
    func markFullyPaid(_ bill: Bill) async throws -> Outcome {
        if bill.isReminderItem { return try await markDone(bill) }
        guard !bill.amountPending else { throw QuickActionError.invalidAmount }
        let remaining = BillRules.remaining(amount: bill.amount, paid: bill.paidAmount)
        guard remaining > 0 else { throw QuickActionError.nothingToPay }
        let result = try await PaymentRecordCoordinator(modelContext: modelContext, now: now)
            .addAndReconcile(
                to: bill,
                amount: remaining,
                paidAt: now(),
                notificationScheduler: notificationScheduler
            )
        return Outcome(
            message: "已还清 \(bill.displayName)",
            undo: .payment(result.record.id),
            report: result.postSaveReport
        )
    }

    /// 金额未填的账单：填上本期金额（及最低还款）并同时记为全部还清，金额与还款流水在同一次保存里落盘；
    /// 失败则两者都不写，界面上的金额改回原样。
    func fillAmountAndMarkPaid(_ bill: Bill, amount: Decimal, minimumPayment: Decimal? = nil) async throws -> Outcome {
        guard bill.amountPending else { throw QuickActionError.amountAlreadyFilled }
        guard amount > 0, BillInputRules.isAllowedNewAmount(amount) else { throw QuickActionError.invalidAmount }
        guard amount >= bill.paidAmount else { throw PaymentRecordError.exceedsRemaining }
        if let minimumPayment {
            guard minimumPayment >= 0, minimumPayment <= amount else { throw QuickActionError.invalidAmount }
        }
        let previous = (bill.amount, bill.amountPending, bill.minimumPayment, bill.isEdited, bill.updatedAt)
        bill.amount = amount
        bill.amountPending = false
        bill.minimumPayment = minimumPayment ?? bill.minimumPayment
        bill.isEdited = true
        bill.updatedAt = now()
        let remaining = BillRules.remaining(amount: amount, paid: bill.paidAmount)
        let result: PaymentRecordMutationResult
        do {
            result = try await PaymentRecordCoordinator(modelContext: modelContext, now: now)
                .addAndReconcile(
                    to: bill,
                    amount: remaining,
                    paidAt: now(),
                    notificationScheduler: notificationScheduler
                )
        } catch {
            // 还款没记上（含校验失败、保存失败）：金额也不落盘，改回原样，避免半成功。
            bill.amount = previous.0
            bill.amountPending = previous.1
            bill.minimumPayment = previous.2
            bill.isEdited = previous.3
            bill.updatedAt = previous.4
            throw error
        }
        return Outcome(
            message: "已还清 \(bill.displayName)",
            undo: .filledAndPaid(billID: bill.id, paymentID: result.record.id),
            report: result.postSaveReport
        )
    }

    /// 只填本期金额（出账催填通知上的输入框）。
    func fillAmount(_ bill: Bill, amount: Decimal) async throws -> Outcome {
        try fill(bill, amount: amount)
        let report = await PaymentRecordCoordinator(modelContext: modelContext, now: now)
            .reconcileAfterSave(notificationScheduler: notificationScheduler)
        return Outcome(message: "已填写 \(bill.displayName) 本期金额", undo: nil, report: report)
    }

    func markDone(_ bill: Bill) async throws -> Outcome {
        guard bill.isReminderItem else { return try await markFullyPaid(bill) }
        guard bill.completedAt == nil else { throw QuickActionError.nothingToPay }
        let doneAt = now()
        try BillEditTransaction.perform(bill: bill, modelContext: modelContext) {
            bill.completedAt = doneAt
            bill.isEdited = true
            bill.updatedAt = now()
        }
        let report = await PaymentRecordCoordinator(modelContext: modelContext, now: now)
            .reconcileAfterSave(notificationScheduler: notificationScheduler)
        return Outcome(
            message: "已办 \(bill.displayName)",
            undo: .completion(billID: bill.id, at: doneAt.timeIntervalSince1970),
            report: report
        )
    }

    func undo(_ token: UndoToken) async throws -> Outcome {
        switch token {
        case let .payment(paymentID):
            let payment = try paymentRecord(id: paymentID)
            let name = payment.bill?.displayName ?? "账单"
            let result = try await PaymentRecordCoordinator(modelContext: modelContext, now: now)
                .voidAndReconcile(payment, notificationScheduler: notificationScheduler)
            return Outcome(message: "已撤销 \(name) 的还款", undo: nil, report: result.postSaveReport)
        case let .completion(billID, at):
            guard let bill = bill(id: billID) else { throw QuickActionError.billNotFound }
            guard let completedAt = bill.completedAt,
                  abs(completedAt.timeIntervalSince1970 - at) < 0.001 else { throw QuickActionError.alreadyUndone }
            try BillEditTransaction.perform(bill: bill, modelContext: modelContext) {
                bill.completedAt = nil
                bill.updatedAt = now()
            }
            let report = await PaymentRecordCoordinator(modelContext: modelContext, now: now)
                .reconcileAfterSave(notificationScheduler: notificationScheduler)
            return Outcome(message: "已撤销 \(bill.displayName)「已办」", undo: nil, report: report)
        case let .filledAndPaid(billID, paymentID):
            // 只撤销还款；填写的本期金额保留（那是账单上的真实数字）。
            let payment = try paymentRecord(id: paymentID)
            guard payment.bill?.id == billID else { throw QuickActionError.billNotFound }
            return try await undo(.payment(paymentID))
        }
    }

    private func fill(_ bill: Bill, amount: Decimal) throws {
        // 只给「金额待填」的账单填：旧的催填通知或延后提醒不能覆盖已经填好的金额。
        guard bill.amountPending else { throw QuickActionError.amountAlreadyFilled }
        guard amount > 0, BillInputRules.isAllowedNewAmount(amount) else {
            throw QuickActionError.invalidAmount
        }
        guard amount >= bill.paidAmount else { throw PaymentRecordError.exceedsRemaining }
        try BillEditTransaction.perform(bill: bill, modelContext: modelContext) {
            bill.amount = amount
            bill.amountPending = false
            bill.isEdited = true
            bill.updatedAt = now()
        }
    }

    private func paymentRecord(id: UUID) throws -> PaymentRecord {
        guard let record = try modelContext.fetch(
            FetchDescriptor<PaymentRecord>(predicate: #Predicate { $0.id == id })
        ).first else { throw QuickActionError.billNotFound }
        guard !record.isVoided else { throw QuickActionError.alreadyUndone }
        return record
    }
}

/// 把通知按钮映射到 `BillQuickActions`，并生成结果通知文案。
@MainActor
enum NotificationQuickActionPerformer {
    static func perform(
        _ action: NotificationScheduler.QuickAction,
        actions: BillQuickActions
    ) async -> NotificationScheduler.QuickActionResult {
        do {
            let outcome: BillQuickActions.Outcome
            let billID: UUID?
            switch action {
            case let .markPaid(id):
                guard let bill = actions.bill(id: id) else { throw BillQuickActions.QuickActionError.billNotFound }
                outcome = try await actions.markFullyPaid(bill)
                billID = id
            case let .markDone(id):
                guard let bill = actions.bill(id: id) else { throw BillQuickActions.QuickActionError.billNotFound }
                outcome = try await actions.markDone(bill)
                billID = id
            case let .fillAmount(id, text):
                guard let bill = actions.bill(id: id) else { throw BillQuickActions.QuickActionError.billNotFound }
                guard let amount = BillInputRules.decimal(from: normalizedAmountText(text)) else {
                    throw BillQuickActions.QuickActionError.invalidAmount
                }
                outcome = try await actions.fillAmount(bill, amount: amount)
                billID = id
            case let .undo(token):
                guard let undo = BillQuickActions.UndoToken(encoded: token) else {
                    throw BillQuickActions.QuickActionError.alreadyUndone
                }
                outcome = try await actions.undo(undo)
                billID = nil
            }
            return .init(
                title: outcome.undo == nil ? "已完成" : "已记录，可撤销",
                body: outcome.message + (outcome.undo == nil ? "" : "。点错了长按这条通知选「撤销」"),
                undoToken: outcome.undo?.encoded,
                billID: billID
            )
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? "请打开 App 后再试。"
            return .init(title: "未能处理", body: message, undoToken: nil, billID: nil)
        }
    }

    /// 通知输入框里用户可能带「¥」「元」、全角数字或千分位逗号。
    nonisolated static func normalizedAmountText(_ text: String) -> String {
        let halfWidth = text.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? text
        let cleaned = halfWidth
            .replacingOccurrences(of: "¥", with: "")
            .replacingOccurrences(of: "￥", with: "")
            .replacingOccurrences(of: "元", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // 只认规范的千分位写法，其余原样返回交给严格解析（「1.2.3,45」这类乱写必须被拒）。
        func matches(_ pattern: String) -> Bool {
            cleaned.range(of: pattern, options: .regularExpression) != nil
        }
        if matches(#"^\d{1,3}(,\d{3})+(\.\d+)?$"#) {          // 1,230 / 1,230.50
            return cleaned.replacingOccurrences(of: ",", with: "")
        }
        if matches(#"^\d{1,3}(\.\d{3})+,\d{1,2}$"#) {          // 1.230,50（欧式）
            return cleaned.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: ".")
        }
        return cleaned
    }
}
