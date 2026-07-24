import XCTest
@testable import CreditCardManager

final class UnlockPromptPolicyTests: XCTestCase {
    func testInitialLockedLaunchPromptsOnce() {
        var policy = UnlockPromptPolicy(autoPromptArmed: true)
        XCTAssertTrue(policy.shouldAutoPrompt(appLockEnabled: true, isUnlocked: false))
        policy.consumeAutoPrompt()
        XCTAssertFalse(policy.shouldAutoPrompt(appLockEnabled: true, isUnlocked: false))
    }

    func testBackgroundReturnPromptsOnce() {
        var policy = UnlockPromptPolicy(autoPromptArmed: false)
        policy.noteLockedDueToLifecycle(isAuthenticationPanel: false)
        XCTAssertTrue(policy.shouldAutoPrompt(appLockEnabled: true, isUnlocked: false))
        policy.consumeAutoPrompt()
        XCTAssertFalse(policy.shouldAutoPrompt(appLockEnabled: true, isUnlocked: false))
    }

    func testOrdinaryInactiveReturnPromptsOnce() {
        var policy = UnlockPromptPolicy(autoPromptArmed: false)
        policy.noteLockedDueToLifecycle(isAuthenticationPanel: false)
        XCTAssertTrue(policy.shouldAutoPrompt(appLockEnabled: true, isUnlocked: false))
        policy.consumeAutoPrompt()
        XCTAssertFalse(policy.shouldAutoPrompt(appLockEnabled: true, isUnlocked: false))
    }

    func testAuthenticationInactiveDoesNotArmAnotherPrompt() {
        var policy = UnlockPromptPolicy(autoPromptArmed: false)
        policy.noteLockedDueToLifecycle(isAuthenticationPanel: true)
        XCTAssertFalse(policy.shouldAutoPrompt(appLockEnabled: true, isUnlocked: false))
    }

    func testCancelledAuthenticationDoesNotAutomaticallyPromptAgain() {
        var policy = UnlockPromptPolicy(autoPromptArmed: true)
        policy.consumeAutoPrompt()
        let attempt = policy.beginAuthenticationAttempt()
        XCTAssertTrue(policy.noteAuthenticationFinished(.cancelled, attemptID: attempt))
        XCTAssertFalse(policy.shouldAutoPrompt(appLockEnabled: true, isUnlocked: false))
    }

    func testFailedAuthenticationDoesNotAutomaticallyPromptAgain() {
        var policy = UnlockPromptPolicy(autoPromptArmed: true)
        policy.consumeAutoPrompt()
        let attempt = policy.beginAuthenticationAttempt()
        XCTAssertTrue(policy.noteAuthenticationFinished(.failed(message: "失败"), attemptID: attempt))
        XCTAssertFalse(policy.shouldAutoPrompt(appLockEnabled: true, isUnlocked: false))
    }

    func testUnavailableAuthenticationDoesNotAutomaticallyPromptAgain() {
        var policy = UnlockPromptPolicy(autoPromptArmed: true)
        policy.consumeAutoPrompt()
        let attempt = policy.beginAuthenticationAttempt()
        XCTAssertTrue(
            policy.noteAuthenticationFinished(.unavailable(message: "不可用"), attemptID: attempt)
        )
        XCTAssertFalse(policy.shouldAutoPrompt(appLockEnabled: true, isUnlocked: false))
    }

    func testManualRetryAfterCancellationStartsAuthentication() {
        var policy = UnlockPromptPolicy(autoPromptArmed: true)
        policy.consumeAutoPrompt()
        let attempt = policy.beginAuthenticationAttempt()
        _ = policy.noteAuthenticationFinished(.cancelled, attemptID: attempt)
        XCTAssertFalse(policy.shouldAutoPrompt(appLockEnabled: true, isUnlocked: false))
        XCTAssertTrue(policy.allowsManualRetry(appLockEnabled: true, isUnlocked: false))
    }

    func testSuccessfulAuthenticationDoesNotPromptAgain() {
        var policy = UnlockPromptPolicy(autoPromptArmed: true)
        policy.consumeAutoPrompt()
        let attempt = policy.beginAuthenticationAttempt()
        _ = policy.noteAuthenticationFinished(.success, attemptID: attempt)
        XCTAssertFalse(policy.shouldAutoPrompt(appLockEnabled: true, isUnlocked: true))
        XCTAssertFalse(policy.allowsManualRetry(appLockEnabled: true, isUnlocked: true))
    }

    func testLateCancelledResultAfterBackgroundDoesNotDisarmNextAutoPrompt() {
        var policy = UnlockPromptPolicy(autoPromptArmed: true)
        policy.consumeAutoPrompt()
        let firstAttempt = policy.beginAuthenticationAttempt()

        // background：重新武装下一次自动认证，并使 firstAttempt 失效
        policy.noteLockedDueToLifecycle(isAuthenticationPanel: false)
        XCTAssertTrue(policy.shouldAutoPrompt(appLockEnabled: true, isUnlocked: false))
        XCTAssertTrue(policy.autoPromptArmed)

        // 旧 cancelled 晚到
        XCTAssertFalse(
            policy.noteAuthenticationFinished(.cancelled, attemptID: firstAttempt)
        )
        XCTAssertTrue(
            policy.autoPromptArmed,
            "旧 cancelled 不得关掉 background 后重新武装的自动解锁"
        )
        XCTAssertTrue(policy.shouldAutoPrompt(appLockEnabled: true, isUnlocked: false))
    }

