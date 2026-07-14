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
    @Published private(set) var isAuthenticating = false

    private let authentication: any AuthenticationClient
    private var generation: UInt = 0
    private var authenticatingGeneration: UInt?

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
        generation &+= 1
        authenticatingGeneration = nil
        isAuthenticating = false
        isUnlocked = false
    }

    private func authenticate() async -> Bool {
        let attemptGeneration = generation
        guard authenticatingGeneration != attemptGeneration else { return false }
        authenticatingGeneration = attemptGeneration
        isAuthenticating = true
        defer {
            if authenticatingGeneration == attemptGeneration {
                authenticatingGeneration = nil
                isAuthenticating = false
            }
        }

        do {
            let succeeded = try await authentication.authenticate(
                reason: "解锁云鑫账单管家"
            )
            guard succeeded, generation == attemptGeneration else { return false }
            isUnlocked = true
            return true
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
