import OSLog
import SwiftUI
import SwiftData
import UserNotifications

enum AppIdentity {
    static let displayName = "云鑫账单管家"
}

enum DataStoreFailureKind: Equatable {
    case migrationFailed
    case insufficientStorage
    case unknownDatabase
}

struct DataStoreFailure: Equatable {
    let kind: DataStoreFailureKind
    let underlyingDomain: String
    let underlyingCode: Int

    static func classify(_ error: Error) -> DataStoreFailure {
        let errors = underlyingErrors(from: error)
        if let storageError = errors.first(where: {
            ($0.domain == NSCocoaErrorDomain
                && $0.code == CocoaError.Code.fileWriteOutOfSpace.rawValue)
                || ($0.domain == "NSSQLiteErrorDomain" && $0.code == 13)
        }) {
            return DataStoreFailure(
                kind: .insufficientStorage,
                underlyingDomain: storageError.domain,
                underlyingCode: storageError.code
            )
        }
        if let migrationError = errors.first(where: {
            ($0.domain == NSCocoaErrorDomain && (134_100...134_190).contains($0.code))
                || $0.localizedDescription.localizedCaseInsensitiveContains("migration")
        }) {
            return DataStoreFailure(
                kind: .migrationFailed,
                underlyingDomain: migrationError.domain,
                underlyingCode: migrationError.code
            )
        }
        let error = errors.first ?? error as NSError
        return DataStoreFailure(
            kind: .unknownDatabase,
            underlyingDomain: error.domain,
            underlyingCode: error.code
        )
    }

    private static func underlyingErrors(from error: Error) -> [NSError] {
        var result: [NSError] = []
        var current: NSError? = error as NSError
        while let error = current, !result.contains(where: { $0 === error }) {
            result.append(error)
            current = error.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return result
    }
}

@MainActor
final class AppDataStore: ObservableObject {
    @Published private(set) var container: ModelContainer?
    @Published private(set) var failure: DataStoreFailure?

    private let loadContainer: () throws -> ModelContainer

    init(loadContainer: @escaping () throws -> ModelContainer) {
        self.loadContainer = loadContainer
        retry()
    }

    func retry() {
        do {
            container = try loadContainer()
            failure = nil
        } catch {
            container = nil
            failure = DataStoreFailure.classify(error)
            Logger.persistence.error(
                "SwiftData 开库失败 domain=\(self.failure?.underlyingDomain ?? "unknown", privacy: .public) code=\(self.failure?.underlyingCode ?? -1) error=\(String(describing: error), privacy: .public)"
            )
        }
    }
}

@main
struct CreditCardManagerApp: App {
    @StateObject private var session: AppSession
    @StateObject private var dataStore: AppDataStore
    @State private var navigation: AppNavigationModel

    private let notificationScheduler: NotificationScheduler
    private let requestsSystemPermission: Bool
    private let enableWindowShieldTestTrigger: Bool
    /// 与 AppSession / @AppStorage / 通知偏好共用；UI 测试为独立 suite。
    private let appStorageDefaults: UserDefaults

