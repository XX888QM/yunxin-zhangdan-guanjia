import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// 「我的 → 备份与恢复」：导出、自动备份、恢复、检查备份文件、清空全部数据。
struct BackupSettingsView: View {
    @Environment(\.modelContext) private var modelContext
    @Query private var bills: [Bill]
    @Query private var cards: [CreditCard]
    @Query private var plans: [BillPlan]

    @ObservedObject var session: AppSession
    @EnvironmentObject private var autoBackup: AutoBackupService
    let notificationScheduler: NotificationScheduler

    @State private var message: String?
    @State private var isExporting = false
    @State private var showsDeleteConfirmation = false
    @State private var isDeleting = false
    @State private var showsFilePicker = false
    @State private var filePurpose = BackupFilePurpose.restore

    /// 从没备份过或上次成功导出已满 30 天：清空前先给一个「先导出备份」。
    private var needsBackupBeforeClearing: Bool {
        guard let last = session.lastSuccessfulBackupAt else { return true }
        let days = Calendar.current.dateComponents([.day], from: last, to: Date()).day ?? 0
        return days >= BackupReminderPolicy.repeatReminderDays
    }

    var body: some View {
        Form {
            Section {
                HStack(alignment: .top, spacing: 12) {
                    AppIconTile("hard-drive", color: AppStyle.accent, size: 40)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(session.lastSuccessfulBackupAt.map { "上次备份：\(SettingsDateText.monthDayTime($0))" }
                             ?? "尚未备份")
                            .font(.headline)
                            .monospacedDigit()
                            .accessibilityIdentifier("settings.backup.lastSuccess")
                        Text(session.lastSuccessfulBackupAt == nil
                             ? "更换设备或删除应用前，请先导出备份。"
                             : "仅记录本机上次成功备份的时间。恢复前请确认文件仍可用。")
                            .font(.subheadline)
                            .foregroundStyle(AppStyle.secondary)
                            .accessibilityIdentifier("settings.backup.history.note")
                    }
                }
                .padding(.top, 6)
                .listRowSeparator(.hidden)
                Button {
                    message = nil
                    isExporting = true
                } label: {
                    Label { Text("导出备份") } icon: { AppIcon("file-up", size: 20) }
                }
                .buttonStyle(PrimaryButtonStyle())
                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 16, trailing: 16))
                .accessibilityIdentifier("settings.export")
            } footer: {
                Text("手动和自动备份的文件均未加密，包含账单名称、金额和参考信息。请保存至可信位置。")
            }

            autoBackupSection

            Section {
                Button {
                    pickFile(for: .restore)
                } label: {
                    Label { Text("从备份恢复") } icon: { AppIcon("file-down", size: 20) }
                }
                .accessibilityIdentifier("settings.import")
#if DEBUG
                if ProcessInfo.processInfo.arguments.contains("-ui-testing"),
                   ProcessInfo.processInfo.arguments.contains("-ui-seed-legacy-backup-conflict") {
                    Text("测试账单数 \(bills.count)")
                        .accessibilityIdentifier("settings.test.backupConflictBillCount")
                }
#endif
            } header: {
                Text("恢复")
            } footer: {
                Text("选择备份文件后，先显示可恢复的记录，确认后才恢复。恢复不会覆盖本机已有记录。旧版单独记录的账单，恢复后不再关联原信用卡。")
            }

            Section {
                Button(role: .destructive) {
                    showsDeleteConfirmation = true
                } label: {
                    Label { Text("清空全部数据") } icon: { AppIcon("trash-2", size: 20).foregroundStyle(.red) }
                }
                .disabled(isDeleting)
                .accessibilityIdentifier("settings.clearData")
            } header: {
                Text("本机数据")
            } footer: {
                Text("清空后无法撤销。已有备份文件会保留，自动备份将关闭。")
            }
        }
        .appListStyle()
        .navigationTitle("备份与恢复")
        .navigationBarTitleDisplayMode(.inline)
        .backupExporter(isPresented: $isExporting, session: session) { message = $0 }
        .alert(
            "备份与恢复",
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
        .alert("清空全部数据？", isPresented: $showsDeleteConfirmation) {
            if needsBackupBeforeClearing {
                Button("先导出备份") { isExporting = true }
            }
            Button("清空全部数据", role: .destructive) { clearAllData() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将永久删除本机所有信用卡、账单、还款记录和提醒，预算和提醒设置恢复默认。此操作无法撤销。"
                 + (needsBackupBeforeClearing ? "近 30 天内没有成功备份的记录，建议先导出备份。" : ""))
        }
        .backupFilePicker(
            isPresented: $showsFilePicker,
            purpose: filePurpose,
            session: session,
            onFolder: chooseAutoBackupFolder,
            onRestored: { summary in
                Task {
                    message = await Self.finishRestore(
                        summary, coordinator: NotificationCoordinator(modelContext: modelContext, scheduler: notificationScheduler)
                    )
                }
            }
        ) { message = $0 }
    }

    private func pickFile(for purpose: BackupFilePurpose) {
        filePurpose = purpose
        showsFilePicker = true
    }

    private var autoBackupSection: some View {
        Section {
            if autoBackup.isEnabled {
                VStack(alignment: .leading, spacing: 5) {
                    Text(autoBackup.folderDisplayName ?? "所选文件夹")
                        .font(.headline)
                        .accessibilityIdentifier("settings.autoBackup.folder")
                    Text(autoBackup.lastAutoBackupAt.map { "上次自动备份：\(SettingsDateText.monthDayTime($0))" }
                         ?? "尚未自动备份")
                        .font(.subheadline)
                        .foregroundStyle(AppStyle.secondary)
                        .accessibilityIdentifier("settings.autoBackup.lastSuccess")
                }
                if let failure = autoBackup.lastFailureMessage {
                    Text(failure)
                        .foregroundStyle(AppStatusColor.overdue)
                        .accessibilityIdentifier("settings.autoBackup.failure")
                }
                Button {
                    runAutoBackupNow()
                } label: {
                    Label { Text("立即备份") } icon: { AppIcon("refresh-cw", size: 20) }
                }
                .accessibilityIdentifier("settings.autoBackup.runNow")
                Button {
                    pickFile(for: .autoBackupFolder)
                } label: {
                    Label { Text("更换文件夹") } icon: { AppIcon("folder", size: 20) }
                }
                .accessibilityIdentifier("settings.autoBackup.changeFolder")
                Button("关闭自动备份", role: .destructive) {
                    autoBackup.disable()
                }
                .accessibilityIdentifier("settings.autoBackup.disable")
            } else {
                Button {
                    pickFile(for: .autoBackupFolder)
                } label: {
                    Label { Text("选择文件夹并开启") } icon: { AppIcon("folder-plus", size: 20) }
                }
                .accessibilityIdentifier("settings.autoBackup.enable")
            }
        } header: {
            Text("自动备份")
        } footer: {
            Text("可选择本机或 iCloud 云盘文件夹。每天首次打开应用时自动备份，本机最多保留 5 份，不影响其他手机的备份。没有账单时暂停备份。")
        }
    }

    private func chooseAutoBackupFolder(_ result: Result<URL, Error>) {
        message = nil
        switch result {
        case .success(let url):
            do {
                // 必须在回调内同步保存书签，回调结束后临时访问权限即失效。
                try autoBackup.setFolder(url)
            } catch {
                message = "无法使用所选文件夹，请选择其他文件夹后重试。"
                return
            }
            runAutoBackupNow()
        case .failure(let error):
            message = fileOperationFailureMessage(error, fallback: "无法选择文件夹，请重试。")
        }
    }

    private func runAutoBackupNow() {
        let now = Date()
        var notice = ""
        let outcome = autoBackup.runNow(
            makeData: {
                try BillBackupService.exportData(modelContext: modelContext, now: now, allowEmpty: false) {
                    notice = BackupExport.legacyPaymentNotice
                }
            },
            now: now
        )
        switch outcome {
        case .succeeded:
            session.recordSuccessfulBackup(at: now)
            message = "已备份至「\(autoBackup.folderDisplayName ?? "所选文件夹")」。" + notice
        case .failed(let text):
            message = text
        case .skipped:
            message = BackupError.emptyAutomaticBackup.errorDescription
        }
    }

    /// 「3 笔账单（共 40 期）」：账单 = 计划 + 单独记的账单，期 = 全部账期。
    private static func contentsText(_ document: BillBackupDocumentModel) -> String {
        let billCount = document.plans.reduce(0) { $0 + $1.bills.count } + document.looseBills.count
        return "\(document.plans.count + document.looseBills.count) 笔账单（共 \(billCount) 期）"
    }

    static func restorePreview(
        _ document: BillBackupDocumentModel, summary: BillBackupService.RestoreSummary
    ) -> String {
        let notice = summary.restoredPayments > 0
            ? "其中将为本机尚未还款的账单补入 \(summary.restoredPayments) 条还款记录，并更新已还金额。本机已有还款记录保持不变。"
            : "恢复时不会更改本机已有的记录。"
        return "\(backupTime(document))备份包含 \(contentsText(document))，预计新增 \(summary.added) 条记录。\(skipDetails(summary))\n\n\(notice)\(legacyCardNotice(document))"
    }

    static func nothingToRestore(
        _ document: BillBackupDocumentModel, summary: BillBackupService.RestoreSummary
    ) -> String {
        let hasDifferences = summary.different > 0 || summary.differentSettings > 0
            || summary.conflictingPlans > 0 || summary.conflictingOccurrences > 0
        return backupTime(document)
            + (hasDifferences ? "未恢复任何记录。" : "备份中没有可恢复的新记录。")
            + skipDetails(summary)
    }

    private static func backupTime(_ document: BillBackupDocumentModel) -> String {
        "备份时间：\(SettingsDateText.monthDayTime(document.exportedAt))\n"
    }

    private static func legacyCardNotice(_ document: BillBackupDocumentModel) -> String {
        document.looseBills.isEmpty ? "" : "旧版单独记录的账单，恢复后不再关联原信用卡。"
    }

    private static func skipDetails(_ summary: BillBackupService.RestoreSummary) -> String {
        var text = ""
        if summary.hasLegacyPaymentDates {
            text += BackupExport.legacyPaymentNotice
        }
        if summary.hasUncertainDates {
            text += "部分旧记录无法确定原时区，请核对还款日和还款记录。"
        }
        if summary.existing > 0 { text += "跳过本机已有的 \(summary.existing) 条记录。" }
        if summary.differentSettings > 0 {
            text += "有 \(summary.differentSettings) 笔账单的设置与备份不同，保留本机设置。请核对还款安排和提醒时间。"
        }
        if summary.different > 0 {
            text += "备份中有 \(summary.different) 期与本机不同，保留本机记录。请核对还款日、金额、还款记录和办理日期。"
        }
        if summary.conflictingOccurrences > 0 {
            text += "另有 \(summary.conflictingOccurrences) 期与本机记录冲突，保留本机记录，不合并备份中的还款记录。"
        }
        if summary.conflictingPlans > 0 {
            text += "为避免重复记账，跳过与本机记录冲突的 \(summary.conflictingPlans) 笔账单及其各期还款记录。请核对备份中的其他各期。"
        }
        if summary.outdatedFuture > 0 {
            text += "因本机账单已停止或设置不同，跳过未处理的 \(summary.outdatedFuture) 期。"
        }
        return text
    }

    static func finishRestore(
        _ summary: BillBackupService.RestoreSummary, coordinator: NotificationCoordinator,
        reconcileNotifications: @MainActor (NotificationCoordinator) async -> NotificationReconcileReport = { await $0.reconcile() }
    ) async -> String {
        var result = summary.added > 0 ? "已恢复 \(summary.added) 条记录。" : "没有新增记录。"
        if summary.restoredPayments > 0 {
            result += "已为本机账单补入 \(summary.restoredPayments) 条还款记录，并更新已还金额。"
        }
        result += skipDetails(summary)
        do {
            try BillPlanCoordinator(modelContext: coordinator.modelContext).reconcile()
        } catch {
            // 恢复已经提交。补期失败也要按已入库的账期刷新小组件和提醒。
            result += "以后各期未能更新，请重新打开应用后重试。"
        }
        let report = await reconcileNotifications(coordinator)
        if report.failures.contains(where: { $0.stage == .fetch }) {
            let settledIDs = summary.settledPaymentTargets.filter {
                $0.modelContext === coordinator.modelContext && !$0.isDeleted && !NotificationCoordinator.needsReminder($0)
            }.map(\.id)
            if !settledIDs.isEmpty {
                await coordinator.scheduler.cancel(billIDs: settledIDs, includingReceipts: false).value
            }
        }
        if coordinator.scheduler.shouldPresentCapacityWarning(for: report) {
            result += report.capacityDescription
        } else if report.failures.contains(where: { $0.stage == .fetch }) {
            result += "未能读取账单，提醒和小组件未更新。"
        } else if !report.isSuccessful && !report.failedOnlyForAuthorization {
            result += "提醒未能更新，请稍后重试。"
        }
        return result
    }

    private func clearAllData() {
        isDeleting = true
        message = nil
        Task {
            do {
                // 先存库，再 cancelAll（见 LocalDataDeletion.perform）。
                try await LocalDataDeletion.deleteAll(
                    bills: bills,
                    plans: plans,
                    cards: cards,
                    modelContext: modelContext,
                    notificationScheduler: notificationScheduler
                ) {
                    // 清空后不再自动备份：否则第二天写入空备份，5 天后轮换会删掉清空前的真实备份。
                    let hadAutoBackup = autoBackup.isEnabled
                    autoBackup.disable()
                    session.clearBackupHistory()
                    LocalDataDeletion.resetSettings(in: ReminderDefaults.store)
                    message = hadAutoBackup
                        ? "全部数据已清空，自动备份已关闭。文件夹中已有的备份文件未删除。"
                        : "全部数据已清空。"
                    let activeStore = modelContext.container.configurations.first?.url
                    if (try? LocalDataDeletion.removeLegacyStore(activeStore: activeStore)) == nil {
                        message = "账单已清空，但旧版本留下的数据文件未能删除，请再清空一次。"
                    }
                    isDeleting = false
                }
            } catch {
                message = "清空失败，数据未更改，请稍后重试。"
                isDeleting = false
            }
        }
    }
}

