import SwiftUI

/// 后台/非活跃隐私遮罩是否展示的纯逻辑（与 Face ID 系统弹窗 guard 配套）。
/// 规则：active 永远不遮罩；锁屏页本身不含账单信息。仅 inactive/background 盖全屏遮罩。
enum PrivacyShieldPolicy {
    /// - Parameters:
    ///   - scenePhase: 当前场景阶段
    ///   - hasCompletedOnboarding: 引导完成前不遮
    ///   - appLockEnabled: 是否开启应用锁（active 时不影响遮罩）
    ///   - isUnlocked: 应用锁是否已解锁（active 时不影响遮罩）
    ///   - isAuthenticating: 认证进行中（系统面板会短暂 inactive，遮罩可显示但不重置认证）
    static func shouldShowShield(
        scenePhase: ScenePhase,
        hasCompletedOnboarding: Bool,
        appLockEnabled: Bool,
        isUnlocked: Bool,
        isAuthenticating: Bool
    ) -> Bool {
        guard hasCompletedOnboarding else { return false }
        // active 永远不显示遮罩，避免盖住可操作的锁屏页。
        _ = appLockEnabled
        _ = isUnlocked
        _ = isAuthenticating

        switch scenePhase {
        case .active:
            return false
        case .inactive, .background:
            return true
        @unknown default:
            return true
        }
    }

    /// 敏感内容是否允许出现在界面（非锁屏）。
    static func canRevealSensitiveContent(
        appLockEnabled: Bool,
        isUnlocked: Bool
    ) -> Bool {
        !appLockEnabled || isUnlocked
    }
}