    init() {
        BeijingTime.useAsDefault()
        let navigation = AppNavigationModel()
        _navigation = State(initialValue: navigation)

        let arguments = ProcessInfo.processInfo.arguments
#if DEBUG
        let isUITesting = arguments.contains("-ui-testing")
        // 旧参数 -ui-show-privacy-shield 映射为「启用测试触发」，不再启动即盖死
        let enableShieldTrigger = isUITesting && (
            arguments.contains("-ui-enable-window-shield-test-trigger")
                || arguments.contains("-ui-show-privacy-shield")
        )
        let startLocked = isUITesting && (
            arguments.contains("-ui-app-lock")
                || arguments.contains("-ui-auth-sequence-cancel-success")
        )
        let cancelThenSuccess = isUITesting
            && arguments.contains("-ui-auth-sequence-cancel-success")
#else
        let isUITesting = false
        let enableShieldTrigger = false
        let startLocked = false
        let cancelThenSuccess = false
#endif
        enableWindowShieldTestTrigger = enableShieldTrigger

        let defaults: UserDefaults
        let authentication: any AuthenticationClient
#if DEBUG
        if isUITesting {
            let suiteName = "com.yunxin.creditcardmanager.ui-testing"
            defaults = UserDefaults(suiteName: suiteName)!
            defaults.removePersistentDomain(forName: suiteName)
            ReminderDefaults.store = defaults
            if startLocked || enableShieldTrigger
                || arguments.contains("-ui-seed-reminder-capacity")
                || arguments.contains("-ui-seed-reminder-coverage")
                || arguments.contains("-ui-seed-legacy-backup-conflict") {
                defaults.set(true, forKey: AppSession.hasCompletedOnboardingKey)
            }
            if startLocked {
                defaults.set(true, forKey: AppSession.faceIDEnabledKey)
            }
            if cancelThenSuccess {
                authentication = UITestAuthenticationClient(
                    alwaysSucceed: false,
                    sequence: [
                        .cancelled,
                        .success,
                        .cancelled,
                        .success,
                        .cancelled,
                        .success
                    ]
                )
            } else if startLocked {
                authentication = UITestAuthenticationClient(alwaysSucceed: false)
            } else {
                authentication = UITestAuthenticationClient(alwaysSucceed: true)
            }
        } else {
            defaults = .standard
            ReminderDefaults.store = .standard
            authentication = SystemAuthenticationClient()
        }
#else
        defaults = .standard
        ReminderDefaults.store = .standard
        authentication = SystemAuthenticationClient()
#endif
        appStorageDefaults = defaults
#if DEBUG
        if isUITesting, arguments.contains("-ui-seed-reminder-coverage") {
            defaults.set(
                OverdueReminderFrequency.threeTimesDaily.rawValue,
                forKey: NotificationPreferences.overdueFrequencyKey
            )
        }
#endif

        let configuration = ModelConfiguration(isStoredInMemoryOnly: isUITesting)
        var failsFirstLoad = isUITesting && arguments.contains("-ui-fail-store-once")
        let dataStore = AppDataStore {
            if failsFirstLoad {
                failsFirstLoad = false
                throw CocoaError(.fileReadUnknown)
            }
            return try ModelContainer(
                for: Schema(versionedSchema: AppSchemaV5.self),
                migrationPlan: AppSchemaMigrationPlan.self,
                configurations: [configuration]
            )
        }
        _dataStore = StateObject(wrappedValue: dataStore)

        let session = AppSession(
            defaults: defaults,
            appLock: AppLockService(authentication: authentication)
        )
        _session = StateObject(wrappedValue: session)

        let preferencesProvider: () -> NotificationPreferences = {
            NotificationPreferences.load(from: defaults)
        }
#if DEBUG
        if isUITesting {
            let status: UNAuthorizationStatus
            if arguments.contains("-ui-notifications-not-determined") {
                status = .notDetermined
            } else if arguments.contains("-ui-notifications-provisional") {
                status = .provisional
            } else if arguments.contains("-ui-notifications-authorized") {
                status = .authorized
            } else {
                status = .denied
            }
            notificationScheduler = NotificationScheduler(
                center: UITestNotificationCenterClient(
                    status: status,
                    failsToAdd: arguments.contains("-ui-notifications-add-fails")
                ),
                preferencesProvider: preferencesProvider,
                warningDefaults: defaults,
                capacityWarningPolicy: session.shouldShowReminderCapacityWarning
            )
        } else {
            notificationScheduler = NotificationScheduler(
                preferencesProvider: preferencesProvider,
                warningDefaults: defaults,
                capacityWarningPolicy: session.shouldShowReminderCapacityWarning
            )
        }
#else
        notificationScheduler = NotificationScheduler(
            preferencesProvider: preferencesProvider,
            warningDefaults: defaults,
            capacityWarningPolicy: session.shouldShowReminderCapacityWarning
        )
#endif
        notificationScheduler.setNavigationModel(navigation)
        notificationScheduler.setQuickActionPerformer { [weak notificationScheduler] action in
            guard let notificationScheduler, let container = dataStore.container else {
                return .init(title: "未能处理", body: "请重新打开应用后重试。", undoToken: nil, billID: nil)
            }
            return await NotificationQuickActionPerformer.perform(
                action,
                actions: BillQuickActions(modelContext: container.mainContext, notificationScheduler: notificationScheduler)
            )
        }
        notificationScheduler.setOpenBillsProvider {
            guard let bills = try? dataStore.container?.mainContext.fetch(FetchDescriptor<Bill>()) else { return nil }
            return bills.filter(NotificationCoordinator.needsReminder).map(BillReminderSnapshot.init(bill:))
        }
        NotificationScheduler.installForegroundPresentation()
        requestsSystemPermission = !isUITesting

        let didRegisterBackgroundRefresh = AppBackgroundRefresh.register(
            isUITesting: isUITesting,
            containerProvider: { dataStore.container },
            scheduler: notificationScheduler
        )
        // 受文件保护影响时不创建空库；仍请求系统下次再尝试。
        if didRegisterBackgroundRefresh {
            AppBackgroundRefresh.scheduleNext(isUITesting: isUITesting)
        }

#if DEBUG
        if isUITesting,
           arguments.contains("-ui-seed-dashboard"),
           let container = dataStore.container {
            Self.seedDashboard(in: container)
        }
        if isUITesting,
           arguments.contains("-ui-seed-multiple-occurrences"),
           let container = dataStore.container {
            Self.seedMultipleOccurrences(
                in: container,
                includesFuture: arguments.contains("-ui-seed-future-occurrence")
            )
        }
        if isUITesting,
           arguments.contains("-ui-seed-sensitive-plan"),
           let container = dataStore.container {
            Self.seedSensitivePlan(in: container)
        }
        if isUITesting,
           arguments.contains("-ui-seed-reminder-capacity"),
           let container = dataStore.container {
            Self.seedReminderCapacity(in: container)
        }
        if isUITesting,
           arguments.contains("-ui-seed-reminder-coverage"),
           let container = dataStore.container {
            Self.seedReminderCoverage(in: container)
        }
        if isUITesting,
           arguments.contains("-ui-seed-legacy-backup-conflict"),
           let container = dataStore.container {
            Self.seedLegacyBackupConflict(in: container)
        }
#endif
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if let container = dataStore.container {
                    AppRootView(
                        session: session,
                        navigation: navigation,
                        notificationScheduler: notificationScheduler,
                        requestsSystemPermission: requestsSystemPermission,
                        enableWindowShieldTestTrigger: enableWindowShieldTestTrigger
                    )
                    .modelContainer(container)
                } else {
                    DataStoreFailureView(failure: dataStore.failure, retry: dataStore.retry)
                }
            }
            .defaultAppStorage(appStorageDefaults)
            .environment(\.timeZone, BeijingTime.zone)
            .environment(\.calendar, .current)
            .onOpenURL { url in
                guard let route = AppRoute.parse(url: url) else { return }
                navigation.handle(route)
            }
        }
    }

