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
    @State private var showsImporter = false
    @State private var showsBackupVerifier = false
    @State private var pendingImport: BillBackupDocumentModel?
    @State private var showsAutoBackupFolderPicker = false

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
                    showsBackupVerifier = true
                } label: {
                    Label { Text("检查备份文件") } icon: { AppIcon("file-check", size: 20) }
                }
                .accessibilityIdentifier("settings.backup.verify")

                Button {
                    showsImporter = true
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
                Text("检查与恢复")
            } footer: {
                Text("检查时仅预览可恢复的记录，不写入数据。恢复时不会覆盖本机记录。未关联计划的旧账单无法恢复原卡片关联。")
            }

            Section {
                Button(role: .destructive) {
                    showsDeleteConfirmation = true
                } label: {
                    Label { Text("清空全部数据") } icon: { AppIcon("trash-2", size: 20) }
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
        .alert("确定清空全部本地数据？", isPresented: $showsDeleteConfirmation) {
            if needsBackupBeforeClearing {
                Button("先导出备份") { isExporting = true }
            }
            Button("清空全部数据", role: .destructive) { clearAllData() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将永久删除本机所有信用卡、账单、还款记录和提醒。此操作无法撤销。"
                 + (needsBackupBeforeClearing ? "近 30 天内没有成功备份的记录，建议先导出备份。" : ""))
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
            Text("文件包含 \(Self.contentsText(document))。\n\n导入时将保留本机已有记录。尚未操作的未来账期如与本机计划不符，将跳过。若旧版备份中存在无法区分的同日账期，将停止导入。\(Self.legacyCardNotice(document))")
        }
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
                    showsAutoBackupFolderPicker = true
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
                    showsAutoBackupFolderPicker = true
                } label: {
                    Label { Text("选择文件夹并开启") } icon: { AppIcon("folder-plus", size: 20) }
                }
                .accessibilityIdentifier("settings.autoBackup.enable")
            }
        } header: {
            Text("自动备份")
        } footer: {
            Text("可选择本机或 iCloud 云盘文件夹。每天首次打开应用时自动备份，最多保留 5 份。没有账单和计划时暂停备份。")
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
        let outcome = autoBackup.runNow(
            makeData: { try BillBackupService.exportData(modelContext: modelContext, now: now, allowEmpty: false) },
            now: now
        )
        switch outcome {
        case .succeeded:
            session.recordSuccessfulBackup(at: now)
            message = "已备份至「\(autoBackup.folderDisplayName ?? "所选文件夹")」。"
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
        // 先解析校验，弹确认框预览条数，用户确认后再写入。
        pendingImport = readBackup(url)
    }

    private func readBackup(_ url: URL) -> BillBackupDocumentModel? {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
        do {
            return try BillBackupService.decode(BillBackupService.readImportData(from: url))
        } catch let error as BackupError {
            message = error.errorDescription
        } catch {
            message = "无法读取备份。请选择由本应用导出的 JSON 文件。"
        }
        return nil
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
        guard let document = readBackup(url) else { return }
        do {
            let summary = try BillBackupService.preflight(document, modelContext: modelContext)
            message = "备份文件检查通过，包含 \(Self.contentsText(document))。\n\n预计新增 \(summary.added) 条记录。"
                + Self.skipDetails(summary) + "\n\n本次检查未写入任何数据。导入时会重新核对旧版备份中的账期冲突。"
                + Self.legacyCardNotice(document)
        } catch let error as BackupError {
            message = error.errorDescription
        } catch {
            message = "无法读取本机账单，未能完成恢复检查。未写入任何数据，请稍后重试。"
        }
    }

    /// 「3 笔账单（共 40 期）」：账单 = 计划 + 单独记的账单，期 = 全部账期。
    private static func contentsText(_ document: BillBackupDocumentModel) -> String {
        let billCount = document.plans.reduce(0) { $0 + $1.bills.count } + document.looseBills.count
        return "\(document.plans.count + document.looseBills.count) 笔账单（共 \(billCount) 期）"
    }

    private static func legacyCardNotice(_ document: BillBackupDocumentModel) -> String {
        document.looseBills.isEmpty ? "" : "未关联计划的旧账单无法恢复原卡片关联。"
    }

    private static func skipDetails(_ summary: BillBackupService.RestoreSummary) -> String {
        var text = ""
        if summary.existing > 0 { text += "跳过本机已有的 \(summary.existing) 条记录。" }
        if summary.conflictingOccurrences > 0 {
            text += "另有 \(summary.conflictingOccurrences) 期与本机账期冲突，保留本机记录，不合并还款流水。"
        }
        if summary.outdatedFuture > 0 {
            text += "因本机计划已停用或规则不同，跳过 \(summary.outdatedFuture) 期未操作的未来账单。"
        }
        return text
    }

    private func performRestore(_ document: BillBackupDocumentModel) {
        message = nil
        do {
            let summary = try BillBackupService.restoreWithSummary(document, modelContext: modelContext)
            // 刚从备份文件恢复，用户手里已有备份；导入的账单保留原创建时间，不要立刻弹「还没有备份」。
            if summary.added > 0 {
                session.snoozeBackupReminder(until: Calendar.current.date(
                    byAdding: .day, value: BackupReminderPolicy.repeatReminderDays, to: Date()
                ) ?? Date())
            }
            Task {
                message = await Self.finishRestore(
                    summary, coordinator: NotificationCoordinator(modelContext: modelContext, scheduler: notificationScheduler)
                )
            }
        } catch {
            message = "导入失败，数据未更改。\(error.localizedDescription)"
        }
    }

    static func finishRestore(
        _ summary: BillBackupService.RestoreSummary, coordinator: NotificationCoordinator
    ) async -> String {
        var result = summary.added > 0 ? "已恢复 \(summary.added) 条记录。" : "没有新增记录。"
        result += skipDetails(summary)
        do {
            try BillPlanCoordinator(modelContext: coordinator.modelContext).reconcile()
        } catch {
            // 恢复已经提交。补期失败也要按已入库的账期刷新小组件和提醒。
            result += "未能补齐账期，请重新打开应用后重试。"
        }
        let report = await coordinator.reconcile()
        if coordinator.scheduler.shouldPresentCapacityWarning(for: report) {
            result += report.capacityDescription
        } else if report.failures.contains(where: { $0.stage == .fetch }) {
            result += "未能读取账期，提醒和小组件未更新。"
        } else if !report.isSuccessful && !report.failedOnlyForAuthorization {
            result += "提醒未能更新，请稍后重试。"
        }
        return result
    }

    private func clearAllData() {
        isDeleting = true
        message = nil
        Task {
            defer { isDeleting = false }
            do {
                // 先存库，再 cancelAll（见 LocalDataDeletion.perform）。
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
                    ? "全部本地数据已清空，自动备份已关闭。文件夹中已有的备份文件未删除。"
                    : "全部本地数据已清空。"
            } catch {
                message = "清空失败，数据未更改，请稍后重试。"
            }
        }
    }
}

