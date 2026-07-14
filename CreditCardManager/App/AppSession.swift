import Combine
import Foundation

@MainActor
final class AppSession: ObservableObject {
    static let hasCompletedOnboardingKey = "hasCompletedOnboarding"
    static let faceIDEnabledKey = "faceIDEnabled"

    @Published private(set) var hasCompletedOnboarding: Bool
    @Published private(set) var faceIDEnabled: Bool

    let appLock: AppLockService

    private let defaults: UserDefaults

    init(
        defaults: UserDefaults = .standard,
        appLock: AppLockService = AppLockService()
    ) {
        self.defaults = defaults
        self.appLock = appLock
        hasCompletedOnboarding = defaults.bool(forKey: Self.hasCompletedOnboardingKey)
        faceIDEnabled = defaults.bool(forKey: Self.faceIDEnabledKey)
        if faceIDEnabled { appLock.lock() }
    }

    var canShowProtectedContent: Bool {
        !faceIDEnabled || appLock.isUnlocked
    }

    func enableFaceID() async -> Bool {
        guard await appLock.enable() else { return false }
        faceIDEnabled = true
        defaults.set(true, forKey: Self.faceIDEnabledKey)
        return true
    }

    func disableFaceID() {
        faceIDEnabled = false
        defaults.set(false, forKey: Self.faceIDEnabledKey)
    }

    func completeOnboarding() {
        hasCompletedOnboarding = true
        defaults.set(true, forKey: Self.hasCompletedOnboardingKey)
    }

    func sceneDidBecomeInactive() {
        guard !appLock.isAuthenticating else { return }
        appLock.lock()
    }

    func sceneDidEnterBackground() {
        appLock.lock()
    }

    func unlockIfNeeded() async -> Bool {
        guard faceIDEnabled else { return true }
        return await appLock.unlock()
    }
}
