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
                VStack(alignment: .leading, spacing: 4) {
                    Text(session.lastSuccessfulBackupAt.map { "上次备份：\(SettingsDateText.monthDayTime($0))" }
                         ?? "尚未备份")
                        .font(.headline)
                        .accessibilityIdentifier("settings.backup.lastSuccess")
                    Text("仅记录本机导出成功的时间。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("settings.backup.history.note")
                }
                Button {
                    message = nil
                    isExporting = true
                } label: {
                    Label("导出备份", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(PrimaryButtonStyle())
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                .accessibilityIdentifier("settings.export")
            } footer: {
                Text("账单数据仅保存在本机。更换设备或删除 App 前，请先导出备份并保存至「文件」或 iCloud 云盘。备份文件未加密，请妥善保管。")
            }

            autoBackupSection

            Section {
                Button {
                    showsImporter = true
                } label: {
                    Label("从备份恢复", systemImage: "square.and.arrow.down")
                }
                .accessibilityIdentifier("settings.import")

                Button {
                    showsBackupVerifier = true
                } label: {
                    Label("检查备份文件", systemImage: "checkmark.shield")
                }
                .accessibilityIdentifier("settings.backup.verify")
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
                Text("恢复时不会覆盖本机已有的账单。「检查备份文件」仅校验文件是否可用，不写入任何数据。")
            }

            Section {
                Button("清空全部数据", role: .destructive) {
                    showsDeleteConfirmation = true
                }
                .disabled(isDeleting)
                .accessibilityIdentifier("settings.clearData")
            } footer: {
                Text("将删除本机的全部账单及提醒，已导出的备份文件不受影响。")
            }
        }
        .navigationTitle("备份与恢复")
        .navigationBarTitleDisplayMode(.inline)
        .backupExporter(isPresented: $isExporting, session: session) { message = $0 }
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
            if needsBackupBeforeClearing {
                Button("先导出备份") { isExporting = true }
            }
            Button("清空全部数据", role: .destructive) { clearAllData() }
            Button("取消", role: .cancel) {}
        } message: {
            Text(needsBackupBeforeClearing
                 ? "将永久删除所有信用卡、账单和还款记录，且无法撤销。近期尚未导出备份，建议先导出。"
                 : "将永久删除所有信用卡、账单和还款记录，且无法撤销。")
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
            Text("将导入 \(Self.contentsText(document))；本机已有的记录将跳过，不会被覆盖。如旧版备份中存在与本机同日且无法区分的账期，将停止导入，数据保持不变。")
        }
    }

    private var autoBackupSection: some View {
        Section {
            if autoBackup.isEnabled {
                LabeledContent("备份位置") {
                    Text(autoBackup.folderDisplayName ?? "所选文件夹")
                        .accessibilityIdentifier("settings.autoBackup.folder")
                }
                Text(autoBackup.lastAutoBackupAt.map { "上次自动备份：\(SettingsDateText.monthDayTime($0))" }
                     ?? "尚未自动备份")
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
            Text("开启后，每天首次打开 App 时将在所选文件夹中自动保存一份备份，最多保留 5 份；可选择 iCloud 云盘中的文件夹。备份文件未加密，包含账单名称、金额及参考信息，请存放在可信的位置。本 App 不联网。")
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
            makeData: { try BillBackupService.exportData(modelContext: modelContext, now: now) },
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
            message = "备份文件检查通过：包含 \(Self.contentsText(document))，未写入任何数据。导入时将跳过本机已有的记录；如旧版备份中存在无法区分的同日账期，将停止导入。"
        } catch let error as BackupError {
            message = error.errorDescription
        } catch {
            message = "无法读取该备份，请确认是本 App 导出的文件。"
        }
    }

    /// 「3 笔账单（共 40 期）」：账单 = 计划 + 单独记的账单，期 = 全部账期。
    private static func contentsText(_ document: BillBackupDocumentModel) -> String {
        let billCount = document.plans.reduce(0) { $0 + $1.bills.count } + document.looseBills.count
        return "\(document.plans.count + document.looseBills.count) 笔账单（共 \(billCount) 期）"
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
                    message = "已导入 \(added) 条记录，但账单更新失败，请重新打开 App 后重试。"
                    return
                }
                let reminderErrors = await NotificationCoordinator(
                    modelContext: modelContext,
                    scheduler: notificationScheduler
                ).reconcile()
                let result = added > 0
                    ? "已恢复 \(added) 条记录，\(skipped) 条本机已存在，已跳过"
                    : "没有需要恢复的记录，\(skipped) 条本机已存在，已跳过"
                if notificationScheduler.shouldPresentCapacityWarning(for: reminderErrors) {
                    message = "\(result)。\(reminderErrors.capacityDescription)"
                } else if reminderErrors.isSuccessful || reminderErrors.failedOnlyForAuthorization {
                    message = "\(result)。"
                } else {
                    message = "\(result)；提醒未能更新，请稍后重试。"
                }
            }
        } catch {
            message = "导入失败，数据未更改。\(error.localizedDescription)"
        }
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
