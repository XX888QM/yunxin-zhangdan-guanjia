import SwiftUI

struct AppRootView: View {
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var session: AppSession
    @ObservedObject private var appLock: AppLockService

    private let notificationScheduler: NotificationScheduler
    private let requestsSystemPermission: Bool

    init(
        session: AppSession,
        notificationScheduler: NotificationScheduler,
        requestsSystemPermission: Bool
    ) {
        self.session = session
        appLock = session.appLock
        self.notificationScheduler = notificationScheduler
        self.requestsSystemPermission = requestsSystemPermission
    }

    var body: some View {
        Group {
            if !session.hasCompletedOnboarding {
                OnboardingView(
                    session: session,
                    notificationScheduler: notificationScheduler,
                    requestsSystemPermission: requestsSystemPermission
                )
            } else if session.canShowProtectedContent {
                Text(AppIdentity.displayName)
            } else {
                lockView
            }
        }
        .onChange(of: scenePhase, initial: true) { _, newPhase in
            switch newPhase {
            case .active:
                if session.hasCompletedOnboarding {
                    Task { _ = await session.unlockIfNeeded() }
                }
            case .inactive, .background:
                session.sceneDidBecomeInactive()
            @unknown default:
                break
            }
        }
    }

    private var lockView: some View {
        ContentUnavailableView {
            Label("已锁定", systemImage: "lock.fill")
        } description: {
            Text("使用 Face ID 解锁后查看账单")
        } actions: {
            Button("使用 Face ID 解锁") {
                Task { _ = await session.unlockIfNeeded() }
            }
            .buttonStyle(.borderedProminent)
        }
    }
}
