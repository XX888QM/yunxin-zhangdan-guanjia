import Foundation
import LocalAuthentication
import XCTest
@testable import CreditCardManager

@MainActor
final class AppSessionTests: XCTestCase {
    func testFaceIDIsPersistedOnlyAfterSuccessfulAuthentication() async {
        let defaults = makeDefaults()
        let authentication = FakeAuthenticationClient(results: [.success])
        let session = makeSession(defaults: defaults, authentication: authentication)

        let enabled = await session.enableFaceID()

        XCTAssertTrue(enabled)
        XCTAssertTrue(session.faceIDEnabled)
        XCTAssertTrue(defaults.bool(forKey: AppSession.faceIDEnabledKey))
        XCTAssertEqual(authentication.authenticateCallCount, 1)
    }

    func testCancelledOrFailedAuthenticationDoesNotEnableFaceID() async {
        let defaults = makeDefaults()
        let cancelled = FakeAuthenticationClient(results: [.cancelled])
        let cancelledSession = makeSession(defaults: defaults, authentication: cancelled)
        let wasCancelledEnabled = await cancelledSession.enableFaceID()
        XCTAssertFalse(wasCancelledEnabled)
        XCTAssertFalse(cancelledSession.faceIDEnabled)

        let failed = FakeAuthenticationClient(results: [.failed(message: "失败")])
        let failedSession = makeSession(defaults: defaults, authentication: failed)
        let wasFailedEnabled = await failedSession.enableFaceID()
        XCTAssertFalse(wasFailedEnabled)
        XCTAssertFalse(failedSession.faceIDEnabled)
        XCTAssertFalse(defaults.bool(forKey: AppSession.faceIDEnabledKey))
    }

    func testDisablingFaceIDPersistsImmediately() async {
        let defaults = makeDefaults()
        let session = makeSession(
            defaults: defaults,
            authentication: FakeAuthenticationClient(results: [.success])
        )
        let enabled = await session.enableFaceID()
        XCTAssertTrue(enabled)

        session.disableFaceID()

        XCTAssertFalse(session.faceIDEnabled)
        XCTAssertFalse(defaults.bool(forKey: AppSession.faceIDEnabledKey))
        XCTAssertTrue(session.canShowProtectedContent)
    }

    func testUnsupportedDeviceAuthenticationDoesNotEnable() async {
        let defaults = makeDefaults()
        let authentication = FakeAuthenticationClient(canAuthenticate: false)
        let session = makeSession(defaults: defaults, authentication: authentication)

        let enabled = await session.enableFaceID()
        XCTAssertFalse(enabled)
        XCTAssertFalse(session.faceIDEnabled)
        // 走 authenticate 映射为 unavailable，不误开锁
        XCTAssertEqual(authentication.authenticateCallCount, 1)
        if case .unavailable = session.appLock.lastResult {
            // ok
        } else {
            XCTFail("expected unavailable, got \(String(describing: session.appLock.lastResult))")
        }
    }

    func testEnteringBackgroundLocksEnabledSessionAndUnlockAuthenticates() async {
        let defaults = makeDefaults()
        let authentication = FakeAuthenticationClient(results: [
            .success,
            .success
        ])
        let session = makeSession(defaults: defaults, authentication: authentication)
        let enabled = await session.enableFaceID()
        XCTAssertTrue(enabled)

        session.sceneDidEnterBackground()

        XCTAssertFalse(session.canShowProtectedContent)
        let unlocked = await session.unlockIfNeeded()
        XCTAssertTrue(unlocked)
        XCTAssertTrue(session.canShowProtectedContent)
        XCTAssertEqual(authentication.authenticateCallCount, 2)
    }

    func testAuthenticationPanelInactiveDoesNotInvalidateUnlock() async {
        let defaults = makeDefaults()
        defaults.set(true, forKey: AppSession.faceIDEnabledKey)
        let authentication = ControlledAuthenticationClient()
        let session = makeSession(defaults: defaults, authentication: authentication)
        let unlockTask = Task { await session.unlockIfNeeded() }
        await authentication.waitForCallCount(1)

        session.sceneDidBecomeInactive()
        authentication.resolveAll(with: .success)

        let unlocked = await unlockTask.value
        XCTAssertTrue(unlocked)
        XCTAssertTrue(session.canShowProtectedContent)
    }