// MARK: - 共享导出

/// 「导出备份」的数据、文案；备份页和首页的一键备份共用。
@MainActor
enum BackupExport {
    static func data(modelContext: ModelContext, now: Date = Date()) throws -> Data {
        let data = try BillBackupService.exportData(modelContext: modelContext, now: now)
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

    static func failureMessage(_ error: Error) -> String {
        if let error = error as? BackupError, case .exportNoteTooLong = error {
            return "未生成备份。" + (error.errorDescription ?? "")
        }
        return "未能生成备份。请检查金额、备注长度和还款记录，或确认数据未超出上限后重试。"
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

    func body(content: Content) -> some View {
        content
            .onChange(of: isPresented) { _, requested in
                guard requested else { return }
                do {
                    file = BillBackupFile(data: try BackupExport.data(modelContext: modelContext))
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
                defaultFilename: "云鑫账单备份"
            ) { result in
                switch result {
                case .success(let url):
                    // 只有系统确认写入成功才记录备份时间。
                    session.recordSuccessfulBackup(at: Date())
                    onMessage(BackupExport.successMessage(savedTo: url))
                case .failure(let error):
                    onMessage(fileOperationFailureMessage(error, fallback: "备份导出失败，请重试。"))
                }
                file = nil
                isPresented = false
            }
    }
}

extension View {
    /// 把 `isPresented` 置为 true 即生成备份并打开系统「存储到文件」；结果文案经 `onMessage` 交回（取消时为 nil）。
    func backupExporter(
        isPresented: Binding<Bool>,
        session: AppSession,
        onMessage: @escaping (String?) -> Void
    ) -> some View {
        modifier(BackupExporterModifier(isPresented: isPresented, session: session, onMessage: onMessage))
    }
}