#if DEBUG
    /// UI 测试种子：到期日用「今天 + N 天」但钳在当月内，避免月末跨月后
    /// 「全部待还=7500 / 本月待还=7500」断言失败。
    private static func seedDueDate(
        offsetDays: Int,
        from today: Date,
        calendar: Calendar
    ) -> Date {
        let monthStart = calendar.date(
            from: calendar.dateComponents([.year, .month], from: today)
        ) ?? today
        let monthEnd = calendar.date(
            byAdding: DateComponents(month: 1, day: -1),
            to: monthStart
        ) ?? today
        let candidate = calendar.date(byAdding: .day, value: offsetDays, to: today) ?? today
        let clamped = min(
            calendar.startOfDay(for: candidate),
            calendar.startOfDay(for: monthEnd)
        )
        return max(clamped, calendar.startOfDay(for: monthStart))
    }

    /// UI 种子里的历史已还金额没有可靠的分笔日期，按 V2 迁移规则建立累计流水。
    private static func insertSeedBills(_ bills: [Bill], into context: ModelContext) {
        for bill in bills {
            context.insert(bill)
            guard bill.paidAmount > 0 else { continue }
            context.insert(PaymentRecord(
                amount: bill.paidAmount,
                paidAt: nil,
                source: .migratedAggregate,
                createdAt: bill.createdAt,
                updatedAt: bill.updatedAt,
                bill: bill
            ))
            assert(PaymentRecordCoordinator.activeTotal(for: bill) == bill.paidAmount)
        }
    }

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
                dueDate: seedDueDate(offsetDays: 5, from: today, calendar: calendar),
                card: card
            ),
            Bill(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000102")!,
                billingMonth: billingMonth,
                amount: 6_500,
                dueDate: seedDueDate(offsetDays: 8, from: today, calendar: calendar),
                title: "房租",
                category: .rent,
                card: nil
            ),
            Bill(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000103")!,
                billingMonth: billingMonth,
                amount: 0,
                dueDate: seedDueDate(offsetDays: 3, from: today, calendar: calendar),
                title: "招行信用卡",
                amountPending: true,
                card: card
            ),
            Bill(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000104")!,
                billingMonth: billingMonth,
                amount: 200,
                paidAmount: 200,
                dueDate: seedDueDate(offsetDays: 10, from: today, calendar: calendar),
                card: card
            )
        ]
        context.insert(card)
        insertSeedBills(bills, into: context)
        do {
            try context.save()
        } catch {
            Logger.persistence.error(
                "UI 测试种子数据保存失败: \(String(describing: error), privacy: .public)"
            )
        }
    }

    /// 仅 UI 测试：61 笔未还账单会生成超过本地待发提醒上限的候选项。
    private static func seedReminderCapacity(in container: ModelContainer) {
        let context = ModelContext(container)
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        // 近 7 天内到期才会触发容量提示；远期排不下属于正常补排。
        let dueDate = calendar.date(byAdding: .day, value: 3, to: today) ?? today
        let billingMonth = calendar.date(
            from: calendar.dateComponents([.year, .month], from: dueDate)
        ) ?? dueDate
        let bills = (0..<61).map { index in
            Bill(
                billingMonth: billingMonth,
                amount: 100,
                dueDate: dueDate,
                title: "容量测试账单\(index + 1)",
                category: .rent,
                card: nil
            )
        }
        insertSeedBills(bills, into: context)
        do {
            try context.save()
        } catch {
            Logger.persistence.error(
                "UI 测试提醒容量种子保存失败: \(String(describing: error), privacy: .public)"
            )
        }
    }

    /// 仅 UI 测试：4 笔逾期账单即使当天已过 20 点仍至少生成 72 条近期催还，
    /// 每笔保留一条后仍会少排重复提醒。
    private static func seedReminderCoverage(in container: ModelContainer) {
        let context = ModelContext(container)
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let remoteDueDate = calendar.date(byAdding: .day, value: 20, to: today) ?? today
        let bills = (0..<4).map { index in
            Bill(
                billingMonth: today,
                amount: 100,
                dueDate: today,
                title: "逾期重复提醒测试\(index + 1)",
                category: .rent,
                card: nil
            )
        } + [
            Bill(
                billingMonth: remoteDueDate,
                amount: 100,
                dueDate: remoteDueDate,
                title: "远期保底提醒测试",
                category: .rent,
                card: nil
            )
        ]
        insertSeedBills(bills, into: context)
        do {
            try context.save()
        } catch {
            Logger.persistence.error(
                "UI 测试提醒覆盖种子保存失败: \(String(describing: error), privacy: .public)"
            )
        }
    }

    /// 仅 UI 测试：为 v1 备份合并冲突验收准备本机已有计划账期。
    private static func seedLegacyBackupConflict(in container: ModelContainer) {
        let context = ModelContext(container)
        let calendar = Calendar.current
        let dueDate = calendar.startOfDay(for: Date())
        let billingMonth = calendar.date(
            from: calendar.dateComponents([.year, .month], from: dueDate)
        ) ?? dueDate
        let planID = UUID(uuidString: "00000000-0000-0000-0000-0000000000C1")!
        let plan = BillPlan(
            id: planID,
            title: "备份冲突测试计划",
            kind: .life,
            category: .rent,
            amountMode: .fixed,
            fixedAmount: 1_000,
            startDate: dueDate,
            recurrenceUnit: .month,
            recurrenceInterval: 1,
            isActive: false
        )
        let bill = Bill(
            id: UUID(uuidString: "00000000-0000-0000-0000-0000000000C2")!,
            billingMonth: billingMonth,
            amount: 1_000,
            dueDate: dueDate,
            title: "备份冲突测试账期",
            category: .rent,
            occurrenceIndex: 0,
            scheduledDueDate: dueDate,
            occurrenceKey: Bill.occurrenceKey(planID: planID, index: 0),
            plan: plan,
            card: nil
        )
        context.insert(plan)
        context.insert(bill)
        do {
            try context.save()
        } catch {
            Logger.persistence.error(
                "UI 测试备份冲突种子保存失败: \(String(describing: error), privacy: .public)"
            )
        }
    }

    /// 同一房租计划的多个未还/部分已还账期。计划设为 isActive=false 冻结 reconcile。
    private static func seedMultipleOccurrences(in container: ModelContainer, includesFuture: Bool) {
        let context = ModelContext(container)
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let planID = UUID(uuidString: "00000000-0000-0000-0000-0000000000A0")!
        let plan = BillPlan(
            id: planID,
            title: "房租",
            kind: .life,
            category: .rent,
            amountMode: .fixed,
            fixedAmount: 6_500,
            startDate: calendar.date(byAdding: .day, value: -90, to: today)!,
            recurrenceUnit: .month,
            recurrenceInterval: 1,
            isActive: false
        )
        context.insert(plan)

        func occurrence(index: Int, dayOffset: Int, paid: Decimal) -> Bill {
            let due = calendar.date(byAdding: .day, value: dayOffset, to: today)!
            let month = calendar.date(from: calendar.dateComponents([.year, .month], from: due)) ?? due
            return Bill(
                billingMonth: month,
                amount: 6_500,
                paidAmount: paid,
                dueDate: due,
                title: "房租",
                category: .rent,
                occurrenceIndex: index,
                scheduledDueDate: due,
                occurrenceKey: Bill.occurrenceKey(planID: planID, index: index),
                plan: plan,
                card: nil
            )
        }
        var bills = [
            occurrence(index: 0, dayOffset: -90, paid: 0),      // 逾期，剩 6,500
            occurrence(index: 1, dayOffset: -60, paid: 2_000),  // 逾期部分，剩 4,500
            occurrence(index: 2, dayOffset: -30, paid: 0),      // 逾期，剩 6,500
            occurrence(index: 3, dayOffset: 0, paid: 0)         // 本月未还，剩 6,500
        ]
        if includesFuture {
            bills.append(occurrence(index: 4, dayOffset: 31, paid: 0)) // 下月未还，不进入待办
        }
        insertSeedBills(bills, into: context)
        do {
            try context.save()
        } catch {
            Logger.persistence.error(
                "UI 测试多账期种子保存失败: \(String(describing: error), privacy: .public)"
            )
        }
    }

    /// 含手机号/保单号的计划，供 UI 测脱敏展示（完整号不得出现在界面上）。
    private static func seedSensitivePlan(in container: ModelContainer) {
        let context = ModelContext(container)
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let phonePlan = BillPlan(
            id: UUID(uuidString: "00000000-0000-0000-0000-0000000000B1")!,
            title: "手机话费",
            kind: .life,
            category: .phone,
            amountMode: .fixed,
            fixedAmount: 99,
            startDate: today,
            recurrenceUnit: .month,
            recurrenceInterval: 1,
            isActive: true,
            bankCardNumber: "13812348000"
        )
        let policyPlan = BillPlan(
            id: UUID(uuidString: "00000000-0000-0000-0000-0000000000B2")!,
            title: "保险费",
            kind: .life,
            category: .insurance,
            amountMode: .fixed,
            fixedAmount: 1_200,
            startDate: today,
            recurrenceUnit: .year,
            recurrenceInterval: 1,
            isActive: true,
            bankCardNumber: "POL-9988776655"
        )
        context.insert(phonePlan)
        context.insert(policyPlan)
        do {
            try context.save()
        } catch {
            Logger.persistence.error(
                "UI 测试敏感字段种子保存失败: \(String(describing: error), privacy: .public)"
            )
        }
    }