    func testAuthenticationPanelInactiveDoesNotInvalidateEnable() async {
        let defaults = makeDefaults()
        let authentication = ControlledAuthenticationClient()
        let session = makeSession(defaults: defaults, authentication: authentication)
        let enableTask = Task { await session.enableFaceID() }
        await authentication.waitForCallCount(1)

        session.sceneDidBecomeInactive()
        authentication.resolveAll(with: .success)

        let enabled = await enableTask.value
        XCTAssertTrue(enabled)
        XCTAssertTrue(session.faceIDEnabled)
        XCTAssertTrue(defaults.bool(forKey: AppSession.faceIDEnabledKey))
    }

    func testAuthenticationStartedBeforeBackgroundCannotUnlockAfterLock() async {
        let defaults = makeDefaults()
        defaults.set(true, forKey: AppSession.faceIDEnabledKey)
        let authentication = ControlledAuthenticationClient()
        let session = makeSession(defaults: defaults, authentication: authentication)
        let unlockTask = Task { await session.unlockIfNeeded() }
        await authentication.waitForCallCount(1)

        session.sceneDidEnterBackground()
        authentication.resolveAll(with: .success)

        let unlocked = await unlockTask.value
        XCTAssertFalse(unlocked)
        XCTAssertFalse(session.canShowProtectedContent)
    }

    func testEnableStartedBeforeBackgroundCannotPersistFaceID() async {
        let defaults = makeDefaults()
        let authentication = ControlledAuthenticationClient()
        let session = makeSession(defaults: defaults, authentication: authentication)
        let enableTask = Task { await session.enableFaceID() }
        await authentication.waitForCallCount(1)

        session.sceneDidEnterBackground()
        authentication.resolveAll(with: .success)

        let enabled = await enableTask.value
        XCTAssertFalse(enabled)
        XCTAssertFalse(session.faceIDEnabled)
        XCTAssertFalse(defaults.bool(forKey: AppSession.faceIDEnabledKey))
        XCTAssertTrue(session.canShowProtectedContent)
    }

    func testRepeatedUnlockDoesNotStartConcurrentAuthentication() async {
        let defaults = makeDefaults()
        defaults.set(true, forKey: AppSession.faceIDEnabledKey)
        let authentication = ControlledAuthenticationClient()
        let session = makeSession(defaults: defaults, authentication: authentication)
        let firstUnlock = Task { await session.unlockIfNeeded() }
        await authentication.waitForCallCount(1)

        let repeatedUnlock = Task { await session.unlockIfNeeded() }
        for _ in 0..<10 { await Task.yield() }
        let callCount = authentication.authenticateCallCount
        authentication.resolveAll(with: .success)
        _ = await firstUnlock.value
        _ = await repeatedUnlock.value

        XCTAssertEqual(callCount, 1)
    }

    func testPersistedFaceIDStartsLockedOnNextLaunch() async {
        let defaults = makeDefaults()
        let firstSession = makeSession(
            defaults: defaults,
            authentication: FakeAuthenticationClient(results: [.success])
        )
        let enabled = await firstSession.enableFaceID()
        XCTAssertTrue(enabled)

        let restoredSession = makeSession(
            defaults: defaults,
            authentication: FakeAuthenticationClient()
        )

        XCTAssertTrue(restoredSession.faceIDEnabled)
        XCTAssertFalse(restoredSession.canShowProtectedContent)
    }

    func testDisabledFaceIDNeverBlocksHome() {
        let defaults = makeDefaults()
        let authentication = FakeAuthenticationClient()
        let session = makeSession(defaults: defaults, authentication: authentication)

        session.sceneDidBecomeInactive()

        XCTAssertTrue(session.canShowProtectedContent)
        XCTAssertEqual(authentication.authenticateCallCount, 0)
    }

    func testCompletingOnboardingIsPersisted() {
        let defaults = makeDefaults()
        let session = makeSession(
            defaults: defaults,
            authentication: FakeAuthenticationClient()
        )

        session.completeOnboarding()

        XCTAssertTrue(session.hasCompletedOnboarding)
        XCTAssertTrue(defaults.bool(forKey: AppSession.hasCompletedOnboardingKey))
    }

    func testReminderCapacityWarningOnlyRepeatsForNewOrRestoredBills() {
        let defaults = makeDefaults()
        let session = makeSession(defaults: defaults, authentication: FakeAuthenticationClient())
        let first = UUID()
        let second = UUID()

        XCTAssertTrue(session.shouldShowReminderCapacityWarning(uncoveredBillIDs: [first, second]))
        let reopened = makeSession(defaults: defaults, authentication: FakeAuthenticationClient())
        XCTAssertFalse(reopened.shouldShowReminderCapacityWarning(uncoveredBillIDs: [first, second]))
        XCTAssertFalse(reopened.shouldShowReminderCapacityWarning(uncoveredBillIDs: [first]))
        XCTAssertTrue(reopened.shouldShowReminderCapacityWarning(uncoveredBillIDs: [first, second]))
        XCTAssertFalse(reopened.shouldShowReminderCapacityWarning(uncoveredBillIDs: []))
        XCTAssertTrue(reopened.shouldShowReminderCapacityWarning(uncoveredBillIDs: [first]))
    }

