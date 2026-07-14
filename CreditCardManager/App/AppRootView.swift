import SwiftData
import SwiftUI

enum AppTheme: Int, CaseIterable {
    case system = 0, light, dark

    static let storageKey = "appTheme"

    var title: String {
        switch self {
        case .system: "跟随系统"
        case .light: "浅色"
        case .dark: "深色"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

struct AppRootView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @State private var unlockTask: Task<Void, Never>?
    @State private var unlockRequestID: UUID?
    @ObservedObject private var session: AppSession
    @ObservedObject private var appLock: AppLockService

    @AppStorage(AppTheme.storageKey) private var appTheme = AppTheme.system.rawValue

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
                RootTabView(
                    session: session,
                    notificationScheduler: notificationScheduler
                )
            } else {
                lockView
            }
        }
        .environment(\.locale, Locale(identifier: "zh-Hans-CN"))
        .preferredColorScheme(AppTheme(rawValue: appTheme)?.colorScheme ?? nil)
        .onChange(of: scenePhase, initial: true) { _, newPhase in
            switch newPhase {
            case .active:
                Task {
                    await NotificationLifecycle.reconcileIfActive(
                        newPhase,
                        modelContext: modelContext,
                        scheduler: notificationScheduler
                    )
                }
                if session.hasCompletedOnboarding {
                    startUnlock()
                }
            case .inactive:
                guard !appLock.isAuthenticating else { break }
                cancelUnlock()
                session.sceneDidBecomeInactive()
            case .background:
                cancelUnlock()
                session.sceneDidEnterBackground()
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
            .frame(minHeight: 44)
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

struct RootTabView: View {
    @ObservedObject var session: AppSession
    let notificationScheduler: NotificationScheduler

    var body: some View {
        TabView {
            HomeView(notificationScheduler: notificationScheduler)
                .tabItem {
                    Label("账单", systemImage: "list.bullet.rectangle")
                        .accessibilityIdentifier("tab.bills")
                }

            StatisticsView()
                .tabItem {
                    Label("统计", systemImage: "chart.bar")
                        .accessibilityIdentifier("tab.statistics")
                }

            SettingsView(
                session: session,
                notificationScheduler: notificationScheduler
            )
                .tabItem {
                    Label("我的", systemImage: "person.crop.circle")
                        .accessibilityIdentifier("tab.profile")
                }
        }
    }
}
