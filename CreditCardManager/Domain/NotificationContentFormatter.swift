import Foundation

/// 通知标题/正文纯逻辑（不含敏感参考字段）。
enum NotificationContentFormatter {
    enum Occasion: Sendable, Equatable {
        /// `daysUntil` 为提醒送达时距到期日的天数，用于「今天要还 / 还有3天」这类标题。
        case preDue(month: Int, day: Int, daysUntil: Int? = nil)
        case overdue(days: Int)
        /// 宽限期最后一天（用户为该账单设置了宽限天数）。
        case graceLastDay
        /// 出账日催填。`chase` 为 0 指出账当天，1/3 为第 1、3 天催填。
        case fillAmount(chase: Int)
        case test
    }

    static func content(
        billName: String,
        remainingAmount: Decimal,
        amountPending: Bool,
        occasion: Occasion,
        privacy: NotificationPrivacyMode,
        isReminderItem: Bool = false
    ) -> (title: String, body: String) {
        if isReminderItem {
            return reminderItem(billName: billName, occasion: occasion, privacy: privacy)
        }
        switch occasion {
        case .preDue(let month, let day, let daysUntil):
            return preDue(
                billName: billName,
                remainingAmount: remainingAmount,
                amountPending: amountPending,
                month: month,
                day: day,
                daysUntil: daysUntil,
                privacy: privacy
            )
        case .graceLastDay:
            switch privacy {
            case .full, .hideAmount:
                return ("宽限期最后一天", "\(billName) 今天是宽限期最后一天，请尽快还款，还完点「已还清」")
            case .hideNameAndAmount:
                return ("账单提醒", "你有一笔账单今天宽限期结束，请打开 App 查看")
            }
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

    /// 锁屏一眼能分清轻重：今天/明天/还有几天。
    private static func preDueTitle(daysUntil: Int?) -> String {
        switch daysUntil {
        case 0: "今天要还"
        case 1: "明天要还"
        case let days? where days > 1: "还有\(days)天到期"
        default: "账单到期提醒"
        }
    }

    private static func preDue(
        billName: String,
        remainingAmount: Decimal,
        amountPending: Bool,
        month: Int,
        day: Int,
        daysUntil: Int?,
        privacy: NotificationPrivacyMode
    ) -> (String, String) {
        let title = preDueTitle(daysUntil: daysUntil)
        switch privacy {
        case .full:
            let amount = amountPhrase(remaining: remainingAmount, amountPending: amountPending)
            let body: String
            if let amount {
                body = "\(billName) \(month)月\(day)日到期，\(amount)"
            } else {
                body = "\(billName) \(month)月\(day)日到期"
            }
            return (title, body)
        case .hideAmount:
            return (title, "\(billName) \(month)月\(day)日到期")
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
                body = "\(billName) 已过还款日\(days)天（\(amount)），还完点「已还清」就不再提醒"
            } else {
                body = "\(billName) 已过还款日\(days)天，还完点「已还清」就不再提醒"
            }
            return ("账单已逾期", body)
        case .hideAmount:
            return ("账单已逾期", "\(billName) 已过还款日\(days)天，还完点「已还清」就不再提醒")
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

    /// 到期事项（年费、年检、证件到期等）没有金额，只提醒办理。
    private static func reminderItem(
        billName: String,
        occasion: Occasion,
        privacy: NotificationPrivacyMode
    ) -> (String, String) {
        let name = privacy == .hideNameAndAmount ? "你有一项事项" : billName
        switch occasion {
        case .preDue(let month, let day, let daysUntil):
            let title = switch daysUntil {
            case 0: "今天到期"
            case 1: "明天到期"
            case let days? where days > 1: "还有\(days)天到期"
            default: "到期提醒"
            }
            return (title, "\(name) \(month)月\(day)日到期，办完点「已办」")
        case .overdue(let days):
            return ("事项已过期", "\(name) 已过期\(days)天，办完点「已办」就不再提醒")
        case .graceLastDay, .fillAmount, .test:
            return ("到期提醒", "\(name) 待办理，请打开 App 查看")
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
