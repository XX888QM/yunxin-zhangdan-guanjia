import Foundation
import UserNotifications

private final class NotificationResponseBox: @unchecked Sendable {
    let response: UNNotificationResponse
    init(_ response: UNNotificationResponse) { self.response = response }
}

private final class NotificationCompletionBox: @unchecked Sendable {
    private let completion: () -> Void
    init(_ completion: @escaping () -> Void) { self.completion = completion }
    func call() { completion() }
}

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
    func setBadgeCount(_ count: Int) async
    func badgeSetting() async -> UNNotificationSetting
}

extension NotificationCenterClient {
    func setBadgeCount(_ count: Int) async {}
    func badgeSetting() async -> UNNotificationSetting { .notSupported }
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
    /// 1...31 时为信用卡出账日；缺省则不安排催填。
    let statementDay: Int?

    init(
        billID: UUID,
        cardName: String,
        dueDate: Date,
        remainingAmount: Decimal,
        amountPending: Bool = false,
        reminderOffsets: [Int] = [7, 3, 1, 0],
        reminderHour: Int = 9,
        reminderMinute: Int = 0,
        statementDay: Int? = nil
    ) {
        self.billID = billID
        self.cardName = cardName
        self.dueDate = dueDate
        self.remainingAmount = remainingAmount
        self.amountPending = amountPending
        self.reminderOffsets = reminderOffsets
        self.reminderHour = reminderHour
        self.reminderMinute = reminderMinute
        self.statementDay = statementDay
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
        let raw = bill.plan?.card?.statementDay ?? bill.card?.statementDay
        if let raw, (1...31).contains(raw) {
            statementDay = raw
        } else {
            statementDay = nil
        }
    }
}

enum NotificationReconcileFailureStage: String, Sendable, Equatable {
    case fetch
    case add
    case rollback
}

struct NotificationReconcileFailure: Sendable, Equatable {
    let billID: UUID?
    let identifier: String?
    let stage: NotificationReconcileFailureStage
    let message: String
}

struct NotificationReconcileReport: Sendable, Equatable {
    var targetCount = 0
    var addedCount = 0
    var updatedCount = 0
    var unchangedCount = 0
    var removedCount = 0
    var failures: [NotificationReconcileFailure] = []

    var isSuccessful: Bool { failures.isEmpty }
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
    let categoryIdentifier: String
    let billID: String
    let route: String
    let badge: Int?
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

    func setBadgeCount(_ count: Int) async {
        try? await center.setBadgeCount(count)
    }

    func badgeSetting() async -> UNNotificationSetting {
        await center.notificationSettings().badgeSetting
    }
}

@MainActor
final class NotificationPresentationDelegate: NSObject, UNUserNotificationCenterDelegate,
    @unchecked Sendable {
    nonisolated static func presentationOptions(
        for identifier: String
    ) -> UNNotificationPresentationOptions {
        if identifier == NotificationScheduler.testIdentifier {
            return [.list, .banner, .sound]
        }
        return [.banner, .sound]
    }
    var responseHandler: ((UNNotificationResponse) async -> Void)?

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler(Self.presentationOptions(for: notification.request.identifier))
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let responseBox = NotificationResponseBox(response)
        let completionBox = NotificationCompletionBox(completionHandler)
        Task { @MainActor [weak self] in
            await self?.responseHandler?(responseBox.response)
            completionBox.call()
        }
    }
}

@MainActor
final class NotificationScheduler {
    static let identifierPrefix = "ccm.bill."
    nonisolated static let testIdentifier = "ccm.test"
    static let snoozeIdentifierPrefix = "ccm.snooze."
    static let notificationCategoryIdentifier = "ccm.bill.actions"
    static let openBillActionIdentifier = "ccm.openBill"
    static let snoozeActionIdentifier = "ccm.snoozeOneHour"
    static let confirmPaidActionIdentifier = "ccm.confirmPaid"
    static let billIDUserInfoKey = "ccm.billID"
    static let routeUserInfoKey = "ccm.route"
    private static let threeTimesHours = [9, 12, 20]
    private static let overdueHorizonDays = 7
    private static let maxLeadDays = 10
    static let fillChaseOffsets = [0, 1, 3]
    private static let presentationDelegate = NotificationPresentationDelegate()

