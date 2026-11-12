import SwiftData
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import UserNotifications

struct SettingsView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Query private var bills: [Bill]
    @Query private var cards: [CreditCard]
    @Query private var plans: [BillPlan]

    @ObservedObject var session: AppSession
    @EnvironmentObject private var autoBackup: AutoBackupService
    let notificationScheduler: NotificationScheduler

    @State private var notificationStatus: UNAuthorizationStatus = .notDetermined
    @State private var badgeSetting: UNNotificationSetting = .notSupported
    @State private var isSchedulingTestReminder = false
    @State private var message: String?
    @State private var showsDeleteConfirmation = false
    @State private var isUpdatingFaceID = false
    @State private var isDeleting = false
    @State private var exportFile: BillBackupFile?
    @State private var showsImporter = false
    @State private var showsBackupVerifier = false
    @State private var pendingImport: BillBackupDocumentModel?
    @State private var showsAutoBackupFolderPicker = false
    @AppStorage(ElderMode.key) private var elderMode = false
    @AppStorage(AppTheme.storageKey) private var appTheme = AppTheme.system.rawValue
    @AppStorage(BudgetPreference.key) private var monthlyBudget = 0.0
    @FocusState private var budgetFocused: Bool

    var body: some View {
        NavigationStack {
            Form {
                notificationSection
                appearanceSection
                budgetSection
                securitySection
                backupSection
                autoBackupSection
                toolsSection
                feedbackSection
                privacySection
                dataSection

                Section {
                } footer: {
                    Text("V\(Bundle.main.marketingVersion)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .multilineTextAlignment(.center)
                        .accessibilityIdentifier("settings.version")
                }
            }
            .contentMargins(.bottom, 88, for: .scrollContent)
            .navigationTitle("我的")
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    if budgetFocused {
                        Spacer()
                        Button("完成") { budgetFocused = false }
                            .accessibilityIdentifier("settings.budget.done")
                    }
                }
            }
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
            .alert("确定清空全部本地数据？", isPresented: $showsDeleteConfirmation) {
                Button("清空全部数据", role: .destructive) { clearAllData() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("将永久删除所有信用卡、账单计划和历史账单，此操作无法撤销。")
            }
            .fileExporter(
                isPresented: Binding(
                    get: { exportFile != nil },
                    set: { if !$0 { exportFile = nil } }
                ),
                document: exportFile,
                contentType: .json,
                defaultFilename: "云鑫账单备份"
            ) { result in
                switch result {
                case .success:
                    session.recordSuccessfulBackup(at: Date())
                    message = "备份已导出。"
                case .failure(let error):
                    message = fileOperationFailureMessage(
                        error,
                        fallback: "备份导出失败，请重试。"
                    )
                }
                exportFile = nil
            }
            .fileImporter(
                isPresented: $showsImporter,
                allowedContentTypes: [.json]
            ) { result in
                handleImport(result)
            }
            .fileImporter(
                isPresented: $showsBackupVerifier,
                allowedContentTypes: [.json]
            ) { result in
                verifyBackup(result)
            }
            .fileImporter(
                isPresented: $showsAutoBackupFolderPicker,
                allowedContentTypes: [.folder]
            ) { result in
                chooseAutoBackupFolder(result)
            }
            .alert(
                "导入备份",
                isPresented: Binding(
                    get: { pendingImport != nil },
                    set: { if !$0 { pendingImport = nil } }
                ),
                presenting: pendingImport
            ) { document in
                Button("导入") { performRestore(document) }
                Button("取消", role: .cancel) {}
            } message: { document in
                let billCount = document.plans.reduce(0) { $0 + $1.bills.count } + document.looseBills.count
                Text("将导入 \(document.plans.count) 个账单计划、\(billCount) 笔账单记录；相同标识或账期的记录会跳过，不会覆盖本机记录。旧版备份若与本机存在无法确认的同日账期，将停止导入，数据不变。")
            }
        }
    }

    private var backupSection: some View {
        Section {
            Button {
                exportBackup()
            } label: {
                Label("导出备份", systemImage: "square.and.arrow.up")
            }
            .accessibilityIdentifier("settings.export")

            Button {
                showsImporter = true
            } label: {
                Label("导入备份", systemImage: "square.and.arrow.down")
            }
            .accessibilityIdentifier("settings.import")

            Button {
                showsBackupVerifier = true
            } label: {
                Label("检查备份文件", systemImage: "checkmark.shield")
            }
            .accessibilityIdentifier("settings.backup.verify")

            LabeledContent("本机上次成功导出") {
                Text(session.lastSuccessfulBackupAt.map {
                    $0.formatted(date: .abbreviated, time: .shortened)
                } ?? "从未备份")
                    .accessibilityIdentifier("settings.backup.lastSuccess")
            }
#if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-ui-testing"),
               ProcessInfo.processInfo.arguments.contains("-ui-seed-legacy-backup-conflict") {
                Text("测试账单数 \(bills.count)")
                    .accessibilityIdentifier("settings.test.backupConflictBillCount")
            }
#endif
        } header: {
            Text("数据备份")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("导出为 JSON 文件，可存到「文件」或发给自己；换手机后导入即可恢复。数据仅在本机，不上传。")
                Text("本机上次成功时间只记录系统导出操作成功，不代表备份文件仍存在或可恢复。")
                    .accessibilityIdentifier("settings.backup.history.note")
            }
        }
    }

    private var autoBackupSection: some View {
        Section {
            if autoBackup.isEnabled {
                LabeledContent("备份到") {
                    Text(autoBackup.folderDisplayName ?? "已选文件夹")
                        .accessibilityIdentifier("settings.autoBackup.folder")
                }
                Text(autoBackup.lastAutoBackupAt.map { "上次自动备份：\(SettingsDateText.monthDayTime($0))" }
                     ?? "还没有自动备份过")
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("settings.autoBackup.lastSuccess")
                if let failure = autoBackup.lastFailureMessage {
                    Text(failure)
                        .foregroundStyle(.red)
                        .accessibilityIdentifier("settings.autoBackup.failure")
                }
                Button {
                    runAutoBackupNow()
                } label: {
                    Label("立即备份", systemImage: "arrow.clockwise")
                }
                .accessibilityIdentifier("settings.autoBackup.runNow")
                Button {
                    showsAutoBackupFolderPicker = true
                } label: {
                    Label("更换文件夹", systemImage: "folder")
                }
                .accessibilityIdentifier("settings.autoBackup.changeFolder")
                Button("关闭自动备份", role: .destructive) {
                    autoBackup.disable()
                }
                .accessibilityIdentifier("settings.autoBackup.disable")
            } else {
                Button {
                    showsAutoBackupFolderPicker = true
                } label: {
                    Label("自动备份到文件夹", systemImage: "folder.badge.plus")
                }
                .accessibilityIdentifier("settings.autoBackup.enable")
            }
        } header: {
            Text("自动备份")
        } footer: {
            Text("每天打开 App 时自动在你选的文件夹里存一份，最多保留 5 份；可以选 iCloud 云盘里的文件夹。备份是未加密的文件，含账单名称、金额和参考信息，请放在你信任的位置。App 本身不联网。")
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
                    message: Text("我在用「云鑫账单管家」记信用卡和房租水电，到期提醒，不联网不上传，推荐给你")
                ) {
                    Label("推荐给朋友", systemImage: "square.and.arrow.up")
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
        } header: {
            Text("评价与反馈")
        } footer: {
            Text("意见反馈会打开你的邮件 App，不会自动附带任何账单数据。")
        }
    }

    private var notificationSection: some View {
        Section("还款提醒") {
            LabeledContent("通知权限") {
                Text(notificationStatus.title)
                    .foregroundStyle(notificationStatus.isAuthorized ? .green : .secondary)
                    .accessibilityIdentifier(notificationStatus == .denied
                        ? "settings.notification.denied"
                        : "settings.notification.status")
            }

            if notificationStatus == .denied {
                Button("前往系统设置") {
                    guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                    openURL(url)
                }
                .accessibilityIdentifier("settings.notification.openSystemSettings")
            }

            if notificationStatus.isAuthorized, badgeSetting != .enabled {
                Button {
                    guard let url = URL(string: UIApplication.openNotificationSettingsURLString) else { return }
                    openURL(url)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("桌面角标未开启")
                        Text("开启后，图标上会显示逾期和今天到期的笔数。点此前往系统设置，打开「标记」。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityIdentifier("settings.notification.badgeOff")
            }

            Button {
                scheduleTestReminder()
            } label: {
                Label("发送测试提醒", systemImage: "bell.badge")
            }
            .disabled(isSchedulingTestReminder)
            .accessibilityIdentifier("settings.notification.test")

            NavigationLink {
                ReminderSettingsView(notificationScheduler: notificationScheduler)
            } label: {
                Label("提醒设置", systemImage: "bell.badge")
            }
            .accessibilityIdentifier("settings.defaultReminder")

        }
    }

    private var appearanceSection: some View {
        Section {
            Picker("主题", selection: $appTheme) {
                ForEach(AppTheme.allCases, id: \.rawValue) { theme in
                    Text(theme.title).tag(theme.rawValue)
                }
            }
            .accessibilityIdentifier("settings.theme")

            Toggle("长辈模式", isOn: $elderMode)
                .accessibilityIdentifier("settings.elderMode")
        } header: {
            Text("外观")
        } footer: {
            Text("字更大、首页只显示最要紧的账单和一个大按钮")
        }
    }

    private var budgetSection: some View {
        Section {
            LabeledContent("每月还款目标") {
                HStack(spacing: 2) {
                    Text("¥").foregroundStyle(.secondary)
                    TextField("不限", value: $monthlyBudget, format: .number)
                        .keyboardType(.decimalPad)
                        .focused($budgetFocused)
                        .multilineTextAlignment(.trailing)
                        .frame(minWidth: 60, maxWidth: 120)
                        .accessibilityIdentifier("settings.budget")
                }
            }
        } header: {
            Text("还款目标")
        } footer: {
            Text("设置每月还款目标金额，在「统计」页查看本月应还是否超出目标。填 0 表示不设。")
        }
    }

    private var securitySection: some View {
        Section {
            Toggle("应用锁", isOn: Binding(
                get: { session.faceIDEnabled },
                set: { updateFaceID(enabled: $0) }
            ))
            .disabled(isUpdatingFaceID)
            .accessibilityIdentifier("settings.faceID")
        } header: {
            Text("安全")
        } footer: {
            Text("使用系统设备身份验证，支持 Face ID、Touch ID 或设备密码。关闭后回到前台不再要求解锁。")
        }
    }

    private var privacySection: some View {
        Section("关于") {
            NavigationLink {
                PrivacyPolicyView()
            } label: {
                Label("隐私政策", systemImage: "hand.raised")
            }
            .accessibilityIdentifier("settings.privacy")

            if let filingURL = URL(string: "https://beian.miit.gov.cn/") {
                Link(destination: filingURL) {
                    Label("陕ICP备2025060958号-13A", systemImage: "checkmark.seal")
                }
                .accessibilityIdentifier("settings.filing")
            }
        }
    }

    private var dataSection: some View {
        Section("本地数据") {
            Button("清空全部数据", role: .destructive) {
                showsDeleteConfirmation = true
            }
            .disabled(isDeleting)
            .accessibilityIdentifier("settings.clearData")
        }
    }

    private func refreshNotificationStatus() {
        Task {
            notificationStatus = await notificationScheduler.authorizationStatus()
            badgeSetting = await notificationScheduler.badgeSetting()
        }
    }

    private func scheduleTestReminder() {
        guard !isSchedulingTestReminder else { return }
        isSchedulingTestReminder = true
        message = nil
        Task {
            defer { isSchedulingTestReminder = false }
            do {
                let isAuthorized = try await notificationScheduler.requestPermission()
                notificationStatus = await notificationScheduler.authorizationStatus()
                guard isAuthorized else {
                    message = notificationStatus == .denied
                        ? "通知权限未开启，未安排测试提醒。请前往系统设置开启通知后重试。"
                        : "未获得通知权限，未安排测试提醒。"
                    return
                }

                try await notificationScheduler.scheduleTestNotification()
                let isTemporaryAuthorization = notificationStatus == .provisional
                    || notificationStatus == .ephemeral
                message = isTemporaryAuthorization
                    ? "测试提醒已安排，5 秒后检查通知中心。临时授权可能静默送达，请查看通知中心或系统设置。"
                    : "测试提醒已安排，5 秒后检查通知中心。若未看到，请检查系统通知设置。"
            } catch {
                notificationStatus = await notificationScheduler.authorizationStatus()
                message = "测试提醒未能安排，请检查通知权限后重试。"
            }
        }
    }

    private func exportBackup() {
        message = nil
        do {
            let data = try exportBackupData()
            exportFile = BillBackupFile(data: data)
        } catch let error as BackupError {
            if case .exportNoteTooLong = error {
                message = "未生成备份。" + (error.errorDescription ?? "")
            } else {
                message = "未生成备份。请检查账单金额、备注长度和还款流水，或确认数据量未超过导入上限后重试。"
            }
        } catch {
            message = "未生成备份。请检查账单金额、备注长度和还款流水，或确认数据量未超过导入上限后重试。"
        }
    }

    private func exportBackupData() throws -> Data {
        let data = try BillBackupService.exportData(modelContext: modelContext, now: Date())
#if DEBUG
        guard ProcessInfo.processInfo.arguments.contains("-ui-testing"),
              ProcessInfo.processInfo.arguments.contains("-ui-seed-legacy-backup-conflict") else {
            return data
        }

        var document = try BillBackupService.decode(data)
        document.version = 1
        for planIndex in document.plans.indices {
            document.plans[planIndex].scheduleEffectiveDate = nil
            document.plans[planIndex].scheduleBaseIndex = nil
            document.plans[planIndex].occurrenceLimit = nil
            for billIndex in document.plans[planIndex].bills.indices {
                document.plans[planIndex].bills[billIndex].id = UUID()
                document.plans[planIndex].bills[billIndex].occurrenceIndex = nil
                document.plans[planIndex].bills[billIndex].scheduledDueDate = nil
                document.plans[planIndex].bills[billIndex].occurrenceKey = nil
                document.plans[planIndex].bills[billIndex].createdAt = nil
                document.plans[planIndex].bills[billIndex].updatedAt = nil
                document.plans[planIndex].bills[billIndex].payments = nil
            }
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(document)
#else
        return data
#endif
    }

    private func chooseAutoBackupFolder(_ result: Result<URL, Error>) {
        message = nil
        switch result {
        case .success(let url):
            do {
                // 必须在回调内同步保存书签，回调结束后临时访问权限即失效。
                try autoBackup.setFolder(url)
            } catch {
                message = "无法使用这个文件夹，请换一个文件夹重试。"
                return
            }
            runAutoBackupNow()
        case .failure(let error):
            message = fileOperationFailureMessage(error, fallback: "无法选择文件夹，请重试。")
        }
    }

    private func runAutoBackupNow() {
        let now = Date()
        let outcome = autoBackup.runNow(
            makeData: { try BillBackupService.exportData(modelContext: modelContext, now: now) },
            now: now
        )
        switch outcome {
        case .succeeded:
            session.recordSuccessfulBackup(at: now)
            message = "已备份到「\(autoBackup.folderDisplayName ?? "所选文件夹")」。"
        case .failed(let text):
            message = text
        case .skipped:
            break
        }
    }

    private func handleImport(_ result: Result<URL, Error>) {
        message = nil
        guard case .success(let url) = result else {
            if case .failure(let error) = result {
                message = fileOperationFailureMessage(
                    error,
                    fallback: "无法选择备份文件，请重试。"
                )
            }
            return
        }
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try BillBackupService.readImportData(from: url)
            // 先解析校验（含版本校验），弹确认框预览条数，用户确认后再写入
            pendingImport = try BillBackupService.decode(data)
        } catch let error as BackupError {
            message = error.errorDescription
        } catch {
            message = "无法读取该备份，请确认是本 App 导出的文件。"
        }
    }

    private func verifyBackup(_ result: Result<URL, Error>) {
        message = nil
        guard case .success(let url) = result else {
            if case .failure(let error) = result {
                message = fileOperationFailureMessage(
                    error,
                    fallback: "无法检查备份文件，请重试。"
                )
            }
            return
        }
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
        do {
            let document = try BillBackupService.decode(BillBackupService.readImportData(from: url))
            let billCount = document.plans.reduce(0) { $0 + $1.bills.count } + document.looseBills.count
            message = "备份文件格式和内容检查通过：含 \(document.plans.count) 个账单计划、\(billCount) 笔账单记录，未写入任何数据。导入时相同标识或账期会跳过；旧版备份若与本机存在无法确认的同日账期，将停止导入。"
        } catch let error as BackupError {
            message = error.errorDescription
        } catch {
            message = "无法读取该备份，请确认是本 App 导出的文件。"
        }
    }

    private func performRestore(_ document: BillBackupDocumentModel) {
        message = nil
        do {
            let added = try BillBackupService.restore(document, modelContext: modelContext)
            let recordCount = document.plans.count
                + document.plans.reduce(0) { $0 + $1.bills.count }
                + document.looseBills.count
            let skipped = max(0, recordCount - added)
            // 刚从备份文件恢复，用户手里已有备份；导入的账单保留原创建时间，不要立刻弹「还没有备份」。
            if added > 0 {
                session.snoozeBackupReminder(until: Calendar.current.date(
                    byAdding: .day, value: BackupReminderPolicy.repeatReminderDays, to: Date()
                ) ?? Date())
            }
            Task {
                do {
                    try BillPlanCoordinator(modelContext: modelContext).reconcile()
                } catch {
                    message = "已导入 \(added) 条记录，但账单更新失败，请重开 App 后再试。"
                    return
                }
                let reminderErrors = await NotificationCoordinator(
                    modelContext: modelContext,
                    scheduler: notificationScheduler
                ).reconcile()
                if notificationScheduler.shouldPresentCapacityWarning(for: reminderErrors) {
                    message = "已新增 \(added) 条计划或账期记录，\(skipped) 条因相同标识或账期被跳过；\(reminderErrors.capacityDescription)"
                } else if reminderErrors.isSuccessful {
                    message = added > 0
                        ? "已新增 \(added) 条计划或账期记录；\(skipped) 条因相同标识或账期被跳过，本机记录未覆盖。"
                        : "没有新增计划或账期记录；\(skipped) 条因相同标识或账期被跳过，本机记录未覆盖。"
                } else {
                    message = "已新增 \(added) 条计划或账期记录，\(skipped) 条因相同标识或账期被跳过；提醒未生效，请稍后重试。"
                }
            }
        } catch {
            message = "导入失败，数据未改动。\(error.localizedDescription)"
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

    private func clearAllData() {
        isDeleting = true
        message = nil
        Task {
            defer { isDeleting = false }
            do {
                try await LocalDataDeletion.deleteAll(
                    bills: bills,
                    plans: plans,
                    cards: cards,
                    modelContext: modelContext,
                    notificationScheduler: notificationScheduler
                )
                // 清空后不再自动备份：否则第二天写入空备份，5 天后轮换会删掉清空前的真实备份。
                let hadAutoBackup = autoBackup.isEnabled
                autoBackup.disable()
                message = hadAutoBackup
                    ? "全部本地数据已清空，自动备份已关闭。之前已备份到文件夹里的文件没有删除。"
                    : "全部本地数据已清空。"
            } catch {
                message = "清空失败，数据仍保留，请稍后重试。"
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

/// 提醒设置：默认提前提醒 + 逾期频率 + 通知隐私 + 预览与已安排数量。
struct ReminderSettingsView: View {
    @Environment(\.modelContext) private var modelContext
    let notificationScheduler: NotificationScheduler

    @AppStorage(ReminderDefaults.offsetKey) private var offset = 3
    @AppStorage(ReminderDefaults.hourKey) private var hour = 9
    @AppStorage(ReminderDefaults.minuteKey) private var minute = 0
    @AppStorage(NotificationPreferences.overdueFrequencyKey) private var overdueFrequencyRaw =
        OverdueReminderFrequency.dailyOnce.rawValue
    @AppStorage(NotificationPreferences.privacyModeKey) private var privacyModeRaw =
        NotificationPrivacyMode.hideAmount.rawValue

    @State private var scheduledCount = 0
    @State private var latestReport: NotificationReconcileReport?
    @State private var isUpdating = false
    @State private var message: String?
    @State private var updateGeneration = 0

    private var overdueFrequency: Binding<OverdueReminderFrequency> {
        Binding(
            get: { OverdueReminderFrequency(rawValue: overdueFrequencyRaw) ?? .dailyOnce },
            set: { newValue in
                overdueFrequencyRaw = newValue.rawValue
                schedulePreferenceReconcile()
            }
        )
    }

    private var privacyMode: Binding<NotificationPrivacyMode> {
        Binding(
            get: { NotificationPrivacyMode(rawValue: privacyModeRaw) ?? .hideAmount },
            set: { newValue in
                privacyModeRaw = newValue.rawValue
                notificationScheduler.requestDeliveredPurgeForPrivacyChange()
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

    var body: some View {
        Form {
            Section {
                Picker("提前提醒", selection: $offset) {
                    ForEach(0...10, id: \.self) { day in
                        Text(day == 0 ? "当天" : "提前\(day)天").tag(day)
                    }
                }
                .accessibilityIdentifier("defaultReminder.offset")
                DatePicker("提醒时间", selection: timeBinding, displayedComponents: .hourAndMinute)
                    .accessibilityIdentifier("defaultReminder.time")
            } header: {
                Text("默认提醒")
            } footer: {
                Text("这两个值只作为新建账单的默认值，每笔计划仍可单独修改。")
            }

            Section {
                Picker("逾期提醒频率", selection: overdueFrequency) {
                    ForEach(OverdueReminderFrequency.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.navigationLink)
                .accessibilityIdentifier("notification.settings.overdueFrequency")
                .accessibilityValue(
                    (OverdueReminderFrequency(rawValue: overdueFrequencyRaw) ?? .dailyOnce).title
                )
            } header: {
                Text("逾期提醒")
            } footer: {
                Text("默认每天提醒一次；也可选择每两天一次、每天三次或关闭逾期重复提醒。到期前提醒不受影响。")
            }

            Section {
                Picker("通知内容", selection: privacyMode) {
                    ForEach(NotificationPrivacyMode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.navigationLink)
                .accessibilityIdentifier("notification.settings.privacyMode")
                .accessibilityValue(
                    (NotificationPrivacyMode(rawValue: privacyModeRaw) ?? .hideAmount).title
                )
                VStack(alignment: .leading, spacing: 6) {
                    Text(preview.title).font(.headline)
                    Text(preview.body).font(.subheadline).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("notification.settings.preview")
            } header: {
                Text("通知内容隐私")
            }

            Section {
                Text("当前系统待发 \(scheduledCount) 条账单提醒（最多 60 条）")
                    .accessibilityIdentifier("notification.settings.scheduledCount")
                if let latestReport, latestReport.isSuccessful {
                    if latestReport.droppedCount > 0 {
                        Text(latestReport.isAtCapacity
                             ? "本轮生成 \(latestReport.candidateCount) 条候选提醒，受 60 条上限影响，近 7 天内有 \(latestReport.nearTermUncoveredBillCount) 笔账单未安排任何近期提醒，可调整提醒频率后再同步。"
                             : "本轮生成 \(latestReport.candidateCount) 条候选提醒，近期每笔账单至少已安排一条；\(latestReport.droppedCount) 条重复或较远提醒暂未排入。打开 App 或系统允许后台刷新时会尝试补排，名额仍不足时不会安排。")
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("notification.settings.capacity")
                    } else {
                        Text("本轮已核对 \(latestReport.targetCount) 条目标提醒。")
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("notification.settings.reconcileResult")
                    }
                }
                Button("重新同步提醒") {
                    schedulePreferenceReconcile()
                }
                .disabled(isUpdating)
                .accessibilityIdentifier("notification.settings.reconcile")
                if isUpdating {
                    HStack {
                        ProgressView()
                        Text("正在更新提醒…")
                    }
                    .accessibilityIdentifier("notification.settings.updating")
                }
                DisclosureGroup("了解更多") {
                    Text("周期计划最多提前生成 12 个未来账期，受总期数限制时可能更少。最近一期按设置提醒；新生成的更远账期最多预排一次到期前提醒，设置了账单日时最多再安排一次催填。逾期提醒只预排一段时间，待发提醒最多保留 60 条。App 会先尽量给每笔账单安排一条提醒，再优先安排近期重复提醒；超过上限的提醒需在空出名额或调整频率后才能安排。请定期打开 App 更新账期和提醒，长期不打开可能漏掉后续提醒。“重新同步提醒”只更新已有账期。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .accessibilityIdentifier("notification.settings.learnMore")
            } header: {
                Text("状态")
            } footer: {
                Text("每月至少打开一次 App，提醒就不会断。")
            }
        }
        .navigationTitle("提醒设置")
        .navigationBarTitleDisplayMode(.inline)
        .task { schedulePreferenceReconcile() }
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
            isUpdating = false
            latestReport = report
            await refreshScheduledCount()
            if !report.isSuccessful {
                message = "部分提醒更新失败，请稍后重试。"
            }
        }
    }

    private func refreshScheduledCount() async {
        scheduledCount = await notificationScheduler.scheduledBillReminderCount()
    }
}

/// 兼容旧类型名。
typealias DefaultReminderView = ReminderSettingsView

struct PrivacyPolicyView: View {
    var body: some View {
        List {
            Section("运营者") {
                LabeledContent("运营者", value: "陕西云鑫实业有限公司")
                LabeledContent("联系方式", value: "yunxin@yunxinzc.com")
            }

            Section("数据处理") {
                Text("不需要注册账号，无服务器。")
                Text("所有数据由您主动输入。App 可能保存：账单名称、金额、已还金额、日期、备注、手机号、宽带账号、保单号、收款人、账户尾号、自定义参考信息、最低还款额、「给谁记」的称呼。")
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
                Text("还款提醒由 iOS 在本机安排。默认每天提醒一次，可改为每两天一次、每天三次或关闭逾期重复提醒；默认隐藏金额，也可完全隐藏账单名称与金额。")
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

private extension UNAuthorizationStatus {
    var isAuthorized: Bool {
        switch self {
        case .authorized, .provisional, .ephemeral: true
        case .notDetermined, .denied: false
        @unknown default: false
        }
    }

    var title: String {
        switch self {
        case .notDetermined: "尚未设置"
        case .denied: "未开启"
        case .authorized: "已开启"
        case .provisional: "临时开启"
        case .ephemeral: "本次开启"
        @unknown default: "未知"
        }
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
                Text("按你填的账单日和还款日估算，以银行实际规则为准")
            }

            if results.isEmpty {
                Section {
                    Text("还没有填写账单日的信用卡。在信用卡账单计划里填上账单日后，这里会显示每张卡的免息天数。")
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
