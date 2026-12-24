import SwiftData
import SwiftUI
import UIKit
import UserNotifications

struct SettingsView: View {
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    @ObservedObject var session: AppSession
    let notificationScheduler: NotificationScheduler

    @State private var notificationStatus: UNAuthorizationStatus?
    @State private var message: String?
    @State private var isUpdatingFaceID = false
    @AppStorage(ElderMode.key) private var elderMode = false
    @AppStorage(AppTheme.storageKey) private var appTheme = AppTheme.system.rawValue

    var body: some View {
        NavigationStack {
            Form {
                reminderAndDataSection
                appearanceAndSecuritySection
                toolsSection
                feedbackSection

                Section {
                } footer: {
                    VStack(spacing: 5) {
                        Text("云鑫账单管家 \(Bundle.main.marketingVersion)")
                            .accessibilityIdentifier("settings.version")
                        Text("陕ICP备2025060958号-13A")
                            .accessibilityIdentifier("settings.filing")
                    }
                    .font(.footnote)
                    .foregroundStyle(AppStyle.secondary)
                    .frame(maxWidth: .infinity)
                    .multilineTextAlignment(.center)
                }
            }
            .appListStyle()
            .contentMargins(.bottom, 88, for: .scrollContent)
            .navigationTitle("我的")
            .onAppear { refreshNotificationStatus() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { refreshNotificationStatus() }
            }
            .alert(
                "应用锁",
                isPresented: Binding(
                    get: { message != nil },
                    set: { if !$0 { message = nil } }
                )
            ) {
                Button("确定", role: .cancel) {}
            } message: {
                Text(message ?? "")
                    .accessibilityIdentifier("settings.message")
            }
        }
    }

