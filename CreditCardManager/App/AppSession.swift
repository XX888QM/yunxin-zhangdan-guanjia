import Combine
import Foundation

@MainActor
final class AppSession: ObservableObject {
    static let hasCompletedOnboardingKey = "hasCompletedOnboarding"
    static let faceIDEnabledKey = "faceIDEnabled"
    static let lastSuccessfulBackupAtKey = "lastSuccessfulBackupAt"
    static let backupReminderSnoozedUntilKey = "backupReminderSnoozedUntil"
    static let hasShownReminderCapacityWarningKey = "hasShownReminderCapacityWarning"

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

    /// 容量恢复后允许下次再次超限时提示一次，避免每次回前台重复打断用户。
    func shouldShowReminderCapacityWarning(isAtCapacity: Bool) -> Bool {
        guard isAtCapacity else {
            defaults.set(false, forKey: Self.hasShownReminderCapacityWarningKey)
            return false
        }
        guard !defaults.bool(forKey: Self.hasShownReminderCapacityWarningKey) else {
            return false
        }
        defaults.set(true, forKey: Self.hasShownReminderCapacityWarningKey)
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
