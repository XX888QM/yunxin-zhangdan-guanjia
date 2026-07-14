import SwiftUI
import SwiftData
import UserNotifications

enum AppIdentity {
    static let displayName = "云鑫账单管家"
}

@MainActor
final class AppDataStore: ObservableObject {
    @Published private(set) var container: ModelContainer?

    private let loadContainer: () throws -> ModelContainer

    init(loadContainer: @escaping () throws -> ModelContainer) {
        self.loadContainer = loadContainer
        retry()
    }

    func retry() {
        do {
            container = try loadContainer()
        } catch {
            container = nil
        }
    }
}

@main
struct CreditCardManagerApp: App {
    @StateObject private var session: AppSession
    @StateObject private var dataStore: AppDataStore

    private let notificationScheduler: NotificationScheduler
    private let requestsSystemPermission: Bool

    init() {
        NotificationScheduler.installForegroundPresentation()

        let arguments = ProcessInfo.processInfo.arguments
#if DEBUG
        let isUITesting = arguments.contains("-ui-testing")
#else
        let isUITesting = false
#endif
        let configuration = ModelConfiguration(isStoredInMemoryOnly: isUITesting)
        var failsFirstLoad = isUITesting && arguments.contains("-ui-fail-store-once")
        let dataStore = AppDataStore {
            if failsFirstLoad {
                failsFirstLoad = false
                throw CocoaError(.fileReadUnknown)
            }
            return try ModelContainer(
                for: CreditCard.self,
                Bill.self,
                BillPlan.self,
                configurations: configuration
            )
        }
        _dataStore = StateObject(wrappedValue: dataStore)
#if DEBUG
        if isUITesting {
            let status: UNAuthorizationStatus = arguments.contains(
                "-ui-notifications-authorized"
            ) ? .authorized : .denied
            notificationScheduler = NotificationScheduler(
                center: UITestNotificationCenterClient(status: status)
            )
        } else {
            notificationScheduler = NotificationScheduler()
        }
#else
        notificationScheduler = NotificationScheduler()
#endif
        requestsSystemPermission = !isUITesting

        let defaults: UserDefaults
        let authentication: any AuthenticationClient
#if DEBUG
        if isUITesting {
            let suiteName = "com.yunxin.creditcardmanager.ui-testing"
            defaults = UserDefaults(suiteName: suiteName)!
            defaults.removePersistentDomain(forName: suiteName)
            authentication = UITestAuthenticationClient()
        } else {
            defaults = .standard
            authentication = SystemAuthenticationClient()
        }
#else
        defaults = .standard
        authentication = SystemAuthenticationClient()
#endif
        _session = StateObject(wrappedValue: AppSession(
            defaults: defaults,
            appLock: AppLockService(authentication: authentication)
        ))

#if DEBUG
        if isUITesting,
           arguments.contains("-ui-seed-dashboard"),
           let container = dataStore.container {
            Self.seedDashboard(in: container)
        }
#endif
    }

    var body: some Scene {
        WindowGroup {
            if let container = dataStore.container {
                AppRootView(
                    session: session,
                    notificationScheduler: notificationScheduler,
                    requestsSystemPermission: requestsSystemPermission
                )
                .modelContainer(container)
            } else {
                DataStoreFailureView(retry: dataStore.retry)
            }
        }
    }

#if DEBUG
    private static func seedDashboard(in container: ModelContainer) {
        let context = ModelContext(container)
        let card = CreditCard(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
            bankName: "测试银行",
            nickname: "日常卡",
            lastFour: "1234",
            creditLimit: 20_000,
            statementDay: 10,
            dueDay: 20
        )
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let billingMonth = calendar.date(
            from: calendar.dateComponents([.year, .month], from: today)
        )!
        let bills = [
            Bill(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000101")!,
                billingMonth: billingMonth,
                amount: 1_000,
                dueDate: calendar.date(byAdding: .day, value: 5, to: today)!,
                card: card
            ),
            Bill(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000102")!,
                billingMonth: billingMonth,
                amount: 6_500,
                dueDate: calendar.date(byAdding: .day, value: 8, to: today)!,
                title: "房租",
                category: .rent,
                card: nil
            ),
            Bill(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000103")!,
                billingMonth: billingMonth,
                amount: 0,
                dueDate: calendar.date(byAdding: .day, value: 3, to: today)!,
                title: "招行信用卡",
                amountPending: true,
                card: card
            ),
            Bill(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000104")!,
                billingMonth: billingMonth,
                amount: 200,
                paidAmount: 200,
                dueDate: calendar.date(byAdding: .day, value: 10, to: today)!,
                card: card
            )
        ]
        context.insert(card)
        bills.forEach(context.insert)
        try! context.save()
    }
#endif
}

private struct DataStoreFailureView: View {
    let retry: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("无法打开本地数据", systemImage: "externaldrive.badge.exclamationmark")
                .accessibilityIdentifier("store.failure.title")
        } description: {
            Text("您的数据没有被删除。请确认设备储存空间充足后重试。")
                .accessibilityIdentifier("store.failure.message")
        } actions: {
            Button("重试", action: retry)
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("store.failure.retry")
        }
    }
}