// MARK: - 共享导出

/// 「导出备份」的数据、文案；备份页和首页的一键备份共用。
@MainActor
enum BackupExport {
    static let legacyPaymentNotice = "部分还款日期早于 1900 年，恢复后将显示为「历史累计还款」，保留金额、备注和撤销状态，不显示原日期。"

    static func data(
        modelContext: ModelContext, now: Date = Date(), onLegacyPaymentDates: (() -> Void)? = nil
    ) throws -> Data {
        let data = try BillBackupService.exportData(
            modelContext: modelContext, now: now, onLegacyPaymentDates: onLegacyPaymentDates
        )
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

    static func defaultFileName(now: Date = Date()) -> String {
        "云鑫账单备份-" + now.formatted(Date.ISO8601FormatStyle(timeZone: Calendar.current.timeZone).year().month().day())
    }

    static func failureMessage(_ error: Error) -> String {
        if let error = error as? BackupError, case .exportNoteTooLong = error {
            return "未能导出备份。" + (error.errorDescription ?? "")
        }
        return "未能导出备份。请检查金额、备注长度和还款记录后重试。记录过多时也会导出失败。"
    }

    /// 告诉用户文件存到哪了：iCloud 云盘 / 我的 iPhone 的根目录换成中文名，其余用文件夹名。
    static func successMessage(savedTo url: URL) -> String {
        let folder = url.deletingLastPathComponent().lastPathComponent
        let place = switch folder {
        case "com~apple~CloudDocs": "iCloud 云盘"
        case "File Provider Storage": "我的 iPhone"
        default: folder
        }
        return "备份已导出至「\(place)」，文件名为「\(url.lastPathComponent)」。"
    }
}

private struct BackupExporterModifier: ViewModifier {
    @Environment(\.modelContext) private var modelContext
    @Binding var isPresented: Bool
    @ObservedObject var session: AppSession
    let onMessage: (String?) -> Void
    @State private var file: BillBackupFile?
    @State private var hasLegacyPaymentDates = false

