import Combine
import SwiftUI
import UIKit

/// 窗口级隐私遮罩的纯状态（便于单测 idempotent / 换 Scene）。
struct PrivacyShieldWindowState: Equatable, Sendable {
    private(set) var isShowing = false
    private(set) var boundSceneID: ObjectIdentifier?

    enum Transition: Equatable {
        case noop
        case create
        case replace
        case destroy
    }

    mutating func show(sceneID: ObjectIdentifier) -> Transition {
        if isShowing, boundSceneID == sceneID {
            return .noop
        }
        if isShowing, boundSceneID != sceneID {
            boundSceneID = sceneID
            return .replace
        }
        isShowing = true
        boundSceneID = sceneID
        return .create
    }

    mutating func hide() -> Transition {
        guard isShowing else { return .noop }
        isShowing = false
        boundSceneID = nil
        return .destroy
    }
}

/// 绝不会成为 keyWindow 的隐私遮罩窗口（系统 Face ID / 密码面板在 alert 层级之上可正常显示）。
final class NonKeyPrivacyShieldWindow: UIWindow {
    override var canBecomeKey: Bool { false }
}

/// 独立 `UIWindow` 隐私遮罩：盖住 sheet / fullScreenCover / 文件选择器。
/// - 不调用 `makeKey` / `makeKeyAndVisible` / `becomeKey`
/// - `windowLevel = alert - 1`：高于 App 内容，低于系统 alert
/// - 绑定指定 `UIWindowScene`，不用 `connectedScenes.first`
@MainActor
final class PrivacyShieldWindowController: ObservableObject {
    /// 生产使用的窗口层级：App 内容之上、系统认证面板之下。
    nonisolated static let privacyWindowLevel = UIWindow.Level(
        rawValue: UIWindow.Level.alert.rawValue - 1
    )

    private var window: NonKeyPrivacyShieldWindow?
    private(set) var state = PrivacyShieldWindowState()

    @Published private(set) var isShowing = false

    /// 测试可见：当前 window 引用（hide 后为 nil）。
    var privacyWindowForTesting: UIWindow? { window }

    func show(on scene: UIWindowScene) {
        let sceneID = ObjectIdentifier(scene)
        switch state.show(sceneID: sceneID) {
        case .noop:
            window?.isHidden = false
            if !isShowing { isShowing = true }
            return
        case .replace, .create:
            tearDownWindowOnly()
            let shieldWindow = NonKeyPrivacyShieldWindow(windowScene: scene)
            shieldWindow.frame = scene.coordinateSpace.bounds
            shieldWindow.windowLevel = Self.privacyWindowLevel
            shieldWindow.backgroundColor = .black
            shieldWindow.isOpaque = true
            shieldWindow.isUserInteractionEnabled = false
            let host = UIHostingController(
                rootView: PrivacyShieldView(identifier: "privacy.window.shield")
            )
            host.view.backgroundColor = .black
            host.view.isOpaque = true
            shieldWindow.rootViewController = host
            // 仅显示，绝不能成为 key
            shieldWindow.isHidden = false
            window = shieldWindow
            isShowing = true
        case .destroy:
            break
        }
    }

    /// 宿主在恢复 active 或 scene 脱离时显式调用；UIKit 清理始终留在 MainActor。
    func hide() {
        switch state.hide() {
        case .noop:
            return
        case .destroy, .create, .replace:
            tearDownWindowOnly()
            isShowing = false
        }
    }

    private func tearDownWindowOnly() {
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
    }
}

@MainActor
final class LockScreenWindowController: ObservableObject {
    nonisolated static let windowLevel = UIWindow.Level(
        rawValue: PrivacyShieldWindowController.privacyWindowLevel.rawValue - 1
    )

    @Published private(set) var isShowing = false

    private var window: UIWindow?
    private var coveredWindows: [UIWindow] = []
    private weak var coveredKeyWindow: UIWindow?

    func show(_ screen: LockScreenView, on scene: UIWindowScene) {
        if window?.windowScene !== scene { hide() }
        if !isShowing { isShowing = true }
        for covered in scene.windows where covered.windowLevel < Self.windowLevel {
            covered.endEditing(true)
            if covered.isKeyWindow { coveredKeyWindow = covered }
            guard !covered.accessibilityElementsHidden else { continue }
            covered.accessibilityElementsHidden = true
            coveredWindows.append(covered)
        }
        if let host = window?.rootViewController as? UIHostingController<LockScreenView> {
            host.rootView = screen
        } else {
            let host = UIHostingController(rootView: screen)
            host.safeAreaRegions = .container
            let lockWindow = UIWindow(windowScene: scene)
            lockWindow.windowLevel = Self.windowLevel
            lockWindow.rootViewController = host
            window = lockWindow
        }
        window?.makeKeyAndVisible()
    }

    func hide() {
        guard let window else { return }
        window.isHidden = true
        window.rootViewController = nil
        self.window = nil
        coveredWindows.forEach { $0.accessibilityElementsHidden = false }
        coveredWindows = []
        coveredKeyWindow?.makeKey()
        UIAccessibility.post(notification: .screenChanged, argument: nil)
        isShowing = false
    }
}

// MARK: - WindowScene 解析（防重复回调）

/// 纯逻辑：同一 scene 只报告一次，切换/脱离才再报。
struct WindowSceneReportFilter: Equatable, Sendable {
    private(set) var lastReportedID: ObjectIdentifier?
    private(set) var hasReportedNil = true

    enum Outcome: Equatable {
        case skip
        case report(ObjectIdentifier?)
    }

    mutating func process(sceneID: ObjectIdentifier?) -> Outcome {
        if let sceneID {
            if lastReportedID == sceneID {
                return .skip
            }
            lastReportedID = sceneID
            hasReportedNil = false
            return .report(sceneID)
        } else {
            if hasReportedNil {
                return .skip
            }
            lastReportedID = nil
            hasReportedNil = true
            return .report(nil)
        }
    }
}

/// 从当前 SwiftUI 视图层级读取真实 `UIWindowScene`（不用 connectedScenes.first）。
struct WindowSceneReader: UIViewRepresentable {
    var onResolve: (UIWindowScene?) -> Void

    func makeUIView(context: Context) -> WindowSceneProbeView {
        let view = WindowSceneProbeView()
        view.onResolve = onResolve
        return view
    }

    func updateUIView(_ uiView: WindowSceneProbeView, context: Context) {
        uiView.onResolve = onResolve
        uiView.reportIfPossible()
    }
}

final class WindowSceneProbeView: UIView {
    var onResolve: ((UIWindowScene?) -> Void)?
    private var filter = WindowSceneReportFilter()
    /// 测试：同一 scene 实际向外回调次数。
    private(set) var emissionCount = 0

    override func didMoveToWindow() {
        super.didMoveToWindow()
        reportIfPossible()
    }

    func reportIfPossible() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let scene = self.window?.windowScene
            let sceneID = scene.map { ObjectIdentifier($0) }
            switch self.filter.process(sceneID: sceneID) {
            case .skip:
                return
            case .report:
                self.emissionCount += 1
                self.onResolve?(scene)
            }
        }
    }

    /// 单测辅助：同步推进过滤器。
    func processForTesting(sceneID: ObjectIdentifier?) -> WindowSceneReportFilter.Outcome {
        filter.process(sceneID: sceneID)
    }
}
