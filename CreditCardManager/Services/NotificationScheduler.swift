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
    /// 提醒会不会出现在屏幕上；只用来在「通知」页提示用户去系统设置打开。
    func alertSetting() async -> UNNotificationSetting
    func deliveredIdentifiers() async -> [String]
}

extension NotificationCenterClient {
    func setBadgeCount(_ count: Int) async {}
    func badgeSetting() async -> UNNotificationSetting { .notSupported }
    func alertSetting() async -> UNNotificationSetting { .notSupported }
    func deliveredIdentifiers() async -> [String] { [] }
}

struct BillReminderSnapshot: Sendable {
    let billID: UUID
    /// 周期计划身份只用于决定远期账期是否预排逾期催还；不会进入通知内容或路由。
    let planID: UUID?
    /// 未被用户编辑、跳过或还款过的计划账期；是否属于未来由调度器的时钟判断。
    let isCleanPlanOccurrence: Bool
    let cardName: String
    let dueDate: Date
    let remainingAmount: Decimal
    let amountPending: Bool
    let reminderOffsets: [Int]
    let reminderHour: Int
    let reminderMinute: Int
    /// 1...31 时为信用卡出账日；缺省则不安排催填。
    let statementDay: Int?
    /// 到期事项（无金额）：未标记「已办」前照常提醒，文案不提金额。
    var isReminderItem: Bool = false
    /// 宽限天数 > 0 时，在宽限期最后一天额外提醒一次。
    var graceDays: Int = 0
    /// 「账单日后第 N 天还款」的计划：出账日 = 还款日往前 N 天（N 可能超过一个月，不能按「还款日所在月」倒推）。
    var dueDaysAfterStatement: Int? = nil

    init(
        billID: UUID,
        planID: UUID? = nil,
        isCleanPlanOccurrence: Bool = false,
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
        self.planID = planID
        self.isCleanPlanOccurrence = isCleanPlanOccurrence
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
        planID = bill.plan?.id
        isCleanPlanOccurrence = planID != nil
            && !bill.isEdited
            && !bill.isSkipped
            && bill.paidAmount == 0
            && bill.payments.isEmpty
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
        isReminderItem = bill.isReminderItem
        graceDays = 0 // 1.0.12 起不再提供宽限期提醒；已存的值保留在数据里但不再生效。
        dueDaysAfterStatement = bill.plan?.statementOffset?.days
    }
}

enum NotificationReconcileFailureStage: String, Sendable, Equatable {
    case authorization
    case planning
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
    /// 本轮根据账单和当前偏好生成的全部候选提醒数，可能超过系统保留上限。
    var candidateCount = 0
    var targetCount = 0
    /// 近期待发中未入选的请求数，包含少排的重复提醒。
    var nearTermDroppedCount = 0
    /// 近期待发候选中，一条近期提醒也未入选的账期。
    var nearTermUncoveredBillIDs = Set<UUID>()
    var addedCount = 0
    var updatedCount = 0
    var unchangedCount = 0
    var removedCount = 0
    var failures: [NotificationReconcileFailure] = []

    var isSuccessful: Bool { failures.isEmpty }
    /// 只是通知没开（未询问或被拒）：首页、通知页已有专门提示，不再弹「没排上，请刷新」。
    var failedOnlyForAuthorization: Bool {
        !failures.isEmpty && failures.allSatisfy { $0.stage == .authorization }
    }
    static let nearTermDays = 7
    var droppedCount: Int { max(0, candidateCount - targetCount) }
    var nearTermUncoveredBillCount: Int { nearTermUncoveredBillIDs.count }
    /// 少排重复提醒只在设置页说明；近期账期完全没有提醒时需要警告。
    var isAtCapacity: Bool { !nearTermUncoveredBillIDs.isEmpty }
    var capacityDescription: String {
        "受系统 60 条上限限制，近 \(Self.nearTermDays) 天内有 \(nearTermUncoveredBillCount) 笔账单暂未安排提醒。建议在「我的」→「通知」中降低逾期提醒频率。"
    }
    /// 已成功调用通知中心但仍有候选未进入待发队列，需向用户说明而非按完整成功处理。
    var requiresAttention: Bool { !isSuccessful || isAtCapacity }
}

/// 「通知」页「待发送的提醒」的一行：哪笔账单、什么时候、哪种提醒。
struct UpcomingBillReminder: Sendable, Equatable {
    enum Kind: Sendable, Equatable {
        case preDue
        case dueToday
        case fillAmount
        case overdue
        case snoozed

        /// 由通知标识判断类型；不是账单提醒（测试、撤销确认等）返回 nil。
        @MainActor
        init?(identifier: String) {
            if identifier.hasPrefix(NotificationScheduler.snoozeIdentifierPrefix) {
                self = .snoozed
                return
            }
            guard identifier.hasPrefix(NotificationScheduler.identifierPrefix) else { return nil }
            let suffix = identifier
                .dropFirst(NotificationScheduler.identifierPrefix.count)
                .split(separator: ".", maxSplits: 1)
                .dropFirst()
                .first ?? ""
            if suffix == "day.0" {
                self = .dueToday
            } else if suffix.hasPrefix("day.") {
                self = .preDue
            } else if suffix.hasPrefix("fill.") {
                self = .fillAmount
            } else if suffix.hasPrefix("od") || suffix == "grace" {
                self = .overdue
            } else {
                return nil
            }
        }

