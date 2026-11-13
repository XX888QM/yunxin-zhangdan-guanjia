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
    let notificationScheduler: NotificationScheduler

    @AppStorage(ReminderDefaults.offsetKey) private var offset = 3
    @AppStorage(ReminderDefaults.hourKey) private var hour = 9
    @AppStorage(ReminderDefaults.minuteKey) private var minute = 0
    @AppStorage(NotificationPreferences.overdueFrequencyKey) private var overdueFrequencyRaw =
        OverdueReminderFrequency.dailyOnce.rawValue
    @AppStorage(NotificationPreferences.privacyModeKey) private var privacyModeRaw =
        NotificationPrivacyMode.hideAmount.rawValue

    @State private var notificationStatus: UNAuthorizationStatus = .notDetermined
    @State private var badgeSetting: UNNotificationSetting = .notSupported
    @State private var alertSetting: UNNotificationSetting = .notSupported
    @State private var isSchedulingTestReminder = false
    @State private var testResult: String?
    @State private var upcoming: [UpcomingBillReminder]?
    @State private var scheduledCount = 0
    @State private var latestReport: NotificationReconcileReport?
    @State private var isUpdating = false
    @State private var updateGeneration = 0
    @State private var defaultsEdited = false
    @State private var showsApplyConfirmation = false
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

    /// 找不到对应账单的提醒（已删除、尚未同步）不显示。
    private var upcomingRows: [(reminder: UpcomingBillReminder, name: String)] {
        let names = Dictionary(bills.map { ($0.id, $0.displayName) }, uniquingKeysWith: { first, _ in first })
        return (upcoming ?? []).compactMap { reminder in
            names[reminder.billID].map { (reminder, $0) }
        }
    }

    private var plansToUpdateCount: Int {
        PlanReminderBulkUpdate.plansNeedingUpdate(plans, offset: offset, hour: hour, minute: minute).count
    }

    private var defaultsText: String {
        "\(offset == 0 ? "当天" : "提前\(offset)天") \(String(format: "%02d:%02d", hour, minute))"
    }

    var body: some View {
        Form {
            permissionSection
            upcomingSection
            defaultReminderSection
            overdueSection
            privacySection
            Section {
                DisclosureGroup("通知快捷操作") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("长按或下拉通知，可使用以下快捷操作：")
                        Text("「已还清」：按剩余应还金额记录一笔还款，完成后发送一条可撤销的结果通知。")
                        Text("「填写金额」：账单出账后，直接在通知中填写本期金额。")
                        Text("「已办」：将年检、续费等到期事项标记为已办理。")
                        Text("「1小时后提醒」：1 小时后再次提醒。")
                        Text("「打开账单」：打开 App 查看该账单。")
                        Text("快捷操作需设备解锁后使用，不经过 App 应用锁；如需限制，可在系统设置中关闭本 App 的锁屏通知。")
                            .foregroundStyle(.secondary)
                    }
                    .font(.subheadline)
                }
                .accessibilityIdentifier("notification.settings.actionsHelp")
            }
        }
        .navigationTitle("通知")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await refreshNotificationStatus()
            schedulePreferenceReconcile()
        }
        .onChange(of: scenePhase) { _, phase in
            // 从系统设置回来时更新权限，并重新对账（串行，结束后刷新结果和待发列表），不留打开前的失败结果。
            guard phase == .active else { return }
            Task {
                await refreshNotificationStatus()
                schedulePreferenceReconcile()
            }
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
            Text("将 \(plansToUpdateCount) 笔账单的最早一次提醒改为\(defaultsText)，其余较晚的提醒保留。金额和还款日不变，已不再继续的账单不受影响。")
        }
        .alert(
            "提示",
            isPresented: Binding(
                get: { message != nil },
                set: { if !$0 { message = nil } }
            )
        ) {
            Button("好", role: .cancel) {}
        } message: {
            Text(message ?? "")
        }
    }

    // MARK: - ① 通知状态

    private var permissionSection: some View {
        Section {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: statusSymbol)
                    .font(.title2)
                    .foregroundStyle(statusTint)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(statusHeadline)
                        .font(.headline)
                        .accessibilityIdentifier(notificationStatus == .denied
                            ? "settings.notification.denied"
                            : "settings.notification.status")
                    Text(statusDetail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("notification.settings.nextSummary")
                }
            }
            .padding(.vertical, 4)

            switch notificationStatus {
            case .notDetermined:
                Button {
                    enableNotifications()
                } label: {
                    Text("开启通知").frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("settings.notification.enable")
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            case .denied:
                Button {
                    openNotificationSettings()
                } label: {
                    Text("前往设置").frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("settings.notification.openSystemSettings")
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            default:
                EmptyView()
            }

            if notificationStatus.isAuthorized, alertSetting == .disabled {
                Button {
                    openNotificationSettings()
                } label: {
                    LabeledContent {
                        Text("前往设置")
                    } label: {
                        Text("横幅已关闭，提醒不会弹出")
                            .foregroundStyle(AppStatusColor.soon)
                    }
                }
                .accessibilityIdentifier("settings.notification.alertOff")
            }

            if notificationStatus.isAuthorized, badgeSetting != .enabled {
                Button {
                    openNotificationSettings()
                } label: {
                    LabeledContent {
                        Text("前往设置")
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("App 图标角标").foregroundStyle(.primary)
                            Text("开启后，App 图标将显示逾期及今日到期的账单数量。")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .accessibilityIdentifier("settings.notification.badgeOff")
            }

            Button {
                scheduleTestReminder()
            } label: {
                Label("发送测试通知", systemImage: "paperplane")
            }
            .disabled(isSchedulingTestReminder)
            .accessibilityIdentifier("settings.notification.test")

            if let testResult {
                Text(testResult)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("settings.notification.testResult")
            }
        } header: {
            Text("通知状态")
        } footer: {
            Text("测试通知约 5 秒后送达，显示内容遵循「通知内容」设置；测试通知不包含快捷操作。")
        }
    }

    private var statusHeadline: String {
        switch notificationStatus {
        case .provisional, .ephemeral: "通知为临时授权"
        default: "通知\(notificationStatus.title)"
        }
    }

    private var statusSymbol: String {
        switch notificationStatus {
        case .denied: "bell.slash.fill"
        case .notDetermined: "bell.badge"
        default: alertSetting == .disabled ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"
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
        case .denied:
            return "App 无法发送还款提醒，账单记录不受影响。"
        case .notDetermined:
            return "开启后，App 将在到期前和到期当天发送提醒。"
        default:
            guard upcoming != nil else { return "正在读取已安排的提醒…" }
            guard let next = upcomingRows.first else { return "暂无待发送的提醒" }
            return "下一条提醒：\(Self.timeText(next.reminder.fireDate)) · \(next.name)"
        }
    }

    // MARK: - ② 待发送的提醒

    private var upcomingSection: some View {
        Section {
            if !notificationStatus.isAuthorized {
                Text("开启通知后，此处将显示待发送的提醒。")
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("notification.settings.next.off")
            } else {
                Text("已安排 \(scheduledCount) 条（系统上限 60 条）")
                    .accessibilityIdentifier("notification.settings.scheduledCount")
                ForEach(Array(upcomingRows.prefix(3).enumerated()), id: \.offset) { _, row in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Self.timeText(row.reminder.fireDate))
                        Text("\(row.name) · \(row.reminder.kind.title)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("notification.settings.next")
                }
                if upcoming != nil, upcomingRows.isEmpty {
                    Text("暂无待发送的提醒")
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("notification.settings.next.empty")
                }
                // 只因没授权而失败的旧结果：现在已经授权了，等重新对账的新结果。
                if let latestReport, !latestReport.failedOnlyForAuthorization {
                    reportText(latestReport)
                    if !latestReport.isSuccessful || latestReport.isAtCapacity {
                        Button("重新安排提醒") {
                            schedulePreferenceReconcile()
                        }
                        .disabled(isUpdating)
                        .accessibilityIdentifier("notification.settings.reconcile")
                    }
                }
                if isUpdating {
                    HStack {
                        ProgressView()
                        Text("正在安排提醒…")
                    }
                    .accessibilityIdentifier("notification.settings.updating")
                }
                DisclosureGroup("关于提醒数量上限") {
                    Text("提醒由系统在本机按时发送，无需联网。系统最多保留 60 条待发送通知，App 优先保证每笔账单至少有一条提醒，再安排重复提醒。长期未打开 App 时，后续提醒可能无法安排，建议每月至少打开一次。专注模式和通知摘要也可能影响提醒的显示。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .accessibilityIdentifier("notification.settings.learnMore")
            }
        } header: {
            Text("待发送的提醒")
        }
    }

    @ViewBuilder
    private func reportText(_ report: NotificationReconcileReport) -> some View {
        if !report.isSuccessful {
            Text("部分提醒未能安排，请点击「重新安排提醒」重试。")
                .foregroundStyle(AppStatusColor.overdue)
                .accessibilityIdentifier("notification.settings.reconcileFailed")
        } else if report.isAtCapacity {
            // 只看 report.isAtCapacity：shouldPresentCapacityWarning 会写 UserDefaults，不能在这里调。
            Text("受系统 60 条上限限制，近 \(NotificationReconcileReport.nearTermDays) 天内有 \(report.nearTermUncoveredBillCount) 笔账单暂未安排提醒。建议在下方「逾期提醒」中降低提醒频率。")
                .foregroundStyle(AppStatusColor.soon)
                .accessibilityIdentifier("notification.settings.capacity")
        } else if report.droppedCount > 0 {
            Text("每笔近期账单均已安排至少一条提醒；另有 \(report.droppedCount) 条重复提醒暂未安排，App 下次打开时将尝试补排。")
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("notification.settings.capacity")
        } else {
            Text("所有提醒均已安排。")
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("notification.settings.reconcileResult")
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
            if defaultsEdited, plansToUpdateCount > 0 {
                Button("将现有 \(plansToUpdateCount) 笔账单同步为：\(defaultsText)") {
                    showsApplyConfirmation = true
                }
                .accessibilityIdentifier("defaultReminder.applyToExisting")
                // 按钮文字一行，放不下时缩小字号而不折行。
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            }
        } header: {
            Text("默认提醒")
        } footer: {
            Text("仅对新建账单生效，修改后可同步至现有账单；到期当天会再次提醒。")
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
            Text("不影响到期前的提醒。")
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
            VStack(alignment: .leading, spacing: 6) {
                Text("预览")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 4) {
                    Text(preview.title).font(.headline)
                    Text(preview.body).font(.subheadline).foregroundStyle(.secondary)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12))
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("notification.settings.preview")
            }
        } header: {
            Text("通知内容")
        } footer: {
            Text("切换为更隐私的方式后，已送达的通知将被清除。")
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
        notificationStatus = await notificationScheduler.authorizationStatus()
        badgeSetting = await notificationScheduler.badgeSetting()
        alertSetting = await notificationScheduler.alertSetting()
    }

    private func refreshUpcoming() async {
        upcoming = await notificationScheduler.upcomingBillReminders(limit: 3)
        scheduledCount = await notificationScheduler.scheduledBillReminderCount()
    }

    private func enableNotifications() {
        Task {
            _ = try? await notificationScheduler.requestPermission()
            await refreshNotificationStatus()
            // 授权后立刻排提醒；UI 测试替身不会触发场景切换，不能只靠回前台兜底。
            schedulePreferenceReconcile()
        }
    }

    private func scheduleTestReminder() {
        guard !isSchedulingTestReminder else { return }
        isSchedulingTestReminder = true
        testResult = nil
        let askedForPermission = notificationStatus == .notDetermined
        Task {
            defer { isSchedulingTestReminder = false }
            do {
                let isAuthorized = try await notificationScheduler.requestPermission()
                await refreshNotificationStatus()
                if askedForPermission, isAuthorized { schedulePreferenceReconcile() }
                guard isAuthorized else {
                    testResult = notificationStatus == .denied
                        ? "通知已关闭，未安排测试通知。请点击「前往设置」开启通知后重试。"
                        : "通知未开启，未安排测试通知。"
                    return
                }

                try await notificationScheduler.scheduleTestNotification()
                let isTemporaryAuthorization = notificationStatus == .provisional
                    || notificationStatus == .ephemeral
                testResult = isTemporaryAuthorization
                    ? "测试通知已安排，约 5 秒后将静默送达通知中心（无声音、无横幅）。如需正常弹出，请在系统设置中将本 App 的通知改为「立即传送」。"
                    : "测试通知已安排，约 5 秒后送达。如未显示，请在系统设置中检查本 App 的通知、横幅及专注模式。"
            } catch {
                await refreshNotificationStatus()
                testResult = "测试通知安排失败，请检查通知权限后重试。"
            }
        }
    }

    private func applyDefaultsToExistingPlans() {
        do {
            let count = try PlanReminderBulkUpdate.apply(
                offset: offset,
                hour: hour,
                minute: minute,
                to: plans,
                modelContext: modelContext
            )
            defaultsEdited = false
            message = "已将 \(count) 笔账单的提醒同步为\(defaultsText)。"
            schedulePreferenceReconcile()
        } catch {
            message = "同步失败，账单提醒保持不变，请稍后重试。"
        }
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
            await refreshUpcoming()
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