    func testLateSuccessResultAfterBackgroundDoesNotDisarmNextAutoPrompt() {
        var policy = UnlockPromptPolicy(autoPromptArmed: true)
        policy.consumeAutoPrompt()
        let firstAttempt = policy.beginAuthenticationAttempt()

        policy.noteLockedDueToLifecycle(isAuthenticationPanel: false)
        XCTAssertTrue(policy.autoPromptArmed)

        XCTAssertFalse(policy.noteAuthenticationFinished(.success, attemptID: firstAttempt))
        XCTAssertTrue(policy.autoPromptArmed)
        XCTAssertTrue(policy.shouldAutoPrompt(appLockEnabled: true, isUnlocked: false))
    }

    @MainActor
    func testLateResultThenActiveStartsSecondAuthentication() async {
        // 第一次挂起，background 后 cancel 结束；第二次用队列 success
        let controlled = ControlledLateClient(followUpResults: [.success])
        let lock = AppLockService(authentication: controlled)
        lock.lock()

        var policy = UnlockPromptPolicy(autoPromptArmed: true)
        policy.consumeAutoPrompt()
        let firstAttempt = policy.beginAuthenticationAttempt()

        let firstTask = Task { await lock.unlock() }
        await controlled.waitForCallCount(1)
        XCTAssertEqual(controlled.authenticateCallCount, 1)

        // background：武装下一次，并使旧 attempt 失效
        policy.noteLockedDueToLifecycle(isAuthenticationPanel: false)
        XCTAssertTrue(policy.autoPromptArmed)
        lock.lock() // invalidate + 结束挂起认证

        _ = await firstTask.value
        // 旧结果晚到（或 lock 已取消）不得 disarm
        XCTAssertFalse(policy.noteAuthenticationFinished(.cancelled, attemptID: firstAttempt))
        XCTAssertTrue(policy.autoPromptArmed)

        // 回 active：第二次认证
        XCTAssertTrue(policy.shouldAutoPrompt(appLockEnabled: true, isUnlocked: false))
        policy.consumeAutoPrompt()
        let secondAttempt = policy.beginAuthenticationAttempt()
        let second = await lock.unlock()
        XCTAssertEqual(second, .success)
        XCTAssertEqual(controlled.authenticateCallCount, 2)
        XCTAssertTrue(policy.noteAuthenticationFinished(second, attemptID: secondAttempt))
    }

    @MainActor
    func testCancelThenManualSuccessSequenceCallCounts() async {
        let authentication = SequenceCountingClient(results: [
            .cancelled,
            .success
        ])
        let lock = AppLockService(authentication: authentication)
        lock.lock()

        let first = await lock.unlock()
        XCTAssertEqual(first, .cancelled)
        XCTAssertEqual(authentication.authenticateCallCount, 1)

        var policy = UnlockPromptPolicy(autoPromptArmed: true)
        policy.consumeAutoPrompt()
        let attempt = policy.beginAuthenticationAttempt()
        _ = policy.noteAuthenticationFinished(first, attemptID: attempt)
        XCTAssertFalse(policy.shouldAutoPrompt(appLockEnabled: true, isUnlocked: false))
        XCTAssertEqual(authentication.authenticateCallCount, 1)

        XCTAssertTrue(policy.allowsManualRetry(appLockEnabled: true, isUnlocked: false))
        let second = await lock.unlock()
        XCTAssertEqual(second, .success)
        XCTAssertEqual(authentication.authenticateCallCount, 2)
    }
}

@MainActor
private final class SequenceCountingClient: AuthenticationClient, @unchecked Sendable {
    private var results: [AppAuthenticationResult]
    private(set) var authenticateCallCount = 0

    init(results: [AppAuthenticationResult]) {
        self.results = results
    }

    func canAuthenticate() -> Bool { true }

    func authenticate(reason: String) async -> AppAuthenticationResult {
        authenticateCallCount += 1
        if results.isEmpty { return .success }
        return results.removeFirst()
    }

    func cancelAuthentication() {}
}

@MainActor
private final class ControlledLateClient: AuthenticationClient, @unchecked Sendable {
    private var continuations: [CheckedContinuation<AppAuthenticationResult, Never>] = []
    private var followUpResults: [AppAuthenticationResult]
    private var hangNext = true
    private(set) var authenticateCallCount = 0

    init(followUpResults: [AppAuthenticationResult] = []) {
        self.followUpResults = followUpResults
    }

    func canAuthenticate() -> Bool { true }

    func authenticate(reason: String) async -> AppAuthenticationResult {
        authenticateCallCount += 1
        if hangNext {
            hangNext = false
            return await withCheckedContinuation { continuation in
                continuations.append(continuation)
            }
        }
        if followUpResults.isEmpty { return .success }
        return followUpResults.removeFirst()
    }

    func cancelAuthentication() {
        // 模拟 invalidate：挂起中的认证以 cancelled 结束
        resolveAll(with: .cancelled)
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
