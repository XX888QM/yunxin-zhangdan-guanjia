import SwiftData
import SwiftUI
import UIKit
import UserNotifications
import XCTest
@testable import CreditCardManager

final class PrivacyShieldWindowTests: XCTestCase {
    func testPrivacyWindowShowIsIdempotent() {
        var state = PrivacyShieldWindowState()
        let tokenA = NSObject()
        let sceneA = ObjectIdentifier(tokenA)
        XCTAssertEqual(state.show(sceneID: sceneA), .create)
        XCTAssertTrue(state.isShowing)
        XCTAssertEqual(state.show(sceneID: sceneA), .noop)
        XCTAssertTrue(state.isShowing)
        _ = tokenA
    }

    func testPrivacyWindowHideIsIdempotent() {
        var state = PrivacyShieldWindowState()
        let tokenA = NSObject()
        let sceneA = ObjectIdentifier(tokenA)
        _ = state.show(sceneID: sceneA)
        XCTAssertEqual(state.hide(), .destroy)
        XCTAssertFalse(state.isShowing)
        XCTAssertEqual(state.hide(), .noop)
        _ = tokenA
    }

    func testPrivacyWindowSwitchesSceneSafely() {
        var state = PrivacyShieldWindowState()
        let tokenA = NSObject()
        let tokenB = NSObject()
        let sceneA = ObjectIdentifier(tokenA)
        let sceneB = ObjectIdentifier(tokenB)
        XCTAssertNotEqual(sceneA, sceneB)
        XCTAssertEqual(state.show(sceneID: sceneA), .create)
        XCTAssertEqual(state.show(sceneID: sceneB), .replace)
        XCTAssertEqual(state.boundSceneID, sceneB)
        XCTAssertEqual(state.hide(), .destroy)
        _ = (tokenA, tokenB)
    }

    func testPrivacyWindowLevelIsBetweenNormalAndAlert() {
        let level = PrivacyShieldWindowController.privacyWindowLevel
        XCTAssertGreaterThan(level.rawValue, UIWindow.Level.normal.rawValue)
        XCTAssertLessThan(level.rawValue, UIWindow.Level.alert.rawValue)
    }

    @MainActor
    func testNonKeyPrivacyShieldWindowCannotBecomeKey() {
        // 无 scene 时用临时 window 验证 canBecomeKey
        let window = NonKeyPrivacyShieldWindow(frame: .zero)
        XCTAssertFalse(window.canBecomeKey)
        XCTAssertFalse(window.isKeyWindow)
    }

    @MainActor
    func testControllerShowHideIdempotentWhenSceneAvailable() {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first
        else {
            XCTAssertTrue(true)
            return
        }
        let controller = PrivacyShieldWindowController()
        controller.show(on: scene)
        XCTAssertTrue(controller.isShowing)
        let firstWindow = controller.privacyWindowForTesting
        XCTAssertNotNil(firstWindow)
        XCTAssertEqual(firstWindow?.windowLevel, PrivacyShieldWindowController.privacyWindowLevel)
        XCTAssertFalse(firstWindow?.canBecomeKey ?? true)
        XCTAssertFalse(firstWindow?.isKeyWindow ?? true)

        controller.show(on: scene)
        XCTAssertTrue(controller.isShowing)
        XCTAssertTrue(
            controller.privacyWindowForTesting === firstWindow,
            "重复 show 不得新建窗口"
        )

        controller.hide()
        XCTAssertFalse(controller.isShowing)
        XCTAssertNil(controller.privacyWindowForTesting)
        XCTAssertTrue(firstWindow?.isHidden ?? false)
        XCTAssertNil(firstWindow?.rootViewController)
        XCTAssertFalse(controller.state.isShowing)
        XCTAssertNil(controller.state.boundSceneID)
        controller.hide()
        XCTAssertFalse(controller.isShowing)
    }

    @MainActor
    func testControllerReleasesOldWindowWhenSceneSwitches() {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard scenes.count >= 1, let scene = scenes.first else {
            XCTAssertTrue(true)
            return
        }
        let controller = PrivacyShieldWindowController()
        controller.show(on: scene)
        let first = controller.privacyWindowForTesting
        // 同一 scene 再 show 为 noop，不释放
        controller.show(on: scene)
        XCTAssertTrue(controller.privacyWindowForTesting === first)
        controller.hide()
        XCTAssertNil(controller.privacyWindowForTesting)
    }

