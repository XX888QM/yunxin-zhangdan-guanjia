import Foundation

/// 通知标题/正文纯逻辑（不含敏感参考字段）。
enum NotificationContentFormatter {
    enum Occasion: Sendable, Equatable {
        case preDue(month: Int, day: Int)
        case overdue(days: Int)
        /// 出账日催填。`chase` 为 0 指出账当天，1/3 为第 1、3 天催填。
        case fillAmount(chase: Int)
        case test
    }

    static func content(
        billName: String,
        remainingAmount: Decimal,
        amountPending: Bool,
        occasion: Occasion,
        privacy: NotificationPrivacyMode
    ) -> (title: String, body: String) {
        switch occasion {
        case .preDue(let month, let day):
            return preDue(
                billName: billName,
                remainingAmount: remainingAmount,
                amountPending: amountPending,
                month: month,
                day: day,
                privacy: privacy
            )
        case .overdue(let days):
            return overdue(
                billName: billName,
                remainingAmount: remainingAmount,
                amountPending: amountPending,
                days: days,
                privacy: privacy
            )
        case .fillAmount(let chase):
            return fillAmount(billName: billName, chase: chase, privacy: privacy)
        case .test:
            return test(privacy: privacy)
        }
    }

    static func preview(privacy: NotificationPrivacyMode) -> (title: String, body: String) {
        content(
            billName: "房租",
            remainingAmount: 6_500,
            amountPending: false,
            occasion: .preDue(month: 7, day: 20),
            privacy: privacy
        )
    }

    /// 延后提醒来自一条已投递通知；隐私设置可能已收紧，不能原样复用旧敏感正文。
    static func snooze(
        sourceTitle: String,
        sourceBody: String,
        privacy: NotificationPrivacyMode
    ) -> (title: String, body: String) {
        guard privacy == .full else {
            return ("账单提醒", "你有一笔账单待处理，请打开 App 查看")
        }
        return (sourceTitle, sourceBody)
    }

    private static func amountPhrase(remaining: Decimal, amountPending: Bool) -> String? {
        if amountPending { return "金额待填写" }
        if remaining <= 0 { return nil }
        // 不显示无意义的 ¥0；金额用十进制字符串，避免科学计数
        return "待缴¥\(NSDecimalNumber(decimal: remaining).stringValue)"
    }

    private static func preDue(
        billName: String,
        remainingAmount: Decimal,
        amountPending: Bool,
        month: Int,
        day: Int,
        privacy: NotificationPrivacyMode
    ) -> (String, String) {
        switch privacy {
        case .full:
            let amount = amountPhrase(remaining: remainingAmount, amountPending: amountPending)
            let body: String
            if let amount {
                body = "\(billName) \(month)月\(day)日到期，\(amount)"
            } else {
                body = "\(billName) \(month)月\(day)日到期"
            }
            return ("账单到期提醒", body)
        case .hideAmount:
            return ("账单到期提醒", "\(billName) \(month)月\(day)日到期")
        case .hideNameAndAmount:
            return ("账单提醒", "你有一笔账单即将到期，请打开 App 查看")
        }
    }

    private static func overdue(
        billName: String,
        remainingAmount: Decimal,
        amountPending: Bool,
        days: Int,
        privacy: NotificationPrivacyMode
    ) -> (String, String) {
        switch privacy {
        case .full:
            let amount = amountPhrase(remaining: remainingAmount, amountPending: amountPending)
            let body: String
            if let amount {
                body = "\(billName) 已逾期\(days)天，请尽快处理（\(amount)）"
            } else {
                body = "\(billName) 已逾期\(days)天，请尽快处理"
            }
            return ("账单已逾期", body)
        case .hideAmount:
            return ("账单已逾期", "\(billName) 已逾期\(days)天，请尽快处理")
        case .hideNameAndAmount:
            return ("账单提醒", "你有一笔账单已逾期，请打开 App 查看")
        }
    }

    private static func fillAmount(
        billName: String,
        chase: Int,
        privacy: NotificationPrivacyMode
    ) -> (String, String) {
        switch privacy {
        case .full, .hideAmount:
            if chase == 0 {
                return ("账单已出账", "\(billName) 本期账单已出，请填写金额")
            }
            return ("催填账单金额", "\(billName) 金额还没填，请打开 App 补上")
        case .hideNameAndAmount:
            if chase == 0 {
                return ("账单提醒", "你有一笔账单已出账，请打开 App 填写金额")
            }
            return ("账单提醒", "你有一笔账单金额未填，请打开 App 查看")
        }
    }

    private static func test(privacy: NotificationPrivacyMode) -> (String, String) {
        switch privacy {
        case .full:
            return ("还款提醒测试", "云鑫账单管家测试提醒，金额示例 ¥100")
        case .hideAmount:
            return ("还款提醒测试", "云鑫账单管家测试提醒")
        case .hideNameAndAmount:
            return ("账单提醒", "你有一条账单提醒")
        }
    }
}
