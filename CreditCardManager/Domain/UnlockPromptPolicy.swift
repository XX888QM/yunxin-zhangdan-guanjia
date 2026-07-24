import Foundation

/// 控制「是否在回到 active 时自动发起一次设备身份验证」。
///
/// 使用 `attemptGeneration` 丢弃 background 前已发起、却晚到的旧认证结果，
/// 避免旧 cancelled/success 把刚重新武装的自动解锁关掉。
struct UnlockPromptPolicy: Equatable, Sendable {
    /// 为 true 时，下一次 active 且处于锁定可自动弹一次认证。
    private(set) var autoPromptArmed: Bool
    /// 当前有效的认证代次；lifecycle lock 会递增，旧 finish 必须忽略。
    private(set) var attemptGeneration: UInt
    /// 进行中的认证 attempt（start 时绑定 generation）。
    private(set) var activeAttemptID: UInt?

    init(autoPromptArmed: Bool = true, attemptGeneration: UInt = 0) {
        self.autoPromptArmed = autoPromptArmed
        self.attemptGeneration = attemptGeneration
        self.activeAttemptID = nil
    }

    /// 生命周期导致锁定（非系统认证面板）。
    mutating func noteLockedDueToLifecycle(isAuthenticationPanel: Bool) {
        // 使进行中的 attempt 失效，晚到的 finish 将被忽略。
        attemptGeneration &+= 1
        activeAttemptID = nil
        if isAuthenticationPanel {
            // 认证系统面板引起的 inactive：不重新武装。
            return
        }
        autoPromptArmed = true
    }

    /// 开始一次认证；返回本 attempt 的 generation，finish 时必须带上。
    @discardableResult
    mutating func beginAuthenticationAttempt() -> UInt {
        let id = attemptGeneration
        activeAttemptID = id
        return id
    }

    /// 认证结束。仅当 `attemptID` 仍是当前有效 generation 时才更新策略。
    /// 返回是否接受了该结果（旧/失效 attempt 返回 false）。
    @discardableResult
    mutating func noteAuthenticationFinished(
        _ result: AppAuthenticationResult,
        attemptID: UInt
    ) -> Bool {
        guard attemptID == attemptGeneration, activeAttemptID == attemptID else {
            // 旧请求：不得改 armed、不得清新请求
            return false
        }
        activeAttemptID = nil
        // 无论结果如何，自动弹窗额度用完；失败/取消后必须用户手动重试。
        autoPromptArmed = false
        _ = result
        return true
    }

    /// 是否应在当前 active 自动发起认证。
    func shouldAutoPrompt(appLockEnabled: Bool, isUnlocked: Bool) -> Bool {
        guard appLockEnabled, !isUnlocked else { return false }
        return autoPromptArmed
    }

    /// 决定自动弹窗后立即消耗，保证只自动一次。
    mutating func consumeAutoPrompt() {
        autoPromptArmed = false
    }

    /// 手动重试不依赖 armed 标志。
    func allowsManualRetry(appLockEnabled: Bool, isUnlocked: Bool) -> Bool {
        appLockEnabled && !isUnlocked
    }
}
