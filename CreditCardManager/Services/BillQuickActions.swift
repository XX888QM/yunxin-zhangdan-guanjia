import Foundation
import SwiftData

/// 一步完成的账单操作：首页「我已还款」、通知上的「已还清 / 填写金额 / 已办」以及对应的撤销。
/// 写账仍走 `PaymentRecordCoordinator` / `BillEditTransaction`，保存成功后统一补齐账期并差量对账提醒。
@MainActor
struct BillQuickActions {
    /// 撤销凭据：通知 userInfo 与界面撤销条都只带这个，不带金额等敏感内容。
    enum UndoToken: Equatable {
        case payment(billID: UUID, paymentID: UUID, revision: String)
        /// 带上「已办」的时间：之后又重新标记已办时，旧通知上的撤销不能撤掉新的。
        case completion(billID: UUID, at: TimeInterval)

        var billID: UUID {
            switch self {
            case let .payment(id, _, _), let .completion(id, _): id
            }
        }

        var encoded: String {
            switch self {
            case let .payment(billID, paymentID, revision): "payment:\(billID.uuidString):\(paymentID.uuidString):\(revision)"
            case let .completion(billID, at): "completion:\(billID.uuidString):\(at)"
            }
        }

        init?(encoded: String) {
            let parts = encoded.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            switch parts.first {
            case "payment":
                guard parts.count == 4, let bill = UUID(uuidString: parts[1]),
                      let payment = UUID(uuidString: parts[2]), UInt64(parts[3]) != nil else { return nil }
                self = .payment(billID: bill, paymentID: payment, revision: parts[3])
            case "completion":
                guard parts.count == 3, let id = UUID(uuidString: parts[1]),
                      let at = TimeInterval(parts[2]) else { return nil }
                self = .completion(billID: id, at: at)
            default:
                return nil
            }
        }
    }

    struct Outcome {
        let message: String
        let undo: UndoToken?
        let report: PaymentRecordPostSaveReport?
        var recordChanged = false

        var isCurrentFullPayment: Bool {
            if case .payment? = undo { return true }
            return false
        }
    }

    enum QuickActionError: LocalizedError, Equatable {
        case billNotFound
        case nothingToPay
        case invalidAmount
        case alreadyUndone
        case amountAlreadyFilled
        case staleAction