    // MARK: - 设备身份验证 / 并发 / inactive

    func testDeviceOwnerAuthenticationAllowsPasscodeFallback() async {
        let authentication = FakeAuthenticationClient(results: [.success])
        let lock = AppLockService(authentication: authentication)
        lock.lock()
        let result = await lock.unlock()
        XCTAssertEqual(result, .success)
        XCTAssertTrue(lock.isUnlocked)
        XCTAssertEqual(authentication.authenticateCallCount, 1)
    }

    func testAuthenticationCancellationKeepsAppLocked() async {
        let authentication = FakeAuthenticationClient(results: [.cancelled])
        let lock = AppLockService(authentication: authentication)
        lock.lock()
        let result = await lock.unlock()
        XCTAssertEqual(result, .cancelled)
        XCTAssertFalse(lock.isUnlocked)
        XCTAssertEqual(lock.lockErrorMessage, "已取消，可再次尝试。")
    }

    func testAuthenticationFailureAllowsRetry() async {
        let authentication = FakeAuthenticationClient(results: [
            .failed(message: "失败"),
            .success
        ])
        let lock = AppLockService(authentication: authentication)
        lock.lock()
        let first = await lock.unlock()
        XCTAssertEqual(first, .failed(message: "失败"))
        XCTAssertFalse(lock.isUnlocked)
        XCTAssertEqual(lock.lockErrorMessage, "失败")
        let second = await lock.unlock()
        XCTAssertEqual(second, .success)
        XCTAssertTrue(lock.isUnlocked)
        XCTAssertNil(lock.lockErrorMessage)
        XCTAssertEqual(authentication.authenticateCallCount, 2)
    }

    func testBiometryLockoutDoesNotPermanentlyBlockApp() async {
        let authentication = FakeAuthenticationClient(results: [
            .failed(message: "面容 ID 或触控 ID 已锁定，请使用设备密码解锁，或稍后重试。"),
            .success
        ])
        let lock = AppLockService(authentication: authentication)
        lock.lock()
        _ = await lock.unlock()
        XCTAssertFalse(lock.isUnlocked)
        let retry = await lock.unlock()
        XCTAssertEqual(retry, .success)
        XCTAssertTrue(lock.isUnlocked)
    }

    func testConcurrentUnlockRequestsOnlyStartOneAuthentication() async {
        let authentication = ControlledAuthenticationClient()
        let lock = AppLockService(authentication: authentication)
        lock.lock()
        let first = Task { await lock.unlock() }
        await authentication.waitForCallCount(1)
        let second = Task { await lock.unlock() }
        for _ in 0..<10 { await Task.yield() }
        XCTAssertEqual(authentication.authenticateCallCount, 1)
        authentication.resolveAll(with: .success)
        _ = await first.value
        _ = await second.value
        XCTAssertEqual(authentication.authenticateCallCount, 1)
    }

    func testInactiveDuringAuthenticationDoesNotInvalidateCurrentRequest() async {
        let defaults = makeDefaults()
        defaults.set(true, forKey: AppSession.faceIDEnabledKey)
        let authentication = ControlledAuthenticationClient()
        let session = makeSession(defaults: defaults, authentication: authentication)
        let unlockTask = Task { await session.unlockIfNeeded() }
        await authentication.waitForCallCount(1)
        XCTAssertTrue(session.appLock.isAuthenticating)

        let cancelsBeforeInactive = authentication.cancelCallCount
        session.sceneDidBecomeInactive()
        XCTAssertTrue(session.appLock.isAuthenticating)
        // inactive 不得再 cancel 进行中的系统认证
        XCTAssertEqual(authentication.cancelCallCount, cancelsBeforeInactive)

        authentication.resolveAll(with: .success)
        let unlocked = await unlockTask.value
        XCTAssertTrue(unlocked)
        XCTAssertTrue(session.canShowProtectedContent)
    }