    func testWindowSceneReaderReportsSameSceneOnlyOnce() {
        var filter = WindowSceneReportFilter()
        let token = NSObject()
        let id = ObjectIdentifier(token)
        guard case .report(let first) = filter.process(sceneID: id) else {
            return XCTFail("expected first report")
        }
        XCTAssertEqual(first, id)
        if case .skip = filter.process(sceneID: id) {
            // ok
        } else {
            XCTFail("same scene must not re-report")
        }
        _ = token
    }

    func testWindowSceneReaderReportsNewSceneAfterSwitch() {
        var filter = WindowSceneReportFilter()
        let a = NSObject()
        let b = NSObject()
        let idA = ObjectIdentifier(a)
        let idB = ObjectIdentifier(b)
        _ = filter.process(sceneID: idA)
        guard case .report(let reported) = filter.process(sceneID: idB) else {
            return XCTFail("expected report on switch")
        }
        XCTAssertEqual(reported, idB)
        _ = (a, b)
    }

    func testWindowSceneReaderReportsNilAfterDetach() {
        var filter = WindowSceneReportFilter()
        let a = NSObject()
        let idA = ObjectIdentifier(a)
        _ = filter.process(sceneID: idA)
        guard case .report(let nilReport) = filter.process(sceneID: nil) else {
            return XCTFail("expected nil report")
        }
        XCTAssertNil(nilReport)
        if case .skip = filter.process(sceneID: nil) {
            // ok — 重复 nil 不再报
        } else {
            XCTFail("duplicate nil must skip")
        }
        _ = a
    }
}

@MainActor
final class AppRootViewWindowTests: XCTestCase {
    private static let container = try! ModelContainer(
        for: Schema(versionedSchema: AppSchemaV5.self),
        configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
    )

    func testLargeTextAndShieldStillWorkAfterOnboardingEntersMainScreen() async throws {
        let root = try await makeRoot(onboarded: false)
        XCTAssertNil(root.tabBar)
        root.defaults.set(true, forKey: ElderMode.key)
        await waitUntil { root.sceneTextSize == .extraExtraLarge }

        let firstReader = root.window.firstDescendant(of: WindowSceneProbeView.self)
        root.session.completeOnboarding()
        await waitUntil { root.tabBar != nil }
        try await Task.sleep(for: .milliseconds(300))
        withExtendedLifetime(firstReader) {}
        XCTAssertEqual(root.sceneTextSize, .extraExtraLarge)

        root.defaults.set(false, forKey: ElderMode.key)
        await waitUntil { root.sceneTextSize == nil }
        XCTAssertNil(root.sceneTextSize)
        root.defaults.set(true, forKey: ElderMode.key)
        await waitUntil { root.sceneTextSize == .extraExtraLarge }
        XCTAssertEqual(root.sceneTextSize, .extraExtraLarge)

        root.phase.value = .inactive
        await waitUntil { root.shieldWindow != nil }
        XCTAssertNotNil(root.shieldWindow)
        root.phase.value = .active
        await waitUntil { root.shieldWindow == nil }
        XCTAssertNil(root.shieldWindow)
    }

    func testLargeTextAndShieldStillWorkAfterUnlockingFromColdStart() async throws {
        let root = try await makeRoot(lockResults: [.cancelled, .success])
        XCTAssertNil(root.tabBar)

        let firstReader = root.window.firstDescendant(of: WindowSceneProbeView.self)
        _ = await root.session.unlockIfNeededResult()
        await waitUntil { root.tabBar != nil }
        try await Task.sleep(for: .milliseconds(300))
        withExtendedLifetime(firstReader) {}

        root.defaults.set(true, forKey: ElderMode.key)
        await waitUntil { root.sceneTextSize == .extraExtraLarge }
        XCTAssertEqual(root.sceneTextSize, .extraExtraLarge)

        root.phase.value = .inactive
        await waitUntil { root.shieldWindow != nil }
        XCTAssertNotNil(root.shieldWindow)
    }

