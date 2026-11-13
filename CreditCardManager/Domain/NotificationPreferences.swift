import Foundation

/// 逾期重复提醒频率（全局，UserDefaults）。
enum OverdueReminderFrequency: String, CaseIterable, Sendable, Equatable {
    /// 每天一次，最多 7 次，用账单自己的 reminderHour/Minute
    case dailyOnce
    /// 每两天一次，最多 7 次，覆盖最长约 14 天
    case everyOtherDay
    /// 每天 9/12/20 三次，滚动 7 天
    case threeTimesDaily
    /// 关闭逾期重复提醒（到期前提醒仍有效）
    case off

    var title: String {
        switch self {
        case .dailyOnce: "每天一次"
        case .everyOtherDay: "每两天一次"
        case .threeTimesDaily: "每天三次（9:00、12:00、20:00）"
        case .off: "关闭"
        }
    }

    /// 关闭逾期提醒时，已过还款日、或今天到期且当天提醒时刻已过，又没有待发提醒的账单属按设置不再提醒，不是没排上。
    /// 今天到期但提醒时刻未到时，当天提醒本应还在待发里，查不到就是真没排上。
    func expectsNoReminder(
        dueDate: Date,
        reminderHour: Int,
        reminderMinute: Int,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> Bool {
        guard self == .off else { return false }
        let dueDay = calendar.startOfDay(for: dueDate)
        let today = calendar.startOfDay(for: now)
        if dueDay < today { return true }
        guard dueDay == today,
              let fire = calendar.date(bySettingHour: reminderHour, minute: reminderMinute, second: 0, of: dueDay) else {
            return false
        }
        return now >= fire
    }

    /// 标识符前缀片段，用于区分模式并清理旧模式。
    var identifierToken: String {
        switch self {
        case .dailyOnce: "od1"
        case .everyOtherDay: "od2"
        case .threeTimesDaily: "od3"
        case .off: "od0"
        }
    }
}

/// 通知正文隐私模式（全局，UserDefaults）。
enum NotificationPrivacyMode: String, CaseIterable, Sendable, Equatable {
    case full
    case hideAmount
    case hideNameAndAmount

    var title: String {
        switch self {
        case .full: "显示名称和金额"
        case .hideAmount: "仅显示名称"
        case .hideNameAndAmount: "不显示名称和金额"
        }
    }

    /// 是否比 `other` 藏得更多（按 allCases 顺序：显示全部 < 隐藏金额 < 隐藏名称和金额）。
    func hidesMore(than other: NotificationPrivacyMode) -> Bool {
        (Self.allCases.firstIndex(of: self) ?? 0) > (Self.allCases.firstIndex(of: other) ?? 0)
    }
}

/// 全局通知偏好。
struct NotificationPreferences: Sendable, Equatable {
    var overdueFrequency: OverdueReminderFrequency
    var privacyMode: NotificationPrivacyMode

    static let overdueFrequencyKey = "notification.overdueFrequency"
    static let privacyModeKey = "notification.privacyMode"

    static let `default` = NotificationPreferences(
        overdueFrequency: .dailyOnce,
        privacyMode: .hideAmount
    )

    static func load(from defaults: UserDefaults = .standard) -> NotificationPreferences {
        let overdueRaw = defaults.string(forKey: overdueFrequencyKey)
        let privacyRaw = defaults.string(forKey: privacyModeKey)
        return NotificationPreferences(
            overdueFrequency: OverdueReminderFrequency(rawValue: overdueRaw ?? "") ?? .dailyOnce,
            privacyMode: NotificationPrivacyMode(rawValue: privacyRaw ?? "") ?? .hideAmount
        )
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(overdueFrequency.rawValue, forKey: Self.overdueFrequencyKey)
        defaults.set(privacyMode.rawValue, forKey: Self.privacyModeKey)
    }
}
