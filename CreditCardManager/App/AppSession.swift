import Combine
import Foundation

@MainActor
final class AppSession: ObservableObject {
    static let hasCompletedOnboardingKey = "hasCompletedOnboarding"
    static let faceIDEnabledKey = "faceIDEnabled"
    static let lastSuccessfulBackupAtKey = "lastSuccessfulBackupAt"
    static let backupReminderSnoozedUntilKey = "backupReminderSnoozedUntil"
    static let reminderCapacityWarningBillIDsKey = "reminderCapacityWarningBillIDs"

    @Published private(set) var hasCompletedOnboarding: Bool
    /// 历史键名 faceIDEnabled；语义为「应用锁」（设备身份验证，含 Face ID + 设备密码）。
    @Published private(set) var faceIDEnabled: Bool
    @Published private(set) var lastSuccessfulBackupAt: Date?
    @Published private(set) var backupReminderSnoozedUntil: Date?

    let appLock: AppLockService

    private let defaults: UserDefaults

    func recordSuccessfulBackup(at date: Date) {
        lastSuccessfulBackupAt = date
        defaults.set(date, forKey: Self.lastSuccessfulBackupAtKey)
    }

    func snoozeBackupReminder(until date: Date) {
        backupReminderSnoozedUntil = date
        defaults.set(date, forKey: Self.backupReminderSnoozedUntilKey)
    }

    func clearBackupHistory() {
        lastSuccessfulBackupAt = nil
        backupReminderSnoozedUntil = nil
        for key in [Self.lastSuccessfulBackupAtKey, Self.backupReminderSnoozedUntilKey, Self.reminderCapacityWarningBillIDsKey] {
            defaults.removeObject(forKey: key)
        }
    }

    /// 同一批或更少的近期无提醒账单不重复提示；出现新账单或风险恢复后再提示。
    func shouldShowReminderCapacityWarning(uncoveredBillIDs: Set<UUID>) -> Bool {
        guard !uncoveredBillIDs.isEmpty else {
            defaults.removeObject(forKey: Self.reminderCapacityWarningBillIDsKey)
            return false
        }
        let identifiers = uncoveredBillIDs.map(\.uuidString).sorted()
        let current = Set(identifiers)
        let previous = Set(defaults.stringArray(forKey: Self.reminderCapacityWarningBillIDsKey) ?? [])
        defaults.set(identifiers, forKey: Self.reminderCapacityWarningBillIDsKey)
        guard !current.isSubset(of: previous) else {
            return false
        }
        return true
    }

    init(
        defaults: UserDefaults = .standard,
        appLock: AppLockService = AppLockService()
    ) {
        self.defaults = defaults
        self.appLock = appLock
        hasCompletedOnboarding = defaults.bool(forKey: Self.hasCompletedOnboardingKey)
        faceIDEnabled = defaults.bool(forKey: Self.faceIDEnabledKey)
        lastSuccessfulBackupAt = defaults.object(forKey: Self.lastSuccessfulBackupAtKey) as? Date
        backupReminderSnoozedUntil = defaults.object(forKey: Self.backupReminderSnoozedUntilKey) as? Date
        if faceIDEnabled { appLock.lock() }
    }

    var canShowProtectedContent: Bool {
        PrivacyShieldPolicy.canRevealSensitiveContent(
            appLockEnabled: faceIDEnabled,
            isUnlocked: appLock.isUnlocked
        )
    }

    @discardableResult
    func enableFaceID() async -> Bool {
        let result = await appLock.enable()
        guard result.isSuccess else { return false }
        faceIDEnabled = true
        defaults.set(true, forKey: Self.faceIDEnabledKey)
        return true
    }

    /// 开启应用锁并返回完整结果（供设置页展示错误文案）。
    func enableAppLock() async -> AppAuthenticationResult {
        let result = await appLock.enable()
        if result.isSuccess {
            faceIDEnabled = true
            defaults.set(true, forKey: Self.faceIDEnabledKey)
        }
        return result
    }

    func disableFaceID() {
        faceIDEnabled = false
        defaults.set(false, forKey: Self.faceIDEnabledKey)
    }

    func completeOnboarding() {
        hasCompletedOnboarding = true
        defaults.set(true, forKey: Self.hasCompletedOnboardingKey)
    }

    /// 引导页首次加卡已保存：先只把「已完成引导」写盘，界面仍停在加卡完成页。
    /// 用户没点「进入首页」就退出时，下次启动直接进首页，不会再引导加卡、重复建卡。
    func persistOnboardingCompletion() {
        defaults.set(true, forKey: Self.hasCompletedOnboardingKey)
    }

    /// 进入 inactive：认证进行中不得加锁（系统 Face ID/密码面板会短暂 inactive）。
    func sceneDidBecomeInactive() {
        guard !appLock.isAuthenticating else { return }
        appLock.lock()
    }

    func sceneDidEnterBackground() {
        appLock.lock()
    }

    @discardableResult
    func unlockIfNeeded() async -> Bool {
        guard faceIDEnabled else { return true }
        return (await appLock.unlock()).isSuccess
    }

    func unlockIfNeededResult() async -> AppAuthenticationResult {
        guard faceIDEnabled else { return .success }
        return await appLock.unlock()
    }
}