    func testBackgroundPrivacyShieldIsVisible() {
        let show = PrivacyShieldPolicy.shouldShowShield(
            scenePhase: .background,
            hasCompletedOnboarding: true,
            appLockEnabled: false,
            isUnlocked: true,
            isAuthenticating: false
        )
        XCTAssertTrue(show)
        let inactive = PrivacyShieldPolicy.shouldShowShield(
            scenePhase: .inactive,
            hasCompletedOnboarding: true,
            appLockEnabled: true,
            isUnlocked: true,
            isAuthenticating: true
        )
        XCTAssertTrue(inactive)
    }

    func testActiveUnlockedStateHidesPrivacyShield() {
        let show = PrivacyShieldPolicy.shouldShowShield(
            scenePhase: .active,
            hasCompletedOnboarding: true,
            appLockEnabled: false,
            isUnlocked: true,
            isAuthenticating: false
        )
        XCTAssertFalse(show)
        let unlockedWithLock = PrivacyShieldPolicy.shouldShowShield(
            scenePhase: .active,
            hasCompletedOnboarding: true,
            appLockEnabled: true,
            isUnlocked: true,
            isAuthenticating: false
        )
        XCTAssertFalse(unlockedWithLock)
    }

    func testActiveLockedStateKeepsSensitiveContentHiddenWithoutShield() {
        XCTAssertFalse(
            PrivacyShieldPolicy.canRevealSensitiveContent(
                appLockEnabled: true,
                isUnlocked: false
            )
        )
        // active + locked：锁屏页保护内容，不得再叠 privacy.shield
        let shield = PrivacyShieldPolicy.shouldShowShield(
            scenePhase: .active,
            hasCompletedOnboarding: true,
            appLockEnabled: true,
            isUnlocked: false,
            isAuthenticating: false
        )
        XCTAssertFalse(shield)
    }

    func testLAErrorMappingCoversUserCancelAndLockout() {
        let cancel = SystemAuthenticationClient.mapError(
            LAError(.userCancel)
        )
        XCTAssertEqual(cancel, .cancelled)
        let lockout = SystemAuthenticationClient.mapError(
            LAError(.biometryLockout)
        )
        if case .failed(let message) = lockout {
            XCTAssertTrue(message.contains("锁定") || message.contains("密码"))
        } else {
            XCTFail("expected failed for biometryLockout, got \(lockout)")
        }
        let noPasscode = SystemAuthenticationClient.mapError(
            LAError(.passcodeNotSet)
        )
        if case .unavailable = noPasscode {
            // ok
        } else {
            XCTFail("expected unavailable for passcodeNotSet, got \(noPasscode)")
        }
    }

    func testUnavailableResultSurfacesPasscodeHint() async {
        let authentication = FakeAuthenticationClient(results: [
            .unavailable(message: "请先在系统设置中设置设备密码，再开启应用锁。")
        ])
        let lock = AppLockService(authentication: authentication)
        lock.lock()
        let result = await lock.unlock()
        if case .unavailable(let message) = result {
            XCTAssertTrue(message.contains("设备密码") || message.contains("系统设置"))
        } else {
            XCTFail("expected unavailable")
        }
        XCTAssertEqual(lock.lockErrorMessage, result.userFacingMessage)
        XCTAssertFalse(lock.isUnlocked)
    }

    func testLockClearsStaleErrorMessage() async {
        let authentication = FakeAuthenticationClient(results: [
            .failed(message: "旧错误"),
            .success
        ])
        let lock = AppLockService(authentication: authentication)
        lock.lock()
        _ = await lock.unlock()
        XCTAssertEqual(lock.lockErrorMessage, "旧错误")
        lock.lock()
        XCTAssertNil(lock.lockErrorMessage)
    }

    func testBackgroundCancelsInFlightAuthenticationBeforeNextAttempt() async {
        let authentication = ControlledAuthenticationClient()
        let lock = AppLockService(authentication: authentication)
        lock.lock()
        let first = Task { await lock.unlock() }
        await authentication.waitForCallCount(1)
        XCTAssertEqual(authentication.cancelCallCount, 1) // lock() 时已 cancel 一次

        // background → lock 再次 cancel
        lock.lock()
        XCTAssertGreaterThanOrEqual(authentication.cancelCallCount, 2)

        authentication.resolveAll(with: .success)
        _ = await first.value
        XCTAssertFalse(lock.isUnlocked)

        // 新的一次认证
        let second = Task { await lock.unlock() }
        await authentication.waitForCallCount(2)
        authentication.resolveAll(with: .success)
        let unlocked = await second.value
        XCTAssertTrue(unlocked.isSuccess)
        XCTAssertTrue(lock.isUnlocked)
    }