    func body(content: Content) -> some View {
        content
            .onChange(of: isPresented) { _, requested in
                guard requested else { return }
                do {
                    hasLegacyPaymentDates = false
                    file = BillBackupFile(data: try BackupExport.data(modelContext: modelContext) {
                        hasLegacyPaymentDates = true
                    })
                } catch {
                    isPresented = false
                    onMessage(BackupExport.failureMessage(error))
                }
            }
            .fileExporter(
                isPresented: Binding(
                    get: { isPresented && file != nil },
                    set: { shown in
                        if !shown {
                            isPresented = false
                            file = nil
                        }
                    }
                ),
                document: file,
                contentType: .json,
                defaultFilename: BackupExport.defaultFileName()
            ) { result in
                switch result {
                case .success(let url):
                    // 只有系统确认写入成功才记录备份时间。
                    session.recordSuccessfulBackup(at: Date())
                    let notice = hasLegacyPaymentDates ? BackupExport.legacyPaymentNotice : ""
                    onMessage(BackupExport.successMessage(savedTo: url) + notice)
                case .failure(let error):
                    onMessage(fileOperationFailureMessage(error, fallback: "备份导出失败，请重试。"))
                }
                file = nil
                isPresented = false
            }
    }
}

enum BackupFilePurpose {
    case restore, autoBackupFolder
}

private struct BackupFilePickerModifier: ViewModifier {
    @Environment(\.modelContext) private var modelContext
    @Binding var isPresented: Bool
    let purpose: BackupFilePurpose
    @ObservedObject var session: AppSession
    let onFolder: (Result<URL, Error>) -> Void
    let onRestored: (BillBackupService.RestoreSummary) -> Void
    let onMessage: (String?) -> Void
    @State private var pendingRestore: (document: BillBackupDocumentModel, preview: String, paymentTargets: [UUID: UUID])?