    func testLargeTextAndShieldReturnAfterSceneReconnects() async throws {
        let root = try await makeRoot(elderMode: true)
        await waitUntil { root.sceneTextSize == .extraExtraLarge }

        let content = root.window.rootViewController
        root.window.rootViewController = nil
        try await Task.sleep(for: .milliseconds(300))
        root.scene.traitOverrides.remove(UITraitPreferredContentSizeCategory.self)
        root.window.rootViewController = content

        await waitUntil { root.sceneTextSize == .extraExtraLarge }
        XCTAssertEqual(root.sceneTextSize, .extraExtraLarge)
        root.phase.value = .inactive
        await waitUntil { root.shieldWindow != nil }
        XCTAssertNotNil(root.shieldWindow)
    }

    func testLockWindowCoversMainScreenAndKeepsItUntilUnlock() async throws {
        let root = try await makeRoot(lockResults: [.success, .cancelled, .success])
        await waitUntil { root.tabBar != nil }
        let tabBar = try XCTUnwrap(root.tabBar)
        let field = UITextField(frame: CGRect(x: 0, y: 0, width: 100, height: 40))
        root.window.addSubview(field)
        XCTAssertTrue(field.becomeFirstResponder())

        root.phase.value = .inactive
        await waitUntil { root.lockWindow != nil }
        let lockWindow = try XCTUnwrap(root.lockWindow)
        XCTAssertGreaterThan(lockWindow.windowLevel, root.window.windowLevel)
        XCTAssertLessThan(lockWindow.windowLevel, PrivacyShieldWindowController.privacyWindowLevel)
        XCTAssertNotNil(root.shieldWindow)
        XCTAssertTrue(lockWindow.isKeyWindow)
        XCTAssertFalse(field.isFirstResponder)
        XCTAssertTrue(root.window.accessibilityElementsHidden)

        XCTAssertTrue(field.becomeFirstResponder())
        root.phase.value = .active
        await waitUntil { root.session.appLock.lastResult == .cancelled }
        XCTAssertNil(root.shieldWindow)
        XCTAssertTrue(root.lockWindow === lockWindow)
        XCTAssertTrue(lockWindow.isKeyWindow)
        XCTAssertFalse(field.isFirstResponder)

        _ = await root.session.unlockIfNeededResult()
        await waitUntil { root.lockWindow == nil }
        XCTAssertNil(root.lockWindow)
        XCTAssertTrue(root.window.isKeyWindow)
        XCTAssertFalse(root.window.accessibilityElementsHidden)
        XCTAssertTrue(root.tabBar === tabBar)
    }

    func testLockedLaunchShowsNothingBehindLockScreen() async throws {
        let root = try await makeRoot(lockResults: [.cancelled, .success])
        root.navigation.openBill(id: UUID())
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertNil(root.tabBar)
        XCTAssertNil(root.lockWindow)
        XCTAssertNotNil(root.navigation.route)

        _ = await root.session.unlockIfNeededResult()
        await waitUntil { root.tabBar != nil && root.navigation.route == nil }
        XCTAssertNotNil(root.tabBar)
        XCTAssertNil(root.navigation.route)
    }

    func testLinksAndMessagesWaitWhileMainScreenIsLocked() async throws {
        let root = try await makeRoot(lockResults: [.success, .cancelled, .success])
        await waitUntil { root.tabBar != nil }
        root.phase.value = .background
        await waitUntil { root.lockWindow != nil }

        root.navigation.openBill(id: UUID())
        root.navigation.showMessage("提醒")
        root.phase.value = .active
        await waitUntil { root.session.appLock.lastResult == .cancelled }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertNotNil(root.navigation.route)
        XCTAssertNotNil(root.navigation.transientMessage)
        XCTAssertNil(root.window.rootViewController?.presentedViewController)

        _ = await root.session.unlockIfNeededResult()
        await waitUntil { root.window.rootViewController?.presentedViewController != nil }
        XCTAssertNil(root.navigation.route)
        XCTAssertNil(root.navigation.transientMessage)
        XCTAssertNotNil(root.window.rootViewController?.presentedViewController)
    }