#endif
}

private struct DataStoreFailureView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var didEnterBackground = false
    let failure: DataStoreFailure?
    let retry: () -> Void

    var body: some View {
        content
            // 设备锁定等临时原因打不开时，用户从后台切回来自动再试一次，不必手动点重试。
            // 回前台通常是 background → inactive → active，所以记住「进过后台」。
            .onChange(of: scenePhase) { _, newPhase in
                switch newPhase {
                case .background:
                    didEnterBackground = true
                case .active where didEnterBackground:
                    didEnterBackground = false
                    retry()
                default:
                    break
                }
            }
    }

    private var content: some View {
        ContentUnavailableView {
            Label { Text("无法打开账单数据") } icon: {
                AppIconTile("shield-alert", color: AppStatusColor.soon, size: 64)
            }
                .accessibilityIdentifier("store.failure.title")
        } description: {
            Text(message)
                .accessibilityIdentifier("store.failure.message")
        } actions: {
            Button("重新打开账单", action: retry)
                .buttonStyle(.borderedProminent)
                .tint(AppStyle.buttonFill)
                .accessibilityIdentifier("store.failure.retry")
        }
    }

    private var message: String {
        switch failure?.kind {
        case .migrationFailed:
            "账单数据升级失败，原数据已保留。请勿卸载应用，稍后重试。"
        case .insufficientStorage:
            "设备储存空间不足，原数据已保留。请释放空间后重试。"
        case .unknownDatabase, nil:
            "账单数据暂时无法打开，原数据已保留。请稍后重试。"
        }
    }
}

private extension Logger {
    static let persistence = Logger(
        subsystem: "com.yunxin.creditcardmanager",
        category: "Persistence"
    )
}
