import Foundation
import UserNotifications

@MainActor
protocol NotificationCenterClient: Sendable {
    func authorizationStatus() async -> UNAuthorizationStatus
    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool
    func add(_ request: UNNotificationRequest) async throws
    func pendingRequests() async -> [UNNotificationRequest]
    func removePending(ids: [String])
    func removeDelivered(ids: [String])
    func removeAllPending()
    func removeAllDelivered()
}

struct BillReminderSnapshot: Sendable {
    let billID: UUID
    let cardName: String
    let dueDate: Date
    let remainingAmount: Decimal
    let amountPending: Bool
    let reminderOffsets: [Int]
    let reminderHour: Int
    let reminderMinute: Int

    init(
        billID: UUID,
        cardName: String,
        dueDate: Date,
        remainingAmount: Decimal,
        amountPending: Bool = false,
        reminderOffsets: [Int] = [7, 3, 1, 0],
        reminderHour: Int = 9,
        reminderMinute: Int = 0
    ) {
        self.billID = billID
        self.cardName = cardName
        self.dueDate = dueDate
        self.remainingAmount = remainingAmount
        self.amountPending = amountPending
        self.reminderOffsets = reminderOffsets
        self.reminderHour = reminderHour
        self.reminderMinute = reminderMinute
    }

    init(bill: Bill) {
        billID = bill.id
        cardName = bill.displayName
        dueDate = bill.dueDate
        remainingAmount = BillRules.remaining(amount: bill.amount, paid: bill.paidAmount)
        amountPending = bill.amountPending
        reminderOffsets = bill.plan?.reminderOffsets ?? [7, 3, 1, 0]
        reminderHour = bill.plan?.reminderHour ?? 9
        reminderMinute = bill.plan?.reminderMinute ?? 0
    }
}

struct ReminderPlan: Sendable, Equatable {
    let identifier: String
    let fireDate: Date
    let title: String
    let body: String
}

@MainActor
final class SystemNotificationCenterClient: NotificationCenterClient {
    private let center: UNUserNotificationCenter

    init(center: UNUserNotificationCenter = .current()) {
        self.center = center
    }

    func authorizationStatus() async -> UNAuthorizationStatus {
        await center.notificationSettings().authorizationStatus
    }

    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool {
        try await center.requestAuthorization(options: options)
    }

    func add(_ request: UNNotificationRequest) async throws {
        try await center.add(request)
    }

    func pendingRequests() async -> [UNNotificationRequest] {
        await center.pendingNotificationRequests()
    }

    func removePending(ids: [String]) {
        center.removePendingNotificationRequests(withIdentifiers: ids)
    }

    func removeDelivered(ids: [String]) {
        center.removeDeliveredNotifications(withIdentifiers: ids)
    }

    func removeAllPending() {
        center.removeAllPendingNotificationRequests()
    }

    func removeAllDelivered() {
        center.removeAllDeliveredNotifications()
    }
}

final class NotificationPresentationDelegate: NSObject, UNUserNotificationCenterDelegate,
    @unchecked Sendable {
    static let presentationOptions: UNNotificationPresentationOptions = [.banner, .sound]

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler(Self.presentationOptions)
    }
}

@MainActor
final class NotificationScheduler {
    private static let reminderOffsets = Array(0...10)
    private static let identifierPrefix = "ccm.bill."
    private static let presentationDelegate = NotificationPresentationDelegate()

    private let center: any NotificationCenterClient
    private let calendar: Calendar
    private let now: () -> Date
    private var operationTail: Task<Void, Never>?

    init(
        center: any NotificationCenterClient = SystemNotificationCenterClient(),
        calendar: Calendar = .current,
        now: @escaping () -> Date = Date.init
    ) {
        self.center = center
        self.calendar = calendar
        self.now = now
    }

    static func installForegroundPresentation() {
        UNUserNotificationCenter.current().delegate = presentationDelegate
    }

    func requestPermission() async throws -> Bool {
        switch await center.authorizationStatus() {
        case .notDetermined:
            return try await center.requestAuthorization(options: [.alert, .sound])
        case .authorized, .provisional, .ephemeral:
            return true
        case .denied:
            return false
        @unknown default:
            return false
        }
    }

    func authorizationStatus() async -> UNAuthorizationStatus {
        await center.authorizationStatus()
    }

