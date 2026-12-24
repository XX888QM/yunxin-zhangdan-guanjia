import SwiftData
import SwiftUI
import UIKit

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

/// 测试专用：请求显示/隐藏窗口级隐私遮罩（仅 DEBUG + UI Testing）。
enum PrivacyShieldTestTrigger {
    static let showNotification = Notification.Name("ccm.ui.showWindowPrivacyShield")
    static let hideNotification = Notification.Name("ccm.ui.hideWindowPrivacyShield")
}

struct AppRootView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @State private var unlockTask: Task<Void, Never>?
    @State private var unlockRequestID: UUID?
    @State private var unlockPrompt = UnlockPromptPolicy()
    @StateObject private var privacyWindow = PrivacyShieldWindowController()
    @StateObject private var lockWindow = LockScreenWindowController()
    @StateObject private var autoBackup = AutoBackupService(defaults: AppRootView.autoBackupDefaults)
    @State private var hostWindowScene: UIWindowScene?
    @State private var hasBeenUnlocked = false
    @State private var mainNavigation = AppNavigationModel()
    @ObservedObject private var session: AppSession
    @ObservedObject private var appLock: AppLockService
    private let navigation: AppNavigationModel

    @AppStorage(AppTheme.storageKey) private var appTheme = AppTheme.system.rawValue
    @AppStorage(ElderMode.key) private var elderMode = false

    private let notificationScheduler: NotificationScheduler
    private let requestsSystemPermission: Bool
    /// DEBUG：允许测试触发按钮；启动时不强制显示遮罩。
    private let enableWindowShieldTestTrigger: Bool

    init(
        session: AppSession,
        navigation: AppNavigationModel,
        notificationScheduler: NotificationScheduler,
        requestsSystemPermission: Bool,
        forcePrivacyShield: Bool = false,
        enableWindowShieldTestTrigger: Bool = false
    ) {
        self.session = session
        self.navigation = navigation
        appLock = session.appLock
        self.notificationScheduler = notificationScheduler
        self.requestsSystemPermission = requestsSystemPermission
        // forcePrivacyShield 保留参数兼容旧启动项：改为启用测试触发，不在启动时盖死界面
        self.enableWindowShieldTestTrigger = enableWindowShieldTestTrigger || forcePrivacyShield
        if session.faceIDEnabled && !session.appLock.isUnlocked {
            _unlockPrompt = State(initialValue: UnlockPromptPolicy(autoPromptArmed: true))
        }
    }

    /// 与 CreditCardManagerApp 的 appStorageDefaults 一致：UI 测试用独立 suite（App.init 已清空），生产用 `.standard`。
    private static var autoBackupDefaults: UserDefaults {
#if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-ui-testing"),
           let defaults = UserDefaults(suiteName: "com.yunxin.creditcardmanager.ui-testing") {
            return defaults
        }
#endif
        return .standard
    }

    /// 视图级后备：窗口已接管时永远 false，禁止两层同时显示。
    private var showsViewLevelPrivacyShield: Bool {
        if privacyWindow.isShowing { return false }
        return PrivacyShieldPolicy.shouldShowShield(
            scenePhase: scenePhase,
            hasCompletedOnboarding: session.hasCompletedOnboarding,
            appLockEnabled: session.faceIDEnabled,
            isUnlocked: appLock.isUnlocked,
            isAuthenticating: appLock.isAuthenticating
        )
    }

    private var isLocked: Bool {
        session.hasCompletedOnboarding && !session.canShowProtectedContent
    }

    var body: some View {
        ZStack {
            if !session.hasCompletedOnboarding {
                OnboardingView(
                    session: session,
                    notificationScheduler: notificationScheduler,
                    requestsSystemPermission: requestsSystemPermission
                )
            } else if session.canShowProtectedContent || lockWindow.isShowing {
                RootTabView(
                    session: session,
                    notificationScheduler: notificationScheduler,
                    navigation: mainNavigation
                )
                .id(ObjectIdentifier(mainNavigation))
            } else {
                lockScreen
            }
        }
        // 大字模式只改字号下限，必须是不带条件分支的修饰符：`if` 会换掉子树身份，
        // 触发下面 scenePhase 的 initial onChange 重放（重复对账、自动弹 Face ID、丢导航栈）。
        // 这个修饰符到 sheet / fullScreenCover 就断了，弹层靠 applyElderTextSize() 的场景级覆盖。
        .dynamicTypeSize(elderMode ? .xxLarge ... .accessibility5 : .xSmall ... .accessibility5)
        // iOS 26 起带边框按钮默认是胶囊形，全 App 统一改成小圆角矩形。
        .buttonBorderShape(.roundedRectangle(radius: 10))
        .environment(\.locale, Locale(identifier: "zh-Hans-CN"))
        .environmentObject(autoBackup)
        .preferredColorScheme(AppTheme(rawValue: appTheme)?.colorScheme ?? nil)
        .background {
            WindowSceneReader { scene in
                handleResolvedScene(scene)
            }
        }
        .overlay {
            if showsViewLevelPrivacyShield {
                PrivacyShieldView(identifier: "privacy.view.shield")
            }
        }
        .onChange(of: scenePhase, initial: true) { _, newPhase in
            handleScenePhase(newPhase)
        }
        .onChange(of: isLocked, initial: true) { _, locked in
            updateLockWindow()
            guard !locked else { return }
            hasBeenUnlocked = true
            deliverPendingNavigation()
        }
        .onChange(of: navigation.route) { deliverPendingNavigation() }
        .onChange(of: navigation.transientMessage) { deliverPendingNavigation() }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            // 一直停留在前台跨日时也要补齐新账期并更新待办和角标。
            if scenePhase == .active, session.hasCompletedOnboarding { refreshReminders() }
        }
        .onChange(of: elderMode) { applyElderTextSize() }
        .onReceive(NotificationCenter.default.publisher(for: UIContentSizeCategory.didChangeNotification)) { _ in
            applyElderTextSize()
        }
        .onReceive(NotificationCenter.default.publisher(for: PrivacyShieldTestTrigger.showNotification)) { _ in
            guard enableWindowShieldTestTrigger else { return }
            presentWindowShieldIfPossible()
        }
        .onReceive(NotificationCenter.default.publisher(for: PrivacyShieldTestTrigger.hideNotification)) { _ in
            guard enableWindowShieldTestTrigger else { return }
            privacyWindow.hide()
        }
    }

    private func handleResolvedScene(_ scene: UIWindowScene?) {
        if let scene {
            if hostWindowScene !== scene {
                hostWindowScene = scene
                applyElderTextSize()
            }
            if shouldShowWindowShield(for: scenePhase) {
                privacyWindow.show(on: scene)
            }
        } else {
            privacyWindow.hide()
            hostWindowScene = nil
        }
        updateLockWindow()
    }

    private func shouldShowWindowShield(for phase: ScenePhase) -> Bool {
        guard session.hasCompletedOnboarding else { return false }
        switch phase {
        case .inactive, .background: return true
        case .active: return false
        @unknown default: return true
        }
    }

    private func refreshReminders() {
        Task {
            if let message = await NotificationLifecycle.reconcileIfActive(
                scenePhase,
                modelContext: modelContext,
                scheduler: notificationScheduler
            ) {
                navigation.showMessage(message)
            }
        }
    }

    private func handleScenePhase(_ newPhase: ScenePhase) {
        switch newPhase {
        case .active:
            privacyWindow.hide()
            AppBackgroundRefresh.scheduleNext(isUITesting: !requestsSystemPermission)
            refreshReminders()
            if session.hasCompletedOnboarding,
               unlockPrompt.shouldAutoPrompt(
                appLockEnabled: session.faceIDEnabled,
                isUnlocked: appLock.isUnlocked
               ) {
                unlockPrompt.consumeAutoPrompt()
                startUnlock(manual: false)
            }
            runAutoBackupIfNeeded()
            deliverPendingNavigation()
        case .inactive:
            presentWindowShieldIfPossible()
            if appLock.isAuthenticating {
                unlockPrompt.noteLockedDueToLifecycle(isAuthenticationPanel: true)
            } else if notificationScheduler.isRequestingAuthorization {
                // App 自己弹出的系统通知权限框：只挂遮罩，不锁；进后台仍照常锁定。
            } else {
                cancelUnlock()
                session.sceneDidBecomeInactive()
                unlockPrompt.noteLockedDueToLifecycle(isAuthenticationPanel: false)
            }
        case .background:
            presentWindowShieldIfPossible()
            cancelUnlock()
            session.sceneDidEnterBackground()
            unlockPrompt.noteLockedDueToLifecycle(isAuthenticationPanel: false)
        @unknown default:
            break
        }
        updateLockWindow()
    }

    private func updateLockWindow() {
        if isLocked, hasBeenUnlocked, let hostWindowScene {
            lockWindow.show(lockScreen, on: hostWindowScene)
        } else {
            lockWindow.hide()
        }
    }

    private func deliverPendingNavigation() {
        guard !isLocked else { return }
        if let route = navigation.consumeRoute() {
            let fresh = AppNavigationModel()
            fresh.handle(route)
            mainNavigation = fresh
        }
        let root = hostWindowScene?.windows.first { $0.windowLevel == .normal }?.rootViewController
        if let message = navigation.transientMessage, root?.presentedViewController == nil {
            navigation.transientMessage = nil
            mainNavigation.showMessage(message)
        }
    }

    /// 回前台时按天自动备份到用户选的文件夹；不展示任何内容，锁定状态下也可执行，不影响应用锁流程。
    private func runAutoBackupIfNeeded() {
        guard session.hasCompletedOnboarding, autoBackup.shouldRun(now: Date()) else { return }
        // 推迟到本轮场景切换之后，避免文件协调阻塞解锁弹窗。
        Task { @MainActor in
            let now = Date()
            let outcome = await autoBackup.runIfNeededInBackground(
                makeData: { try BillBackupService.exportData(modelContext: modelContext, now: now, allowEmpty: false) },
                now: now
            )
            if case .succeeded = outcome {
                session.recordSuccessfulBackup(at: now)
            }
        }
    }

    /// 大字模式覆盖到弹层：在窗口场景上把系统字号抬到至少 xxLarge（系统本来更大就沿用系统），关掉时移除覆盖。
    /// 只改 trait，不换视图身份。
    private func applyElderTextSize() {
        guard let scene = hostWindowScene else { return }
        if elderMode {
            let system = UIApplication.shared.preferredContentSizeCategory
            scene.traitOverrides.preferredContentSizeCategory = system < .extraExtraLarge ? .extraExtraLarge : system
        } else if scene.traitOverrides.contains(UITraitPreferredContentSizeCategory.self) {
            scene.traitOverrides.remove(UITraitPreferredContentSizeCategory.self)
        }
    }

    private func presentWindowShieldIfPossible() {
        if let scene = hostWindowScene {
            privacyWindow.show(on: scene)
        }
    }

    private var lockScreen: LockScreenView {
        LockScreenView(
            appLock: appLock,
            colorScheme: AppTheme(rawValue: appTheme)?.colorScheme ?? nil
        ) {
            startUnlock(manual: true)
        }
    }

    private func startUnlock(manual: Bool) {
        guard scenePhase == .active else { return }
        if manual {
            guard unlockPrompt.allowsManualRetry(
                appLockEnabled: session.faceIDEnabled,
                isUnlocked: appLock.isUnlocked
            ) else { return }
        }
        guard unlockRequestID == nil else { return }
        let requestID = UUID()
        unlockRequestID = requestID
        let attemptID = unlockPrompt.beginAuthenticationAttempt()
        unlockTask = Task { @MainActor in
            defer {
                if unlockRequestID == requestID {
                    unlockRequestID = nil
                    unlockTask = nil
                }
            }
            guard !Task.isCancelled else { return }
            guard scenePhase == .active else { return }
            guard unlockRequestID == requestID else { return }
            let result = await session.unlockIfNeededResult()
            // 旧请求 / 已取消 / 已非 active：不得改 UnlockPromptPolicy
            guard !Task.isCancelled else { return }
            guard unlockRequestID == requestID else { return }
            guard scenePhase == .active else { return }
            _ = unlockPrompt.noteAuthenticationFinished(result, attemptID: attemptID)
        }
    }

    private func cancelUnlock() {
        unlockTask?.cancel()
        unlockTask = nil
        unlockRequestID = nil
    }
}