    func body(content: Content) -> some View {
        content
            .fileImporter(
                isPresented: $isPresented,
                allowedContentTypes: purpose == .restore ? [.json] : [.folder]
            ) { result in
                switch purpose {
                case .restore: previewRestore(result)
                case .autoBackupFolder: onFolder(result)
                }
            }
            .alert(
                "从备份恢复",
                isPresented: Binding(
                    get: { pendingRestore != nil },
                    set: { if !$0 { pendingRestore = nil } }
                ),
                presenting: pendingRestore
            ) { pending in
                Button("恢复") { performRestore(pending.document, paymentTargets: pending.paymentTargets) }
                Button("取消", role: .cancel) {}
            } message: { pending in
                Text(pending.preview)
            }
    }

    private func previewRestore(_ result: Result<URL, Error>) {
        onMessage(nil)
        guard case .success(let url) = result else {
            if case .failure(let error) = result {
                onMessage(fileOperationFailureMessage(error, fallback: "无法选择备份文件，请重试。"))
            }
            return
        }
        // 先解析校验，弹确认框预览条数，用户确认后再写入。
        guard let document = readBackup(url) else { return }
        do {
            let summary = try BillBackupService.preflight(document, modelContext: modelContext)
            guard summary.added > 0 else {
                onMessage(BackupSettingsView.nothingToRestore(document, summary: summary))
                return
            }
            pendingRestore = (document, BackupSettingsView.restorePreview(document, summary: summary), summary.restoredPaymentTargets)
        } catch let error as BackupError {
            onMessage(error.errorDescription)
        } catch {
            onMessage("无法读取本机账单，未恢复任何数据，请稍后重试。")
        }
    }