    func testOldAuthenticationResultCannotUnlockAfterBackground() async {
        let authentication = ControlledAuthenticationClient()
        let lock = AppLockService(authentication: authentication)
        lock.lock()
        let first = Task { await lock.unlock() }
        await authentication.waitForCallCount(1)

        lock.lock() // 模拟 background
        authentication.resolveAll(with: .success)
        let stale = await first.value
        XCTAssertFalse(stale.isSuccess)
        XCTAssertFalse(lock.isUnlocked)
    }

    func testOnlyOneAuthenticationRequestIsActive() async {
        let authentication = ControlledAuthenticationClient()
        let lock = AppLockService(authentication: authentication)
        lock.lock()
        async let a = lock.unlock()
        await authentication.waitForCallCount(1)
        async let b = lock.unlock()
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(authentication.authenticateCallCount, 1)
        authentication.resolveAll(with: .success)
        _ = await a
        _ = await b
        XCTAssertEqual(authentication.authenticateCallCount, 1)
    }

    func testCancelledUnlockTaskDoesNotStartAuthentication() async {
        let authentication = FakeAuthenticationClient(results: [.success])
        let lock = AppLockService(authentication: authentication)
        lock.lock()

        let task = Task {
            await lock.unlock()
        }
        // 在 Task 体调用 unlock 前取消，要求 unlock 检测到 isCancelled 且不 authenticate
        task.cancel()
        let result = await task.value

        XCTAssertEqual(result, .cancelled)
        XCTAssertEqual(authentication.authenticateCallCount, 0)
        XCTAssertFalse(lock.isUnlocked)
        XCTAssertNil(lock.lastResult)
    }

    func testCancelledEnableTaskDoesNotStartAuthentication() async {
        let authentication = FakeAuthenticationClient(results: [.success])
        let defaults = makeDefaults()
        let session = makeSession(defaults: defaults, authentication: authentication)

        let task = Task {
            await session.enableAppLock()
        }
        task.cancel()
        let result = await task.value

        XCTAssertEqual(result, .cancelled)
        XCTAssertEqual(authentication.authenticateCallCount, 0)
        XCTAssertFalse(session.faceIDEnabled)
        XCTAssertFalse(defaults.bool(forKey: AppSession.faceIDEnabledKey))
        XCTAssertNil(session.appLock.lastResult)
    }

    private func makeDefaults() -> UserDefaults {
        let suiteName = "AppSessionTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suiteName)
        }
        return defaults
    }

    private func makeSession(
        defaults: UserDefaults,
        authentication: any AuthenticationClient
    ) -> AppSession {
        AppSession(
            defaults: defaults,
            appLock: AppLockService(authentication: authentication)
        )
    }
}

@MainActor
private final class ControlledAuthenticationClient: AuthenticationClient,
    @unchecked Sendable {
    private var continuations: [CheckedContinuation<AppAuthenticationResult, Never>] = []
    private(set) var authenticateCallCount = 0
    private(set) var cancelCallCount = 0

    func canAuthenticate() -> Bool { true }

    func authenticate(reason: String) async -> AppAuthenticationResult {
        authenticateCallCount += 1
        return await withCheckedContinuation { continuation in
            continuations.append(continuation)
        }
    }

    func cancelAuthentication() {
        cancelCallCount += 1
        // 不 resolve continuations：模拟 invalidate 后系统抛错由调用方 generation 丢弃
    }

    func waitForCallCount(_ expected: Int) async {
        while authenticateCallCount < expected { await Task.yield() }
    }

    func resolveAll(with result: AppAuthenticationResult) {
        let pending = continuations
        continuations.removeAll()
        pending.forEach { $0.resume(returning: result) }
    }
}

@MainActor
private final class FakeAuthenticationClient: AuthenticationClient, @unchecked Sendable {
    let canAuthenticateResult: Bool
    var results: [AppAuthenticationResult]
    private(set) var authenticateCallCount = 0
    private(set) var cancelCallCount = 0

    init(
        canAuthenticate: Bool = true,
        results: [AppAuthenticationResult] = []
    ) {
        canAuthenticateResult = canAuthenticate
        self.results = results
    }

    func canAuthenticate() -> Bool {
        canAuthenticateResult
    }

    func authenticate(reason: String) async -> AppAuthenticationResult {
        authenticateCallCount += 1
        guard canAuthenticateResult else {
            return .unavailable(message: "当前设备无法进行身份验证，请先在系统设置中设置设备密码。")
        }
        guard !results.isEmpty else { return .success }
        return results.removeFirst()
    }

    func cancelAuthentication() {
        cancelCallCount += 1
    }
}
