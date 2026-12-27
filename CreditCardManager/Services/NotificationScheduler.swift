import Combine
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
    func deliveredRequests() async -> [UNNotificationRequest]
}

extension NotificationCenterClient {
    func setBadgeCount(_ count: Int) async {}
    func badgeSetting() async -> UNNotificationSetting { .notSupported }
    func alertSetting() async -> UNNotificationSetting { .notSupported }
    func deliveredRequests() async -> [UNNotificationRequest] { [] }
}

extension Bill {
    var scheduledDayOfMonth: Int? {
        guard let plan, plan.recurrenceUnit == .month, plan.statementOffset == nil,
              occurrenceIndex >= plan.scheduleBaseIndex,
              Calendar.current.isDate(scheduledDueDate, inSameDayAs: dueDate) else { return nil }
        return Calendar.current.component(.day, from: plan.startDate)
    }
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
    let scheduledDay: Int?
    /// 到期事项（无金额）：未标记「已办」前照常提醒，文案不提金额。
    var isReminderItem: Bool = false
    /// 宽限天数 > 0 时，在宽限期最后一天额外提醒一次。
    var graceDays: Int = 0
    /// 「账单日后第 N 天还款」的计划：出账日 = 还款日往前 N 天（N 可能超过一个月，不能按「还款日所在月」倒推）。
    var dueDaysAfterStatement: Int? = nil
    var revision: String?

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
        statementDay: Int? = nil,
        scheduledDay: Int? = nil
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
        self.scheduledDay = scheduledDay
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
        scheduledDay = bill.scheduledDayOfMonth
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
        revision = NotificationQuickActionPerformer.revision(for: bill.updatedAt)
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
    /// 近期完全没有提醒，或者还款日当天提醒未排上的账期。
    var nearTermUncoveredBillIDs = Set<UUID>()
    var missingDueDays: [UUID: Date] = [:]
    var addedCount = 0
    var unverifiedDeliveryCount = 0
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
    /// 远期缺口留在通知页，近期缺口还应主动告知。
    var isAtCapacity: Bool { !nearTermUncoveredBillIDs.isEmpty }
    var capacityDescription: String {
        "近 \(Self.nearTermDays) 天内有 \(nearTermUncoveredBillCount) 笔账单暂未安排提醒或缺少到期当天提醒。请在「我的」→「通知」中查看。"
    }
    /// 已成功调用通知中心但仍有候选未进入待发队列，需向用户说明而非按完整成功处理。
    var requiresAttention: Bool { !isSuccessful || isAtCapacity || unverifiedDeliveryCount > 0 }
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
            case .snoozed: "延后提醒"
            }
        }
    }

    let billID: UUID
    let fireDate: Date
    let kind: Kind

    func coversDueDay(of snapshot: BillReminderSnapshot, calendar: Calendar) -> Bool {
        guard billID == snapshot.billID else { return false }
        return coversDueDay(at: calendar.date(
            bySettingHour: snapshot.reminderHour, minute: snapshot.reminderMinute, second: 0, of: snapshot.dueDate
        ))
    }

    fileprivate func coversDueDay(at expected: Date?) -> Bool {
        (kind == .dueToday || kind == .snoozed) && fireDate == expected
    }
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
    let revision: String?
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

    func deliveredRequests() async -> [UNNotificationRequest] {
        await center.deliveredNotifications().map(\.request)
    }
}

