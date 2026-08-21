import Foundation
import Observation

enum AppTab: Hashable {
    case todo
    case bills
    case statistics
    case profile
}

enum AppRoute: Hashable {
    case bill(UUID, AppRouteIntent)
    case addBill

    static func parse(url: URL) -> AppRoute? {
        let path = url.pathComponents.filter { $0 != "/" }
        guard url.scheme?.lowercased() == "ccm",
              url.host?.lowercased() == "bill",
              url.user == nil,
              url.password == nil,
              url.port == nil,
              url.query == nil,
              url.fragment == nil,
              path.count == 1,
              let id = UUID(uuidString: path[0]) else {
            return nil
        }
        return .bill(id, .view)
    }
}

enum AppRouteIntent: Hashable {
    case view
    case confirmPaid
}

/// 跨 Tab 的唯一导航入口；页面消费 route 后自行清空，避免重复弹出。
@MainActor
@Observable
final class AppNavigationModel {
    var selectedTab: AppTab = .todo
    var route: AppRoute?
    var transientMessage: String?

    func showBills() {
        selectedTab = .bills
    }

    func showAddBill() {
        selectedTab = .bills
        route = .addBill
    }

    func openBill(id: UUID, intent: AppRouteIntent = .view) {
        selectedTab = .bills
        route = .bill(id, intent)
    }

    func showMessage(_ message: String) {
        transientMessage = message
    }

    func handle(_ route: AppRoute) {
        switch route {
        case let .bill(billID, intent): openBill(id: billID, intent: intent)
        case .addBill: showAddBill()
        }
    }

    func consumeRoute() -> AppRoute? {
        defer { route = nil }
        return route
    }
}