    private var reminderAndDataSection: some View {
        Section {
            NavigationLink {
                ReminderSettingsPage(notificationScheduler: notificationScheduler)
            } label: {
                HStack(spacing: 14) {
                    AppIconTile("bell", color: AppStyle.accent, size: 40)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("通知").font(.headline)
                        if let notificationStatus {
                            Text(notificationStatus.title)
                                .foregroundStyle(notificationStatusTint(notificationStatus))
                                .font(.subheadline)
                        }
                    }
                }
                .padding(.vertical, 4)
            }
            .accessibilityIdentifier("settings.defaultReminder")

            NavigationLink {
                BackupSettingsView(session: session, notificationScheduler: notificationScheduler)
            } label: {
                HStack(spacing: 14) {
                    AppIconTile("hard-drive", color: AppStyle.accent, size: 40)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("备份与恢复").font(.headline)
                        backupStatusText.font(.subheadline)
                    }
                }
                .padding(.vertical, 4)
            }
            .accessibilityIdentifier("settings.backup")
        }
    }

    private func notificationStatusTint(_ status: UNAuthorizationStatus) -> Color {
        switch status {
        case .authorized: AppStatusColor.paid
        case .denied: AppStatusColor.overdue
        case .notDetermined: AppStatusColor.soon
        default: .secondary
        }
    }

    private var backupStatusText: Text {
        guard let last = session.lastSuccessfulBackupAt else {
            return Text("尚未备份").foregroundStyle(AppStatusColor.soon)
        }
        let calendar = Calendar.current
        let days = calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: last),
            to: calendar.startOfDay(for: Date())
        ).day ?? 0
        let text = switch days {
        case ...0: "今天"
        case 1: "昨天"
        default: "\(days) 天前"
        }
        return Text("上次备份：\(text)").foregroundStyle(AppStyle.secondary)
    }

    private var appearanceAndSecuritySection: some View {
        Section("外观与安全") {
            Picker("主题", selection: $appTheme) {
                ForEach(AppTheme.allCases, id: \.rawValue) { theme in
                    Text(theme.title).tag(theme.rawValue)
                }
            }
            .accessibilityIdentifier("settings.theme")

            Toggle("大字模式", isOn: $elderMode)
                .accessibilityHint("放大应用内的文字和按钮")
                .accessibilityIdentifier("settings.elderMode")

            Toggle(isOn: Binding(
                get: { session.faceIDEnabled },
                set: { updateFaceID(enabled: $0) }
            )) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("应用锁")
                    Text("打开应用时验证面容 ID、触控 ID 或设备密码。")
                        .font(.footnote)
                        .foregroundStyle(AppStyle.secondary)
                }
            }
            .disabled(isUpdatingFaceID)
            .accessibilityIdentifier("settings.faceID")
        }
    }

    private var toolsSection: some View {
        Section("工具") {
            NavigationLink {
                InterestFreeReferenceView()
            } label: {
                Label { Text("刷卡免息参考") } icon: { AppIcon("credit-card", size: 20) }
            }
            .accessibilityIdentifier("settings.interestFree")
        }
    }

    private var feedbackSection: some View {
        Section {
            Button {
                if let url = URL(string: "https://apps.apple.com/app/id6790917944?action=write-review") {
                    openURL(url)
                }
            } label: {
                Label { Text("在 App Store 评分") } icon: { AppIcon("star", size: 20) }
            }
            .accessibilityIdentifier("settings.rate")

            if let appURL = URL(string: "https://apps.apple.com/app/id6790917944") {
                ShareLink(
                    item: appURL,
                    message: Text("「云鑫账单管家」支持在本机记录信用卡、房租和水电等账单，并设置到期提醒。")
                ) {
                    Label { Text("推荐给朋友") } icon: { AppIcon("share-2", size: 20) }
                }
                .accessibilityIdentifier("settings.share")
            }

            Button {
                var components = URLComponents()
                components.scheme = "mailto"
                components.path = "yunxin@yunxinzc.com"
                components.queryItems = [URLQueryItem(name: "subject", value: "云鑫账单管家反馈")]
                if let url = components.url {
                    openURL(url)
                }
            } label: {
                Label { Text("意见反馈") } icon: { AppIcon("mail", size: 20) }
            }
            .accessibilityIdentifier("settings.feedback")

            NavigationLink {
                PrivacyPolicyView()
            } label: {
                Label { Text("隐私政策") } icon: { AppIcon("shield-check", size: 20) }
            }
            .accessibilityIdentifier("settings.privacy")
        } header: {
            Text("关于与反馈")
        } footer: {
            Text("反馈邮件不会自动附带账单数据。")
        }
    }

    private func refreshNotificationStatus() {
        Task {
            notificationStatus = await notificationScheduler.authorizationStatus()
        }
    }

    private func updateFaceID(enabled: Bool) {
        message = nil
        guard enabled else {
            session.disableFaceID()
            return
        }

        isUpdatingFaceID = true
        Task {
            defer { isUpdatingFaceID = false }
            let result = await session.enableAppLock()
            if !result.isSuccess {
                switch result {
                case .cancelled:
                    message = "已取消，应用锁未开启。"
                case .failed(let text), .unavailable(let text):
                    message = text
                case .success:
                    break
                }
            }
        }
    }
}

func fileOperationFailureMessage(_ error: Error, fallback: String) -> String? {
    if error is CancellationError { return nil }
    let error = error as NSError
    if error.domain == NSCocoaErrorDomain,
       error.code == CocoaError.Code.userCancelled.rawValue {
        return nil
    }
    return fallback
}

