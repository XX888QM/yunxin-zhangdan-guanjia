import SwiftData
import SwiftUI
import UIKit
import UserNotifications

/// 默认提醒设置，存 UserDefaults，新建账单时自动带上。
enum ReminderDefaults {
    static let offsetKey = "defaultReminderOffset"
    static let hourKey = "defaultReminderHour"
    static let minuteKey = "defaultReminderMinute"

    /// UI 测试可切到专用 suite；生产为 `.standard`。
    nonisolated(unsafe) static var store: UserDefaults = .standard

    static var offset: Int { store.object(forKey: offsetKey) as? Int ?? 3 }
    static var hour: Int { store.object(forKey: hourKey) as? Int ?? 9 }
    static var minute: Int { store.object(forKey: minuteKey) as? Int ?? 0 }
}

/// 「我的 → 通知」：通知状态、待发送的提醒、默认提醒、逾期提醒、通知内容、通知快捷操作。
/// 整页只调用 NotificationCoordinator.reconcile()，不手动增删任何通知。
struct ReminderSettingsView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Query private var bills: [Bill]
    @Query private var plans: [BillPlan]
    @ObservedObject var notificationScheduler: NotificationScheduler

    @AppStorage(ReminderDefaults.offsetKey) private var offset = 3
    @AppStorage(ReminderDefaults.hourKey) private var hour = 9
    @AppStorage(ReminderDefaults.minuteKey) private var minute = 0
    @AppStorage(NotificationPreferences.overdueFrequencyKey) private var overdueFrequencyRaw =
        OverdueReminderFrequency.dailyOnce.rawValue
    @AppStorage(NotificationPreferences.privacyModeKey) private var privacyModeRaw =
        NotificationPrivacyMode.hideAmount.rawValue

    @State private var notificationStatus: UNAuthorizationStatus?
    @State private var authorizationRevision = 0
    @State private var badgeSetting: UNNotificationSetting = .notSupported
    @State private var alertSetting: UNNotificationSetting = .notSupported
    @State private var upcoming: [UpcomingBillReminder]?
    @State private var latestReport: NotificationReconcileReport?
    @State private var isUpdating = false
    @State private var updateGeneration = 0
    @State private var defaultsEdited = false
    @State private var showsApplyConfirmation = false
    @State private var pendingSync: (count: Int, defaults: String)?
    @State private var message: String?

    private var overdueFrequency: Binding<OverdueReminderFrequency> {
        Binding(
            get: { OverdueReminderFrequency(rawValue: overdueFrequencyRaw) ?? .dailyOnce },
            set: { newValue in
                guard newValue.rawValue != overdueFrequencyRaw else { return }
                overdueFrequencyRaw = newValue.rawValue
                schedulePreferenceReconcile()
            }
        )
    }

    private var privacyMode: Binding<NotificationPrivacyMode> {
        Binding(
            get: { NotificationPrivacyMode(rawValue: privacyModeRaw) ?? .hideAmount },
            set: { newValue in
                let current = NotificationPrivacyMode(rawValue: privacyModeRaw) ?? .hideAmount
                guard newValue != current else { return }
                privacyModeRaw = newValue.rawValue
                // 顺序不能动：先要求清掉已送达的旧通知，再对账。
                if newValue.hidesMore(than: current) {
                    WidgetSnapshotStore.clear()
                    notificationScheduler.requestDeliveredPurgeForPrivacyChange()
                }
                schedulePreferenceReconcile()
            }
        )
    }

    private var timeBinding: Binding<Date> {
        Binding(
            get: { Calendar.current.date(from: DateComponents(hour: hour, minute: minute)) ?? Date() },
            set: {
                let components = Calendar.current.dateComponents([.hour, .minute], from: $0)
                hour = components.hour ?? 9
                minute = components.minute ?? 0
            }
        )
    }

    private var preview: (title: String, body: String) {
        NotificationContentFormatter.preview(
            privacy: NotificationPrivacyMode(rawValue: privacyModeRaw) ?? .hideAmount
        )
    }

    private var upcomingRows: [(reminder: UpcomingBillReminder, bill: Bill)] {
        guard let notificationStatus else { return [] }
        return Self.visibleRows(upcoming ?? [], bills: bills, authorization: notificationStatus)
    }

    static func visibleRows(
        _ reminders: [UpcomingBillReminder], bills: [Bill], authorization: UNAuthorizationStatus, now: Date = Date()
    ) -> [(reminder: UpcomingBillReminder, bill: Bill)] {
        guard authorization.isAuthorized else { return [] }
        let byID = Dictionary(bills.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return reminders.compactMap { reminder in
            guard reminder.fireDate > now, let bill = byID[reminder.billID], bill.isOpen else { return nil }
            return (reminder, bill)
        }
    }

    private var missingDueBills: [Bill] {
        let missing = notificationScheduler.missingDueDays
        guard !missing.isEmpty else { return [] }
        let now = Date()
        return bills.filter { $0.isOpen && (missing[$0.id] ?? .distantPast) > now }.sorted { $0.dueDate < $1.dueDate }
    }

    private var plansToUpdateCount: Int {
        PlanReminderBulkUpdate.plansNeedingUpdate(plans, offset: offset, hour: hour, minute: minute).count
    }

    private var defaultsText: String {
        "\(offset == 0 ? "当天" : "提前\(offset)天") \(String(format: "%02d:%02d", hour, minute))"
    }

    private var refreshDates: [Date] {
        let times = (upcoming ?? []).map(\.fireDate) + Array(notificationScheduler.missingDueDays.values)
        return [.distantPast] + times.sorted()
    }

    var body: some View {
        TimelineView(.explicit(refreshDates)) { _ in
            settingsForm
        }
    }

    private var settingsForm: some View {
        Form {
            permissionSection
            attentionSection
            defaultReminderSection
            overdueSection
            privacySection
            Section {
                DisclosureGroup("通知快捷操作") {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("长按或下拉通知可查看可用操作。")
                        Text("「记录全额还款」按剩余应还金额记录还款，不会实际扣款。")
                        Text("「填写金额」可直接录入本期金额。")
                        Text("「标记为已办理」用于确认年检、续费等事项已完成。")
                        Text("以上操作在设备解锁后即可修改账单，无需通过应用锁。全额还款和办理记录可在结果通知中撤销。若需限制锁屏操作，请在系统设置中关闭本应用的锁屏通知。")
                            .foregroundStyle(AppStyle.secondary)
                        Text("「1 小时后提醒」和「明天再提醒」可延后提醒。「打开账单」可查看详情，仍受应用锁保护。")
                    }
                    .font(.subheadline)
                }
                .accessibilityIdentifier("notification.settings.actionsHelp")
            }
        }
        .appListStyle()
        .navigationTitle("通知")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: notificationScheduler.queueRevision) {
            guard scenePhase == .active else { return }
            latestReport = notificationScheduler.lastReconcileReport
            if !isUpdating { Task { await refreshUpcoming() } }
        }
        .task(id: scenePhase == .active ? authorizationRevision : nil) {
            // 从系统设置回来时更新权限，并重新对账（串行，结束后刷新结果和待发列表），不留打开前的失败结果。
            notificationStatus = nil
            upcoming = nil
            latestReport = nil
            guard scenePhase == .active else { return }
            await refreshNotificationStatus()
            guard !Task.isCancelled else { return }
            schedulePreferenceReconcile()
        }
        .onChange(of: offset) { defaultsEdited = true }
        .onChange(of: hour) { defaultsEdited = true }
        .onChange(of: minute) { defaultsEdited = true }
        .alert(
            "同步现有账单的提醒？",
            isPresented: $showsApplyConfirmation
        ) {
            Button("同步") { applyDefaultsToExistingPlans() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将 \(plansToUpdateCount) 笔账单的首次提醒改为\(defaultsText)，保留之后的提醒日期。金额和到期日不变，已停止的账单不受影响。\n\n若今天的新提醒时间已过，今日尚未发送的到期提醒将保留原定时间。")
        }
        .alert(
            "同步提醒",
            isPresented: Binding(
                get: { message != nil },
                set: { if !$0 { message = nil } }
            )
        ) {
            Button("确定", role: .cancel) {}
        } message: {
            Text(message ?? "")
        }
    }

    // MARK: - ① 通知状态

    private var permissionSection: some View {
        Section {
            HStack(alignment: .top, spacing: 12) {
                AppIconTile(statusSymbol, color: statusTint, size: 40)
                VStack(alignment: .leading, spacing: 6) {
                    Text(statusHeadline)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(AppStyle.ink)
                        .accessibilityIdentifier(notificationStatus == .denied
                            ? "settings.notification.denied"
                            : "settings.notification.status")
                    Text(statusDetail)
                        .font(.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(AppStyle.secondary)
                        .accessibilityIdentifier("notification.settings.nextSummary")
                }
            }
            .padding(.vertical, 6)

            switch notificationStatus {
            case .notDetermined:
                Button("开启通知") { enableNotifications() }
                    .buttonStyle(PrimaryButtonStyle())
                    .accessibilityIdentifier("settings.notification.enable")
            case .denied:
                Button("前往设置") { openNotificationSettings() }
                    .buttonStyle(PrimaryButtonStyle())
                    .accessibilityIdentifier("settings.notification.openSystemSettings")
            default:
                EmptyView()
            }

            if notificationStatus?.isAuthorized == true, alertSetting == .disabled {
                Button {
                    openNotificationSettings()
                } label: {
                    LabeledContent {
                        Text("前往设置")
                    } label: {
                        Text("通知横幅已关闭")
                            .foregroundStyle(AppStatusColor.soon)
                    }
                }
                .accessibilityIdentifier("settings.notification.alertOff")
            }

            if notificationStatus?.isAuthorized == true, badgeSetting != .enabled {
                Button {
                    openNotificationSettings()
                } label: {
                    LabeledContent {
                        Text("前往设置")
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("应用角标未开启").foregroundStyle(AppStyle.ink)
                            Text("角标显示逾期和今日到期的未结账单数。")
                                .font(.footnote)
                                .foregroundStyle(AppStyle.secondary)
                        }
                    }
                }
                .accessibilityIdentifier("settings.notification.badgeOff")
            }
        }
    }

    private var statusHeadline: String {
        switch notificationStatus {
        case nil: "正在核对通知权限"
        case .provisional, .ephemeral: "通知已获临时授权"
        case let status?: "通知\(status.title)"
        }
    }

    private var statusSymbol: String {
        switch notificationStatus {
        case .denied: "bell-off"
        case nil, .notDetermined: "bell"
        default: alertSetting == .disabled ? "triangle-alert" : "bell-ring"
        }
    }

    private var statusTint: Color {
        switch notificationStatus {
        case .denied: AppStatusColor.overdue
        case .notDetermined: AppStatusColor.soon
        case .authorized: alertSetting == .disabled ? AppStatusColor.soon : AppStatusColor.paid
        default: .secondary
        }
    }

    private var statusDetail: String {
        switch notificationStatus {
        case nil:
            return "正在读取系统通知设置…"
        case .denied:
            return "系统已停用提醒，账单记录不受影响。"
        case .notDetermined:
            return "允许通知后，可安排到期前和到期当天的提醒。"
        default:
            guard !isUpdating, upcoming != nil else { return "正在核对提醒安排…" }
            guard let next = upcomingRows.first else {
                return bills.contains(where: \.isOpen)
                    ? "专注模式和通知摘要可能影响提醒的显示时间。"
                    : "添加账单后，应用将自动安排提醒。"
            }
            return "下一条提醒：\(Self.timeText(next.reminder.fireDate))\(BeijingTime.isLocal ? "" : "（北京时间）")"
        }
    }

    // MARK: - ② 待发送的提醒

    @ViewBuilder
    private var attentionSection: some View {
        let missing = missingDueBills
        // 只因没授权而失败的旧结果：现在已经授权了，等重新对账的新结果。
        let report = latestReport.flatMap { (!$0.isSuccessful || $0.isAtCapacity) && !$0.failedOnlyForAuthorization ? $0 : nil }
        let showsReport = notificationStatus?.isAuthorized == true && (report != nil || !missing.isEmpty)
        if notificationScheduler.lostSnooze || notificationScheduler.hasUnverifiedDelivery || showsReport {
            Section {
                if notificationScheduler.hasUnverifiedDelivery {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(Self.deliveryNotice)
                            .foregroundStyle(AppStatusColor.overdue)
                        Button("关闭提示") { notificationScheduler.acknowledgeUnverifiedDelivery() }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("关闭未确认送达提示")
                    }
                    .accessibilityIdentifier("notification.settings.unverifiedDelivery")
                }
                if notificationScheduler.lostSnooze {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("部分延后提醒无法按新设置隐藏信息，已取消。请核对「待办」中的账单。")
                            .foregroundStyle(AppStatusColor.overdue)
                        Button("关闭提示") { notificationScheduler.acknowledgeLostSnooze() }
                            .buttonStyle(.borderless)
                    }
                    .accessibilityIdentifier("notification.settings.lostSnooze")
                }
                if showsReport {
                    if !missing.isEmpty {
                        missingDueLink(missing)
                    }
                    if let report {
                        reportText(report)
                            .font(.subheadline)
                        if !report.isSuccessful {
                            Button(isUpdating ? "正在安排提醒…" : "重新安排提醒") {
                                schedulePreferenceReconcile()
                            }
                            .disabled(isUpdating)
                            .accessibilityIdentifier("notification.settings.reconcile")
                        }
                    }
                }
            } header: {
                Text("需要处理")
            }
        }
    }

    private func missingDueLink(_ missing: [Bill]) -> some View {
        NavigationLink {
            MissingDueRemindersPage(scheduler: notificationScheduler)
        } label: {
            Label {
                Text("\(missing.count) 笔账单未安排到期当天提醒")
                    .font(.headline)
            } icon: {
                AppIcon("triangle-alert")
            }
            .foregroundStyle(AppStatusColor.soon)
        }
        .accessibilityIdentifier("notification.settings.missingDue")
    }

    private struct MissingDueRemindersPage: View {
        let scheduler: NotificationScheduler

        var body: some View {
            MissingDueRemindersContent(scheduler: scheduler)
        }
    }

    /// 详情页独立观察权限和队列。导航后父页面可能暂停刷新，不能复用进入时的列表。
    private struct MissingDueRemindersContent: View {
        @Environment(\.scenePhase) private var phase
        @Environment(\.openURL) private var openURL
        @Query private var bills: [Bill]
        @ObservedObject var scheduler: NotificationScheduler
        @State private var authorization: UNAuthorizationStatus?

        var body: some View {
            let missing = scheduler.missingDueDays
            TimelineView(.explicit([.distantPast] + missing.values.sorted())) { _ in
                List {
                    if phase != .active || authorization == nil {
                        ProgressView("正在核对提醒安排")
                    } else if let authorization, authorization.isAuthorized {
                        let now = Date()
                        let open = bills.filter { $0.isOpen && (missing[$0.id] ?? .distantPast) > now }
                        if open.isEmpty { Text("暂无缺少到期当天提醒的账单") }
                        ForEach(open.sorted { $0.dueDate < $1.dueDate }) { bill in
                            NavigationLink {
                                BillOccurrenceDetailView(bill: bill, notificationScheduler: scheduler)
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(bill.homeName).font(.headline)
                                    Text(AppFormat.dueDate(bill.dueDate) + " 到期")
                                        .font(.subheadline).foregroundStyle(AppStyle.secondary)
                                }
                            }
                        }
                    } else {
                        Text("通知已关闭，无法发送提醒。")
                            .foregroundStyle(AppStatusColor.overdue)
                            .accessibilityIdentifier("notification.settings.queue.off")
                        if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                            Button("前往设置") { openURL(url) }
                        }
                    }
                }
                .appListStyle()
            }
            .navigationTitle("缺少到期当天提醒")
            .task(id: phase == .active ? scheduler.queueRevision : nil) {
                guard phase == .active else {
                    authorization = nil
                    return
                }
                let status = await scheduler.authorizationStatus()
                guard !Task.isCancelled else { return }
                authorization = status
            }
        }
    }

    @ViewBuilder
    private func reportText(_ report: NotificationReconcileReport) -> some View {
        if !report.isSuccessful {
            Text("未能完成提醒更新，请重新安排提醒。")
                .foregroundStyle(AppStatusColor.overdue)
                .accessibilityIdentifier("notification.settings.reconcileFailed")
        } else if report.isAtCapacity {
            // 只看 report.isAtCapacity：shouldPresentCapacityWarning 会写 UserDefaults，不能在这里调。
            Text("近 \(NotificationReconcileReport.nearTermDays) 天内有 \(report.nearTermUncoveredBillCount) 笔账单暂未安排提醒或缺少到期当天提醒。请在「待办」中核对到期日期。")
                .foregroundStyle(AppStatusColor.soon)
                .accessibilityIdentifier("notification.settings.capacity")
        }
    }

    // MARK: - ③ 默认提醒

    private var defaultReminderSection: some View {
        Section {
            Picker("提前天数", selection: $offset) {
                ForEach(0...10, id: \.self) { day in
                    Text(day == 0 ? "当天" : "提前\(day)天").tag(day)
                }
            }
            .accessibilityIdentifier("defaultReminder.offset")
            DatePicker("提醒时间", selection: timeBinding, displayedComponents: .hourAndMinute)
                .accessibilityIdentifier("defaultReminder.time")
            if !BeijingTime.isLocal {
                Text("提醒按北京时间发出。").font(.subheadline).foregroundStyle(AppStyle.secondary)
            }
            if let pendingSync {
                ProgressView("正在核对 \(pendingSync.count) 笔账单的提醒安排…")
            } else if defaultsEdited, plansToUpdateCount > 0 {
                Button {
                    showsApplyConfirmation = true
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("同步至现有 \(plansToUpdateCount) 笔账单")
                        Text(defaultsText)
                            .font(.subheadline)
                            .monospacedDigit()
                            .foregroundStyle(AppStyle.secondary)
                    }
                }
                .accessibilityLabel("同步至现有 \(plansToUpdateCount) 笔账单，\(defaultsText)")
                .accessibilityIdentifier("defaultReminder.applyToExisting")
            }
        } header: {
            Text("默认提醒")
        } footer: {
            Text("新建账单使用此设置。选择提前提醒时，也会安排到期当天的提醒。修改后可同步至现有账单。")
        }
    }

    // MARK: - ④ 逾期提醒

    private var overdueSection: some View {
        Section {
            Picker("提醒频率", selection: overdueFrequency) {
                ForEach(OverdueReminderFrequency.allCases, id: \.self) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("notification.settings.overdueFrequency")
            .accessibilityValue(
                (OverdueReminderFrequency(rawValue: overdueFrequencyRaw) ?? .dailyOnce).title
            )
            if overdueFrequencyRaw == OverdueReminderFrequency.off.rawValue {
                Text("关闭后，逾期账单将不再提醒。")
                    .foregroundStyle(AppStatusColor.overdue)
                    .accessibilityIdentifier("notification.settings.overdueOffWarning")
            }
        } header: {
            Text("逾期提醒")
        } footer: {
            Text("此设置不影响到期前和到期当天的提醒。")
        }
    }

    // MARK: - ⑤ 通知内容

    private var privacySection: some View {
        Section {
            Picker("显示方式", selection: privacyMode) {
                ForEach(NotificationPrivacyMode.allCases, id: \.self) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("notification.settings.privacyMode")
            .accessibilityValue(
                (NotificationPrivacyMode(rawValue: privacyModeRaw) ?? .hideAmount).title
            )
            HStack(alignment: .top, spacing: 12) {
                AppIconTile("bell", size: 34)
                VStack(alignment: .leading, spacing: 4) {
                    Text("通知预览").font(.footnote).foregroundStyle(AppStyle.secondary)
                    Text(preview.title).font(.headline)
                    Text(preview.body).font(.subheadline).foregroundStyle(AppStyle.secondary)
                }
            }
            .padding(.vertical, 6)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("notification.settings.preview")
        } header: {
            Text("通知内容")
        } footer: {
            Text("小组件也使用此显示方式。改为隐藏更多信息时，应用会清除通知中心内已送达的本应用通知。")
        }
    }

    // MARK: - 动作

    /// 「11月15日 周六 09:00」；不随系统 12/24 小时制变化。
    static func timeText(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return AppFormat.dueDate(date, calendar: calendar)
            + String(format: " %02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    private func openNotificationSettings() {
        guard let url = URL(string: UIApplication.openNotificationSettingsURLString) else { return }
        openURL(url)
    }

    private func refreshNotificationStatus() async {
        let status = await notificationScheduler.authorizationStatus()
        guard !Task.isCancelled else { return }
        let badge = status.isAuthorized ? await notificationScheduler.badgeSetting() : .notSupported
        let alert = status.isAuthorized ? await notificationScheduler.alertSetting() : .notSupported
        guard !Task.isCancelled else { return }
        notificationStatus = status
        badgeSetting = badge
        alertSetting = alert
    }

    private func refreshUpcoming() async {
        upcoming = await notificationScheduler.upcomingBillReminders(limit: 200)
    }

    private func enableNotifications() {
        notificationStatus = nil
        Task {
            _ = try? await notificationScheduler.requestPermission()
            // 授权后立刻排提醒；UI 测试替身不会触发场景切换，不能只靠回前台兜底。
            authorizationRevision += 1
        }
    }

    private func applyDefaultsToExistingPlans() {
        guard pendingSync == nil else { return }
        do {
            let count = try PlanReminderBulkUpdate.apply(
                offset: offset,
                hour: hour,
                minute: minute,
                to: plans,
                modelContext: modelContext
            )
            defaultsEdited = false
            pendingSync = (count, defaultsText)
            schedulePreferenceReconcile()
        } catch {
            message = "同步失败，账单提醒保持不变，请稍后重试。"
        }
    }

    private static let deliveryNotice = "部分提醒已到预定时间，但无法确认是否送达。请核对「待办」中的账单。"

    static func syncResultText(count: Int, defaults: String, report: NotificationReconcileReport) -> String {
        if report.failedOnlyForAuthorization { return "提醒设置已保存。通知未开启，暂时无法发送提醒。" }
        if !report.isSuccessful { return "提醒设置已保存，但部分提醒未能更新。请重新安排提醒。" }
        if report.isAtCapacity { return "提醒设置已保存。部分账单缺少到期提醒，请查看「需要处理」。" }
        if report.unverifiedDeliveryCount > 0 { return "提醒设置已保存。\(deliveryNotice)" }
        return "已将 \(count) 笔账单的提醒同步为\(defaults)。"
    }

    private func schedulePreferenceReconcile() {
        updateGeneration += 1
        let generation = updateGeneration
        isUpdating = true
        Task {
            // 快速连点：只让最后一次生效
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard generation == updateGeneration else { return }
            let report = await NotificationCoordinator(
                modelContext: modelContext,
                scheduler: notificationScheduler
            ).reconcile()
            guard generation == updateGeneration else { return }
            latestReport = report
            if notificationStatus != nil, let applied = pendingSync {
                pendingSync = nil
                message = Self.syncResultText(count: applied.count, defaults: applied.defaults, report: report)
            }
            await refreshUpcoming()
            guard generation == updateGeneration else { return }
            isUpdating = false
        }
    }
}

/// 兼容旧类型名。
typealias DefaultReminderView = ReminderSettingsView

extension UNAuthorizationStatus {
    var isAuthorized: Bool {
        switch self {
        case .authorized, .provisional, .ephemeral: true
        case .notDetermined, .denied: false
        @unknown default: false
        }
    }

    /// 「我的」行右侧、通知页统一说法：拒绝叫「已关闭」，没问过叫「未开启」。
    var title: String {
        switch self {
        case .notDetermined: "未开启"
        case .denied: "已关闭"
        case .authorized: "已开启"
        case .provisional, .ephemeral: "临时授权"
        @unknown default: "未知"
        }
    }
}