        var errorDescription: String? {
            switch self {
            case .billNotFound: "账单不存在或已删除。"
            case .nothingToPay: "本期已处理，无需重复操作。"
            case .invalidAmount: "请输入大于 0 的金额，最多保留两位小数。"
            case .alreadyUndone: "此操作已撤销。"
            case .amountAlreadyFilled: "本期金额已填写。请在应用中修改本期账单。"
            case .staleAction: "操作已失效，请在应用中核对最新记录。"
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
        let coordinator = PaymentRecordCoordinator(modelContext: modelContext, now: now)
        let record = try coordinator.add(to: bill, amount: remaining, paidAt: now())
        // 对账期间流水可能再次被编辑，撤销只能针对刚保存的版本。
        let undo = UndoToken.payment(
            billID: bill.id, paymentID: record.id,
            revision: NotificationQuickActionPerformer.revision(for: record.updatedAt)
        )
        return await reconciledOutcome(bill, message: "已还清 \(bill.displayName)", undo: undo)
    }

    /// 金额未填的账单：填上本期金额（及最低还款）并同时记为全部还清，金额与还款流水在同一次保存里落盘；
    /// 失败则两者都不写，界面上的金额改回原样。
    func fillAmountAndMarkPaid(_ bill: Bill, amount: Decimal, minimumPayment: Decimal? = nil) async throws -> Outcome {
        guard bill.amountPending, !bill.isReminderItem else { throw QuickActionError.amountAlreadyFilled }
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
        do {
            // 撤销只冲销还款，保留本期金额。
            return try await markFullyPaid(bill)
        } catch {
            // 还款没记上（含校验失败、保存失败）：金额也不落盘，改回原样，避免半成功。
            bill.amount = previous.0
            bill.amountPending = previous.1
            bill.minimumPayment = previous.2
            bill.isEdited = previous.3
            bill.updatedAt = previous.4
            throw error
        }
    }

    /// 只填本期金额（出账催填通知上的输入框）。
    func fillAmount(_ bill: Bill, amount: Decimal) async throws -> Outcome {
        try fill(bill, amount: amount)
        return await reconciledOutcome(bill, message: "已填写 \(bill.displayName) 本期金额")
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
        return await reconciledOutcome(
            bill, message: "已办理「\(bill.displayName)」",
            undo: .completion(billID: bill.id, at: doneAt.timeIntervalSince1970)
        )
    }

    func undo(_ token: UndoToken) async throws -> Outcome {
        switch token {
        case let .payment(billID, paymentID, revision):
            let payment = try paymentRecord(id: paymentID)
            guard let bill = payment.bill, bill.id == billID,
                  revision == NotificationQuickActionPerformer.revision(for: payment.updatedAt) else {
                throw QuickActionError.staleAction
            }
            try PaymentRecordCoordinator(modelContext: modelContext, now: now).void(payment)
            return await reconciledOutcome(bill, message: "已撤销 \(bill.displayName) 的还款")
        case let .completion(billID, at):
            guard let bill = bill(id: billID) else { throw QuickActionError.billNotFound }
            guard let completedAt = bill.completedAt,
                  abs(completedAt.timeIntervalSince1970 - at) < 0.001 else { throw QuickActionError.alreadyUndone }
            try BillEditTransaction.perform(bill: bill, modelContext: modelContext) {
                bill.completedAt = nil
                bill.updatedAt = now()
            }
            return await reconciledOutcome(bill, message: "已撤销「\(bill.displayName)」的办理记录")
        }
    }

    private func reconciledOutcome(_ bill: Bill, message: String, undo: UndoToken? = nil) async -> Outcome {
        let id = bill.id
        let savedAt = bill.updatedAt
        let paidAmount = bill.paidAmount
        let completedAt = bill.completedAt
        let report = await PaymentRecordCoordinator(modelContext: modelContext, now: now)
            .reconcileAfterSave(for: bill, notificationScheduler: notificationScheduler)
        // 等待通知中心时可能已改账或清空，先重新查库，再读取仍有效的对象。
        let changed = Outcome(message: "记录已变更，请核对", undo: nil, report: report, recordChanged: true)
        guard let current = self.bill(id: id), current === bill, current.updatedAt == savedAt,
              current.paidAmount == paidAmount, current.completedAt == completedAt else { return changed }
        if case let .payment(_, paymentID, revision) = undo {
            guard !current.isSkipped, !current.amountPending, current.paidAmount == current.amount,
                  let record = try? paymentRecord(id: paymentID), record.bill === current,
                  NotificationQuickActionPerformer.revision(for: record.updatedAt) == revision else { return changed }
        }
        return Outcome(message: message, undo: undo, report: report)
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
    nonisolated static func revision(for date: Date) -> String {
        String(date.timeIntervalSinceReferenceDate.bitPattern)
    }

    static func perform(
        _ action: NotificationScheduler.QuickAction,
        actions: BillQuickActions
    ) async -> NotificationScheduler.QuickActionResult {
        func currentBill(_ id: UUID, _ expectedRevision: String?, reminder: Bool = false) throws -> Bill {
            guard let bill = actions.bill(id: id) else { throw BillQuickActions.QuickActionError.billNotFound }
            guard expectedRevision == revision(for: bill.updatedAt), bill.isOpen, bill.isReminderItem == reminder else {
                throw BillQuickActions.QuickActionError.staleAction
            }
            return bill
        }

        do {
            let outcome: BillQuickActions.Outcome
            let billID: UUID?
            switch action {
            case let .markPaid(id, revision):
                let bill = try currentBill(id, revision)
                outcome = try await actions.markFullyPaid(bill)
                billID = id
            case let .markDone(id, revision):
                let bill = try currentBill(id, revision, reminder: true)
                outcome = try await actions.markDone(bill)
                billID = id
            case let .fillAmount(id, text, revision):
                let bill = try currentBill(id, revision)
                guard let amount = BillInputRules.decimal(from: normalizedAmountText(text)) else {
                    throw BillQuickActions.QuickActionError.invalidAmount
                }
                outcome = try await actions.fillAmount(bill, amount: amount)
                billID = id
            case let .undo(token):
                guard let undo = BillQuickActions.UndoToken(encoded: token) else {
                    throw BillQuickActions.QuickActionError.staleAction
                }
                outcome = try await actions.undo(undo)
                billID = undo.billID
            }
            let undoHint = outcome.undo == nil ? "" : "。如需撤销，请长按此通知并选择「撤销」"
            if let report = outcome.report {
                let warning: String?
                if report.scheduleErrorMessage != nil {
                    warning = "以后各期未能更新，请重新打开应用核对。"
                } else if report.notificationReport.failedOnlyForAuthorization {
                    warning = "通知权限未开启，提醒未更新。请在系统设置中开启通知。"
                } else if !report.notificationReport.isSuccessful {
                    warning = "部分提醒未能安排，请在「我的」→「通知」中重新安排提醒。"
                } else if actions.notificationScheduler.shouldPresentCapacityWarning(for: report.notificationReport) {
                    warning = "近期有账单未安排提醒，请打开应用查看。"
                } else {
                    warning = nil
                }
                if let warning {
                    return .init(
                        title: outcome.recordChanged ? outcome.message : "已保存，请核对",
                        body: outcome.message + undoHint + "。" + warning,
                        undoToken: outcome.undo?.encoded, billID: billID, privateBody: warning
                    )
                }
            }
            if outcome.recordChanged {
                return .init(title: outcome.message, body: "请打开应用查看最新记录。", undoToken: nil,
                             billID: billID, privateBody: "请打开应用查看最新记录。")
            }
            return .init(
                title: outcome.undo == nil ? "已完成" : "已记录，可撤销",
                body: outcome.message + undoHint,
                undoToken: outcome.undo?.encoded,
                billID: billID
            )
        } catch {
            let message = (error as? BillQuickActions.QuickActionError)?.errorDescription
                ?? (error as? PaymentRecordError)?.errorDescription ?? "请重新打开应用后重试。"
            return .init(title: "未能处理", body: message, undoToken: nil, billID: nil, privateBody: message)
        }
    }

    /// 通知输入框里用户可能带「¥」「元」、全角数字或千分位逗号。
    nonisolated static func normalizedAmountText(_ text: String) -> String {
        let halfWidth = text.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? text
        // 只剥去首尾单位，不能把「10元5」拼成「105」。
        var cleaned = halfWidth.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("¥") || cleaned.hasPrefix("￥") { cleaned.removeFirst() }
        if cleaned.hasSuffix("元") { cleaned.removeLast() }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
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