struct PrivacyPolicyView: View {
    var body: some View {
        List {
            Section("数据存储与使用") {
                Text("无需注册账号，本应用不设服务器。")
                Text("账单数据默认保存在本机。本应用不会主动上传、分享或销售您的数据。")
                Text("应用仅处理您主动提供的信息，包括账单名称、金额、已还金额、最低还款额、日期、备注，以及旧版本中填写过的称呼。")
                Text("您填写的参考信息可能包括手机号、宽带账号、保单号、收款人、账户尾号和自定义内容。界面会隐藏手机号、宽带账号和保单号等信息的部分字符。")
                Text("本应用不连接银行、邮箱或短信，不自动获取账单，不执行支付、还款或转账，也不保存完整银行卡号、卡片安全码、密码或验证码。")
            }

            Section("截图识别") {
                Text("本应用仅在本机识别您选择的图片，不上传或保存图片。")
            }

            Section("备份文件与自动备份") {
                Text("手动导出和自动备份的文件均未加密，可能包含上述账单和参考信息。自动备份仅保存到您选择的文件夹。")
                Text("保存到 iCloud 云盘、邮件或其他服务的文件由相应服务管理。Apple 可能通过 iCloud 将文件同步至您的其他设备。本应用不会自行上传或同步文件。")
            }

            Section("应用锁与通知操作") {
                Text("开启应用锁后，系统使用面容 ID、触控 ID 或设备密码验证身份。面容 ID 或触控 ID 不可用或验证失败时，可使用设备密码。应用锁不用于支付或联网登录。")
                Text("设备解锁后，通知中的「记录全额还款」「填写金额」「标记为已办理」可直接修改账单，无需通过应用锁。如需限制锁屏操作，请在系统设置中关闭本应用的锁屏通知。")
            }

            Section("通知") {
                Text("iOS 在本机安排提醒。逾期后默认每天提醒一次，也可改为每两天一次、每天三次或关闭。专注模式、通知摘要和系统通知设置可能影响显示时间。")
                Text("通知默认显示账单名称并隐藏金额，也可同时隐藏名称和金额。通知和小组件不会显示单独填写的参考信息。请勿在账单名称中填写卡号、手机号等敏感信息。")
                Text("修改设置后，应用会更新受影响的提醒。账单较多时，优先安排近期到期的提醒，其余提醒在后续使用中自动补充。")
            }

            Section("分享与反馈") {
                Text("选择「推荐给朋友」或「意见反馈」后，系统才会打开分享菜单或邮件应用。反馈邮件由您的邮件应用发送，不会自动附带账单数据。")
            }

            Section("数据管理") {
                Text("您可在「我的」中关闭应用锁，在「备份与恢复」中导出或恢复备份，也可清空本机的账单数据。")
            }

            Section("运营者与联系方式") {
                Text("陕西云鑫实业有限公司")
                Text("yunxin@yunxinzc.com").textSelection(.enabled)
            }
        }
        .appListStyle()
        .lineSpacing(4)
        .navigationTitle("隐私政策")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("privacy.policy")
    }
}

@MainActor
enum LocalDataDeletion {
    static func deleteAll(
        bills: [Bill],
        plans: [BillPlan],
        cards: [CreditCard],
        modelContext: ModelContext,
        notificationScheduler: NotificationScheduler,
        afterSave: () -> Void = {}
    ) async throws {
        try await perform(
            billIDs: bills.map(\.id),
            delete: {
                bills.forEach(modelContext.delete)
                plans.forEach(modelContext.delete)
                cards.forEach(modelContext.delete)
            },
            save: { try modelContext.save() },
            rollback: { modelContext.rollback() },
            afterSave: {
                WidgetSnapshotStore.clear()
                afterSave()
            },
            cancelNotifications: { _ in
                await notificationScheduler.cancelAll().value
            }
        )
    }

    static func perform(
        billIDs: [UUID],
        delete: () -> Void,
        save: () throws -> Void,
        rollback: () -> Void,
        afterSave: () -> Void = {},
        cancelNotifications: ([UUID]) async -> Void
    ) async throws {
        delete()
        do {
            try save()
        } catch {
            rollback()
            throw error
        }
        afterSave()
        await cancelNotifications(billIDs)
    }

