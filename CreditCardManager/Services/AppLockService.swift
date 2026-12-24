import Combine
import LocalAuthentication

/// 设备身份验证结果（生物识别 + 设备密码，由系统 deviceOwnerAuthentication 提供）。
enum AppAuthenticationResult: Equatable, Sendable {
    case success
    case cancelled
    case failed(message: String)
    case unavailable(message: String)

    var isSuccess: Bool {
        if case .success = self { return true }
        return false
    }

    /// 锁屏页展示用文案；success 为 nil。
    var userFacingMessage: String? {
        switch self {
        case .success:
            nil
        case .cancelled:
            "已取消，可再次尝试。"
        case .failed(let message), .unavailable(let message):
            message
        }
    }
}

@MainActor
protocol AuthenticationClient: Sendable {
    /// 设备是否具备至少一种可用的身份验证（生物识别或设备密码）。
    func canAuthenticate() -> Bool
    /// 执行系统身份验证（Face ID / Touch ID / 设备密码，由系统策略决定）。
    func authenticate(reason: String) async -> AppAuthenticationResult
    /// 取消进行中的系统认证（invalidate LAContext）。background / lock 时调用。
    func cancelAuthentication()
}

/// 系统实现：持有当前 LAContext，可在 lock/background 时 invalidate。
@MainActor
final class SystemAuthenticationClient: AuthenticationClient {
    private var activeContext: LAContext?

    func canAuthenticate() -> Bool {
        let context = LAContext()
        var error: NSError?
        return context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error)
    }

    func authenticate(reason: String) async -> AppAuthenticationResult {
        // 新请求前先清掉旧 context，避免两块系统面板。
        cancelAuthentication()
        let context = LAContext()
        activeContext = context
        defer {
            if activeContext === context {
                activeContext = nil
            }
        }

        var evaluateError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &evaluateError) else {
            return mapEvaluateError(evaluateError)
        }
        do {
            let succeeded = try await context.evaluatePolicy(
                .deviceOwnerAuthentication,
                localizedReason: reason
            )
            return succeeded ? .success : .failed(message: "身份验证未通过，请重试。")
        } catch {
            return mapAuthenticationError(error)
        }
    }

    func cancelAuthentication() {
        activeContext?.invalidate()
        activeContext = nil
    }

    /// 将 LAError 映射为可向用户展示的结果（不崩溃、不永久锁死）。
    static func mapError(_ error: Error) -> AppAuthenticationResult {
        SystemAuthenticationClient().mapAuthenticationError(error)
    }

    private func mapEvaluateError(_ error: NSError?) -> AppAuthenticationResult {
        if let error {
            return mapAuthenticationError(error)
        }
        return .unavailable(message: "当前设备无法进行身份验证。")
    }

    private func mapAuthenticationError(_ error: Error) -> AppAuthenticationResult {
        let laError = error as? LAError
        let code = laError?.code
        switch code {
        case .userCancel, .appCancel:
            return .cancelled
        case .systemCancel:
            return .cancelled
        case .authenticationFailed:
            return .failed(message: "身份验证失败，可重试或使用设备密码。")
        case .biometryLockout:
            return .failed(message: "面容 ID 或触控 ID 已锁定，请使用设备密码解锁，或稍后重试。")
        case .biometryNotEnrolled, .biometryNotAvailable:
            return .failed(message: "面容 ID 或触控 ID 不可用，请使用设备密码。")
        case .passcodeNotSet:
            return .unavailable(message: "请先在系统设置中设置设备密码，再开启应用锁。")
        case .userFallback:
            return .failed(message: "请使用设备密码完成验证。")
        case .invalidContext:
            return .cancelled
        default:
            if let laError {
                return .failed(message: laError.localizedDescription)
            }
            return .failed(message: "身份验证失败，请重试。")
        }
    }
}

@MainActor
final class AppLockService: ObservableObject {
    @Published private(set) var isUnlocked = true
    @Published private(set) var isAuthenticating = false
    @Published private(set) var lastResult: AppAuthenticationResult?

    private let authentication: any AuthenticationClient
    private var generation: UInt = 0
    private var authenticatingGeneration: UInt?

