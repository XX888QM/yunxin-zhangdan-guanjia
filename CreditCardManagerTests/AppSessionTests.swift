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

        session.sceneDidBecomeInactive()

        XCTAssertFalse(session.canShowProtectedContent)
        let unlocked = await session.unlockIfNeeded()
        XCTAssertTrue(unlocked)
        XCTAssertTrue(session.canShowProtectedContent)
        XCTAssertEqual(authentication.authenticateCallCount, 2)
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
        authentication: FakeAuthenticationClient
    ) -> AppSession {
        AppSession(
            defaults: defaults,
            appLock: AppLockService(authentication: authentication)
        )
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