    static func resetSettings(in defaults: UserDefaults) {
        for key in [
            BudgetPreference.key,
            ReminderDefaults.offsetKey, ReminderDefaults.hourKey, ReminderDefaults.minuteKey,
            NotificationPreferences.overdueFrequencyKey, NotificationPreferences.privacyModeKey,
            RatingPromptPolicy.paidCountKey, RatingPromptPolicy.firstUseKey, RatingPromptPolicy.lastRequestKey,
            AutoBackupService.deviceTagsKey
        ] {
            defaults.removeObject(forKey: key)
        }
    }

    static func removeLegacyStore(activeStore: URL?, legacyDirectory: URL = .applicationSupportDirectory) throws {
        let legacyStore = legacyDirectory.appendingPathComponent("default.store")
        guard let activeStore, activeStore.lastPathComponent == legacyStore.lastPathComponent,
              FileManager.default.fileExists(atPath: activeStore.path),
              activeStore.resolvingSymlinksInPath().path != legacyStore.resolvingSymlinksInPath().path else { return }
        for path in ["", "-wal", "-shm"].map({ legacyStore.path + $0 }) where FileManager.default.fileExists(atPath: path) {
            try FileManager.default.removeItem(atPath: path)
        }
    }
}

private extension Bundle {
    var marketingVersion: String {
        object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"
    }
}

/// 备份时间使用 24 小时制，跨年时补充年份，避免误判备份日期。
enum SettingsDateText {
    static func monthDayTime(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let year = parts.year == calendar.component(.year, from: Date()) ? "" : "\(parts.year ?? 0)年"
        return year + String(format: "%d月%d日 %02d:%02d", parts.month ?? 0, parts.day ?? 0, parts.hour ?? 0, parts.minute ?? 0)
    }
}

/// 刷卡免息参考：按每张信用卡计划的账单日和还款日估算某天刷卡的最长免息天数。
struct InterestFreeReferenceView: View {
    @Query private var plans: [BillPlan]
    @State private var purchaseDate = Date()

    private var cardInputs: [InterestFreeCardInput] {
        plans.compactMap { plan in
            guard plan.kind == .creditCard, plan.isActive, let card = plan.card else { return nil }
            let dueRule: DueDayRule = plan.dueDaysAfterStatement.map { .daysAfterStatement($0) }
                ?? .fixedDay(Calendar.current.component(.day, from: plan.startDate))
            return InterestFreeCardInput(id: plan.id, name: plan.title, statementDay: card.statementDay, dueRule: dueRule)
        }
    }

    var body: some View {
        let inputs = cardInputs
        let results = InterestFreeCalculator.ranked(inputs, purchaseDate: purchaseDate, calendar: .current)
        Form {
            Section {
                DatePicker("刷卡日期", selection: $purchaseDate, displayedComponents: .date)
                    .accessibilityIdentifier("interestFree.date")
            } footer: {
                Text("按账单日和还款日估算，账单日当天的消费计入当期。实际免息期以发卡行规则为准。")
            }

            if results.isEmpty {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        AppIcon("credit-card", size: 26).foregroundStyle(AppStyle.accent)
                        Text("暂无可估算的信用卡").font(.headline)
                        Text("请打开信用卡账单，选择「修改账单」并填写账单日。")
                            .font(.subheadline)
                            .foregroundStyle(AppStyle.secondary)
                    }
                    .padding(.vertical, 8)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("interestFree.empty")
                }
            } else {
                Section {
                    ForEach(results, id: \.cardID) { result in
                        LabeledContent {
                            Text("\(result.interestFreeDays) 天")
                                .font(.title3.weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(AppStyle.accent)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(result.name).font(.headline)
                                Text("还款日 \(AppFormat.dueDate(result.dueDate))")
                                    .font(.subheadline)
                                    .foregroundStyle(AppStyle.secondary)
                            }
                        }
                        .padding(.vertical, 4)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("interestFree.row")
                    }
                } header: {
                    Text("预计最长免息期（从长到短）")
                }
            }
        }
        .appListStyle()
        .navigationTitle("刷卡免息参考")
        .navigationBarTitleDisplayMode(.inline)
    }
}