    func plans(for snapshot: BillReminderSnapshot) -> [ReminderPlan] {
        guard snapshot.amountPending || snapshot.remainingAmount > 0 else { return [] }
        let dueDate = calendar.date(
            bySettingHour: snapshot.reminderHour,
            minute: snapshot.reminderMinute,
            second: 0,
            of: snapshot.dueDate
        )!
        let dueMonth = calendar.component(.month, from: dueDate)
        let dueDay = calendar.component(.day, from: dueDate)
        let currentDate = now()
        let body = snapshot.amountPending
            ? "\(snapshot.cardName) \(dueMonth)月\(dueDay)日到期，金额待填写"
            : "\(snapshot.cardName) \(dueMonth)月\(dueDay)日到期，待缴¥\(snapshot.remainingAmount)"

        return snapshot.reminderOffsets.compactMap { offset in
            let fireDate = calendar.date(byAdding: .day, value: -offset, to: dueDate)!
            guard fireDate > currentDate else { return nil }
            return ReminderPlan(
                identifier: Self.identifier(for: snapshot.billID, offset: offset),
                fireDate: fireDate,
                title: "账单到期提醒",
                body: body
            )
        }
    }

    func reconcile(_ snapshots: [BillReminderSnapshot]) async -> [Error] {
        await enqueueMutation { [self] in
            await performReconcile(snapshots)
        }.value
    }

    private func performReconcile(_ snapshots: [BillReminderSnapshot]) async -> [Error] {
        // ponytail: iOS 的待发通知队列有限；首版保留最近 60 条，真实用户需要更多时再做分批补排策略。
        let selectedPlans = snapshots
            .flatMap(plans(for:))
            .sorted { ($0.fireDate, $0.identifier) < ($1.fireDate, $1.identifier) }
            .prefix(60)
        let existingIDs = await center.pendingRequests()
            .map(\.identifier)
            .filter { $0.hasPrefix(Self.identifierPrefix) }

        center.removePending(ids: existingIDs)
        center.removeDelivered(ids: Array(Set(existingIDs + selectedPlans.map(\.identifier))))

        var errors: [Error] = []
        for plan in selectedPlans {
            do {
                try await center.add(request(for: plan))
            } catch {
                errors.append(error)
            }
        }
        return errors
    }

    @discardableResult
    func cancel(billIDs: [UUID]) -> Task<Void, Never> {
        let ids = billIDs.flatMap { billID in
            Self.reminderOffsets.map { Self.identifier(for: billID, offset: $0) }
        }
        center.removePending(ids: ids)
        center.removeDelivered(ids: ids)
        return enqueueMutation { [center] in
            center.removePending(ids: ids)
            center.removeDelivered(ids: ids)
        }
    }

    @discardableResult
    func cancelAll() -> Task<Void, Never> {
        center.removeAllPending()
        center.removeAllDelivered()
        return enqueueMutation { [center] in
            center.removeAllPending()
            center.removeAllDelivered()
        }
    }

    func scheduleTestNotification() async throws {
        let content = UNMutableNotificationContent()
        content.title = "还款提醒测试"
        content.body = "本地还款提醒可正常显示"
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: "ccm.test",
            content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 5, repeats: false)
        )
        let result = await enqueueMutation { [center] in
            do {
                try await center.add(request)
                return Result<Void, Error>.success(())
            } catch {
                return .failure(error)
            }
        }.value
        try result.get()
    }

    private func enqueueMutation<Output: Sendable>(
        _ mutation: @escaping @MainActor @Sendable () async -> Output
    ) -> Task<Output, Never> {
        let predecessor = operationTail
        let operation = Task { @MainActor in
            _ = await predecessor?.value
            return await mutation()
        }
        operationTail = Task { @MainActor in
            _ = await operation.value
        }
        return operation
    }

    private func request(for plan: ReminderPlan) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = plan.title
        content.body = plan.body
        content.sound = .default
        var components = calendar.dateComponents(
            [.year, .month, .day, .hour, .minute],
            from: plan.fireDate
        )
        components.timeZone = calendar.timeZone
        return UNNotificationRequest(
            identifier: plan.identifier,
            content: content,
            trigger: UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        )
    }

    private static func identifier(for billID: UUID, offset: Int) -> String {
        "\(identifierPrefix)\(billID.uuidString).day.\(offset)"
    }
}

#if DEBUG
@MainActor
final class UITestNotificationCenterClient: NotificationCenterClient {
    private let status: UNAuthorizationStatus

    init(status: UNAuthorizationStatus) {
        self.status = status
    }

    func authorizationStatus() async -> UNAuthorizationStatus { status }
    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool {
        status == .authorized
    }
    func add(_ request: UNNotificationRequest) async throws {}
    func pendingRequests() async -> [UNNotificationRequest] { [] }
    func removePending(ids: [String]) {}
    func removeDelivered(ids: [String]) {}
    func removeAllPending() {}
    func removeAllDelivered() {}
}
#endif