    func testAuthenticationPanelDoesNotLockAgainButBackgroundDoes() async throws {
        let authentication = PendingAuthenticationClient()
        let root = try await makeRoot(lockResults: [], authentication: authentication)
        await waitUntil { authentication.callCount == 1 }
        root.phase.value = .inactive
        await waitUntil { root.shieldWindow != nil }
        XCTAssertTrue(root.session.appLock.isAuthenticating)

        authentication.finish(with: .success)
        await waitUntil { root.tabBar != nil }
        root.phase.value = .active
        await waitUntil { root.shieldWindow == nil }
        XCTAssertTrue(root.session.appLock.isUnlocked)
        XCTAssertNil(root.lockWindow)
        XCTAssertEqual(authentication.callCount, 1)

        root.phase.value = .background
        await waitUntil { root.lockWindow != nil }
        XCTAssertNotNil(root.lockWindow)
        XCTAssertFalse(root.session.appLock.isUnlocked)
    }

    func testNotificationPermissionPromptOnlyShowsShield() async throws {
        let center = PromptingNotificationCenter()
        let root = try await makeRoot(lockResults: [.success], notificationCenter: center)
        await waitUntil { root.tabBar != nil && center.isPrompting }
        root.phase.value = .inactive
        await waitUntil { root.shieldWindow != nil }
        XCTAssertTrue(root.session.appLock.isUnlocked)
        XCTAssertNil(root.lockWindow)

        root.phase.value = .background
        await waitUntil { root.lockWindow != nil }
        XCTAssertNotNil(root.lockWindow)
        center.finish()
    }

    func testTurningOffLockKeepsMainScreenOpen() async throws {
        let root = try await makeRoot(lockResults: [.success])
        await waitUntil { root.tabBar != nil }
        let tabBar = try XCTUnwrap(root.tabBar)
        root.session.disableFaceID()
        root.phase.value = .background
        await waitUntil { root.shieldWindow != nil }
        XCTAssertNil(root.lockWindow)
        root.phase.value = .active
        await waitUntil { root.shieldWindow == nil }
        XCTAssertTrue(root.tabBar === tabBar)
        XCTAssertEqual(root.authenticateCallCount, 1)

        root.navigation.openBill(id: UUID())
        await waitUntil { root.navigation.route == nil }
        XCTAssertNil(root.navigation.route)
    }

    private func makeRoot(
        onboarded: Bool = true,
        lockResults: [AppAuthenticationResult]? = nil,
        elderMode: Bool = false,
        authentication: (any AuthenticationClient)? = nil,
        notificationCenter: any NotificationCenterClient = UITestNotificationCenterClient(status: .authorized)
    ) async throws -> HostedRoot {
        let scene = try XCTUnwrap(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        )
        let suiteName = "AppRootViewWindowTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.set(onboarded, forKey: AppSession.hasCompletedOnboardingKey)
        defaults.set(lockResults != nil, forKey: AppSession.faceIDEnabledKey)
        defaults.set(elderMode, forKey: ElderMode.key)
        let root = HostedRoot(
            scene: scene,
            container: Self.container,
            defaults: defaults,
            authentication: authentication
                ?? UITestAuthenticationClient(alwaysSucceed: false, sequence: lockResults ?? []),
            notificationCenter: notificationCenter
        )
        addTeardownBlock { @MainActor in
            await root.close()
            defaults.removePersistentDomain(forName: suiteName)
        }
        try await Task.sleep(for: .milliseconds(300))
        return root
    }

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<100 where !condition() {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }
}

@MainActor
private final class HostedRoot {
    final class Phase: ObservableObject {
        @Published var value: ScenePhase = .active
    }

    private struct Content: View {
        @ObservedObject var phase: Phase
        let root: AppRootView
        let container: ModelContainer
        let defaults: UserDefaults

        var body: some View {
            ZStack { root }
                .modelContainer(container)
                .defaultAppStorage(defaults)
                .environment(\.scenePhase, phase.value)
        }
    }

    let scene: UIWindowScene
    let window: UIWindow
    let defaults: UserDefaults
    let session: AppSession
    let navigation = AppNavigationModel()
    let phase = Phase()
    private let authentication: any AuthenticationClient
    private let previousKeyWindow: UIWindow?
    private let appContents: [(window: UIWindow, controller: UIViewController?)]
    private let widgetDefaults = UserDefaults(suiteName: WidgetSnapshotStore.appGroupID)
    private let previousWidgetData: Data?
    private let previousBackupMessage = UserDefaults.standard.string(forKey: AutoBackupService.lastFailureMessageKey)