    private let center: any NotificationCenterClient
    private let calendar: Calendar
    private let now: () -> Date
    private let preferencesProvider: () -> NotificationPreferences
    private var operationTail: Task<Void, Never>?
    private weak var navigation: AppNavigationModel?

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
        Self.presentationDelegate.responseHandler = { [weak self] response in
            await self?.handle(response)
        }
    }

    static func installForegroundPresentation() {
        let center = UNUserNotificationCenter.current()
        center.delegate = presentationDelegate
        center.setNotificationCategories([
            UNNotificationCategory(
                identifier: notificationCategoryIdentifier,
                actions: [
                    UNNotificationAction(identifier: openBillActionIdentifier, title: "打开账单", options: [.foreground]),
                    UNNotificationAction(identifier: snoozeActionIdentifier, title: "1小时后提醒", options: [.foreground]),
                    UNNotificationAction(identifier: confirmPaidActionIdentifier, title: "确认已还清", options: [.foreground])
                ],
                intentIdentifiers: [],
                options: []
            )
        ])
    }

    func setNavigationModel(_ navigation: AppNavigationModel) {
        self.navigation = navigation
    }

    func requestPermission() async throws -> Bool {
        switch await center.authorizationStatus() {
        case .notDetermined:
            return try await center.requestAuthorization(options: [.alert, .sound, .badge])
        case .authorized, .provisional, .ephemeral:
            await refreshBadgeAuthorizationIfNeeded()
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

    func currentPreferences() -> NotificationPreferences {
        preferencesProvider()
    }

    /// 当前已安排的 `ccm.bill.` 前缀待发通知数量（串行于 reconcile/cancel 之后）。
    func badgeSetting() async -> UNNotificationSetting {
        await center.badgeSetting()
    }

    /// 1.0.6 及以前只申请了提醒和声音。已授权时再次请求不会弹窗，只把角标选项补进授权；
    /// 用户在系统设置里手动关掉的角标不会被改回。
    func refreshBadgeAuthorizationIfNeeded() async {
        switch await center.authorizationStatus() {
        case .authorized, .provisional, .ephemeral:
            guard await center.badgeSetting() != .enabled else { return }
            _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
        default:
            return
        }
    }

    func scheduledBillReminderCount() async -> Int {
        await enqueueMutation { [self] in
            await center.pendingRequests()
                .filter { $0.identifier.hasPrefix(Self.identifierPrefix) }
                .count
        }.value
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

        if snapshot.amountPending {
            plans.append(contentsOf: fillAmountPlans(
                for: snapshot,
                currentDate: currentDate,
                privacy: prefs.privacyMode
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

    private func fillAmountPlans(
        for snapshot: BillReminderSnapshot,
        currentDate: Date,
        privacy: NotificationPrivacyMode
    ) -> [ReminderPlan] {
        guard snapshot.amountPending, let statementDay = snapshot.statementDay else { return [] }
        let statementDate = BillRules.statementDate(
            forDueDate: snapshot.dueDate,
            statementDay: statementDay,
            calendar: calendar
        )
        var plans: [ReminderPlan] = []
        for chase in Self.fillChaseOffsets {
            guard let day = calendar.date(byAdding: .day, value: chase, to: statementDate),
                  let fireDate = calendar.date(
                    bySettingHour: snapshot.reminderHour,
                    minute: snapshot.reminderMinute,
                    second: 0,
                    of: day
                  ),
                  fireDate > currentDate else { continue }
            let content = NotificationContentFormatter.content(
                billName: snapshot.cardName,
                remainingAmount: snapshot.remainingAmount,
                amountPending: true,
                occasion: .fillAmount(chase: chase),
                privacy: privacy
            )
            plans.append(ReminderPlan(
                billID: snapshot.billID,
                kind: .fillAmount,
                identifier: Self.identifier(for: snapshot.billID, suffix: "fill.\(chase)"),
                fireDate: fireDate,
                title: content.title,
                body: content.body
            ))
        }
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
            return spacedOverdue(
                snapshot: snapshot,
                dueDayStart: dueDayStart,
                currentDate: currentDate,
                dayStride: 1,
                hour: snapshot.reminderHour,
                minute: snapshot.reminderMinute,
                token: OverdueReminderFrequency.dailyOnce.identifierToken,
                privacy: preferences.privacyMode
            )
        case .everyOtherDay:
            return spacedOverdue(
                snapshot: snapshot,
                dueDayStart: dueDayStart,
                currentDate: currentDate,
                dayStride: 2,
                hour: snapshot.reminderHour,
                minute: snapshot.reminderMinute,
                token: OverdueReminderFrequency.everyOtherDay.identifierToken,
                privacy: preferences.privacyMode
            )
        case .threeTimesDaily:
            return threeTimesOverdue(
                snapshot: snapshot,
                dueDayStart: dueDayStart,
                currentDate: currentDate,
                privacy: preferences.privacyMode
            )
        }
    }

    /// 每天一次 / 每两天一次：先定第一个可安排日，再按步长排满 7 次。
    private func spacedOverdue(
        snapshot: BillReminderSnapshot,
        dueDayStart: Date,
        currentDate: Date,
        dayStride: Int,
        hour: Int,
        minute: Int,
        token: String,
        privacy: NotificationPrivacyMode
    ) -> [ReminderPlan] {
        guard let firstOverdueDay = calendar.date(byAdding: .day, value: 1, to: dueDayStart) else {
            return []
        }
        let todayStart = calendar.startOfDay(for: currentDate)
        let candidateDay = max(firstOverdueDay, todayStart)
        guard let candidateFire = calendar.date(
            bySettingHour: hour,
            minute: minute,
            second: 0,
            of: candidateDay
        ) else { return [] }

        let firstDay: Date
        if candidateFire > currentDate {
            firstDay = candidateDay
        } else if let tomorrow = calendar.date(byAdding: .day, value: 1, to: candidateDay) {
            firstDay = tomorrow
        } else {
            return []
        }

        var plans: [ReminderPlan] = []
        for slot in 1...Self.overdueHorizonDays {
            let dayOffset = (slot - 1) * dayStride
            guard let day = calendar.date(byAdding: .day, value: dayOffset, to: firstDay),
                  let fireDate = calendar.date(
                    bySettingHour: hour,
                    minute: minute,
                    second: 0,
                    of: day
                  ),
                  fireDate > currentDate else { continue }
            let overdueDays = calendar.dateComponents([.day], from: dueDayStart, to: day).day ?? slot
            let content = NotificationContentFormatter.content(
                billName: snapshot.cardName,
                remainingAmount: snapshot.remainingAmount,
                amountPending: snapshot.amountPending,
                occasion: .overdue(days: overdueDays),
                privacy: privacy
            )
            plans.append(ReminderPlan(
                billID: snapshot.billID,
                kind: .overdue,
                identifier: Self.identifier(for: snapshot.billID, suffix: "\(token).\(slot)"),
                fireDate: fireDate,
                title: content.title,
                body: content.body
            ))
        }
        return plans
    }

    /// 每天三次：严格 7 个自然日窗口；已过时刻跳过，不往后多排第 8 天凑数。
    private func threeTimesOverdue(
        snapshot: BillReminderSnapshot,
        dueDayStart: Date,
        currentDate: Date,
        privacy: NotificationPrivacyMode
    ) -> [ReminderPlan] {
        guard let firstOverdueDay = calendar.date(byAdding: .day, value: 1, to: dueDayStart) else {
            return []
        }
        let todayStart = calendar.startOfDay(for: currentDate)
        let candidateDay = max(firstOverdueDay, todayStart)
        let windowStart: Date
        if hasFutureSlot(on: candidateDay, hours: Self.threeTimesHours, currentDate: currentDate) {
            windowStart = candidateDay
        } else if let next = calendar.date(byAdding: .day, value: 1, to: candidateDay) {
            windowStart = next
        } else {
            return []
        }

        var plans: [ReminderPlan] = []
        let token = OverdueReminderFrequency.threeTimesDaily.identifierToken
        for dayOffset in 0..<Self.overdueHorizonDays {
            guard let day = calendar.date(byAdding: .day, value: dayOffset, to: windowStart) else {
                break
            }
            let overdueDays = calendar.dateComponents([.day], from: dueDayStart, to: day).day
                ?? (dayOffset + 1)
            for hour in Self.threeTimesHours {
                guard let fireDate = calendar.date(
                    bySettingHour: hour,
                    minute: 0,
                    second: 0,
                    of: day
                ), fireDate > currentDate else { continue }
                let content = NotificationContentFormatter.content(
                    billName: snapshot.cardName,
                    remainingAmount: snapshot.remainingAmount,
                    amountPending: snapshot.amountPending,
                    occasion: .overdue(days: overdueDays),
                    privacy: privacy
                )
                plans.append(ReminderPlan(
                    billID: snapshot.billID,
                    kind: .overdue,
                    identifier: Self.identifier(
                        for: snapshot.billID,
                        suffix: "\(token).\(dayOffset + 1).\(hour)"
                    ),
                    fireDate: fireDate,
                    title: content.title,
                    body: content.body
                ))
            }
        }
        return plans
    }

    private func hasFutureSlot(on day: Date, hours: [Int], currentDate: Date) -> Bool {
        hours.contains { hour in
            guard let fire = calendar.date(
                bySettingHour: hour,
                minute: 0,
                second: 0,
                of: day
            ) else { return false }
            return fire > currentDate
        }
    }

    /// - Parameters:
    ///   - snapshots: 仍需安排提醒的账期（参与 60 条分配与差量 upsert）
    ///   - cleanupOnlyBillIDs: 已还清/已跳过等只需清理通知的账期；不参与分配。
    ///     若某 id 同时出现在 snapshots 中，以 snapshots 为准，不清理。
    func reconcile(
        _ snapshots: [BillReminderSnapshot],
        cleanupOnlyBillIDs: Set<UUID> = []
    ) async -> NotificationReconcileReport {
        await enqueueMutation { [self] in
            await performReconcile(snapshots, cleanupOnlyBillIDs: cleanupOnlyBillIDs)
        }.value
    }

    private func performReconcile(
        _ snapshots: [BillReminderSnapshot],
        cleanupOnlyBillIDs: Set<UUID>
    ) async -> NotificationReconcileReport {
        let snapshotBillIDs = Set(snapshots.map(\.billID))
        // snapshots 优先：同一 billID 不得在本轮被 cleanup 删掉新安排
        let effectiveCleanup = cleanupOnlyBillIDs.subtracting(snapshotBillIDs)

        let preferences = preferencesProvider()
        let allPlans = snapshots.flatMap { plans(for: $0, preferences: preferences) }
        let dueDates = snapshots.map(\.dueDate)
        // ponytail: 角标只在通知送达或打开 App 时更新；60 条配额外的提醒、以及按天/周计划尚未生成的
        // 后续账期，要等下一次送达/打开 App 才计入。月度计划基本不受影响。
        let selectedPlans = NotificationPlanAllocator.select(plans: allPlans).map { plan in
            var plan = plan
            plan.badge = BadgeCounter.count(at: plan.fireDate, dueDates: dueDates, calendar: calendar)
            return plan
        }
        var report = NotificationReconcileReport(targetCount: selectedPlans.count)

        let pending = await center.pendingRequests()
        report.failures.append(contentsOf: await sanitizeSnoozeRequests(
            pending,
            privacy: preferences.privacyMode
        ))
        let existing = pending.filter { $0.identifier.hasPrefix(Self.identifierPrefix) }
        let existingByID = Dictionary(uniqueKeysWithValues: existing.map { ($0.identifier, $0) })
        let targetByID = Dictionary(uniqueKeysWithValues: selectedPlans.map { ($0.identifier, $0) })
        let targetIDs = Set(targetByID.keys)

        var toUpsert: [ReminderPlan] = []
        for plan in selectedPlans {
            if let existingRequest = existingByID[plan.identifier],
               signature(of: existingRequest) == signature(of: plan) {
                report.unchangedCount += 1
            } else {
                toUpsert.append(plan)
            }
        }

        // 按账单分组处理；失败账单完整回滚到修改前 pending
        let upsertByBill = Dictionary(grouping: toUpsert, by: \.billID)
        let billOrder = upsertByBill.keys.sorted { $0.uuidString < $1.uuidString }
        var failedBillIDs = Set<UUID>()
        var committedUpsertIDs = Set<String>()

        for billID in billOrder {
            let plansForBill = upsertByBill[billID] ?? []
            let originalPending = existing.filter { Self.billID(fromIdentifier: $0.identifier) == billID }
            let originalIDs = Set(originalPending.map(\.identifier))
            var newlyIntroducedIDs: [String] = []
            var billAdded = 0
            var billUpdated = 0
            var failedIdentifier: String?
            var failedMessage: String?

            for plan in plansForBill {
                let isUpdate = originalIDs.contains(plan.identifier) || existingByID[plan.identifier] != nil
                do {
                    try await center.add(request(for: plan))
                    if isUpdate {
                        billUpdated += 1
                    } else {
                        billAdded += 1
                        newlyIntroducedIDs.append(plan.identifier)
                    }
                    committedUpsertIDs.insert(plan.identifier)
                } catch {
                    failedIdentifier = plan.identifier
                    failedMessage = error.localizedDescription
                    break
                }
            }

            if let failedIdentifier {
                failedBillIDs.insert(billID)
                report.failures.append(NotificationReconcileFailure(
                    billID: billID,
                    identifier: failedIdentifier,
                    stage: .add,
                    message: failedMessage ?? "add failed"
                ))
                // 去掉本轮新引入、原 pending 没有的 identifier
                if !newlyIntroducedIDs.isEmpty {
                    center.removePending(ids: newlyIntroducedIDs)
                }
                committedUpsertIDs.subtract(plansForBill.map(\.identifier))
                // 恢复该账单全部原始 pending（含被同 id 覆盖的内容）
                for original in originalPending {
                    do {
                        try await center.add(original)
                    } catch {
                        report.failures.append(NotificationReconcileFailure(
                            billID: billID,
                            identifier: original.identifier,
                            stage: .rollback,
                            message: error.localizedDescription
                        ))
                    }
                }
            } else {
                report.addedCount += billAdded
                report.updatedCount += billUpdated
            }
        }

        // 全部账单 add/rollback 结束后，再删成功账单的 stale pending
        let staleIDs = existing
            .map(\.identifier)
            .filter { !targetIDs.contains($0) }
            .filter { id in
                guard let billID = Self.billID(fromIdentifier: id) else { return true }
                return !failedBillIDs.contains(billID)
            }
        if !staleIDs.isEmpty {
            center.removePending(ids: staleIDs)
            report.removedCount = staleIDs.count
        }

        // delivered：成功账单清 stale + 成功 upsert 的同 id 旧内容；
        // snapshots 中 target=0 的账单也要清（如逾期关闭后仅剩历史 overdue）
        let successfulSnapshotBills = snapshotBillIDs.subtracting(failedBillIDs)
        var deliveredCleanup = Set(staleIDs)
        for billID in successfulSnapshotBills {
            for id in Self.allPossibleIdentifiers(for: billID) where !targetIDs.contains(id) {
                deliveredCleanup.insert(id)
            }
        }
        let successfulUpsertIDs = committedUpsertIDs.filter { id in
            guard let billID = Self.billID(fromIdentifier: id) else { return false }
            return !failedBillIDs.contains(billID)
        }
        deliveredCleanup.formUnion(successfulUpsertIDs)
        // 失败账单：任何 delivered 都不删
        deliveredCleanup = deliveredCleanup.filter { id in
            guard let billID = Self.billID(fromIdentifier: id) else { return true }
            return !failedBillIDs.contains(billID)
        }
        if !deliveredCleanup.isEmpty {
            center.removeDelivered(ids: Array(deliveredCleanup))
        }
        await center.setBadgeCount(BadgeCounter.count(at: now(), dueDates: dueDates, calendar: calendar))

        // 已还清 / 已跳过：清全部 pending + delivered（含仅存在于通知中心、不在 pending 的）
        // 不碰 ccm.test；不碰仍在 snapshots 中的账单
        // pending 若已在 stale 阶段删除，removedCount 不再重复累计
        for billID in effectiveCleanup {
            let ids = Self.allPossibleIdentifiers(for: billID)
            let notYetCountedPending = existing.filter {
                ids.contains($0.identifier) && !staleIDs.contains($0.identifier)
            }.count
            report.removedCount += notYetCountedPending
            center.removePending(ids: ids)
            center.removeDelivered(ids: ids)
        }

        return report
    }

    /// Snooze 不参与 60 条公平分配，但隐私收紧时必须重写旧正文，不能遗留完整金额/名称。
    private func sanitizeSnoozeRequests(
        _ pending: [UNNotificationRequest],
        privacy: NotificationPrivacyMode
    ) async -> [NotificationReconcileFailure] {
        guard privacy != .full else { return [] }
        var failures: [NotificationReconcileFailure] = []
        for request in pending where request.identifier.hasPrefix(Self.snoozeIdentifierPrefix) {
            let text = NotificationContentFormatter.snooze(
                sourceTitle: request.content.title,
                sourceBody: request.content.body,
                privacy: privacy
            )
            guard request.content.title != text.title || request.content.body != text.body else {
                continue
            }
            let content = UNMutableNotificationContent()
            content.title = text.title
            content.body = text.body
            content.sound = request.content.sound
            content.badge = request.content.badge
            content.categoryIdentifier = Self.notificationCategoryIdentifier
            content.userInfo = request.content.userInfo
            center.removePending(ids: [request.identifier])
            do {
                try await center.add(UNNotificationRequest(
                    identifier: request.identifier,
                    content: content,
                    trigger: request.trigger
                ))
            } catch {
                let rawBillID = request.content.userInfo[Self.billIDUserInfoKey] as? String
                failures.append(NotificationReconcileFailure(
                    billID: rawBillID.flatMap(UUID.init(uuidString:)),
                    identifier: request.identifier,
                    stage: .add,
                    message: error.localizedDescription
                ))
            }
        }
        return failures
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
        center.removeAllPending()
        center.removeAllDelivered()
        return enqueueMutation { [center] in
            center.removeAllPending()
            center.removeAllDelivered()
            await center.setBadgeCount(0)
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
        content.badge = plan.badge.map { NSNumber(value: $0) }
        content.categoryIdentifier = Self.notificationCategoryIdentifier
        content.userInfo = Self.userInfo(for: plan.billID)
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
            timeZoneIdentifier: calendar.timeZone.identifier,
            categoryIdentifier: Self.notificationCategoryIdentifier,
            billID: plan.billID.uuidString,
            route: Self.routeURL(for: plan.billID).absoluteString,
            badge: plan.badge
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
            timeZoneIdentifier: tz,
            categoryIdentifier: request.content.categoryIdentifier,
            billID: request.content.userInfo[Self.billIDUserInfoKey] as? String ?? "",
            route: request.content.userInfo[Self.routeUserInfoKey] as? String ?? "",
            badge: request.content.badge?.intValue
        )
    }

    private static func userInfo(for billID: UUID) -> [AnyHashable: Any] {
        [
            billIDUserInfoKey: billID.uuidString,
            routeUserInfoKey: routeURL(for: billID).absoluteString
        ]
    }

    private static func routeURL(for billID: UUID) -> URL {
        URL(string: "ccm://bill/\(billID.uuidString)")!
    }

    private func handle(_ response: UNNotificationResponse) async {
        guard let rawBillID = response.notification.request.content.userInfo[Self.billIDUserInfoKey] as? String,
              let billID = UUID(uuidString: rawBillID) else { return }
        if let route = Self.route(forNotificationAction: response.actionIdentifier, billID: billID) {
            // “确认已还清”也只生成路由；真正写账仍需用户在 App 内点保存。
            navigation?.handle(route)
        } else if response.actionIdentifier == Self.snoozeActionIdentifier {
            let scheduled = await scheduleSnooze(
                for: billID,
                from: response.notification.request.content
            )
            navigation?.showMessage(scheduled ? "已延后 1 小时提醒。" : "延后提醒失败，请稍后重试。")
        }
    }

    static func route(forNotificationAction actionIdentifier: String, billID: UUID) -> AppRoute? {
        switch actionIdentifier {
        case UNNotificationDefaultActionIdentifier, openBillActionIdentifier:
            .bill(billID, .view)
        case confirmPaidActionIdentifier:
            .bill(billID, .confirmPaid)
        default:
            nil
        }
    }

    func scheduleSnooze(for billID: UUID, from source: UNNotificationContent) async -> Bool {
        let text = NotificationContentFormatter.snooze(
            sourceTitle: source.title,
            sourceBody: source.body,
            privacy: preferencesProvider().privacyMode
        )
        let content = UNMutableNotificationContent()
        content.title = text.title
        content.body = text.body
        content.sound = source.sound
        content.badge = source.badge
        content.categoryIdentifier = Self.notificationCategoryIdentifier
        content.userInfo = Self.userInfo(for: billID)
        let request = UNNotificationRequest(
            identifier: Self.snoozeIdentifier(for: billID),
            content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 3_600, repeats: false)
        )
        return await enqueueMutation { [center] in
            do {
                try await center.add(request)
                return true
            } catch {
                return false
            }
        }.value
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

    static func snoozeIdentifier(for billID: UUID) -> String {
        "\(snoozeIdentifierPrefix)\(billID.uuidString)"
    }

    /// 所有历史/当前模式可能用到的标识（cancel 与 delivered 清理用）。
    static func allPossibleIdentifiers(for billID: UUID) -> [String] {
        var list = [snoozeIdentifier(for: billID)]
        list += (0...maxLeadDays).map { identifier(for: billID, suffix: "day.\($0)") }
        for chase in fillChaseOffsets {
            list.append(identifier(for: billID, suffix: "fill.\(chase)"))
        }
        for day in 1...overdueHorizonDays {
            for hour in threeTimesHours {
                list.append(identifier(for: billID, suffix: "od.\(day).\(hour)"))
            }
        }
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
    private let failsToAdd: Bool

    init(status: UNAuthorizationStatus, failsToAdd: Bool = false) {
        self.status = status
        self.failsToAdd = failsToAdd
    }

    func authorizationStatus() async -> UNAuthorizationStatus { status }
    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool {
        status == .authorized || status == .provisional || status == .ephemeral
    }
    func badgeSetting() async -> UNNotificationSetting { .enabled }
    func add(_ request: UNNotificationRequest) async throws {
        if failsToAdd {
            throw NSError(domain: "UITestNotificationCenterClient", code: 1)
        }
    }
    func pendingRequests() async -> [UNNotificationRequest] { [] }
    func removePending(ids: [String]) {}
    func removeDelivered(ids: [String]) {}
    func removeAllPending() {}
    func removeAllDelivered() {}
}
#endif