struct LockScreenView: View {
    @ObservedObject var appLock: AppLockService
    let colorScheme: ColorScheme?
    let unlock: () -> Void

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 18) {
                    AppIconTile("lock-keyhole", size: 72)
                    Text("已锁定").font(.title.bold()).foregroundStyle(AppStyle.ink)
                    Text("验证身份后即可查看账单")
                        .font(.body)
                        .foregroundStyle(AppStyle.secondary)
                    if let message = appLock.lockErrorMessage {
                        Text(message)
                            .font(.subheadline)
                            .foregroundStyle(AppStatusColor.overdue)
                            .accessibilityIdentifier("lock.error")
                    }
                    Button("验证身份并解锁", action: unlock)
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(appLock.isAuthenticating)
                        .accessibilityIdentifier("lock.unlock")
                        .padding(.top, 8)
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
                .padding(26)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("lock.screen")
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(AppStyle.canvas)
        .preferredColorScheme(colorScheme)
    }
}

/// 隐私遮罩内容；identifier 区分窗口级 / 视图级。
struct PrivacyShieldView: View {
    var identifier: String = "privacy.view.shield"
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            AppStyle.navy.ignoresSafeArea()
            VStack(spacing: 16) {
                AppIcon("shield-check", size: 46)
                    .foregroundStyle(.white.opacity(0.85))
                    .accessibilityHidden(true)
                Text(AppIdentity.displayName)
                    .font(.title2.bold())
                    .foregroundStyle(.white)
                Text("账单内容已隐藏")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.8))
            }
            .padding(32)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(AppIdentity.displayName)，账单内容已隐藏")
        .accessibilityIdentifier(identifier)
    }
}

