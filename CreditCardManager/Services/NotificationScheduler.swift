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

struct NotificationReconcileFailure: Sendable, Equatable {
    let billID: UUID
    let identifier: String
    let message: String
}

struct NotificationReconcileReport: Sendable, Equatable {
    var targetCount = 0
    var addedCount = 0
    var updatedCount = 0
    var unchangedCount = 0
    var removedCount = 0
    var failures: [NotificationReconcileFailure] = []

    var isEmpty: Bool { failures.isEmpty }
}

/// 差量比较签名。
struct NotificationRequestSignature: Hashable, Sendable {
    let identifier: String
    let title: String
    let body: String
    let year: Int
    let month: Int
    let day: Int
    let hour: Int
    let minute: Int
    let timeZoneIdentifier: String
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
    static let identifierPrefix = "ccm.bill."
    static let testIdentifier = "ccm.test"
    private static let threeTimesHours = [9, 12, 20]
    private static let overdueHorizonDays = 7
    private static let maxLeadDays = 10
    private static let presentationDelegate = NotificationPresentationDelegate()

    private let center: any NotificationCenterClient
    private let calendar: Calendar
    private let now: () -> Date
    private let preferencesProvider: () -> NotificationPreferences
    private var operationTail: Task<Void, Never>?

    init(
        center: any NotificationCenterClient = SystemNotificationCenterClient(),
        calendar: Calendar = .current,
        now: @escaping () -> Date = Date.init,
        preferencesProvider: @escaping () -> NotificationPreferences = { NotificationPreferences.load() }
    ) {
        self.center = center
        self.calendar = calendar
        self.now = now
        self.preferencesProvider = preferencesProvider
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

    /// 当前已安排的 `ccm.bill.` 前缀待发通知数量。
    func scheduledBillReminderCount() async -> Int {
        await center.pendingRequests()
            .filter { $0.identifier.hasPrefix(Self.identifierPrefix) }
            .count
    }

    func plans(
        for snapshot: BillReminderSnapshot,
        preferences: NotificationPreferences? = nil
    ) -> [ReminderPlan] {
        let prefs = preferences ?? preferencesProvider()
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

        var plans: [ReminderPlan] = []

        for offset in snapshot.reminderOffsets {
            guard let fireDate = calendar.date(byAdding: .day, value: -offset, to: dueAtTime),
                  fireDate > currentDate else { continue }
            let content = NotificationContentFormatter.content(
                billName: snapshot.cardName,
                remainingAmount: snapshot.remainingAmount,
                amountPending: snapshot.amountPending,
                occasion: .preDue(month: dueMonth, day: dueDayNum),
                privacy: prefs.privacyMode
            )
            plans.append(ReminderPlan(
                billID: snapshot.billID,
                kind: .preDue,
                identifier: Self.identifier(for: snapshot.billID, suffix: "day.\(offset)"),
                fireDate: fireDate,
                title: content.title,
                body: content.body
            ))
        }

        plans.append(contentsOf: overduePlans(
            for: snapshot,
            dueDayStart: dueDayStart,
            currentDate: currentDate,
            preferences: prefs
        ))
        return plans
    }

    private func overduePlans(
        for snapshot: BillReminderSnapshot,
        dueDayStart: Date,
        currentDate: Date,
        preferences: NotificationPreferences
    ) -> [ReminderPlan] {
        switch preferences.overdueFrequency {
        case .off:
            return []
        case .dailyOnce:
            return rollingOverdue(
                snapshot: snapshot,
                dueDayStart: dueDayStart,
                currentDate: currentDate,
                dayStride: 1,
                hours: [snapshot.reminderHour],
                minutes: [snapshot.reminderMinute],
                token: OverdueReminderFrequency.dailyOnce.identifierToken,
                privacy: preferences.privacyMode
            )
        case .everyOtherDay:
            return rollingOverdue(
                snapshot: snapshot,
                dueDayStart: dueDayStart,
                currentDate: currentDate,
                dayStride: 2,
                hours: [snapshot.reminderHour],
                minutes: [snapshot.reminderMinute],
                token: OverdueReminderFrequency.everyOtherDay.identifierToken,
                privacy: preferences.privacyMode
            )
        case .threeTimesDaily:
            return rollingOverdue(
                snapshot: snapshot,
                dueDayStart: dueDayStart,
                currentDate: currentDate,
                dayStride: 1,
                hours: Self.threeTimesHours,
                minutes: [0, 0, 0],
                token: OverdueReminderFrequency.threeTimesDaily.identifierToken,
                privacy: preferences.privacyMode
            )
        }
    }

    private func rollingOverdue(
        snapshot: BillReminderSnapshot,
        dueDayStart: Date,
        currentDate: Date,
        dayStride: Int,
        hours: [Int],
        minutes: [Int],
        token: String,
        privacy: NotificationPrivacyMode
    ) -> [ReminderPlan] {
        guard let firstOverdueDay = calendar.date(byAdding: .day, value: 1, to: dueDayStart) else {
            return []
        }
        let windowStart = max(firstOverdueDay, calendar.startOfDay(for: currentDate))
        var plans: [ReminderPlan] = []
        // 每天三次：7 天 × 3；其余模式最多 7 次
        let maxOccurrences = hours.count > 1
            ? Self.overdueHorizonDays * hours.count
            : Self.overdueHorizonDays
        var dayIndex = 0
        var dayOffset = 0
        while plans.count < maxOccurrences {
            guard let day = calendar.date(byAdding: .day, value: dayOffset, to: windowStart) else {
                break
            }
            let overdueDays = calendar.dateComponents([.day], from: dueDayStart, to: day).day ?? (dayOffset + 1)
            for (index, hour) in hours.enumerated() {
                guard plans.count < maxOccurrences else { break }
                let minute = minutes.indices.contains(index) ? minutes[index] : 0
                guard let fireDate = calendar.date(
                    bySettingHour: hour,
                    minute: minute,
                    second: 0,
                    of: day
                ), fireDate > currentDate else { continue }
                let slot = plans.count + 1
                let content = NotificationContentFormatter.content(
                    billName: snapshot.cardName,
                    remainingAmount: snapshot.remainingAmount,
                    amountPending: snapshot.amountPending,
                    occasion: .overdue(days: overdueDays),
                    privacy: privacy
                )
                let suffix: String
                if hours.count > 1 {
                    // od3.<dayIndex>.<hour> 稳定可解析
                    suffix = "\(token).\(dayIndex + 1).\(hour)"
                } else {
                    suffix = "\(token).\(slot)"
                }
                plans.append(ReminderPlan(
                    billID: snapshot.billID,
                    kind: .overdue,
                    identifier: Self.identifier(for: snapshot.billID, suffix: suffix),
                    fireDate: fireDate,
                    title: content.title,
                    body: content.body
                ))
            }
            dayIndex += 1
            dayOffset += dayStride
            // 该日全部时刻已过且未加入任何：仍前进，避免死循环
            if dayOffset > Self.overdueHorizonDays * dayStride + 14 { break }
        }
        return plans
    }

    func reconcile(_ snapshots: [BillReminderSnapshot]) async -> NotificationReconcileReport {
        await enqueueMutation { [self] in
            await performReconcile(snapshots)
        }.value
    }

    private func performReconcile(_ snapshots: [BillReminderSnapshot]) async -> NotificationReconcileReport {
        let preferences = preferencesProvider()
        let allPlans = snapshots.flatMap { plans(for: $0, preferences: preferences) }
        let selectedPlans = NotificationPlanAllocator.select(plans: allPlans)
        var report = NotificationReconcileReport(targetCount: selectedPlans.count)

        let existing = await center.pendingRequests()
            .filter { $0.identifier.hasPrefix(Self.identifierPrefix) }
        let existingByID = Dictionary(uniqueKeysWithValues: existing.map { ($0.identifier, $0) })

        var toUpsert: [ReminderPlan] = []
        for plan in selectedPlans {
            if let existingRequest = existingByID[plan.identifier],
               signature(of: existingRequest) == signature(of: plan) {
                report.unchangedCount += 1
            } else {
                toUpsert.append(plan)
                if existingByID[plan.identifier] != nil {
                    report.updatedCount += 1
                } else {
                    report.addedCount += 1
                }
            }
        }

        // billID → 是否有任何 add 失败
        var failedBillIDs = Set<UUID>()
        for plan in toUpsert {
            do {
                try await center.add(request(for: plan))
            } catch {
                failedBillIDs.insert(plan.billID)
                report.failures.append(NotificationReconcileFailure(
                    billID: plan.billID,
                    identifier: plan.identifier,
                    message: error.localizedDescription
                ))
            }
        }

        // stale：现有有、目标无；失败账单保留其全部旧通知（含 stale）
        let targetIDs = Set(selectedPlans.map(\.identifier))
        let staleIDs = existing
            .map(\.identifier)
            .filter { !targetIDs.contains($0) }
            .filter { id in
                // 解析 billID；失败账单不删
                guard let billID = Self.billID(fromIdentifier: id) else { return true }
                return !failedBillIDs.contains(billID)
            }

        if !staleIDs.isEmpty {
            center.removePending(ids: staleIDs)
            center.removeDelivered(ids: staleIDs)
            report.removedCount = staleIDs.count
        }

        // delivered 清理：仅成功账单
        let successfulBillIDs = Set(selectedPlans.map(\.billID)).subtracting(failedBillIDs)
        let deliveredCleanupIDs = successfulBillIDs.flatMap { Self.allPossibleIdentifiers(for: $0) }
        if !deliveredCleanupIDs.isEmpty {
            // 只清 delivered，不碰 pending 成功项；用成功账单全量 ID 安全
            let deliveredStale = deliveredCleanupIDs.filter { !targetIDs.contains($0) }
            if !deliveredStale.isEmpty {
                center.removeDelivered(ids: deliveredStale)
            }
        }

        return report
    }

    @discardableResult
    func cancel(billIDs: [UUID]) -> Task<Void, Never> {
        let ids = billIDs.flatMap { Self.allPossibleIdentifiers(for: $0) }
        center.removePending(ids: ids)
        center.removeDelivered(ids: ids)
        return enqueueMutation { [center] in
            center.removePending(ids: ids)
            center.removeDelivered(ids: ids)
        }
    }

    @discardableResult
    func cancelAll() -> Task<Void, Never> {
        // 清空本 App 全部待发/已送达（含测试通知），仅在清空数据时使用
        center.removeAllPending()
        center.removeAllDelivered()
        return enqueueMutation { [center] in
            center.removeAllPending()
            center.removeAllDelivered()
        }
    }

    func scheduleTestNotification() async throws {
        let privacy = preferencesProvider().privacyMode
        let contentText = NotificationContentFormatter.content(
            billName: "",
            remainingAmount: 100,
            amountPending: false,
            occasion: .test,
            privacy: privacy
        )
        let content = UNMutableNotificationContent()
        content.title = contentText.title
        content.body = contentText.body
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: Self.testIdentifier,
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

    private func signature(of plan: ReminderPlan) -> NotificationRequestSignature {
        let components = calendar.dateComponents(
            [.year, .month, .day, .hour, .minute],
            from: plan.fireDate
        )
        return NotificationRequestSignature(
            identifier: plan.identifier,
            title: plan.title,
            body: plan.body,
            year: components.year ?? 0,
            month: components.month ?? 0,
            day: components.day ?? 0,
            hour: components.hour ?? 0,
            minute: components.minute ?? 0,
            timeZoneIdentifier: calendar.timeZone.identifier
        )
    }

    private func signature(of request: UNNotificationRequest) -> NotificationRequestSignature {
        let trigger = request.trigger as? UNCalendarNotificationTrigger
        let components = trigger?.dateComponents
        let tz = components?.timeZone?.identifier
            ?? calendar.timeZone.identifier
        return NotificationRequestSignature(
            identifier: request.identifier,
            title: request.content.title,
            body: request.content.body,
            year: components?.year ?? 0,
            month: components?.month ?? 0,
            day: components?.day ?? 0,
            hour: components?.hour ?? 0,
            minute: components?.minute ?? 0,
            timeZoneIdentifier: tz
        )
    }

    static func identifier(for billID: UUID, suffix: String) -> String {
        "\(identifierPrefix)\(billID.uuidString).\(suffix)"
    }

    static func billID(fromIdentifier identifier: String) -> UUID? {
        guard identifier.hasPrefix(identifierPrefix) else { return nil }
        let rest = identifier.dropFirst(identifierPrefix.count)
        let uuidPart = rest.prefix(while: { $0 != "." })
        return UUID(uuidString: String(uuidPart))
    }

    /// 所有历史/当前模式可能用到的标识（cancel 与 delivered 清理用）。
    static func allPossibleIdentifiers(for billID: UUID) -> [String] {
        var list = (0...maxLeadDays).map { identifier(for: billID, suffix: "day.\($0)") }
        // 旧 three-times 风格 od.<slot>.<hour>
        for day in 1...overdueHorizonDays {
            for hour in threeTimesHours {
                list.append(identifier(for: billID, suffix: "od.\(day).\(hour)"))
            }
        }
        // 新模式 od1 / od2 / od3
        for slot in 1...overdueHorizonDays {
            list.append(identifier(for: billID, suffix: "od1.\(slot)"))
            list.append(identifier(for: billID, suffix: "od2.\(slot)"))
            for hour in threeTimesHours {
                list.append(identifier(for: billID, suffix: "od3.\(slot).\(hour)"))
            }
        }
        return list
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