@MainActor
final class NotificationPresentationDelegate: NSObject, UNUserNotificationCenterDelegate,
    @unchecked Sendable {
    nonisolated static func presentationOptions(
        for identifier: String
    ) -> UNNotificationPresentationOptions {
        // 横幅消失后仍可在通知中心核对本期提醒。
        if identifier.hasPrefix(NotificationScheduler.identifierPrefix)
            || identifier.hasPrefix(NotificationScheduler.snoozeIdentifierPrefix) {
            return [.list, .banner, .sound]
        }
        if identifier == NotificationScheduler.reopenReminderIdentifier { return [] }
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
final class NotificationScheduler: ObservableObject {
    @Published private(set) var missingDueDays: [UUID: Date] = [:]
    @Published private(set) var queueRevision: UInt = 0
    private(set) var lastReconcileReport: NotificationReconcileReport?
    nonisolated static let identifierPrefix = "ccm.bill."
    nonisolated static let snoozeIdentifierPrefix = "ccm.snooze."
    nonisolated static let reopenReminderIdentifier = "ccm.reopen"
    static let notificationCategoryIdentifier = "ccm.bill.actions"
    static let openBillActionIdentifier = "ccm.openBill"
    static let snoozeActionIdentifier = "ccm.snoozeOneHour"
    static let snoozeTomorrowActionIdentifier = "ccm.snoozeTomorrow"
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
    static let revisionUserInfoKey = "ccm.revision"
    private static let privacyUserInfoKey = "ccm.contentPrivacy"
    static let routeUserInfoKey = "ccm.route"
    private static let threeTimesHours = [9, 12, 20]
    private static let overdueHorizonDays = 7
    private static let maxLeadDays = 10
    private static let systemPendingLimit = 64
    static let fillChaseOffsets = [0, 1, 3]
    private static let presentationDelegate = NotificationPresentationDelegate()

    private let center: any NotificationCenterClient
    private let calendar: Calendar
    private let now: () -> Date
    private let preferencesProvider: () -> NotificationPreferences
    private let capacityWarningPolicy: (Set<UUID>) -> Bool
    private var operationTail: Task<Void, Never>?
    private var clearGeneration = 0
    private var operationGeneration = 0
    private var pendingCancellations: [UUID: UUID] = [:]
    private var pendingReceipts: [UUID: UUID] = [:]
    private var lastDueRequests: [UUID: Date] = [:]
    private static let unverifiedKey = "reminder.unverifiedDelivery"
    @Published private(set) var hasUnverifiedDelivery: Bool {
        didSet { warningDefaults?.set(hasUnverifiedDelivery, forKey: Self.unverifiedKey) }
    }
    private static let lostSnoozeKey = "reminder.lostSnooze"
    private let warningDefaults: UserDefaults?
    @Published private(set) var lostSnooze: Bool {
        didSet { warningDefaults?.set(lostSnooze, forKey: Self.lostSnoozeKey) }
    }

    func acknowledgeLostSnooze() {
        lostSnooze = false
    }

    func acknowledgeUnverifiedDelivery() {
        hasUnverifiedDelivery = false
    }

    /// 不依赖下一次数据库读取。即使重排失败，收紧隐私后也不能留着旧正文。
    func requestDeliveredPurgeForPrivacyChange() {
        center.removeAllDelivered()
        _ = enqueueMutation { [self] in
            let mode = preferencesProvider().privacyMode
            guard mode != .full else { return }
            let pending = await center.pendingRequests()
            let stale = pending.filter {
                $0.identifier.hasPrefix(Self.identifierPrefix) || $0.identifier.hasPrefix(Self.snoozeIdentifierPrefix)
            }
            _ = await sanitizeRequests(stale, privacy: mode)
            center.removeAllDelivered()
        }
    }
    private weak var navigation: AppNavigationModel?
    /// 通知按钮直接完成的操作；由组装根注入，能拿到数据库。返回给用户看的结果文案与撤销凭据。
    enum QuickAction: Equatable {
        case markPaid(billID: UUID, revision: String?)
        case markDone(billID: UUID, revision: String?)
        case fillAmount(billID: UUID, text: String, revision: String?)
        case undo(token: String)
    }
    struct QuickActionResult {
        let title: String
        let body: String
        let undoToken: String?
        let billID: UUID?
        var privateBody: String = "请打开应用查看处理结果。"
    }
    private var quickActionPerformer: ((QuickAction) async -> QuickActionResult)?

    func setQuickActionPerformer(_ performer: @escaping (QuickAction) async -> QuickActionResult) {
        quickActionPerformer = performer
    }

    private var openBillsProvider: (() -> [BillReminderSnapshot]?)?

    func setOpenBillsProvider(_ provider: @escaping () -> [BillReminderSnapshot]?) {
        openBillsProvider = provider
    }

    init(
        center: any NotificationCenterClient = SystemNotificationCenterClient(),
        calendar: Calendar = .current,
        now: @escaping () -> Date = Date.init,
        preferencesProvider: @escaping () -> NotificationPreferences = { NotificationPreferences.load() },
        warningDefaults: UserDefaults? = nil,
        capacityWarningPolicy: @escaping (Set<UUID>) -> Bool = { !$0.isEmpty }
    ) {
        self.center = center
        self.calendar = calendar
        self.now = now
        self.preferencesProvider = preferencesProvider
        self.warningDefaults = warningDefaults
        self.lostSnooze = warningDefaults?.bool(forKey: Self.lostSnoozeKey) ?? false
        self.hasUnverifiedDelivery = warningDefaults?.bool(forKey: Self.unverifiedKey) ?? false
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
        let snooze = UNNotificationAction(identifier: snoozeActionIdentifier, title: "1 小时后提醒", options: [])
        let snoozeTomorrow = UNNotificationAction(identifier: snoozeTomorrowActionIdentifier, title: "明天再提醒", options: [])
        center.setNotificationCategories([
            UNNotificationCategory(
                identifier: notificationCategoryIdentifier,
                actions: [
                    UNNotificationAction(identifier: markPaidActionIdentifier, title: "记录全额还款", options: [.authenticationRequired]),
                    snooze,
                    snoozeTomorrow,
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
                        textInputPlaceholder: "本期金额"
                    ),
                    snooze,
                    snoozeTomorrow,
                    open
                ],
                intentIdentifiers: [],
                options: []
            ),
            UNNotificationCategory(
                identifier: reminderItemCategoryIdentifier,
                actions: [
                    UNNotificationAction(identifier: markDoneActionIdentifier, title: "标记为已办理", options: [.authenticationRequired]),
                    snooze,
                    snoozeTomorrow,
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
                .filter { $0.identifier.hasPrefix(Self.identifierPrefix) || $0.identifier.hasPrefix(Self.snoozeIdentifierPrefix) }
                .count
        }.value
    }

    /// 只读：系统里最近要发的账单提醒（含延后 1 小时），按发送时间升序；串行在对账/取消之后，不增删任何请求。
    func upcomingBillReminders(limit: Int) async -> [UpcomingBillReminder] {
        await enqueueMutation { [self] in
            let reminders = await center.pendingRequests().compactMap { upcomingReminder(for: $0) }
            return Array(reminders.sorted { $0.fireDate < $1.fireDate }.prefix(max(0, limit)))
        }.value
    }

    private func upcomingReminder(for request: UNNotificationRequest) -> UpcomingBillReminder? {
        guard var kind = UpcomingBillReminder.Kind(identifier: request.identifier) else { return nil }
        let rawBillID = request.content.userInfo[Self.billIDUserInfoKey] as? String
        guard let billID = rawBillID.flatMap(UUID.init(uuidString:))
                ?? Self.billID(fromIdentifier: request.identifier) else { return nil }
        if kind == .snoozed {
            guard request.identifier == Self.snoozeIdentifier(for: billID), let date = fixedFireDate(of: request) else { return nil }
            return UpcomingBillReminder(billID: billID, fireDate: date, kind: kind)
        }
        guard let date = fireDate(of: request.trigger) else { return nil }
        if kind == .overdue, request.content.categoryIdentifier == Self.fillCategoryIdentifier {
            kind = .fillAmount
        }
        return UpcomingBillReminder(billID: billID, fireDate: date, kind: kind)
    }

    /// 本 App 的日历触发器（含 1.0.12 起的延后提醒）都带完整年月日时分，直接换算，不受「现在」影响。
    /// 1.0.11 留下的时间间隔延后提醒：系统只会按「现在 + 间隔」报时间，不准，不列出（最多一小时就发完）。
    private func fireDate(of trigger: UNNotificationTrigger?) -> Date? {
        guard let trigger = trigger as? UNCalendarNotificationTrigger else { return nil }
        return trigger.dateComponents.year == nil
            ? trigger.nextTriggerDate()
            : calendar.date(from: trigger.dateComponents)
    }

    private func fixedFireDate(of request: UNNotificationRequest) -> Date? {
        guard let trigger = request.trigger as? UNCalendarNotificationTrigger, !trigger.repeats else { return nil }
        let components = trigger.dateComponents
        guard components.year != nil, components.month != nil, components.day != nil,
              components.hour != nil, components.minute != nil else { return nil }
        return fireDate(of: trigger)
    }

    func plans(
        for snapshot: BillReminderSnapshot,
        preferences: NotificationPreferences? = nil,
        includeOverdue: Bool = true,
        deferredKeeping existing: Set<String>? = nil,
        asOf planningDate: Date? = nil,
        dueDayOverride: Date? = nil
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
        let currentDate = planningDate ?? now()

        var plans: [ReminderPlan] = []

        // 无论用户选提前几天，应还日当天都固定提醒一次。
        for offset in Set(snapshot.reminderOffsets + [0]).sorted(by: >) {
            let base = offset == 0 ? dueDayOverride ?? dueAtTime : dueAtTime
            guard let fireDate = calendar.date(byAdding: .day, value: -offset, to: base),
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
            ).filter { $0.fireDate <= dueAtTime })
        }

        if includeOverdue {
            plans.append(contentsOf: overduePlans(
                for: snapshot,
                dueDayStart: dueDayStart,
                currentDate: currentDate,
                preferences: prefs
            ))
        }
        // 先裁剪远期，再合并同刻提醒，避免截掉本应替代催填的那条提前提醒。
        if let existing {
            let firstIDs = Set(Dictionary(grouping: plans, by: \.kind).values.compactMap { group in
                group.min { ($0.fireDate, $0.identifier) < ($1.fireDate, $1.identifier) }?.identifier
            })
            plans.removeAll { !$0.isDueDay && !firstIDs.contains($0.identifier) && !existing.contains($0.identifier) }
        }
        // 到期前提醒和当天提醒都有填金额按钮，同一时刻不再发第二条催填。
        let dueTimes = Set(plans.filter { $0.kind == .preDue }.map(\.fireDate))
        return plans.compactMap { plan in
            if plan.kind == .fillAmount && dueTimes.contains(plan.fireDate) { return nil }
            var plan = plan
            plan.revision = snapshot.revision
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
            scheduledDay: snapshot.scheduledDay,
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

        // 间隔从逾期首日算起，打开应用不能把隔日催还重置成每天催还。
        guard let elapsed = calendar.dateComponents([.day], from: firstOverdueDay, to: candidateDay).day else {
            return []
        }
        let earliest = elapsed + (candidateFire > currentDate ? 0 : 1)
        let nextOffset = ((earliest + dayStride - 1) / dayStride) * dayStride
        guard let firstDay = calendar.date(byAdding: .day, value: nextOffset, to: firstOverdueDay) else { return [] }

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
        let requestedAt = now()
        let cleanup = cleanupOnlyBillIDs.subtracting(snapshots.map(\.billID))
        let token = beginCancellation(cleanup)
        return await enqueueMutation { [self] in
            defer { finishCancellation(cleanup, token: token) }
            let snapshots = snapshots.filter { pendingCancellations[$0.billID] == nil }
            var report = await performReconcile(snapshots, cleanupOnlyBillIDs: cleanup, requestedAt: requestedAt)
            let current = now()
            let cutoff = nearTermCutoff(at: current)
            let pending = await center.pendingRequests()
            lastDueRequests = lastDueRequests.filter { calendar.isDate($0.value, inSameDayAs: current) && $0.value <= current }
            for request in pending where request.identifier.hasSuffix(".day.0") {
                if let id = Self.billID(fromIdentifier: request.identifier), let time = fireDate(of: request.trigger) {
                    lastDueRequests[id] = time
                }
            }
            // 写入失败可能已回滚到旧时刻，不能拿原目标表充当实际待发结果。
            if !report.isSuccessful, !report.failedOnlyForAuthorization {
                let actual = Dictionary(pending.compactMap { request -> (String, Date)? in
                    guard request.identifier.hasSuffix(".day.0"), let date = fireDate(of: request.trigger) else { return nil }
                    return (request.identifier, date)
                }, uniquingKeysWith: { _, last in last })
                report.missingDueDays = [:]
                for bill in snapshots where bill.isReminderItem || bill.amountPending || bill.remainingAmount > 0 {
                    guard let day = calendar.date(bySettingHour: bill.reminderHour, minute: bill.reminderMinute,
                                                  second: 0, of: bill.dueDate), day > current else { continue }
                    if actual[Self.identifier(for: bill.billID, suffix: "day.0")] != day {
                        report.missingDueDays[bill.billID] = day
                    }
                }
            }
            let snoozes = pending.compactMap { request -> UpcomingBillReminder? in
                guard request.identifier.hasPrefix(Self.snoozeIdentifierPrefix),
                      let reminder = upcomingReminder(for: request), reminder.fireDate > current else { return nil }
                return reminder
            }
            for snooze in snoozes where snooze.coversDueDay(at: report.missingDueDays[snooze.billID]) {
                report.missingDueDays[snooze.billID] = nil
            }
            let missing = report.missingDueDays.filter { $0.value > current && $0.value < cutoff }
            for snooze in snoozes where snooze.fireDate < cutoff && missing[snooze.billID] == nil {
                report.nearTermUncoveredBillIDs.remove(snooze.billID)
            }
            if missingDueDays != missing { missingDueDays = missing }
            if !report.failedOnlyForAuthorization {
                report.failures.append(contentsOf: await refreshSnoozes(for: snapshots, pending: pending))
            }
            if let failure = await updateReopenReminder(before: Array(report.missingDueDays.values), pending: pending) {
                report.failures.append(failure)
            }
            if report.unverifiedDeliveryCount > 0 { hasUnverifiedDelivery = true }
            lastReconcileReport = report
            queueRevision &+= 1
            return report
        }.value
    }

    private func nearTermCutoff(at date: Date) -> Date {
        calendar.date(byAdding: .day, value: NotificationReconcileReport.nearTermDays + 1,
                      to: calendar.startOfDay(for: date)) ?? date
    }

    private enum DeliveryMatch {
        case confirmed, absent, uncertain
    }

    private func deliveryMatch(
        in delivered: [UNNotificationRequest], identifier: String, at date: Date
    ) -> DeliveryMatch {
        var result = DeliveryMatch.absent
        for request in delivered where request.identifier == identifier {
            guard let fire = fixedFireDate(of: request) else {
                result = .uncertain
                continue
            }
            if fire == date { return .confirmed }
        }
        return result
    }

    private func dueDayOverrides(
        _ snapshots: [BillReminderSnapshot], pending: [UNNotificationRequest],
        requestedAt: Date, planningDate: Date
    ) async -> (dates: [UUID: Date], unverified: Int) {
        let pendingDays = Dictionary(pending.compactMap { request -> (UUID, Date)? in
            guard request.identifier.hasSuffix(".day.0"), let id = Self.billID(fromIdentifier: request.identifier),
                  let date = fireDate(of: request.trigger) else { return nil }
            return (id, date)
        }, uniquingKeysWith: max)
        var overrides: [UUID: Date] = [:]
        var elapsed: [UUID: Date] = [:]
        for bill in snapshots {
            guard let due = calendar.date(bySettingHour: bill.reminderHour, minute: bill.reminderMinute,
                                          second: 0, of: bill.dueDate), due <= planningDate else { continue }
            if let prior = pendingDays[bill.billID], prior > planningDate.addingTimeInterval(-3),
               calendar.isDate(prior, inSameDayAs: due) {
                overrides[bill.billID] = prior
            } else if due > requestedAt, pendingDays[bill.billID] != due {
                elapsed[bill.billID] = due
            }
        }
        guard !elapsed.isEmpty else { return (overrides, 0) }
        let delivered = await center.deliveredRequests()
        let retry = Date(timeIntervalSinceReferenceDate: now().timeIntervalSinceReferenceDate.rounded(.up) + 1)
        var unverified = 0
        for (id, due) in elapsed {
            guard pendingCancellations[id] == nil else { continue }
            switch deliveryMatch(in: delivered, identifier: Self.identifier(for: id, suffix: "day.0"), at: due) {
            case .confirmed: continue
            case .uncertain:
                unverified += 1
                continue
            case .absent: break
            }
            if let prior = lastDueRequests[id], calendar.isDate(prior, inSameDayAs: due), prior <= planningDate {
                unverified += 1
            } else if calendar.isDate(retry, inSameDayAs: due) {
                overrides[id] = retry
            } else {
                unverified += 1
            }
        }
        return (overrides, unverified)
    }

    private func updateReopenReminder(
        before dueTimes: [Date],
        pending: [UNNotificationRequest]
    ) async -> NotificationReconcileFailure? {
        let id = Self.reopenReminderIdentifier
        center.removeDelivered(ids: [id])
        let current = now()
        let existing = pending.first { $0.identifier == id }
        let reminderDate = dueTimes.map { due in
            let dayBefore = calendar.date(byAdding: .day, value: -1, to: due) ?? due
            return dayBefore > current ? dayBefore : due
        }.min()
        guard let reminderDate, pending.count(where: { $0.identifier != id }) < Self.systemPendingLimit else {
            if existing != nil { center.removePending(ids: [id]) }
            return nil
        }
        guard fireDate(of: existing?.trigger) != reminderDate else { return nil }
        let content = UNMutableNotificationContent()
        content.title = "请打开一次\(AppIdentity.displayName)"
        content.body = "打开后，后续账单的到期提醒会自动安排好。"
        content.sound = .default
        do {
            let request = UNNotificationRequest(identifier: id, content: content, trigger: trigger(at: reminderDate))
            guard try await addIfActive(request, for: nil) else { return nil }
            let confirmed = await center.pendingRequests().contains {
                $0.identifier == id && fireDate(of: $0.trigger) == reminderDate
            }
            if !confirmed, reminderDate > now() {
                return NotificationReconcileFailure(
                    billID: nil, identifier: id, stage: .add, message: "未能确认后续提醒的更新提示已安排。"
                )
            }
            return nil
        } catch {
            return NotificationReconcileFailure(
                billID: nil, identifier: id, stage: .add, message: error.localizedDescription
            )
        }
    }

    private func refreshSnoozes(
        for snapshots: [BillReminderSnapshot], pending: [UNNotificationRequest]
    ) async -> [NotificationReconcileFailure] {
        var failures: [NotificationReconcileFailure] = []
        var updates: [String: (UUID, UNNotificationRequest)] = [:]
        for request in pending where request.identifier.hasPrefix(Self.snoozeIdentifierPrefix) {
            guard let bill = snapshots.first(where: { Self.snoozeIdentifier(for: $0.billID) == request.identifier }),
                  let date = fireDate(of: request.trigger), date > now() else { continue }
            if pending.contains(where: {
                Self.billID(fromIdentifier: $0.identifier) == bill.billID && fireDate(of: $0.trigger) == date
            }) {
                center.removePending(ids: [request.identifier])
                continue
            }
            let updated = UNNotificationRequest(
                identifier: request.identifier,
                content: snoozeContent(for: bill, at: date, among: snapshots),
                trigger: request.trigger
            )
            guard signature(of: updated) != signature(of: request) else { continue }
            do {
                guard try await addIfActive(updated, for: bill.billID) else { continue }
                updates[request.identifier] = (bill.billID, updated)
            } catch {
                failures.append(NotificationReconcileFailure(
                    billID: bill.billID, identifier: request.identifier, stage: .add, message: error.localizedDescription
                ))
            }
        }
        if !updates.isEmpty {
            let actual = await center.pendingRequests()
            for (id, (billID, expected)) in updates {
                guard pendingCancellations[billID] == nil, let date = fireDate(of: expected.trigger), date > now(),
                      !actual.contains(where: {
                          $0.identifier == id && fireDate(of: $0.trigger) == date && signature(of: $0) == signature(of: expected)
                      }) else { continue }
                failures.append(NotificationReconcileFailure(
                    billID: billID, identifier: id, stage: .add, message: "未能确认延后提醒已更新。"
                ))
            }
        }
        return failures
    }

    private func performReconcile(
        _ snapshots: [BillReminderSnapshot],
        cleanupOnlyBillIDs: Set<UUID>,
        requestedAt: Date
    ) async -> NotificationReconcileReport {
        let snapshotBillIDs = Set(snapshots.map(\.billID))
        // snapshots 优先：同一 billID 不得在本轮被 cleanup 删掉新安排
        let effectiveCleanup = cleanupOnlyBillIDs.subtracting(snapshotBillIDs)
        // 已还账单的延后请求不应挤占本轮当天提醒的名额。
        let paidSnoozes = Set(effectiveCleanup.map(Self.snoozeIdentifier(for:)))
        if !paidSnoozes.isEmpty { center.removePending(ids: Array(paidSnoozes)) }
        // 已入库的还清或跳过不会随通知回滚，任何退出路径都要清掉旧提醒。
        defer { removeNotifications(for: effectiveCleanup) }

        let preferences = preferencesProvider()
        // 权限关闭时不改动仍需提醒的账单，保留用户重新开启通知后的可恢复请求；
        // 但已还清/跳过的旧提醒和收紧隐私后的稍后提醒必须立即清掉。
        let authorization = await center.authorizationStatus()
        if authorization == .denied || authorization == .notDetermined {
            let pending = await center.pendingRequests()
            let idsToRemove = pending
                .filter {
                    $0.identifier.hasPrefix(Self.snoozeIdentifierPrefix) &&
                        !cancellationPending(for: $0.identifier) &&
                        !Self.meetsPrivacyMode($0, privacy: preferences.privacyMode)
                }
                .map(\.identifier)
            if !idsToRemove.isEmpty {
                center.removePending(ids: idsToRemove)
                center.removeDelivered(ids: idsToRemove)
                lostSnooze = true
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
        for snapshot in snapshots where snapshot.isReminderItem || snapshot.amountPending || snapshot.remainingAmount > 0 {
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
                    scheduledDay: snapshot.scheduledDay,
                    calendar: calendar
                  ) == nil else { continue }
            planningFailures[snapshot.billID] = "无法计算催填日期"
        }
        let failedPlanningBillIDs = Set(planningFailures.keys)
        var pending = await center.pendingRequests()
        for _ in 0..<2 where pending.contains(where: { paidSnoozes.contains($0.identifier) }) {
            try? await Task.sleep(for: .milliseconds(50))
            pending = await center.pendingRequests()
        }
        let settled = pending.map(\.identifier).filter {
            Self.billID(fromIdentifier: $0).map(effectiveCleanup.contains) == true
        }
        if !settled.isEmpty {
            center.removePending(ids: settled)
            pending.removeAll { settled.contains($0.identifier) }
        }
        let hadReopenReminder = pending.contains { $0.identifier == Self.reopenReminderIdentifier }
        pending.removeAll { $0.identifier == Self.reopenReminderIdentifier }
        let existing = pending.filter { $0.identifier.hasPrefix(Self.identifierPrefix) }
        let planningDate = now()
        let overrides = await dueDayOverrides(snapshots, pending: existing, requestedAt: requestedAt, planningDate: planningDate)
        let firing = Dictionary(existing.compactMap { request -> (String, Date)? in
            guard let date = fireDate(of: request.trigger), abs(date.timeIntervalSince(planningDate)) < 3,
                  Self.privacySanitized(request, privacy: preferences.privacyMode) === request else { return nil }
            return (request.identifier, date)
        }, uniquingKeysWith: min)
        let justDue = Dictionary(firing.compactMap { id, date -> (UUID, Date)? in
            guard date <= planningDate, let billID = Self.billID(fromIdentifier: id) else { return nil }
            return (billID, date)
        }, uniquingKeysWith: min)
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
        let deferredBillIDs = Set(cleanFutureByPlan.values.flatMap { entries -> [UUID] in
            let bills = entries.map(\.1)
            let first = bills.min {
                ($0.dueDate, $0.billID.uuidString) < ($1.dueDate, $1.billID.uuidString)
            }
            return bills.map(\.billID).filter { $0 != first?.billID }
        })
        let existingIDs = Set(existing.map(\.identifier))
        var matchingSnoozes: [String: String] = [:]
        let candidates = snapshots.filter { !failedPlanningBillIDs.contains($0.billID) }.flatMap { snapshot in
            let snoozeID = Self.snoozeIdentifier(for: snapshot.billID)
            let snoozedUntil = pending.first { $0.identifier == snoozeID }
                .flatMap { fireDate(of: $0.trigger) } ?? .distantPast
            var options = plans(for: snapshot, preferences: preferences,
                                deferredKeeping: deferredBillIDs.contains(snapshot.billID) ? existingIDs : nil,
                                asOf: justDue[snapshot.billID]?.addingTimeInterval(-0.001) ?? planningDate,
                                dueDayOverride: overrides.dates[snapshot.billID])
            if !firing.isEmpty {
                let prefix = Self.identifier(for: snapshot.billID, suffix: preferences.overdueFrequency.identifierToken + ".")
                for (id, date) in firing where id.hasPrefix(prefix) {
                    guard let index = options.firstIndex(where: { $0.fireDate == date && $0.identifier.hasPrefix(prefix) }),
                          options[index].identifier != id else { continue }
                    let replacement = options[index].identifier
                    if let other = options.firstIndex(where: { $0.identifier == id }) {
                        options[other].identifier = replacement
                    }
                    options[index].identifier = id
                }
            }
            options.removeAll {
                ($0.fireDate <= planningDate && firing[$0.identifier] != $0.fireDate)
                    || ($0.kind == .overdue && $0.fireDate <= snoozedUntil)
            }
            if let same = options.first(where: { $0.fireDate == snoozedUntil }) {
                matchingSnoozes[same.identifier] = snoozeID
            }
            return options
        }
        let dueDayBillIDs = Set(candidates.filter(\.isDueDay).map(\.billID))
        let nextPeriodCutoff = calendar.date(byAdding: .day, value: 93, to: currentDay) ?? currentDay
        var nextBillIDs = Set<UUID>()
        var futureDueRanks: [UUID: Int] = [:]
        for bills in Dictionary(grouping: snapshots.filter {
            $0.planID != nil && dueDayBillIDs.contains($0.billID)
        }, by: \.planID).values where bills.count > 1 {
            let ordered = bills.sorted {
                ($0.dueDate, $0.billID.uuidString) < ($1.dueDate, $1.billID.uuidString)
            }
            guard ordered[1].dueDate < nextPeriodCutoff else { continue }
            nextBillIDs.insert(ordered[1].billID)
            for (rank, bill) in ordered.enumerated().dropFirst(2) { futureDueRanks[bill.billID] = rank }
        }
        let dueDates = snapshots.map(\.dueDate)
        // ponytail: 角标只在通知送达或打开 App 时更新；60 条配额外的提醒、以及按天/周计划尚未生成的
        // 后续账期，要等下一次送达/打开 App 才计入。月度计划基本不受影响。
        let nearTermLimit = nearTermCutoff(at: now())
        var mergedSlots = matchingSnoozes.count
        var selectedFreshPlans: [ReminderPlan]
        var replacedSnoozes: Set<String>
        repeat {
            selectedFreshPlans = NotificationPlanAllocator.select(
            // 已存在的远期请求也必须和本轮候选一起按触发时间分配，
            // 否则它们会占满配额并挤掉新近到期的账单。
                plans: candidates,
                limit: max(0, NotificationPlanAllocator.defaultLimit - reservedPlanCount - nonBillPendingCount + mergedSlots),
                nearTermCutoff: nearTermLimit,
                deferredBillIDs: deferredBillIDs,
                nextBillIDs: nextBillIDs,
                futureDueRanks: futureDueRanks,
                nextPeriodCutoff: nextPeriodCutoff
            )
            replacedSnoozes = Set(selectedFreshPlans.compactMap { matchingSnoozes[$0.identifier] })
            if replacedSnoozes.count >= mergedSlots { break }
            mergedSlots = replacedSnoozes.count
        } while true
        let selectedPlans = selectedFreshPlans.map { plan in
            var plan = plan
            plan.badge = BadgeCounter.count(at: plan.fireDate, dueDates: dueDates, calendar: calendar)
            return plan
        }
        let selectedIDs = Set(selectedPlans.map(\.identifier))
        let missing = Dictionary(candidates.filter { $0.isDueDay && !selectedIDs.contains($0.identifier) }
            .map { ($0.billID, $0.fireDate) }, uniquingKeysWith: min)
        let nearTermBillIDs = Set(candidates
            .filter { $0.fireDate < nearTermLimit }.map(\.billID))
        let selectedNearTermBillIDs = Set(selectedPlans
            .filter { $0.fireDate < nearTermLimit }.map(\.billID))
        var report = NotificationReconcileReport(
            candidateCount: candidates.count + reservedPlanCount,
            targetCount: selectedPlans.count + reservedPlanCount,
            nearTermDroppedCount: candidates.count {
                !selectedIDs.contains($0.identifier) && $0.fireDate < nearTermLimit
            },
            nearTermUncoveredBillIDs: nearTermBillIDs.subtracting(selectedNearTermBillIDs)
                .union(missing.filter { $0.value < nearTermLimit }.keys),
            missingDueDays: missing
        )
        report.failures.append(contentsOf: planningFailures.map {
            NotificationReconcileFailure(
                billID: $0.key,
                identifier: nil,
                stage: .planning,
                message: $0.value
            )
        })

        report.failures.append(contentsOf: await sanitizeRequests(
            pending.filter { $0.identifier.hasPrefix(Self.snoozeIdentifierPrefix) },
            privacy: preferences.privacyMode
        ))
        let existingByID = Dictionary(uniqueKeysWithValues: existing.map { ($0.identifier, $0) })
        let targetIDs = selectedIDs

        var toUpsert: [ReminderPlan] = []
        for plan in selectedPlans {
            if let existingRequest = existingByID[plan.identifier],
               signature(of: existingRequest) == signature(of: plan)
                || (firing[plan.identifier] == plan.fireDate &&
                    (plan.fireDate <= planningDate || (!plan.isDueDay && existingRequest.content.title == plan.title &&
                        existingRequest.content.body == plan.body &&
                        existingRequest.content.categoryIdentifier == Self.categoryIdentifier(for: plan)))) {
                report.unchangedCount += 1
            } else {
                toUpsert.append(plan)
            }
        }

        let staleBeforeUpsert = existing.filter { request in
            guard !targetIDs.contains(request.identifier) else { return false }
            guard let billID = Self.billID(fromIdentifier: request.identifier) else { return true }
            return !failedPlanningBillIDs.contains(billID)
        } + pending.filter { replacedSnoozes.contains($0.identifier) }
        let newlyIntroducedCount = toUpsert.count { existingByID[$0.identifier] == nil }
        if hadReopenReminder, missing.isEmpty, newlyIntroducedCount > 0,
           pending.count + newlyIntroducedCount >= NotificationPlanAllocator.defaultLimit {
            center.removePending(ids: [Self.reopenReminderIdentifier])
        }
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
                        try await restore(original, privacy: preferences.privacyMode)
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
                    if cancellationPending(for: original.identifier) { continue }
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
        let urgent = Set(toUpsert.filter { $0.isDueDay && $0.fireDate.timeIntervalSince(planningDate) < 60 }.map(\.billID))
        let billOrder = upsertByBill.keys.sorted {
            if urgent.contains($0) != urgent.contains($1) { return urgent.contains($0) }
            return $0.uuidString < $1.uuidString
        }
        var failedBillIDs = failedPlanningBillIDs
        var committedUpsertIDs = Set<String>()
        var adjustedTimes: [String: Date] = [:]
        var hasUpsertFailure = false

        for billID in billOrder {
            let plansForBill = upsertByBill[billID] ?? []
            let originalPending = existing.filter { Self.billID(fromIdentifier: $0.identifier) == billID }
            let originalIDs = Set(originalPending.map(\.identifier))
            var newlyIntroducedIDs: [String] = []
            var overwritten = Set<String>()
            var billAdded = 0
            var billUpdated = 0
            var failedIdentifier: String?
            var failedMessage: String?

            for var plan in plansForBill {
                guard pendingCancellations[billID] == nil else { break }
                let isUpdate = originalIDs.contains(plan.identifier) || existingByID[plan.identifier] != nil
                do {
                    if plan.isDueDay, plan.fireDate <= now() {
                        if let old = existingByID[plan.identifier], fireDate(of: old.trigger) == plan.fireDate { continue }
                        let delivered = await center.deliveredRequests()
                        guard deliveryMatch(in: delivered, identifier: plan.identifier, at: plan.fireDate) == .absent else { continue }
                        let retry = Date(timeIntervalSinceReferenceDate: now().timeIntervalSinceReferenceDate.rounded(.up) + 1)
                        guard calendar.isDate(retry, inSameDayAs: plan.fireDate) else { continue }
                        plan.fireDate = retry
                        adjustedTimes[plan.identifier] = retry
                    }
                    guard try await addIfActive(request(for: plan, privacy: preferences.privacyMode), for: billID) else { break }
                    if plan.isDueDay { lastDueRequests[billID] = plan.fireDate }
                    if isUpdate {
                        billUpdated += 1
                        overwritten.insert(plan.identifier)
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
                // 首次添加就失败时，未改过的旧请求仍然有效，不能再因回滚失败把它们删除。
                for original in originalPending where overwritten.contains(original.identifier) {
                    do {
                        try await restore(original, privacy: preferences.privacyMode)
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
        let confirmed = Dictionary(pendingAfterUpsert.map { ($0.identifier, $0) }, uniquingKeysWith: { _, last in last })
        let checkedAt = now()
        let unconfirmed = selectedPlans.compactMap { original -> ReminderPlan? in
            var plan = original
            if let actual = adjustedTimes[plan.identifier] { plan.fireDate = actual }
            guard !failedBillIDs.contains(plan.billID), pendingCancellations[plan.billID] == nil else { return nil }
            guard let request = confirmed[plan.identifier] else { return plan }
            if plan.isDueDay && plan.fireDate <= checkedAt { return plan }
            return committedUpsertIDs.contains(plan.identifier) && !confirms(request, for: plan) ? plan : nil
        }
        // 待发请求可能在两次读取之间正常到点。不要因此撤回其它账单的新提醒。
        let elapsed = unconfirmed.filter { $0.fireDate <= checkedAt }
        let delivered = elapsed.isEmpty ? [] : await center.deliveredRequests()
        let unconfirmedFuture = unconfirmed.filter { $0.fireDate > checkedAt }
        report.unverifiedDeliveryCount = overrides.unverified + elapsed.count {
            deliveryMatch(in: delivered, identifier: $0.identifier, at: $0.fireDate) != .confirmed
        }
        for plan in unconfirmedFuture {
            report.failures.append(NotificationReconcileFailure(
                billID: plan.billID,
                identifier: plan.identifier,
                stage: .add,
                message: "系统未确认该提醒已加入待发队列。"
            ))
        }

        // 为腾出容量而删除过旧请求时，本轮必须全量回滚；系统未确认新请求入队也同样回滚，
        // 否则某账单失败会让其他账单的旧提醒被永久淘汰。
        if (hasUpsertFailure && !capacityEvictions.isEmpty) || !unconfirmedFuture.isEmpty {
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
                    try await restore(original, privacy: preferences.privacyMode)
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
                if cancellationPending(for: id) { continue }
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
                if isStaleOverdueMode || isStaleFill {
                    deliveredCleanup.insert(id)
                }
            }
        }
        if !deliveredCleanup.isEmpty {
            center.removeDelivered(ids: Array(deliveredCleanup))
        }
        await center.setBadgeCount(BadgeCounter.count(at: now(), dueDates: dueDates, calendar: calendar))

        return report
    }

    /// 恢复失败时，只有原请求不符合当前隐私设置才需撤下。
    private func restore(_ request: UNNotificationRequest, privacy: NotificationPrivacyMode) async throws {
        let billID = Self.billID(fromIdentifier: request.identifier)
            ?? (request.content.userInfo[Self.billIDUserInfoKey] as? String).flatMap(UUID.init(uuidString:))
        let sanitized = Self.privacySanitized(request, privacy: privacy)
        do {
            _ = try await addIfActive(sanitized, for: billID)
        } catch {
            // 升级时旧请求没有隐私标记，当前 ID 可能已经换成了新版本的合规内容。
            if sanitized !== request,
               let current = await center.pendingRequests().first(where: { $0.identifier == request.identifier }),
               Self.privacySanitized(current, privacy: privacy) !== current {
                center.removePending(ids: [request.identifier])
            }
            throw error
        }
    }

    private static func meetsPrivacyMode(_ request: UNNotificationRequest, privacy: NotificationPrivacyMode) -> Bool {
        guard privacy != .full else { return true }
        guard let value = request.content.userInfo[privacyUserInfoKey] as? String,
              let previous = NotificationPrivacyMode(rawValue: value) else { return false }
        return !privacy.hidesMore(than: previous)
    }

    private static func privacySanitized(
        _ request: UNNotificationRequest,
        privacy: NotificationPrivacyMode
    ) -> UNNotificationRequest {
        if meetsPrivacyMode(request, privacy: privacy) { return request }
        let text = NotificationContentFormatter.snooze(
            sourceTitle: request.content.title, sourceBody: request.content.body, privacy: privacy
        )
        guard request.content.title != text.title || request.content.body != text.body else { return request }
        let content = UNMutableNotificationContent()
        content.title = text.title
        content.body = text.body
        content.sound = request.content.sound
        content.badge = request.content.badge
        copyPresentation(from: request.content, to: content)
        content.categoryIdentifier = request.content.categoryIdentifier.isEmpty
            ? notificationCategoryIdentifier : request.content.categoryIdentifier
        content.userInfo = request.content.userInfo
        content.userInfo[privacyUserInfoKey] = privacy.rawValue
        return UNNotificationRequest(identifier: request.identifier, content: content, trigger: request.trigger)
    }

    private func sanitizeRequests(
        _ pending: [UNNotificationRequest],
        privacy: NotificationPrivacyMode
    ) async -> [NotificationReconcileFailure] {
        guard privacy != .full else { return [] }
        var failures: [NotificationReconcileFailure] = []
        var rewritten: [String: UNNotificationRequest] = [:]
        for request in pending {
            let replacement = Self.privacySanitized(request, privacy: privacy)
            guard replacement !== request else { continue }
            do {
                let id = (request.content.userInfo[Self.billIDUserInfoKey] as? String).flatMap(UUID.init(uuidString:))
                    ?? Self.billID(fromIdentifier: request.identifier)
                guard try await addIfActive(replacement, for: id) else { continue }
                rewritten[request.identifier] = replacement
            } catch {
                center.removePending(ids: [request.identifier])
                failures.append(NotificationReconcileFailure(
                    billID: (request.content.userInfo[Self.billIDUserInfoKey] as? String).flatMap(UUID.init(uuidString:)),
                    identifier: request.identifier, stage: .add, message: error.localizedDescription
                ))
            }
        }
        if !rewritten.isEmpty {
            let current = await center.pendingRequests()
            for safe in rewritten.values {
                if cancellationPending(for: safe.identifier) { continue }
                if let request = current.first(where: { $0.identifier == safe.identifier }) {
                    guard request.content.title != safe.content.title || request.content.body != safe.content.body else { continue }
                    center.removePending(ids: [request.identifier])
                } else if let date = fireDate(of: safe.trigger), date <= now() {
                    continue
                }
                failures.append(NotificationReconcileFailure(
                    billID: (safe.content.userInfo[Self.billIDUserInfoKey] as? String).flatMap(UUID.init(uuidString:)),
                    identifier: safe.identifier, stage: .add, message: "系统未确认更新隐私内容，已撤下旧提醒。"
                ))
            }
        }
        // 延后提醒无法自动重建。保留到用户看过为止，不能由别的页面的对账误消耗。
        if failures.contains(where: { $0.identifier?.hasPrefix(Self.snoozeIdentifierPrefix) == true }) {
            lostSnooze = true
        }
        return failures
    }

    private func cancellationPending(for identifier: String) -> Bool {
        let billID = identifier.hasPrefix(Self.snoozeIdentifierPrefix)
            ? UUID(uuidString: String(identifier.dropFirst(Self.snoozeIdentifierPrefix.count)))
            : Self.billID(fromIdentifier: identifier)
        return cancellationPending(for: billID)
    }

    private func cancellationPending(for billID: UUID?) -> Bool {
        return operationGeneration != clearGeneration || billID.map { pendingCancellations[$0] != nil } == true
    }

    private func addIfActive(_ request: UNNotificationRequest, for billID: UUID?) async throws -> Bool {
        guard !cancellationPending(for: billID) else { return false }
        do {
            try await center.add(request)
        } catch {
            if cancellationPending(for: billID) { return false }
            throw error
        }
        guard !cancellationPending(for: billID) else {
            center.removePending(ids: [request.identifier])
            center.removeDelivered(ids: [request.identifier])
            return false
        }
        return true
    }

    private func removeNotifications(for billIDs: Set<UUID>) {
        var remaining = billIDs[...]
        while !remaining.isEmpty {
            let batch = remaining.prefix(32)
            let ids = batch.flatMap { Self.allPossibleIdentifiers(for: $0) }
            center.removePending(ids: ids)
            center.removeDelivered(ids: ids)
            remaining = remaining[batch.endIndex...]
        }
    }

    private func beginCancellation(_ billIDs: Set<UUID>) -> UUID {
        let token = UUID()
        for id in billIDs {
            pendingCancellations[id] = token
            lastDueRequests[id] = nil
        }
        removeNotifications(for: billIDs)
        return token
    }

    private func finishCancellation(_ billIDs: Set<UUID>, token: UUID) {
        for id in billIDs where pendingCancellations[id] == token {
            pendingCancellations[id] = nil
            lastDueRequests[id] = nil
        }
    }

    @discardableResult
    func cancel(billIDs: [UUID], includingReceipts: Bool = true) -> Task<Void, Never> {
        let bills = Set(billIDs)
        if includingReceipts {
            pendingReceipts = pendingReceipts.filter { !bills.contains($0.value) }
        }
        let token = beginCancellation(bills)
        return enqueueMutation { [self] in
            removeNotifications(for: bills)
            if includingReceipts, !bills.isEmpty {
                let pending = await center.pendingRequests()
                let delivered = await center.deliveredRequests()
                let receiptIDs = Set((pending + delivered).compactMap { request -> String? in
                    guard request.identifier.hasPrefix(Self.confirmationIdentifierPrefix),
                          let rawID = request.content.userInfo[Self.billIDUserInfoKey] as? String,
                          let id = UUID(uuidString: rawID), bills.contains(id) else { return nil }
                    return request.identifier
                })
                if !receiptIDs.isEmpty {
                    center.removePending(ids: Array(receiptIDs))
                    center.removeDelivered(ids: Array(receiptIDs))
                }
            }
            finishCancellation(bills, token: token)
            queueRevision &+= 1
        }
    }

    @discardableResult
    func cancelAll() -> Task<Void, Never> {
        clearGeneration &+= 1
        center.removeAllPending()
        center.removeAllDelivered()
        return enqueueMutation { [self] in
            if !missingDueDays.isEmpty { missingDueDays = [:] }
            if lostSnooze { lostSnooze = false }
            if hasUnverifiedDelivery { hasUnverifiedDelivery = false }
            lastDueRequests.removeAll()
            lastReconcileReport = nil
            center.removeAllPending()
            center.removeAllDelivered()
            await center.setBadgeCount(0)
            queueRevision &+= 1
        }
    }

    private func enqueueMutation<Output: Sendable>(
        _ mutation: @escaping @MainActor @Sendable () async -> Output
    ) -> Task<Output, Never> {
        let predecessor = operationTail
        let generation = clearGeneration
        let operation = Task { @MainActor in
            _ = await predecessor?.value
            self.operationGeneration = generation
            return await mutation()
        }
        operationTail = Task { @MainActor in
            _ = await operation.value
        }
        return operation
    }

    private func request(for plan: ReminderPlan, privacy: NotificationPrivacyMode) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = plan.title
        content.body = plan.body
        content.sound = .default
        content.badge = plan.badge.map { NSNumber(value: $0) }
        Self.applyPresentation(Self.presentation(for: plan), to: content)
        content.categoryIdentifier = Self.categoryIdentifier(for: plan)
        content.userInfo = Self.userInfo(for: plan.billID, revision: plan.revision)
        content.userInfo[Self.privacyUserInfoKey] = privacy.rawValue
        return UNNotificationRequest(identifier: plan.identifier, content: content, trigger: trigger(at: plan.fireDate))
    }

    private func trigger(at date: Date) -> UNCalendarNotificationTrigger {
        var components = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        components.timeZone = calendar.timeZone
        return UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
    }

    /// 核对可见内容、实际时刻和动作归属。系统调整展示属性不能导致撤回其它已安排的提醒。
    private func confirms(_ request: UNNotificationRequest, for plan: ReminderPlan) -> Bool {
        let content = request.content
        return request.trigger?.repeats == false
            && fireDate(of: request.trigger) == plan.fireDate
            && content.title == plan.title && content.body == plan.body
            && content.categoryIdentifier == Self.categoryIdentifier(for: plan)
            && content.userInfo[Self.billIDUserInfoKey] as? String == plan.billID.uuidString
            && content.userInfo[Self.routeUserInfoKey] as? String == Self.routeURL(for: plan.billID).absoluteString
            && content.userInfo[Self.revisionUserInfoKey] as? String == plan.revision
    }

    /// 同一账期的提醒归组，时效性通知仍受系统设置控制。
    struct Presentation: Hashable, Sendable {
        let interruptionLevel: UInt
        let threadIdentifier: String
        // 通知中心回读只有单精度，签名也使用单精度，避免每次重排都重复更新。
        let relevanceScore: Float
    }

    nonisolated static func presentation(for plan: ReminderPlan) -> Presentation {
        let suffix = plan.identifier.split(separator: ".").suffix(2).joined(separator: ".")
        let isDueToday = plan.kind == .preDue && suffix == "day.0"
        let isGraceLastDay = plan.identifier.hasSuffix(".grace")
        let urgent = plan.kind == .overdue || isDueToday || isGraceLastDay
        let score: Float = switch true {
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
        content.relevanceScore = Double(presentation.relevanceScore)
    }

    nonisolated static func presentation(of content: UNNotificationContent) -> Presentation {
        Presentation(
            interruptionLevel: content.interruptionLevel.rawValue,
            threadIdentifier: content.threadIdentifier,
            relevanceScore: Float(content.relevanceScore)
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
            revision: plan.revision,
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
            revision: request.content.userInfo[Self.revisionUserInfoKey] as? String,
            badge: request.content.badge?.intValue,
            presentation: Self.presentation(of: request.content)
        )
    }

    private static func userInfo(for billID: UUID, revision: String?) -> [AnyHashable: Any] {
        var info = [
            billIDUserInfoKey: billID.uuidString,
            routeUserInfoKey: routeURL(for: billID).absoluteString
        ]
        info[revisionUserInfoKey] = revision
        return info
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
        let revision = userInfo[Self.revisionUserInfoKey] as? String
        switch response.actionIdentifier {
        case Self.markPaidActionIdentifier:
            await performQuickAction(.markPaid(billID: billID, revision: revision))
            return
        case Self.markDoneActionIdentifier:
            await performQuickAction(.markDone(billID: billID, revision: revision))
            return
        case Self.fillAmountActionIdentifier:
            let text = (response as? UNTextInputNotificationResponse)?.userText ?? ""
            await performQuickAction(.fillAmount(billID: billID, text: text, revision: revision))
            return
        default:
            break
        }
        if let route = Self.route(forNotificationAction: response.actionIdentifier, billID: billID) {
            // “确认已还清”也只生成路由；真正写账仍需用户在 App 内点保存。
            navigation?.handle(route)
        } else if [Self.snoozeActionIdentifier, Self.snoozeTomorrowActionIdentifier].contains(response.actionIdentifier) {
            let tomorrow = response.actionIdentifier == Self.snoozeTomorrowActionIdentifier
            let scheduled = await scheduleSnooze(
                for: billID,
                from: response.notification.request.content,
                tomorrow: tomorrow
            )
            if !scheduled { navigation?.showMessage("延后提醒失败，请稍后重试。") }
        }
    }

    /// 执行后推一条结果通知（成功可撤销 / 失败说明原因），用户不用打开 App 就知道办好了没有。
    func performQuickAction(_ action: QuickAction) async {
        guard let quickActionPerformer else { return }
        let generation = clearGeneration
        let receiptID = UUID()
        switch action {
        case .markPaid(let id, _), .markDone(let id, _), .fillAmount(let id, _, _):
            pendingReceipts[receiptID] = id
        case .undo(let token):
            pendingReceipts[receiptID] = BillQuickActions.UndoToken(encoded: token)?.billID
        }
        defer { pendingReceipts[receiptID] = nil }
        let result = await quickActionPerformer(action)
        guard generation == clearGeneration else { return }
        let privacy = preferencesProvider().privacyMode
        let content = UNMutableNotificationContent()
        content.title = result.title
        content.body = privacy == .hideNameAndAmount ? result.privateBody : result.body
        if let token = result.undoToken {
            content.categoryIdentifier = Self.undoCategoryIdentifier
            content.userInfo[Self.undoTokenUserInfoKey] = token
        }
        if let billID = result.billID {
            content.userInfo[Self.billIDUserInfoKey] = billID.uuidString
            content.userInfo[Self.routeUserInfoKey] = Self.routeURL(for: billID).absoluteString
        }
        let request = UNNotificationRequest(
            identifier: Self.confirmationIdentifierPrefix + receiptID.uuidString,
            content: content,
            trigger: nil
        )
        _ = await enqueueMutation { [self] in
            guard generation == clearGeneration, result.billID == nil || pendingReceipts[receiptID] == result.billID else { return }
            _ = try? await addIfActive(request, for: nil)
            if result.billID != nil, pendingReceipts[receiptID] == nil {
                center.removePending(ids: [request.identifier])
                center.removeDelivered(ids: [request.identifier])
            }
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

    func scheduleSnooze(for billID: UUID, from source: UNNotificationContent, tomorrow: Bool = false) async -> Bool {
        let scheduled = await enqueueMutation { [self] in
            let bills = openBillsProvider?()
            let bill = bills?.first { $0.billID == billID }
            let current = now()
            guard bills == nil || bill != nil,
                  let nextDay = calendar.date(byAdding: .day, value: 1, to: current) else { return false }
            // 写死完整送达时刻：时间间隔触发器读出来总是「现在 + 1 小时」，隐私重写时重新加入还会从头计时。
            let date = tomorrow
                ? bill.flatMap {
                    calendar.date(bySettingHour: $0.reminderHour, minute: $0.reminderMinute, second: 0, of: nextDay)
                } ?? nextDay
                : current.addingTimeInterval(3_600)
            let content: UNNotificationContent
            if let bill, let bills {
                content = snoozeContent(for: bill, at: date, among: bills)
            } else {
                let canReuseText = openBillsProvider == nil && calendar.isDate(date, inSameDayAs: current)
                content = snoozeContent(
                    for: billID, from: source,
                    privacy: canReuseText ? preferencesProvider().privacyMode : .hideNameAndAmount
                )
            }
            let request = UNNotificationRequest(
                identifier: Self.snoozeIdentifier(for: billID), content: content, trigger: trigger(at: date)
            )
            let fire = fireDate(of: request.trigger)
            if let bill, let fire,
               let ordinary = plans(for: bill).first(where: { $0.kind != .overdue && $0.fireDate == fire }),
               await center.pendingRequests().contains(where: { $0.identifier == ordinary.identifier && confirms($0, for: ordinary) }) {
                center.removePending(ids: [request.identifier])
                queueRevision &+= 1
                return true
            }
            do {
                guard try await addIfActive(request, for: billID) else { return false }
                queueRevision &+= 1
                let pending = await center.pendingRequests()
                let confirmed = pending.contains {
                    $0.identifier == request.identifier && fireDate(of: $0.trigger) == fire
                        && $0.content.title == content.title && $0.content.body == content.body
                        && $0.content.categoryIdentifier == content.categoryIdentifier
                        && $0.content.userInfo[Self.revisionUserInfoKey] as? String == content.userInfo[Self.revisionUserInfoKey] as? String
                }
                if confirmed, bills == nil, let fire {
                    let prefix = Self.identifier(for: billID, suffix: "od")
                    let earlier = pending.filter {
                        $0.identifier.hasPrefix(prefix) && (fireDate(of: $0.trigger) ?? .distantFuture) <= fire
                    }
                    if !earlier.isEmpty { center.removePending(ids: earlier.map(\.identifier)) }
                }
                return confirmed
            } catch {
                return false
            }
        }.value
        if scheduled, let bills = openBillsProvider?() { _ = await reconcile(bills) }
        return scheduled
    }

    private func snoozeContent(
        for bill: BillReminderSnapshot,
        at date: Date,
        among bills: [BillReminderSnapshot]
    ) -> UNNotificationContent {
        let privacy = preferencesProvider().privacyMode
        let dueDay = calendar.startOfDay(for: bill.dueDate)
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: dueDay).day ?? 0
        let needsAmount = bill.amountPending && !bill.isReminderItem && days > (bill.reminderOffsets.max() ?? 0)
        let occasion: NotificationContentFormatter.Occasion = if days < 0 {
            .overdue(days: -days)
        } else if needsAmount {
            .fillAmount(chase: 1)
        } else {
            .preDue(
                month: calendar.component(.month, from: dueDay), day: calendar.component(.day, from: dueDay), daysUntil: days
            )
        }
        let text = NotificationContentFormatter.content(
            billName: bill.cardName,
            remainingAmount: bill.remainingAmount,
            amountPending: bill.amountPending,
            occasion: occasion,
            privacy: privacy,
            isReminderItem: bill.isReminderItem
        )
        return request(for: ReminderPlan(
            billID: bill.billID,
            kind: days < 0 ? .overdue : needsAmount ? .fillAmount : .preDue,
            identifier: Self.identifier(for: bill.billID, suffix: "day.\(days)"),
            fireDate: date,
            title: text.title,
            body: text.body,
            badge: BadgeCounter.count(at: date, dueDates: bills.map(\.dueDate), calendar: calendar),
            isReminderItem: bill.isReminderItem,
            isAmountPending: bill.amountPending,
            revision: bill.revision
        ), privacy: privacy).content
    }

    private func snoozeContent(
        for billID: UUID,
        from source: UNNotificationContent,
        privacy: NotificationPrivacyMode
    ) -> UNNotificationContent {
        let text = NotificationContentFormatter.snooze(sourceTitle: source.title, sourceBody: source.body, privacy: privacy)
        let content = UNMutableNotificationContent()
        content.title = text.title
        content.body = text.body
        content.sound = source.sound
        Self.copyPresentation(from: source, to: content)
        // 延后后仍保留原来的按钮（已还清 / 填写金额 / 已办）。
        content.categoryIdentifier = source.categoryIdentifier.isEmpty
            ? Self.notificationCategoryIdentifier : source.categoryIdentifier
        content.userInfo = Self.userInfo(for: billID, revision: source.userInfo[Self.revisionUserInfoKey] as? String)
        content.userInfo[Self.privacyUserInfoKey] = privacy.rawValue
        return content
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
