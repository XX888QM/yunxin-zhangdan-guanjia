import Foundation

/// 纯离线 App 的数据只在本机：从未备份且已用满 7 天，或距上次成功导出满 30 天，就在待办页轻提醒。
enum BackupReminderPolicy {
    static let firstReminderDays = 7
    static let repeatReminderDays = 30
    static let snoozeDays = 7

    static func shouldRemind(
        lastBackupAt: Date?,
        earliestDataAt: Date?,
        snoozedUntil: Date?,
        now: Date,
        calendar: Calendar = .current
    ) -> Bool {
        guard let earliestDataAt else { return false }
        if let snoozedUntil, snoozedUntil > now { return false }
        let reference = lastBackupAt ?? earliestDataAt
        let threshold = lastBackupAt == nil ? firstReminderDays : repeatReminderDays
        let days = calendar.dateComponents([.day], from: reference, to: now).day ?? 0
        return days >= threshold
    }

    /// 横幅文案用的天数；从未备份返回 nil。
    static func daysSinceBackup(_ lastBackupAt: Date?, now: Date, calendar: Calendar = .current) -> Int? {
        lastBackupAt.map { calendar.dateComponents([.day], from: $0, to: now).day ?? 0 }
    }
}
