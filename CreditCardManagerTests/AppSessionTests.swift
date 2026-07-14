import Foundation
import XCTest
@testable import CreditCardManager

@MainActor
final class AppSessionTests: XCTestCase {
    func testFaceIDIsPersistedOnlyAfterSuccessfulAuthentication() async {
        let defaults = makeDefaults()
        let authentication = FakeAuthenticationClient(results: [.success(true)])
        let session = makeSession(defaults: defaults, authentication: authentication)

        let enabled = await session.enableFaceID()

        XCTAssertTrue(enabled)
        XCTAssertTrue(session.faceIDEnabled)
        XCTAssertTrue(defaults.bool(forKey: AppSession.faceIDEnabledKey))
        XCTAssertEqual(authentication.authenticateCallCount, 1)
    }

    func testCancelledOrFailedAuthenticationDoesNotEnableFaceID() async {
        let defaults = makeDefaults()
        let cancelled = FakeAuthenticationClient(results: [.success(false)])
        let cancelledSession = makeSession(defaults: defaults, authentication: cancelled)
        let wasCancelledEnabled = await cancelledSession.enableFaceID()
        XCTAssertFalse(wasCancelledEnabled)
        XCTAssertFalse(cancelledSession.faceIDEnabled)

        let failed = FakeAuthenticationClient(results: [.failure(AuthenticationError.failed)])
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
            authentication: FakeAuthenticationClient(results: [.success(true)])
        )
        let enabled = await session.enableFaceID()
        XCTAssertTrue(enabled)

        session.disableFaceID()

        XCTAssertFalse(session.faceIDEnabled)
        XCTAssertFalse(defaults.bool(forKey: AppSession.faceIDEnabledKey))
        XCTAssertTrue(session.canShowProtectedContent)
    }

    func testUnsupportedBiometricsDoesNotPromptOrEnableFaceID() async {
        let defaults = makeDefaults()
        let authentication = FakeAuthenticationClient(canAuthenticate: false)
        let session = makeSession(defaults: defaults, authentication: authentication)

        let enabled = await session.enableFaceID()
        XCTAssertFalse(enabled)
        XCTAssertFalse(session.faceIDEnabled)
        XCTAssertEqual(authentication.authenticateCallCount, 0)
    }

    func testEnteringBackgroundLocksEnabledSessionAndUnlockAuthenticates() async {
        let defaults = makeDefaults()
        let authentication = FakeAuthenticationClient(results: [
            .success(true),
            .success(true)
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
        authentication.resolveAll(with: true)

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
        authentication.resolveAll(with: true)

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
        authentication.resolveAll(with: true)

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
        authentication.resolveAll(with: true)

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
        authentication.resolveAll(with: true)
        _ = await firstUnlock.value
        _ = await repeatedUnlock.value

        XCTAssertEqual(callCount, 1)
    }

    func testPersistedFaceIDStartsLockedOnNextLaunch() async {
        let defaults = makeDefaults()
        let firstSession = makeSession(
            defaults: defaults,
            authentication: FakeAuthenticationClient(results: [.success(true)])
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
    private var continuations: [CheckedContinuation<Bool, Never>] = []
    private(set) var authenticateCallCount = 0

    func canAuthenticate() -> Bool { true }

    func authenticate(reason: String) async throws -> Bool {
        authenticateCallCount += 1
        return await withCheckedContinuation { continuation in
            continuations.append(continuation)
        }
    }

    func waitForCallCount(_ expected: Int) async {
        while authenticateCallCount < expected { await Task.yield() }
    }

    func resolveAll(with result: Bool) {
        let pending = continuations
        continuations.removeAll()
        pending.forEach { $0.resume(returning: result) }
    }
}

@MainActor
private final class FakeAuthenticationClient: AuthenticationClient, @unchecked Sendable {
    let canAuthenticateResult: Bool
    var results: [Result<Bool, Error>]
    private(set) var authenticateCallCount = 0

    init(
        canAuthenticate: Bool = true,
        results: [Result<Bool, Error>] = []
    ) {
        canAuthenticateResult = canAuthenticate
        self.results = results
    }

    func canAuthenticate() -> Bool {
        canAuthenticateResult
    }

    func authenticate(reason: String) async throws -> Bool {
        authenticateCallCount += 1
        return try results.removeFirst().get()
    }
}

private enum AuthenticationError: Error {
    case failed
}
