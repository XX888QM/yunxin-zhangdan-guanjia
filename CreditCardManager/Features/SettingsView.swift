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
                    VStack(spacing: 4) {
                        Text("V\(Bundle.main.marketingVersion)")
                            .accessibilityIdentifier("settings.version")
                        Text("陕ICP备2025060958号-13A")
                            .accessibilityIdentifier("settings.filing")
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .multilineTextAlignment(.center)
                }
            }
            .contentMargins(.bottom, 88, for: .scrollContent)
            .navigationTitle("我的")
            .onAppear { refreshNotificationStatus() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { refreshNotificationStatus() }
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
                    .accessibilityIdentifier("settings.message")
            }
        }
    }

    private var reminderAndDataSection: some View {
        Section("提醒与数据") {
            NavigationLink {
                ReminderSettingsView(notificationScheduler: notificationScheduler)
            } label: {
                LabeledContent {
                    if let notificationStatus {
                        Text(notificationStatus.title)
                            .foregroundStyle(notificationStatusTint(notificationStatus))
                    }
                } label: {
                    Label("通知", systemImage: "bell")
                }
            }
            .accessibilityIdentifier("settings.defaultReminder")

            NavigationLink {
                BackupSettingsView(session: session, notificationScheduler: notificationScheduler)
            } label: {
                LabeledContent {
                    backupStatusText
                } label: {
                    Label("备份与恢复", systemImage: "externaldrive")
                }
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

    /// 「今天 / 昨天 / 3天前」；从没备份过显示橙色「尚未备份」。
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
        default: "\(days)天前"
        }
        return Text(text).foregroundStyle(.secondary)
    }

    private var appearanceAndSecuritySection: some View {
        Section("外观与安全") {
            Toggle(isOn: $elderMode) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("大字模式")
                    Text("放大全 App 的文字和按钮。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityIdentifier("settings.elderMode")

            Picker("主题", selection: $appTheme) {
                ForEach(AppTheme.allCases, id: \.rawValue) { theme in
                    Text(theme.title).tag(theme.rawValue)
                }
            }
            .accessibilityIdentifier("settings.theme")

            Toggle(isOn: Binding(
                get: { session.faceIDEnabled },
                set: { updateFaceID(enabled: $0) }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("应用锁")
                    Text("打开 App 时需验证面容 ID、触控 ID 或设备密码。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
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
                Label("刷卡免息参考", systemImage: "creditcard")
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
                Label("给我们评分", systemImage: "star")
            }
            .accessibilityIdentifier("settings.rate")

            if let appURL = URL(string: "https://apps.apple.com/app/id6790917944") {
                ShareLink(
                    item: appURL,
                    message: Text("推荐「云鑫账单管家」：记录信用卡、房租、水电等账单，到期前本地提醒，数据仅保存在本机。")
                ) {
                    Label("推荐给朋友", systemImage: "person.2")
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
                Label("意见反馈", systemImage: "envelope")
            }
            .accessibilityIdentifier("settings.feedback")

            NavigationLink {
                PrivacyPolicyView()
            } label: {
                Label("隐私政策", systemImage: "hand.raised")
            }
            .accessibilityIdentifier("settings.privacy")
        } header: {
            Text("关于与反馈")
        } footer: {
            Text("意见反馈将打开邮件 App，不会附带任何账单数据。")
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
            Section("运营者") {
                LabeledContent("运营者", value: "陕西云鑫实业有限公司")
                LabeledContent("联系方式", value: "yunxin@yunxinzc.com")
            }

            Section("数据处理") {
                Text("不需要注册账号，无服务器。")
                Text("所有数据由您主动输入。App 可能保存：账单名称、金额、已还金额、日期、备注、手机号、宽带账号、保单号、收款人、账户尾号、自定义参考信息、最低还款额、「帮谁记」的称呼。")
                Text("App 默认将数据保存在设备本地（SwiftData），不主动上传、分享或销售数据。")
                Text("不连接银行、邮箱或短信；不自动抓取账单。")
                Text("不执行支付、还款或转账。")
                Text("不保存完整银行卡号、CVV、密码或验证码。界面展示会对手机号、宽带账号、保单号等参考信息脱敏。")
            }

            Section("备份文件") {
                Text("导出的 JSON 备份可能包含您输入的上述信息。")
                Text("若您将备份保存到 iCloud Drive、邮件或其他位置，该文件由相应服务管理，不由本 App 上传或同步。")
            }

            Section("截图识别") {
                Text("只识别您主动选择的图片，使用系统 Vision 在本机识别文字；图片不上传，也不保存。")
            }

            Section("自动备份") {
                Text("开启后，备份文件只写入您选择的文件夹，文件未加密，包含您录入的账单信息。若该文件夹位于 iCloud 云盘，文件由 Apple / iCloud 管理并可能同步到您的其他设备，本 App 不上传或同步。")
            }

            Section("分享与反馈") {
                Text("只有在您点击「推荐给朋友」或「意见反馈」时才会调用系统分享或邮件；邮件由您的邮件 App 发送，不会自动附带账单数据。")
            }

            Section("应用锁") {
                Text("可选应用锁使用系统设备身份验证，支持 Face ID、Touch ID 或设备密码；生物识别不可用或失败时可由系统提供设备密码。应用锁不用于支付或联网登录。")
                Text("通知上的「已还清」「填写金额」「已办」只要求手机已解锁，不经过本 App 的应用锁；如不希望他人在解锁的手机上操作，请在系统设置中关闭本 App 的锁屏通知。")
            }

            Section("本地通知") {
                Text("还款提醒由 iOS 在本机安排。逾期后默认每天提醒一次，可改为每两天一次、每天三次或关闭；默认仅显示账单名称，也可不显示名称和金额。")
                Text("通知不含手机号、卡号、宽带账号、保单号、收款人或自定义参考信息。设置改变后本地提醒会立即差量重排，最多保留 60 条待发提醒并按多账单公平分配。")
                Text("专注模式、通知摘要或系统通知设置可能影响显示时间。")
            }

            Section("您的控制") {
                Text("可在「我的」中关闭应用锁、导出/导入本地备份，或清空全部本地数据。")
            }
        }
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
        notificationScheduler: NotificationScheduler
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
            afterSave: { WidgetSnapshotStore.clear() },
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
}

private extension Bundle {
    var marketingVersion: String {
        object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"
    }
}

/// 设置页统一的「11月11日 09:30」/「11月11日」格式，不随系统 12/24 小时制变化。
enum SettingsDateText {
    static func monthDayTime(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.month, .day, .hour, .minute], from: date)
        return String(format: "%d月%d日 %02d:%02d", parts.month ?? 0, parts.day ?? 0, parts.hour ?? 0, parts.minute ?? 0)
    }

    static func monthDay(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.month, .day], from: date)
        return "\(parts.month ?? 0)月\(parts.day ?? 0)日"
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
        let isToday = Calendar.current.isDateInToday(purchaseDate)
        Form {
            Section {
                DatePicker("刷卡日期", selection: $purchaseDate, displayedComponents: .date)
                    .accessibilityIdentifier("interestFree.date")
            } footer: {
                Text("根据已填写的账单日和还款日估算，实际以发卡行规则为准。")
            }

            if results.isEmpty {
                Section {
                    Text("暂无已填写账单日的信用卡。在信用卡账单的「修改设置」中设置「账单日」后，此处将显示各卡的免息天数。")
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("interestFree.empty")
                }
            } else {
                Section {
                    ForEach(results, id: \.cardID) { result in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(result.name).font(.headline)
                            Text("\(isToday ? "今天" : SettingsDateText.monthDay(purchaseDate))刷，最长免息 \(result.interestFreeDays) 天（\(SettingsDateText.monthDay(result.dueDate))还款）")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("interestFree.row")
                    }
                } header: {
                    Text("按免息天数从长到短")
                }
            }
        }
        .navigationTitle("刷卡免息参考")
        .navigationBarTitleDisplayMode(.inline)
    }
}