        var title: String {
            switch self {
            case .preDue: "提前提醒"
            case .dueToday: "到期提醒"
            case .fillAmount: "填写金额提醒"
            case .overdue: "逾期提醒"
            case .snoozed: "稍后提醒"
            }
        }
    }

    let billID: UUID
    let fireDate: Date
    let kind: Kind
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
    /// 计入签名：老版本排好的提醒在升级后会被改成新的展示方式（时效性 / 分组）。
    let presentation: NotificationScheduler.Presentation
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

    /// 横幅样式选了「无」时提醒同样不会弹出，一并算作关闭。
    func alertSetting() async -> UNNotificationSetting {
        let settings = await center.notificationSettings()
        return settings.alertStyle == .none ? .disabled : settings.alertSetting
    }

    func deliveredIdentifiers() async -> [String] {
        await center.deliveredNotifications().map(\.request.identifier)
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
    /// 1.0.10 及以前已安排的通知仍带此按钮：只打开预填还款页。
    static let confirmPaidActionIdentifier = "ccm.confirmPaid"
    static let fillCategoryIdentifier = "ccm.bill.fill"
    static let reminderItemCategoryIdentifier = "ccm.item.actions"
    static let undoCategoryIdentifier = "ccm.undo"
    static let markPaidActionIdentifier = "ccm.markPaid"
    static let fillAmountActionIdentifier = "ccm.fillAmount"
    static let markDoneActionIdentifier = "ccm.markDone"
    static let undoActionIdentifier = "ccm.undoQuickAction"
    static let undoTokenUserInfoKey = "ccm.undoToken"
    static let confirmationIdentifierPrefix = "ccm.done."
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
    private let capacityWarningPolicy: (Set<UUID>) -> Bool
    private var operationTail: Task<Void, Never>?
    /// 收紧通知隐私后，通知中心里旧的已送达提醒可能仍显示金额/名称，下次对账一并清掉。
    private var purgeDeliveredOnNextReconcile = false

    func requestDeliveredPurgeForPrivacyChange() {
        purgeDeliveredOnNextReconcile = true
    }
    private weak var navigation: AppNavigationModel?
    /// 通知按钮直接完成的操作；由组装根注入，能拿到数据库。返回给用户看的结果文案与撤销凭据。
    enum QuickAction: Equatable {
        case markPaid(billID: UUID)
        case markDone(billID: UUID)
        case fillAmount(billID: UUID, text: String)
        case undo(token: String)
    }
    struct QuickActionResult {
        let title: String
        let body: String
        let undoToken: String?
        let billID: UUID?
    }
    private var quickActionPerformer: ((QuickAction) async -> QuickActionResult)?

    func setQuickActionPerformer(_ performer: @escaping (QuickAction) async -> QuickActionResult) {
        quickActionPerformer = performer
    }

    init(
        center: any NotificationCenterClient = SystemNotificationCenterClient(),
        calendar: Calendar = .current,
        now: @escaping () -> Date = Date.init,
        preferencesProvider: @escaping () -> NotificationPreferences = { NotificationPreferences.load() },
        capacityWarningPolicy: @escaping (Set<UUID>) -> Bool = { !$0.isEmpty }
    ) {
        self.center = center
        self.calendar = calendar
        self.now = now
        self.preferencesProvider = preferencesProvider
        self.capacityWarningPolicy = capacityWarningPolicy
        Self.presentationDelegate.responseHandler = { [weak self] response in
            await self?.handle(response)
        }
    }

    func shouldPresentCapacityWarning(for report: NotificationReconcileReport) -> Bool {
        guard report.isSuccessful else { return false }
        return capacityWarningPolicy(report.nearTermUncoveredBillIDs)
    }

    static func installForegroundPresentation() {
        let center = UNUserNotificationCenter.current()
        center.delegate = presentationDelegate
        // 「已还清 / 填写金额 / 已办」在后台直接完成，需手机已解锁（authenticationRequired），
        // 完成后再推一条可撤销的确认通知；「打开账单」才进入 App（仍受应用锁保护）。
        let open = UNNotificationAction(identifier: openBillActionIdentifier, title: "打开账单", options: [.foreground])
        let snooze = UNNotificationAction(identifier: snoozeActionIdentifier, title: "1小时后提醒", options: [])
        center.setNotificationCategories([
            UNNotificationCategory(
                identifier: notificationCategoryIdentifier,
                actions: [
                    UNNotificationAction(identifier: markPaidActionIdentifier, title: "已还清", options: [.authenticationRequired]),
                    snooze,
                    open
                ],
                intentIdentifiers: [],
                options: []
            ),
            UNNotificationCategory(
                identifier: fillCategoryIdentifier,
                actions: [
                    UNTextInputNotificationAction(
                        identifier: fillAmountActionIdentifier,
                        title: "填写金额",
                        options: [.authenticationRequired],
                        textInputButtonTitle: "保存",
                        textInputPlaceholder: "本期应还金额"
                    ),
                    snooze,
                    open
                ],
                intentIdentifiers: [],
                options: []
            ),
            UNNotificationCategory(
                identifier: reminderItemCategoryIdentifier,
                actions: [
                    UNNotificationAction(identifier: markDoneActionIdentifier, title: "已办", options: [.authenticationRequired]),
                    snooze,
                    open
                ],
                intentIdentifiers: [],
                options: []
            ),
            UNNotificationCategory(
                identifier: undoCategoryIdentifier,
                actions: [
                    UNNotificationAction(identifier: undoActionIdentifier, title: "撤销", options: [.authenticationRequired, .destructive]),
                    open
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
            return try await requestAuthorizationShowingSystemPrompt()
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

    func alertSetting() async -> UNNotificationSetting {
        await center.alertSetting()
    }

    /// 1.0.6 及以前只申请了提醒和声音。已授权时再次请求不会弹窗，只把角标选项补进授权；
    /// 用户在系统设置里手动关掉的角标不会被改回。
    /// 正在等系统通知权限弹窗。弹窗会让场景短暂 inactive，AppRootView 据此不把应用锁上，
    /// 否则开着应用锁时点「开启通知」，点完「允许」就被锁回刷脸界面、页面也丢了。
    private(set) var isRequestingAuthorization = false

    private func requestAuthorizationShowingSystemPrompt() async throws -> Bool {
        isRequestingAuthorization = true
        defer { isRequestingAuthorization = false }
        return try await center.requestAuthorization(options: [.alert, .sound, .badge])
    }

    func refreshBadgeAuthorizationIfNeeded() async {
        switch await center.authorizationStatus() {
        case .authorized, .provisional, .ephemeral:
            guard await center.badgeSetting() != .enabled else { return }
            _ = try? await requestAuthorizationShowingSystemPrompt()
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

    /// 只读：系统里最近要发的账单提醒（含延后 1 小时），按发送时间升序；串行在对账/取消之后，不增删任何请求。
    func upcomingBillReminders(limit: Int) async -> [UpcomingBillReminder] {
        await enqueueMutation { [self] in
            let reminders = await center.pendingRequests().compactMap { request -> UpcomingBillReminder? in
                guard let kind = UpcomingBillReminder.Kind(identifier: request.identifier),
                      let fireDate = fireDate(of: request.trigger) else { return nil }
                let rawBillID = request.content.userInfo[Self.billIDUserInfoKey] as? String
                guard let billID = rawBillID.flatMap(UUID.init(uuidString:))
                        ?? Self.billID(fromIdentifier: request.identifier) else { return nil }
                return UpcomingBillReminder(billID: billID, fireDate: fireDate, kind: kind)
            }
            return Array(reminders.sorted { $0.fireDate < $1.fireDate }.prefix(max(0, limit)))
        }.value
    }

    /// 本 App 的日历触发器（含 1.0.12 起的延后提醒）都带完整年月日时分，直接换算，不受「现在」影响。
    /// 1.0.11 留下的时间间隔延后提醒：系统只会按「现在 + 间隔」报时间，不准，不列出（最多一小时就发完）。
    private func fireDate(of trigger: UNNotificationTrigger?) -> Date? {
        guard let trigger = trigger as? UNCalendarNotificationTrigger else { return nil }
        return trigger.dateComponents.year == nil
            ? trigger.nextTriggerDate()
            : calendar.date(from: trigger.dateComponents)
    }

    func plans(
        for snapshot: BillReminderSnapshot,
        preferences: NotificationPreferences? = nil,
        includeOverdue: Bool = true
    ) -> [ReminderPlan] {
        let prefs = preferences ?? preferencesProvider()
        guard snapshot.isReminderItem || snapshot.amountPending || snapshot.remainingAmount > 0 else { return [] }

        guard let dueAtTime = calendar.date(
            bySettingHour: snapshot.reminderHour,
            minute: snapshot.reminderMinute,
            second: 0,
            of: snapshot.dueDate
        ) else { return [] }
        let dueDayStart = calendar.startOfDay(for: snapshot.dueDate)
        let dueMonth = calendar.component(.month, from: snapshot.dueDate)
        let dueDayNum = calendar.component(.day, from: snapshot.dueDate)
        let currentDate = now()

        var plans: [ReminderPlan] = []

        // 无论用户选提前几天，应还日当天都固定提醒一次。
        for offset in Set(snapshot.reminderOffsets + [0]).sorted(by: >) {
            guard let fireDate = calendar.date(byAdding: .day, value: -offset, to: dueAtTime),
                  fireDate > currentDate else { continue }
            let content = NotificationContentFormatter.content(
                billName: snapshot.cardName,
                remainingAmount: snapshot.remainingAmount,
                amountPending: snapshot.amountPending,
                occasion: .preDue(month: dueMonth, day: dueDayNum, daysUntil: offset),
                privacy: prefs.privacyMode,
                isReminderItem: snapshot.isReminderItem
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

        if snapshot.graceDays > 0, !snapshot.isReminderItem, includeOverdue, prefs.overdueFrequency != .off,
           let graceDay = calendar.date(byAdding: .day, value: snapshot.graceDays, to: dueAtTime),
           graceDay > currentDate {
            let content = NotificationContentFormatter.content(
                billName: snapshot.cardName,
                remainingAmount: snapshot.remainingAmount,
                amountPending: snapshot.amountPending,
                occasion: .graceLastDay,
                privacy: prefs.privacyMode
            )
            plans.append(ReminderPlan(
                billID: snapshot.billID,
                kind: .overdue,
                identifier: Self.identifier(for: snapshot.billID, suffix: "grace"),
                fireDate: graceDay,
                title: content.title,
                body: content.body
            ))
        }

        if snapshot.amountPending, !snapshot.isReminderItem {
            plans.append(contentsOf: fillAmountPlans(
                for: snapshot,
                currentDate: currentDate,
                privacy: prefs.privacyMode
            ))
        }

        if includeOverdue {
            plans.append(contentsOf: overduePlans(
                for: snapshot,
                dueDayStart: dueDayStart,
                currentDate: currentDate,
                preferences: prefs
            ))
        }
        return plans.map { plan in
            var plan = plan
            plan.isReminderItem = snapshot.isReminderItem
            plan.isAmountPending = snapshot.amountPending
            return plan
        }
    }

    static func categoryIdentifier(for plan: ReminderPlan) -> String {
        if plan.isReminderItem { return reminderItemCategoryIdentifier }
        return plan.kind == .fillAmount || plan.isAmountPending
            ? fillCategoryIdentifier : notificationCategoryIdentifier
    }

    /// 纯净远期账期先保留最早的到期前/出账催填/逾期第一次各一条；到成为最近一期后再恢复完整规则。
    /// 用户长期不打开 App、后台刷新也没跑时，远期账期到期后仍至少有一次逾期提醒。
    private func minimalFuturePlans(
        for snapshot: BillReminderSnapshot,
        preferences: NotificationPreferences
    ) -> [ReminderPlan] {
        let plans = plans(for: snapshot, preferences: preferences, includeOverdue: true)
        let firstPreDue = plans
            .filter { $0.kind == .preDue }
            .min { ($0.fireDate, $0.identifier) < ($1.fireDate, $1.identifier) }
        let firstFill = plans
            .filter { $0.kind == .fillAmount }
            .min { ($0.fireDate, $0.identifier) < ($1.fireDate, $1.identifier) }
        let firstOverdue = plans
            .filter { $0.kind == .overdue }
            .min { ($0.fireDate, $0.identifier) < ($1.fireDate, $1.identifier) }
        return [firstPreDue, firstFill, firstOverdue].compactMap { $0 }
    }

    private func fillAmountPlans(
        for snapshot: BillReminderSnapshot,
        currentDate: Date,
        privacy: NotificationPrivacyMode
    ) -> [ReminderPlan] {
        guard snapshot.amountPending, let statementDay = snapshot.statementDay else { return [] }
        let offsetStatement = snapshot.dueDaysAfterStatement.flatMap {
            calendar.date(byAdding: .day, value: -$0, to: calendar.startOfDay(for: snapshot.dueDate))
        }
        guard let statementDate = offsetStatement ?? BillRules.statementDate(
            forDueDate: snapshot.dueDate,
            statementDay: statementDay,
            calendar: calendar
        ) else { return [] }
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
                privacy: privacy,
                isReminderItem: snapshot.isReminderItem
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
                    privacy: privacy,
                    isReminderItem: snapshot.isReminderItem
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
        // 权限关闭时不改动仍需提醒的账单，保留用户重新开启通知后的可恢复请求；
        // 但已还清/跳过的旧提醒和收紧隐私后的稍后提醒必须立即清掉。
        let authorization = await center.authorizationStatus()
        if authorization == .denied || authorization == .notDetermined {
            let pending = await center.pendingRequests()
            let cleanupIDs = effectiveCleanup.flatMap(Self.allPossibleIdentifiers(for:))
            let privacySnoozeIDs = preferences.privacyMode == .full ? [] : pending
                .filter { $0.identifier.hasPrefix(Self.snoozeIdentifierPrefix) }
                .map(\.identifier)
            let idsToRemove = Array(Set(cleanupIDs + privacySnoozeIDs))
            if !idsToRemove.isEmpty {
                center.removePending(ids: idsToRemove)
                center.removeDelivered(ids: idsToRemove)
            }
            guard !snapshots.isEmpty else {
                return NotificationReconcileReport(removedCount: idsToRemove.count)
            }
            return NotificationReconcileReport(
                removedCount: idsToRemove.count,
                failures: [
                    NotificationReconcileFailure(
                        billID: nil,
                        identifier: nil,
                        stage: .authorization,
                        message: "系统通知权限未开启，未更新提醒。"
                    )
                ]
            )
        }

        var planningFailures: [UUID: String] = [:]
        for snapshot in snapshots where snapshot.amountPending || snapshot.remainingAmount > 0 {
            guard calendar.date(
                bySettingHour: snapshot.reminderHour,
                minute: snapshot.reminderMinute,
                second: 0,
                of: snapshot.dueDate
            ) != nil else {
                planningFailures[snapshot.billID] = "无法计算提醒日期"
                continue
            }
            guard snapshot.amountPending,
                  let statementDay = snapshot.statementDay,
                  BillRules.statementDate(
                    forDueDate: snapshot.dueDate,
                    statementDay: statementDay,
                    calendar: calendar
                  ) == nil else { continue }
            planningFailures[snapshot.billID] = "无法计算催填日期"
        }
        let failedPlanningBillIDs = Set(planningFailures.keys)
        let pending = await center.pendingRequests()
        let existing = pending.filter { $0.identifier.hasPrefix(Self.identifierPrefix) }
        // 待发上限由同一 App 的全部本地通知共享；测试和稍后提醒也必须预留位置。
        let nonBillPendingCount = pending.count { !$0.identifier.hasPrefix(Self.identifierPrefix) }
        let reservedPlanCount = existing.count { request in
            guard let billID = Self.billID(fromIdentifier: request.identifier) else { return false }
            return failedPlanningBillIDs.contains(billID)
        }
        let currentDay = calendar.startOfDay(for: now())
        let cleanFutureByPlan = Dictionary(grouping: snapshots.compactMap { snapshot -> (UUID, BillReminderSnapshot)? in
            guard let planID = snapshot.planID,
                  snapshot.isCleanPlanOccurrence,
                  calendar.startOfDay(for: snapshot.dueDate) > currentDay else {
                return nil
            }
            return (planID, snapshot)
        }, by: \.0)
        let firstCleanFutureBillIDs = cleanFutureByPlan
        .values
        .compactMap { entries in
            entries.map(\.1).min {
                ($0.dueDate, $0.billID.uuidString) < ($1.dueDate, $1.billID.uuidString)
            }?.billID
        }
        let deferredOverdueBillIDs = Set(cleanFutureByPlan.values.flatMap { entries in
            entries.map(\.1).map(\.billID).filter { !firstCleanFutureBillIDs.contains($0) }
        })
        let existingIDs = Set(existing.map(\.identifier))
        let retainedFutureSnapshots = snapshots.filter { snapshot in
            guard snapshot.planID != nil,
                  calendar.startOfDay(for: snapshot.dueDate) > currentDay else {
                return false
            }
            return deferredOverdueBillIDs.contains(snapshot.billID)
                || !snapshot.isCleanPlanOccurrence
        }
        // 旧版本已为远期账期排好的请求，以及用户操作过的未来账期，均保留并按当前隐私偏好重写。
        let retainedExistingPlans = retainedFutureSnapshots
            .filter {
                !failedPlanningBillIDs.contains($0.billID)
            }
            .flatMap { snapshot in
                plans(for: snapshot, preferences: preferences, includeOverdue: true).filter {
                    existingIDs.contains($0.identifier)
                }
            }
        let retainedExistingIDs = Set(retainedExistingPlans.map(\.identifier))
        let candidatePlans = snapshots
            .filter { !failedPlanningBillIDs.contains($0.billID) }
            .flatMap { snapshot in
                // 纯净远期账期只给最早一期预排逾期催还，避免多期前瞻把 60 条配额耗在数月后的催收上。
                let includeOverdue = !snapshot.isCleanPlanOccurrence
                    || calendar.startOfDay(for: snapshot.dueDate) <= currentDay
                    || firstCleanFutureBillIDs.contains(snapshot.billID)
                let generatedPlans: [ReminderPlan]
                if deferredOverdueBillIDs.contains(snapshot.billID) {
                    generatedPlans = minimalFuturePlans(for: snapshot, preferences: preferences)
                } else {
                    generatedPlans = plans(
                        for: snapshot,
                        preferences: preferences,
                        includeOverdue: includeOverdue
                    )
                }
                return generatedPlans.filter { !retainedExistingIDs.contains($0.identifier) }
            }
        let dueDates = snapshots.map(\.dueDate)
        // ponytail: 角标只在通知送达或打开 App 时更新；60 条配额外的提醒、以及按天/周计划尚未生成的
        // 后续账期，要等下一次送达/打开 App 才计入。月度计划基本不受影响。
        let nearTermLimit = calendar.date(
            byAdding: .day, value: NotificationReconcileReport.nearTermDays, to: now()
        ) ?? now()
        let selectedFreshPlans = NotificationPlanAllocator.select(
            // 已存在的远期请求也必须和本轮候选一起按触发时间分配，
            // 否则它们会占满配额并挤掉新近到期的账单。
            plans: retainedExistingPlans + candidatePlans,
            limit: max(
                0,
                NotificationPlanAllocator.defaultLimit
                    - reservedPlanCount
                    - nonBillPendingCount
            ),
            nearTermCutoff: nearTermLimit,
            deferredBillIDs: deferredOverdueBillIDs
        )
        let selectedPlans = selectedFreshPlans.map { plan in
            var plan = plan
            plan.badge = BadgeCounter.count(at: plan.fireDate, dueDates: dueDates, calendar: calendar)
            return plan
        }
        let selectedIDs = Set(selectedPlans.map(\.identifier))
        let nearTermBillIDs = Set((retainedExistingPlans + candidatePlans)
            .filter { $0.fireDate < nearTermLimit }.map(\.billID))
        let selectedNearTermBillIDs = Set(selectedPlans
            .filter { $0.fireDate < nearTermLimit }.map(\.billID))
        var report = NotificationReconcileReport(
            candidateCount: candidatePlans.count + retainedExistingPlans.count + reservedPlanCount,
            targetCount: selectedPlans.count + reservedPlanCount,
            nearTermDroppedCount: (retainedExistingPlans + candidatePlans).count {
                !selectedIDs.contains($0.identifier) && $0.fireDate < nearTermLimit
            },
            nearTermUncoveredBillIDs: nearTermBillIDs.subtracting(selectedNearTermBillIDs)
        )
        report.failures.append(contentsOf: planningFailures.map {
            NotificationReconcileFailure(
                billID: $0.key,
                identifier: nil,
                stage: .planning,
                message: $0.value
            )
        })

        report.failures.append(contentsOf: await sanitizeSnoozeRequests(
            pending,
            privacy: preferences.privacyMode
        ))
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

        let staleBeforeUpsert = existing.filter { request in
            guard !targetIDs.contains(request.identifier) else { return false }
            guard let billID = Self.billID(fromIdentifier: request.identifier) else { return true }
            return !failedPlanningBillIDs.contains(billID)
        }
        let newlyIntroducedCount = toUpsert.count { existingByID[$0.identifier] == nil }
        // 容量按通知中心当前全部待发请求计算，包含 snooze、测试提醒等本 App 的请求。
        let slotsToRelease = max(
            0,
            pending.count + newlyIntroducedCount - NotificationPlanAllocator.defaultLimit
        )
        guard staleBeforeUpsert.count >= slotsToRelease else {
            report.failures.append(NotificationReconcileFailure(
                billID: nil,
                identifier: nil,
                stage: .add,
                message: "系统待发提醒数量已满，无法安全替换旧提醒。"
            ))
            await center.setBadgeCount(BadgeCounter.count(at: now(), dueDates: dueDates, calendar: calendar))
            return report
        }

        let capacityEvictions = Array(staleBeforeUpsert.prefix(slotsToRelease))
        if !capacityEvictions.isEmpty {
            let ids = capacityEvictions.map(\.identifier)
            center.removePending(ids: ids)
            var pendingAfterRemoval = await center.pendingRequests()
            for _ in 0..<2 where ids.contains(where: { id in
                pendingAfterRemoval.contains { $0.identifier == id }
            }) {
                try? await Task.sleep(nanoseconds: 50_000_000)
                pendingAfterRemoval = await center.pendingRequests()
            }
            let pendingIDs = Set(pendingAfterRemoval.map(\.identifier))
            let confirmedRemoved = capacityEvictions.filter { !pendingIDs.contains($0.identifier) }
            guard confirmedRemoved.count == capacityEvictions.count else {
                for original in confirmedRemoved {
                    do {
                        try await center.add(original)
                    } catch {
                        report.failures.append(NotificationReconcileFailure(
                            billID: Self.billID(fromIdentifier: original.identifier),
                            identifier: original.identifier,
                            stage: .rollback,
                            message: error.localizedDescription
                        ))
                    }
                }
                let restoredPending = await center.pendingRequests()
                let restoredIDs = Set(restoredPending.map(\.identifier))
                for original in confirmedRemoved where !restoredIDs.contains(original.identifier) {
                    report.failures.append(NotificationReconcileFailure(
                        billID: Self.billID(fromIdentifier: original.identifier),
                        identifier: original.identifier,
                        stage: .rollback,
                        message: "未能恢复被移除的旧提醒。"
                    ))
                }
                report.failures.append(NotificationReconcileFailure(
                    billID: nil,
                    identifier: nil,
                    stage: .add,
                    message: "系统未确认释放旧提醒，未更新提醒队列。"
                ))
                await center.setBadgeCount(BadgeCounter.count(at: now(), dueDates: dueDates, calendar: calendar))
                return report
            }
        }

        // 按账单分组处理；失败账单完整回滚到修改前 pending
        let upsertByBill = Dictionary(grouping: toUpsert, by: \.billID)
        let billOrder = upsertByBill.keys.sorted { $0.uuidString < $1.uuidString }
        var failedBillIDs = failedPlanningBillIDs
        var committedUpsertIDs = Set<String>()
        var hasUpsertFailure = false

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
                hasUpsertFailure = true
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
                // 恢复该账单全部原始 pending（含被同 id 覆盖的内容）。隐私已收紧时，旧请求的正文可能还带名称/金额，
                // 恢复前按当前隐私模式脱敏，不能借回滚把敏感内容放回去。
                for original in originalPending {
                    do {
                        try await center.add(Self.privacySanitized(original, privacy: preferences.privacyMode))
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

        let pendingAfterUpsert = await center.pendingRequests()
        let pendingAfterUpsertIDs = Set(pendingAfterUpsert.map(\.identifier))
        let successfulTargetIDs = targetIDs.filter { id in
            guard let billID = Self.billID(fromIdentifier: id) else { return true }
            return !failedBillIDs.contains(billID)
        }
        let unconfirmedTargetIDs = successfulTargetIDs.filter { !pendingAfterUpsertIDs.contains($0) }
        for id in unconfirmedTargetIDs {
            report.failures.append(NotificationReconcileFailure(
                billID: Self.billID(fromIdentifier: id),
                identifier: id,
                stage: .add,
                message: "系统未确认该提醒已加入待发队列。"
            ))
        }

        // 为腾出容量而删除过旧请求时，本轮必须全量回滚；系统未确认新请求入队也同样回滚，
        // 否则某账单失败会让其他账单的旧提醒被永久淘汰。
        if (hasUpsertFailure && !capacityEvictions.isEmpty) || !unconfirmedTargetIDs.isEmpty {
            let newlyIntroducedIDs = committedUpsertIDs.filter { existingByID[$0] == nil }
            if !newlyIntroducedIDs.isEmpty {
                center.removePending(ids: Array(newlyIntroducedIDs))
            }
            let overwrittenIDs = committedUpsertIDs.filter { existingByID[$0] != nil }
            let originalsToRestore = Dictionary(
                uniqueKeysWithValues: (capacityEvictions + overwrittenIDs.compactMap { existingByID[$0] })
                    .map { ($0.identifier, $0) }
            ).values
            for original in originalsToRestore {
                do {
                    // 和单账单回滚一样：隐私已收紧时，恢复的旧请求先按当前模式脱敏。
                    try await center.add(Self.privacySanitized(original, privacy: preferences.privacyMode))
                } catch {
                    report.failures.append(NotificationReconcileFailure(
                        billID: Self.billID(fromIdentifier: original.identifier),
                        identifier: original.identifier,
                        stage: .rollback,
                        message: error.localizedDescription
                    ))
                }
            }
            report.addedCount = 0
            report.updatedCount = 0
            let restoredPending = await center.pendingRequests()
            let restoredIDs = Set(restoredPending.map(\.identifier))
            let expectedOriginalIDs = Set(capacityEvictions.map(\.identifier)).union(overwrittenIDs)
            for id in expectedOriginalIDs where !restoredIDs.contains(id) {
                report.failures.append(NotificationReconcileFailure(
                    billID: Self.billID(fromIdentifier: id),
                    identifier: id,
                    stage: .rollback,
                    message: "未能恢复原有提醒。"
                ))
            }
            await center.setBadgeCount(BadgeCounter.count(at: now(), dueDates: dueDates, calendar: calendar))
            return report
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

        // delivered：仍未还清的账单，已送达但用户还没看的提醒要留在锁屏/通知中心，
        // 只清掉已切换或关闭的逾期频率留下的旧逾期提醒；收紧隐私后才整体清理旧正文。
        let successfulSnapshotBills = snapshotBillIDs.subtracting(failedBillIDs)
        let purgeAllDelivered = purgeDeliveredOnNextReconcile
        let currentOverduePrefix = preferences.overdueFrequency.identifierToken + "."
        let pendingAmountBillIDs = Set(snapshots.filter(\.amountPending).map(\.billID))
        var deliveredCleanup = Set<String>()
        for billID in successfulSnapshotBills {
            let billPrefix = Self.identifier(for: billID, suffix: "")
            let amountFilled = !pendingAmountBillIDs.contains(billID)
            for id in Self.allPossibleIdentifiers(for: billID) where !targetIDs.contains(id) {
                let suffix = id.hasPrefix(billPrefix) ? String(id.dropFirst(billPrefix.count)) : ""
                let isStaleOverdueMode = suffix.hasPrefix("od") && !suffix.hasPrefix(currentOverduePrefix)
                // 金额已经填好：留在通知中心的「请填写金额」已过时（误点也会被 BillQuickActions 拒绝）。
                let isStaleFill = amountFilled && suffix.hasPrefix("fill.")
                if purgeAllDelivered || isStaleOverdueMode || isStaleFill {
                    deliveredCleanup.insert(id)
                }
            }
        }
        if purgeAllDelivered {
            // 收紧隐私后，旧的「已还清 某某账单」结果通知也不能继续显示名称。
            deliveredCleanup.formUnion(
                await center.deliveredIdentifiers().filter { $0.hasPrefix(Self.confirmationIdentifierPrefix) }
            )
            deliveredCleanup.formUnion(staleIDs)
            deliveredCleanup.formUnion(committedUpsertIDs.filter { id in
                guard let billID = Self.billID(fromIdentifier: id) else { return false }
                return !failedBillIDs.contains(billID)
            })
        }
        // 失败账单：普通对账不删它的 delivered（留着提醒用户）；但收紧隐私时，已弹出的旧通知可能带名称/金额，
        // 一律清掉——清的只是通知中心里的展示，账单和待发提醒不受影响。
        if purgeAllDelivered {
            for billID in failedBillIDs {
                deliveredCleanup.formUnion(Self.allPossibleIdentifiers(for: billID))
            }
        } else {
            deliveredCleanup = deliveredCleanup.filter { id in
                guard let billID = Self.billID(fromIdentifier: id) else { return true }
                return !failedBillIDs.contains(billID)
            }
        }
        if !deliveredCleanup.isEmpty {
            center.removeDelivered(ids: Array(deliveredCleanup))
        }
        if purgeAllDelivered {
            // 只执行一次，避免以后每次对账都清掉用户没看的提醒（失败账单的已送达通知上面已一并清掉）。
            purgeDeliveredOnNextReconcile = false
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

    /// 按当前隐私模式改写一条已存在请求的标题/正文（其余内容原样保留）；`.full` 或无需改写时原样返回。
    private static func privacySanitized(
        _ request: UNNotificationRequest,
        privacy: NotificationPrivacyMode
    ) -> UNNotificationRequest {
        guard privacy != .full else { return request }
        let text = NotificationContentFormatter.snooze(
            sourceTitle: request.content.title,
            sourceBody: request.content.body,
            privacy: privacy
        )
        guard request.content.title != text.title || request.content.body != text.body,
              let content = request.content.mutableCopy() as? UNMutableNotificationContent else { return request }
        content.title = text.title
        content.body = text.body
        return UNNotificationRequest(identifier: request.identifier, content: content, trigger: request.trigger)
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
            Self.copyPresentation(from: request.content, to: content)
            content.categoryIdentifier = request.content.categoryIdentifier.isEmpty
                ? Self.notificationCategoryIdentifier : request.content.categoryIdentifier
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
        Self.applyPresentation(Self.presentation(for: plan), to: content)
        content.categoryIdentifier = Self.categoryIdentifier(for: plan)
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

    /// 通知的展示方式：当天到期、宽限最后一天和逾期设为「时效性」，专注/勿扰模式下也能弹出；
    /// 同一账期的提醒归成一组；系统定时摘要里逾期排最前。
    struct Presentation: Hashable, Sendable {
        let interruptionLevel: UInt
        let threadIdentifier: String
        let relevanceScore: Double
    }

    nonisolated static func presentation(for plan: ReminderPlan) -> Presentation {
        let suffix = plan.identifier.split(separator: ".").suffix(2).joined(separator: ".")
        let isDueToday = plan.kind == .preDue && suffix == "day.0"
        let isGraceLastDay = plan.identifier.hasSuffix(".grace")
        let urgent = plan.kind == .overdue || isDueToday || isGraceLastDay
        let score: Double = switch true {
        case plan.kind == .overdue: 1.0
        case urgent: 0.8
        case plan.kind == .fillAmount: 0.5
        default: 0.3
        }
        return Presentation(
            interruptionLevel: (urgent ? UNNotificationInterruptionLevel.timeSensitive : .active).rawValue,
            threadIdentifier: "ccm.bill.\(plan.billID.uuidString)",
            relevanceScore: score
        )
    }

    nonisolated static func applyPresentation(_ presentation: Presentation, to content: UNMutableNotificationContent) {
        content.interruptionLevel = UNNotificationInterruptionLevel(rawValue: presentation.interruptionLevel) ?? .active
        content.threadIdentifier = presentation.threadIdentifier
        content.relevanceScore = presentation.relevanceScore
    }

    nonisolated static func presentation(of content: UNNotificationContent) -> Presentation {
        Presentation(
            interruptionLevel: content.interruptionLevel.rawValue,
            threadIdentifier: content.threadIdentifier,
            relevanceScore: content.relevanceScore
        )
    }

    private static func copyPresentation(from source: UNNotificationContent, to content: UNMutableNotificationContent) {
        applyPresentation(presentation(of: source), to: content)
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
            categoryIdentifier: Self.categoryIdentifier(for: plan),
            billID: plan.billID.uuidString,
            route: Self.routeURL(for: plan.billID).absoluteString,
            badge: plan.badge,
            presentation: Self.presentation(for: plan)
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
            badge: request.content.badge?.intValue,
            presentation: Self.presentation(of: request.content)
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
        let userInfo = response.notification.request.content.userInfo
        if response.actionIdentifier == Self.undoActionIdentifier,
           let token = userInfo[Self.undoTokenUserInfoKey] as? String {
            await performQuickAction(.undo(token: token))
            return
        }
        guard let rawBillID = userInfo[Self.billIDUserInfoKey] as? String,
              let billID = UUID(uuidString: rawBillID) else { return }
        switch response.actionIdentifier {
        case Self.markPaidActionIdentifier:
            await performQuickAction(.markPaid(billID: billID))
            return
        case Self.markDoneActionIdentifier:
            await performQuickAction(.markDone(billID: billID))
            return
        case Self.fillAmountActionIdentifier:
            let text = (response as? UNTextInputNotificationResponse)?.userText ?? ""
            await performQuickAction(.fillAmount(billID: billID, text: text))
            return
        default:
            break
        }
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

    /// 执行后推一条结果通知（成功可撤销 / 失败说明原因），用户不用打开 App 就知道办好了没有。
    private func performQuickAction(_ action: QuickAction) async {
        guard let quickActionPerformer else { return }
        let result = await quickActionPerformer(action)
        let privacy = preferencesProvider().privacyMode
        let content = UNMutableNotificationContent()
        content.title = result.title
        content.body = privacy == .hideNameAndAmount ? "已处理，打开 App 查看" : result.body
        if let token = result.undoToken {
            content.categoryIdentifier = Self.undoCategoryIdentifier
            content.userInfo[Self.undoTokenUserInfoKey] = token
        }
        if let billID = result.billID {
            content.userInfo[Self.billIDUserInfoKey] = billID.uuidString
            content.userInfo[Self.routeUserInfoKey] = Self.routeURL(for: billID).absoluteString
        }
        let request = UNNotificationRequest(
            identifier: Self.confirmationIdentifierPrefix + UUID().uuidString,
            content: content,
            trigger: nil
        )
        _ = await enqueueMutation { [center] in
            try? await center.add(request)
        }.value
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
        Self.copyPresentation(from: source, to: content)
        // 延后后仍保留原来的按钮（已还清 / 填写金额 / 已办）。
        content.categoryIdentifier = source.categoryIdentifier.isEmpty
            ? Self.notificationCategoryIdentifier : source.categoryIdentifier
        content.userInfo = Self.userInfo(for: billID)
        // 写死完整送达时刻：时间间隔触发器读出来总是「现在 + 1 小时」，隐私重写时重新加入还会从头计时。
        var components = calendar.dateComponents(
            [.year, .month, .day, .hour, .minute, .second],
            from: now().addingTimeInterval(3_600)
        )
        components.timeZone = calendar.timeZone
        let request = UNNotificationRequest(
            identifier: Self.snoozeIdentifier(for: billID),
            content: content,
            trigger: UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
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
        var list = [snoozeIdentifier(for: billID), identifier(for: billID, suffix: "grace")]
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
    private var pending: [String: UNNotificationRequest] = [:]

    init(status: UNAuthorizationStatus, failsToAdd: Bool = false) {
        self.status = status
        self.failsToAdd = failsToAdd
    }

    func authorizationStatus() async -> UNAuthorizationStatus { status }
    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool {
        status == .authorized || status == .provisional || status == .ephemeral
    }
    func badgeSetting() async -> UNNotificationSetting { .enabled }
    func alertSetting() async -> UNNotificationSetting { .enabled }
    func add(_ request: UNNotificationRequest) async throws {
        if failsToAdd {
            throw NSError(domain: "UITestNotificationCenterClient", code: 1)
        }
        pending[request.identifier] = request
    }
    func pendingRequests() async -> [UNNotificationRequest] { Array(pending.values) }
    func removePending(ids: [String]) {
        for id in ids {
            pending.removeValue(forKey: id)
        }
    }
    func removeDelivered(ids: [String]) {}
    func removeAllPending() { pending.removeAll() }
    func removeAllDelivered() {}
}
#endif
