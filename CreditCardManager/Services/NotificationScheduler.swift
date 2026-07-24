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
    private static let identifierPrefix = "ccm.bill."
    /// 逾期后每天提醒的三个时间点（早/中/晚）
    private static let overdueHours = [9, 12, 20]
    /// 逾期提醒最多向后排多少天。控制在 7 天（每笔约 21 条），避免挤爆 iOS 全局 60 条上限；
    /// App 每次打开都会以「当前时间」重排，未还清则窗口持续向后滚动。
    private static let overdueHorizonDays = 7
    /// 到期前提醒允许的最大提前天数（用于删除时构造标识）
    private static let maxLeadDays = 10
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
        let dueAtTime = calendar.date(
            bySettingHour: snapshot.reminderHour,
            minute: snapshot.reminderMinute,
            second: 0,
            of: snapshot.dueDate
        )!
        let dueDayStart = calendar.startOfDay(for: snapshot.dueDate)
        let dueMonth = calendar.component(.month, from: snapshot.dueDate)
        let dueDayNum = calendar.component(.day, from: snapshot.dueDate)
        let currentDate = now()
        let amountText = snapshot.amountPending ? "金额待填写" : "待缴¥\(snapshot.remainingAmount)"

        var plans: [ReminderPlan] = []

        // 到期前提醒：按用户设置的「提前 N 天」在设定时间发一次
        for offset in snapshot.reminderOffsets {
            guard let fireDate = calendar.date(byAdding: .day, value: -offset, to: dueAtTime),
                  fireDate > currentDate else { continue }
            plans.append(ReminderPlan(
                identifier: Self.identifier(for: snapshot.billID, suffix: "day.\(offset)"),
                fireDate: fireDate,
                title: "账单到期提醒",
                body: "\(snapshot.cardName) \(dueMonth)月\(dueDayNum)日到期，\(amountText)"
            ))
        }

        // 逾期提醒采用滚动 7 天窗口：首次排到期后的 7 天；之后每次 App 对账时，
        // 从今天起继续补排未来 7 个逾期日，直到还清或跳过。通知 ID 固定为 7 个槽位，
        // 既方便每次对账覆盖，也能让删除时确定性取消。
        guard let firstOverdueDay = calendar.date(byAdding: .day, value: 1, to: dueDayStart) else {
            return plans
        }
        let windowStart = max(firstOverdueDay, calendar.startOfDay(for: currentDate))
        for slot in 1...Self.overdueHorizonDays {
            guard let day = calendar.date(byAdding: .day, value: slot - 1, to: windowStart) else { continue }
            let overdueDays = calendar.dateComponents([.day], from: dueDayStart, to: day).day ?? slot
            for hour in Self.overdueHours {
                guard let fireDate = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day),
                      fireDate > currentDate else { continue }
                plans.append(ReminderPlan(
                    identifier: Self.identifier(for: snapshot.billID, suffix: "od.\(slot).\(hour)"),
                    fireDate: fireDate,
                    title: "账单已逾期",
                    body: "\(snapshot.cardName) 已逾期\(overdueDays)天，请尽快还款（\(amountText)）"
                ))
            }
        }

        return plans
    }

    func reconcile(_ snapshots: [BillReminderSnapshot]) async -> [Error] {
        await enqueueMutation { [self] in
            await performReconcile(snapshots)
        }.value
    }

    private func performReconcile(_ snapshots: [BillReminderSnapshot]) async -> [Error] {
        // iOS 待发通知队列有限（约 60 条）。若按 fireDate 一刀切取 60，某笔账单的大量逾期提醒
        // 会把其他账单的「到期前提醒」挤出队列。故先保证每笔账单的到期前提醒（.day.）全部入队，
        // 再用逾期提醒（.od.）按时间填满剩余额度。
        let allPlans = snapshots.flatMap(plans(for:))
        let byFireDate: (ReminderPlan, ReminderPlan) -> Bool = {
            ($0.fireDate, $0.identifier) < ($1.fireDate, $1.identifier)
        }
        let preDue = allPlans.filter { $0.identifier.contains(".day.") }.sorted(by: byFireDate)
        let overdue = allPlans.filter { $0.identifier.contains(".od.") }.sorted(by: byFireDate)
        let selectedPlans = (preDue + overdue.prefix(max(0, 60 - preDue.count))).prefix(60)
        let existingIDs = await center.pendingRequests()
            .map(\.identifier)
            .filter { $0.hasPrefix(Self.identifierPrefix) }
        let selectedIDs = Set(selectedPlans.map(\.identifier))
        let staleIDs = existingIDs.filter { !selectedIDs.contains($0) }

        center.removePending(ids: existingIDs)
        center.removeDelivered(ids: staleIDs)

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
        // 确定性构造每笔账单所有可能的标识（到期前 day.0…10 + 逾期 od.<天>.<时>），直接删除，
        // 不依赖 pendingRequests 查询结果，保证同步且可靠。
        let ids = billIDs.flatMap { billID -> [String] in
            var list = (0...Self.maxLeadDays).map { Self.identifier(for: billID, suffix: "day.\($0)") }
            for day in 1...Self.overdueHorizonDays {
                for hour in Self.overdueHours {
                    list.append(Self.identifier(for: billID, suffix: "od.\(day).\(hour)"))
                }
            }
            return list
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

    private static func identifier(for billID: UUID, suffix: String) -> String {
        "\(identifierPrefix)\(billID.uuidString).\(suffix)"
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