    init(authentication: any AuthenticationClient = SystemAuthenticationClient()) {
        self.authentication = authentication
    }

    var canUseDeviceAuthentication: Bool {
        authentication.canAuthenticate()
    }

    /// 锁屏页展示的错误/提示（success 为 nil）。
    var lockErrorMessage: String? {
        lastResult?.userFacingMessage
    }

    func enable() async -> AppAuthenticationResult {
        // 已取消的 Task：不弹系统认证、不写 lastResult、不开启应用锁。
        if Task.isCancelled { return .cancelled }
        return await authenticate()
    }

    func unlock() async -> AppAuthenticationResult {
        guard !isUnlocked else {
            lastResult = .success
            return .success
        }
        if Task.isCancelled { return .cancelled }
        return await authenticate()
    }

    /// 锁定并取消进行中的系统认证，bump generation 使旧结果失效。
    func lock() {
        authentication.cancelAuthentication()
        generation &+= 1
        authenticatingGeneration = nil
        isAuthenticating = false
        isUnlocked = false
        lastResult = nil
    }

    /// 认证进行中时，系统弹窗导致的 inactive 不得调用此方法重置认证。
    private func authenticate() async -> AppAuthenticationResult {
        // 真正调用 AuthenticationClient 前必须再检查取消。
        if Task.isCancelled { return .cancelled }

        let attemptGeneration = generation
        // 同一代认证进行中：拒绝并发二次请求，避免叠多个系统面板。
        guard authenticatingGeneration != attemptGeneration else {
            return .failed(message: "正在验证，请稍候。")
        }
        if Task.isCancelled { return .cancelled }

        authenticatingGeneration = attemptGeneration
        isAuthenticating = true
        lastResult = nil
        defer {
            if authenticatingGeneration == attemptGeneration {
                authenticatingGeneration = nil
                isAuthenticating = false
            }
        }

        // 进入系统面板前最后一次检查，避免 inactive/background 刚 cancel 仍弹窗。
        if Task.isCancelled { return .cancelled }

        let result = await authentication.authenticate(reason: "解锁云鑫账单管家")
        // 后台 lock 会 bump generation，旧请求即使成功也不能解锁。
        guard generation == attemptGeneration else {
            // 不写 lastResult，避免过期错误刷到新锁屏
            return .cancelled
        }
        if Task.isCancelled {
            // 取消路径：不解锁、不写错误
            return .cancelled
        }
        lastResult = result
        if case .success = result {
            isUnlocked = true
        }
        return result
    }
}

#if DEBUG
@MainActor
final class UITestAuthenticationClient: AuthenticationClient {
    /// `true`：自动成功；`false`：走 sequence / failureResult。
    var alwaysSucceed: Bool
    /// 失败时返回的结果（默认 failed）。
    var failureResult: AppAuthenticationResult
    /// 第几次 authenticate 起改为成功（1-based）；nil 表示永不因计数成功。
    var succeedAfterAttempts: Int?
    /// 按调用顺序返回的结果；用尽后回落 alwaysSucceed/failureResult。
    /// 例：cancel → success 用于 `-ui-auth-sequence-cancel-success`。
    var sequence: [AppAuthenticationResult]
    private(set) var authenticateCallCount = 0
    private(set) var cancelCallCount = 0

    init(
        alwaysSucceed: Bool = true,
        failureResult: AppAuthenticationResult = .failed(message: "UI 测试保持锁定"),
        succeedAfterAttempts: Int? = nil,
        sequence: [AppAuthenticationResult] = []
    ) {
        self.alwaysSucceed = alwaysSucceed
        self.failureResult = failureResult
        self.succeedAfterAttempts = succeedAfterAttempts
        self.sequence = sequence
    }

    func canAuthenticate() -> Bool { true }

    func authenticate(reason: String) async -> AppAuthenticationResult {
        authenticateCallCount += 1
        if !sequence.isEmpty {
            let index = authenticateCallCount - 1
            if index < sequence.count {
                return sequence[index]
            }
        }
        if alwaysSucceed { return .success }
        if let threshold = succeedAfterAttempts, authenticateCallCount >= threshold {
            return .success
        }
        return failureResult
    }

    func cancelAuthentication() {
        cancelCallCount += 1
    }
}
#endif