    private func readBackup(_ url: URL) -> BillBackupDocumentModel? {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
        do {
            return try BillBackupService.decode(BillBackupService.readImportData(from: url))
        } catch let error as BackupError {
            onMessage(error.errorDescription)
        } catch {
            onMessage("无法读取备份。请选择由本应用导出的备份文件。")
        }
        return nil
    }

    private func performRestore(_ document: BillBackupDocumentModel, paymentTargets: [UUID: UUID]) {
        do {
            let summary = try BillBackupService.restoreWithSummary(
                document, modelContext: modelContext, confirmedPaymentTargets: paymentTargets
            )
            // 刚从备份文件恢复，用户手里已有备份；导入的账单保留原创建时间，不要立刻弹「还没有备份」。
            if summary.added > 0 {
                session.snoozeBackupReminder(until: Calendar.current.date(
                    byAdding: .day, value: BackupReminderPolicy.repeatReminderDays, to: Date()
                ) ?? Date())
            }
            onRestored(summary)
        } catch {
            onMessage("恢复失败。" + ((error as? BackupError)?.errorDescription ?? "数据未更改，请稍后重试。"))
        }
    }
}

extension View {
    func backupFilePicker(
        isPresented: Binding<Bool>,
        purpose: BackupFilePurpose = .restore,
        session: AppSession,
        onFolder: @escaping (Result<URL, Error>) -> Void = { _ in },
        onRestored: @escaping (BillBackupService.RestoreSummary) -> Void,
        onMessage: @escaping (String?) -> Void
    ) -> some View {
        modifier(BackupFilePickerModifier(
            isPresented: isPresented, purpose: purpose, session: session,
            onFolder: onFolder, onRestored: onRestored, onMessage: onMessage
        ))
    }

    /// 把 `isPresented` 置为 true 即生成备份并打开系统「存储到文件」；结果文案经 `onMessage` 交回（取消时为 nil）。
    func backupExporter(
        isPresented: Binding<Bool>,
        session: AppSession,
        onMessage: @escaping (String?) -> Void
    ) -> some View {
        modifier(BackupExporterModifier(isPresented: isPresented, session: session, onMessage: onMessage))
    }
}
