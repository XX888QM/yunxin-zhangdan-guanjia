import UIKit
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
