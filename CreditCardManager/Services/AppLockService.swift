import Combine
import LocalAuthentication

@MainActor
protocol AuthenticationClient: Sendable {
    func canAuthenticate() -> Bool
    func authenticate(reason: String) async throws -> Bool
}

@MainActor
struct SystemAuthenticationClient: AuthenticationClient {
    func canAuthenticate() -> Bool {
        let context = LAContext()
        var error: NSError?
        return context.canEvaluatePolicy(
            .deviceOwnerAuthenticationWithBiometrics,
            error: &error
        )
    }

    func authenticate(reason: String) async throws -> Bool {
        let context = LAContext()
        return try await context.evaluatePolicy(
            .deviceOwnerAuthenticationWithBiometrics,
            localizedReason: reason
        )
    }
}

@MainActor
final class AppLockService: ObservableObject {
    @Published private(set) var isUnlocked = true

    private let authentication: any AuthenticationClient

    init(authentication: any AuthenticationClient = SystemAuthenticationClient()) {
        self.authentication = authentication
    }

    func enable() async -> Bool {
        guard authentication.canAuthenticate() else { return false }
        return await authenticate()
    }

    func unlock() async -> Bool {
        guard !isUnlocked else { return true }
        guard authentication.canAuthenticate() else { return false }
        return await authenticate()
    }

    func lock() {
        isUnlocked = false
    }

    private func authenticate() async -> Bool {
        do {
            let succeeded = try await authentication.authenticate(
                reason: "解锁信用卡管家"
            )
            if succeeded { isUnlocked = true }
            return succeeded
        } catch {
            return false
        }
    }
}

#if DEBUG
@MainActor
struct UITestAuthenticationClient: AuthenticationClient {
    func canAuthenticate() -> Bool { true }
    func authenticate(reason: String) async throws -> Bool { true }
}
#endif