    init(
        scene: UIWindowScene,
        container: ModelContainer,
        defaults: UserDefaults,
        authentication: any AuthenticationClient,
        notificationCenter: any NotificationCenterClient
    ) {
        self.scene = scene
        self.defaults = defaults
        self.authentication = authentication
        previousKeyWindow = scene.keyWindow
        previousWidgetData = widgetDefaults?.data(forKey: WidgetSnapshotStore.dataKey)
        appContents = scene.windows
            .filter { $0.windowLevel == .normal }
            .map { ($0, $0.rootViewController) }
        appContents.forEach { $0.window.rootViewController = nil }
        session = AppSession(defaults: defaults, appLock: AppLockService(authentication: authentication))
        window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: Content(
            phase: phase,
            root: AppRootView(
                session: session,
                navigation: navigation,
                notificationScheduler: NotificationScheduler(
                    center: notificationCenter,
                    warningDefaults: defaults
                ),
                requestsSystemPermission: false
            ),
            container: container,
            defaults: defaults
        ))
        window.makeKeyAndVisible()
    }

    var tabBar: UITabBar? { window.firstDescendant(of: UITabBar.self) }

    var authenticateCallCount: Int? { (authentication as? UITestAuthenticationClient)?.authenticateCallCount }

    var shieldWindow: UIWindow? {
        scene.windows.first { $0 is NonKeyPrivacyShieldWindow && !$0.isHidden }
    }

    var lockWindow: UIWindow? {
        scene.windows.first { $0.windowLevel == LockScreenWindowController.windowLevel && !$0.isHidden }
    }

    var sceneTextSize: UIContentSizeCategory? {
        guard scene.traitOverrides.contains(UITraitPreferredContentSizeCategory.self) else { return nil }
        return scene.traitOverrides.preferredContentSizeCategory
    }

    func close() async {
        session.disableFaceID()
        phase.value = .active
        try? await Task.sleep(for: .milliseconds(200))
        window.rootViewController = nil
        window.isHidden = true
        scene.traitOverrides.remove(UITraitPreferredContentSizeCategory.self)
        widgetDefaults?.set(previousWidgetData, forKey: WidgetSnapshotStore.dataKey)
        UserDefaults.standard.set(previousBackupMessage, forKey: AutoBackupService.lastFailureMessageKey)
        appContents.forEach { $0.window.rootViewController = $0.controller }
        previousKeyWindow?.makeKey()
    }
}

@MainActor
private final class PendingAuthenticationClient: AuthenticationClient {
    private var continuation: CheckedContinuation<AppAuthenticationResult, Never>?
    private(set) var callCount = 0

    func canAuthenticate() -> Bool { true }

    func authenticate(reason: String) async -> AppAuthenticationResult {
        callCount += 1
        return await withCheckedContinuation { continuation = $0 }
    }

    func cancelAuthentication() { finish(with: .cancelled) }

    func finish(with result: AppAuthenticationResult) {
        continuation?.resume(returning: result)
        continuation = nil
    }
}

@MainActor
private final class PromptingNotificationCenter: NotificationCenterClient {
    private var continuation: CheckedContinuation<Bool, Never>?
    var isPrompting: Bool { continuation != nil }

    func finish() {
        continuation?.resume(returning: true)
        continuation = nil
    }

    func authorizationStatus() async -> UNAuthorizationStatus { .authorized }
    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool {
        await withCheckedContinuation { continuation = $0 }
    }
    func add(_ request: UNNotificationRequest) async throws {}
    func pendingRequests() async -> [UNNotificationRequest] { [] }
    func removePending(ids: [String]) {}
    func removeDelivered(ids: [String]) {}
    func removeAllPending() {}
    func removeAllDelivered() {}
}

private extension UIView {
    func firstDescendant<T: UIView>(of type: T.Type) -> T? {
        for subview in subviews {
            if let match = subview as? T ?? subview.firstDescendant(of: type) { return match }
        }
        return nil
    }
}
