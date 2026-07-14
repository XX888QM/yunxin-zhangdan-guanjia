import SwiftUI

struct AppRootView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var unlockTask: Task<Void, Never>?
    @State private var unlockRequestID: UUID?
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
                TabView {
                    CardListView(notificationScheduler: notificationScheduler)
                        .tabItem {
                            Label("卡片", systemImage: "creditcard")
                        }

                    BillListView(notificationScheduler: notificationScheduler)
                        .tabItem {
                            Label("账单", systemImage: "doc.text")
                        }
                }
            } else {
                lockView
            }
        }
        .onChange(of: scenePhase, initial: true) { _, newPhase in
            switch newPhase {
            case .active:
                if session.hasCompletedOnboarding {
                    startUnlock()
                }
            case .inactive, .background:
                cancelUnlock()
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
                startUnlock()
            }
            .buttonStyle(.borderedProminent)
            .disabled(unlockRequestID != nil || appLock.isAuthenticating)
        }
    }

    private func startUnlock() {
        guard unlockRequestID == nil else { return }
        let requestID = UUID()
        unlockRequestID = requestID
        unlockTask = Task {
            _ = await session.unlockIfNeeded()
            guard unlockRequestID == requestID else { return }
            unlockRequestID = nil
            unlockTask = nil
        }
    }

    private func cancelUnlock() {
        unlockTask?.cancel()
        unlockTask = nil
        unlockRequestID = nil
    }
}