struct RootTabView: View {
    @ObservedObject var session: AppSession
    let notificationScheduler: NotificationScheduler
    let navigation: AppNavigationModel

    var body: some View {
        @Bindable var navigation = navigation
        TabView(selection: $navigation.selectedTab) {
            HomeView(session: session, notificationScheduler: notificationScheduler)
                .tabItem {
                    Label("待办", image: "Lucide-list-todo")
                        .accessibilityIdentifier("tab.todo")
                }
                .tag(AppTab.todo)

            BillHistoryView(notificationScheduler: notificationScheduler)
                .tabItem {
                    Label("账单", image: "Lucide-receipt-text")
                        .accessibilityIdentifier("tab.bills")
                }
                .tag(AppTab.bills)

            SettingsView(
                session: session,
                notificationScheduler: notificationScheduler
            )
                .tabItem {
                    Label("我的", image: "Lucide-user-round")
                        .accessibilityIdentifier("tab.profile")
                }
                .tag(AppTab.profile)
        }
        .environment(navigation)
        .alert(
            "提示",
            isPresented: Binding(
                get: { navigation.transientMessage != nil },
                set: { if !$0 { navigation.transientMessage = nil } }
            )
        ) {
            Button("确定", role: .cancel) {}
        } message: {
            Text(navigation.transientMessage ?? "")
        }
    }
}
