import Combine
import Foundation
import UIKit

/// 自动备份一次的结果；UI 路径一律拿结果，不抛错。
enum AutoBackupOutcome: Equatable {
    /// 未开启，或今天已成功备份过。
    case skipped
    case succeeded(fileName: String)
    case failed(message: String)
}

/// 自动备份到用户选择的文件夹（「文件」App 中的本机/iCloud 云盘/第三方位置）。
///
/// 规则：
/// - 用户用 `.fileImporter(allowedContentTypes: [.folder])` 选一次文件夹，这里保存书签（iOS 只支持 `[]` 选项，
///   `.withSecurityScope` 仅 macOS）；每次访问前解析书签，过期则用解析出的 URL 重建。
/// - 每个自然日最多自动成功一次（`shouldRun`）：App 回到前台时调用 `runIfNeeded`；失败不记成功时间，下次回前台重试。
/// - 写入 `<所选文件夹>/云鑫账单备份/云鑫账单备份-yyyyMMdd.json`，同一天重复写覆盖当天文件（原子写入）。
/// - 保留刚写入的文件和其余日期最新的 4 份；文件夹里其他任何文件都不碰。
/// - 所选文件夹本身不存在时直接失败，不会替用户重新创建。
/// - 不引用 App 业务类型：备份内容由调用方的 `makeData`（如 `BillBackupService.exportData`）提供，抛错则不写任何文件。
@MainActor
final class AutoBackupService: ObservableObject {
    nonisolated static let bookmarkKey = "autoBackup.bookmark"
    nonisolated static let folderNameKey = "autoBackup.folderName"
    nonisolated static let lastSuccessAtKey = "autoBackup.lastSuccessAt"
    nonisolated static let lastFailureMessageKey = "autoBackup.lastFailureMessage"
    nonisolated static let deviceTagsKey = "autoBackup.deviceTags"

    nonisolated static let subfolderName = "云鑫账单备份"
    nonisolated static let filePrefix = "云鑫账单备份-"
    nonisolated static let retainedFileCount = 5

    @Published private(set) var folderDisplayName: String?
    @Published private(set) var lastAutoBackupAt: Date?
    @Published private(set) var lastFailureMessage: String?

    var isEnabled: Bool { defaults.data(forKey: Self.bookmarkKey) != nil }

    var deviceTag: String {
        var tags = defaults.dictionary(forKey: Self.deviceTagsKey) as? [String: String] ?? [:]
        if let tag = tags[deviceID] { return tag }
        let tag = String(UUID().uuidString.prefix(6))
        tags[deviceID] = tag
        defaults.set(tags, forKey: Self.deviceTagsKey)
        return tag
    }

    private let defaults: UserDefaults
    private let calendar: Calendar
    private let deviceID: String
    /// 后台自动备份正在写的文件夹（书签）：同一天的备份写同一个文件，同一文件夹期间不再开始另一次写入，
    /// 免得旧数据晚写完覆盖新备份。换了文件夹则互不影响。
    private var writingBookmark: Data?
    private var disableGeneration: UInt = 0

    init(
        defaults: UserDefaults = .standard,
        calendar: Calendar = .current,
        deviceID: String = UIDevice.current.identifierForVendor?.uuidString ?? ""
    ) {
        self.defaults = defaults
        self.calendar = calendar
        self.deviceID = deviceID
        folderDisplayName = Self.displayName(defaults.string(forKey: Self.folderNameKey))
        lastAutoBackupAt = defaults.object(forKey: Self.lastSuccessAtKey) as? Date
        lastFailureMessage = defaults.string(forKey: Self.lastFailureMessageKey)
    }

    /// 保存 fileImporter 返回的文件夹并开启自动备份；换文件夹会清空上次成功时间，让下一次 `runIfNeeded` 立即执行。
    func setFolder(_ url: URL) throws {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let bookmark = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        defaults.set(bookmark, forKey: Self.bookmarkKey)
        setFolderName(url.lastPathComponent)
        setLastSuccess(nil)
        setFailure(nil)
    }

    /// 关闭自动备份：只清本机设置，已写出的备份文件保留。
    func disable() {
        disableGeneration &+= 1
        defaults.removeObject(forKey: Self.bookmarkKey)
        setFolderName(nil)
        setLastSuccess(nil)
        setFailure(nil)
    }

    /// 已开启，且从未成功过或上次成功不在今天（按注入的日历判断）。
    func shouldRun(now: Date) -> Bool {
        guard isEnabled else { return false }
        guard let lastAutoBackupAt else { return true }
        return !calendar.isDate(lastAutoBackupAt, inSameDayAs: now)
    }

    @discardableResult
    func runIfNeeded(makeData: () throws -> Data, now: Date) -> AutoBackupOutcome {
        guard shouldRun(now: now) else { return .skipped }
        return runNow(makeData: makeData, now: now)
    }

    /// 立即备份（设置页「立即备份」或刚选完文件夹时用）。
    @discardableResult
    func runNow(makeData: () throws -> Data, now: Date) -> AutoBackupOutcome {
        if let writingBookmark, writingBookmark == defaults.data(forKey: Self.bookmarkKey) {
            return .failed(message: "正在进行自动备份，请稍后再试。")
        }
        let outcome = perform(makeData: makeData, now: now)
        switch outcome {
        case .succeeded:
            setLastSuccess(now)
            setFailure(nil)
        case .failed(let message):
            setFailure(message)
        case .skipped:
            setFailure(nil)
        }
        return outcome
    }

    /// 回前台时用：数据在主线程生成（SwiftData 要求），写文件放到后台线程，
    /// iCloud 云盘或网盘响应慢时不卡界面。
    func runIfNeededInBackground(makeData: () throws -> Data, now: Date) async -> AutoBackupOutcome {
        guard shouldRun(now: now), writingBookmark == nil else { return .skipped }
        let generation = disableGeneration
        defer { writingBookmark = nil }
        let outcome: AutoBackupOutcome
        let prepared = prepare(makeData: makeData)
        // 在 prepare 之后取：书签过期时 prepare 会刷新存储的书签数据。
        writingBookmark = defaults.data(forKey: Self.bookmarkKey)
        switch prepared {
        case let .failure(failed):
            outcome = failed.outcome
        case let .success((folder, data)):
            let deviceTag = deviceTag
            let fileName = Self.fileName(for: now, calendar: calendar, deviceTag: deviceTag)
            outcome = await Task.detached(priority: .utility) {
                Self.write(data: data, fileName: fileName, deviceTag: deviceTag, to: folder)
            }.value
        }
        guard generation == disableGeneration else { return .skipped }
        // 写的过程中用户换了文件夹：这次结果属于旧位置，不能记成新位置「今天已备份」。
        guard defaults.data(forKey: Self.bookmarkKey) == writingBookmark else { return isEnabled ? outcome : .skipped }
        switch outcome {
        case .succeeded:
            setLastSuccess(now)
            setFailure(nil)
        case .failed(let message):
            setFailure(message)
        case .skipped:
            setFailure(nil)
        }
        return outcome
    }

    // MARK: - 实现

    private func prepare(makeData: () throws -> Data) -> Result<(URL, Data), AutoBackupFailure> {
        guard let bookmark = defaults.data(forKey: Self.bookmarkKey) else {
            return .failure(AutoBackupFailure(.failed(message: "尚未选择自动备份文件夹。")))
        }
        guard let folder = resolveFolder(bookmark) else {
            return .failure(AutoBackupFailure(.failed(message: "无法访问自动备份文件夹，可能已被删除、移动或授权已失效，请重新选择文件夹。")))
        }
        do {
            return .success((folder, try makeData()))
        } catch BackupError.emptyAutomaticBackup {
            return .failure(AutoBackupFailure(.skipped))
        } catch {
            let reason = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            return .failure(AutoBackupFailure(.failed(message: "备份未完成：\(reason)")))
        }
    }

    private func perform(makeData: () throws -> Data, now: Date) -> AutoBackupOutcome {
        switch prepare(makeData: makeData) {
        case let .failure(failed):
            return failed.outcome
        case let .success((folder, data)):
            let deviceTag = deviceTag
            let fileName = Self.fileName(for: now, calendar: calendar, deviceTag: deviceTag)
            return Self.write(data: data, fileName: fileName, deviceTag: deviceTag, to: folder)
        }
    }

    private nonisolated static func write(
        data: Data, fileName: String, deviceTag: String, to folder: URL
    ) -> AutoBackupOutcome {
        let accessing = folder.startAccessingSecurityScopedResource()
        defer { if accessing { folder.stopAccessingSecurityScopedResource() } }

        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return .failed(message: "自动备份文件夹不存在，请重新选择文件夹。")
        }

        let directory = folder.appendingPathComponent(Self.subfolderName, isDirectory: true)
        do {
            // 上面已确认所选文件夹存在，这里只会补建「云鑫账单备份」子文件夹。
            try Self.coordinate(writing: directory) { directory in
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: nil)
            }
            try Self.coordinate(writing: directory.appendingPathComponent(fileName), options: .forReplacing) { target in
                try data.write(to: target, options: .atomic)
            }
        } catch {
            return .failed(message: Self.writeFailureMessage(error))
        }
        // ponytail: 轮换失败不影响本次备份成功，下次成功时会再清。
        Self.pruneOldBackups(in: directory, keeping: fileName, deviceTag: deviceTag)
        return .succeeded(fileName: fileName)
    }

    private func resolveFolder(_ bookmark: Data) -> URL? {
        var isStale = false
        guard let url = try? URL(
            resolvingBookmarkData: bookmark,
            options: [.withoutUI],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ), !url.pathComponents.contains(".Trash") else { return nil }
        if isStale {
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            if let refreshed = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
                defaults.set(refreshed, forKey: Self.bookmarkKey)
                setFolderName(url.lastPathComponent)
            }
        }
        return url
    }

    private nonisolated static func pruneOldBackups(in directory: URL, keeping fileName: String, deviceTag: String) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
        // 时钟回拨后当天文件可能最旧，仍要为本次成功写入保留一个位置。
        // 只轮换普通文件：用户放进来的同名文件夹不能被当成旧备份删掉。
        let backups = names.filter { name in
            guard name != fileName, Self.isManagedBackupFileName(name, deviceTag: deviceTag) else { return false }
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(
                atPath: directory.appendingPathComponent(name).path, isDirectory: &isDirectory
            ) && !isDirectory.boolValue
        }.sorted(by: >)
        for name in backups.dropFirst(Self.retainedFileCount - 1) {
            try? Self.coordinate(writing: directory.appendingPathComponent(name), options: .forDeleting) { url in
                try FileManager.default.removeItem(at: url)
            }
        }
    }

    /// iCloud 云盘/第三方文件提供方要求经 NSFileCoordinator 读写。
    private nonisolated static func coordinate(
        writing url: URL,
        options: NSFileCoordinator.WritingOptions = [],
        _ body: (URL) throws -> Void
    ) throws {
        var coordinationError: NSError?
        var bodyError: Error?
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: url, options: options, error: &coordinationError) { url in
            do { try body(url) } catch { bodyError = error }
        }
        if let bodyError { throw bodyError }
        if let coordinationError { throw coordinationError }
    }

    private static func displayName(_ name: String?) -> String? {
        ["File Provider Storage": "我的 iPhone", "com~apple~CloudDocs": "iCloud 云盘"][name ?? ""] ?? name
    }

    private func setFolderName(_ name: String?) {
        folderDisplayName = Self.displayName(name)
        defaults.set(name, forKey: Self.folderNameKey)
    }

    private func setLastSuccess(_ date: Date?) {
        lastAutoBackupAt = date
        defaults.set(date, forKey: Self.lastSuccessAtKey)
    }

    private func setFailure(_ message: String?) {
        lastFailureMessage = message
        defaults.set(message, forKey: Self.lastFailureMessageKey)
    }

    // MARK: - 纯函数

    static func fileName(for date: Date, calendar: Calendar, deviceTag: String) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        let stamp = String(format: "%04d%02d%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
        return "\(filePrefix)\(stamp)-\(deviceTag).json"
    }

    /// 只认本服务写出的文件名：前缀 + 8 位数字 + .json，其余一律不删。
    nonisolated static func isManagedBackupFileName(_ name: String, deviceTag: String) -> Bool {
        let suffix = "-\(deviceTag).json"
        guard name.hasPrefix(filePrefix), name.hasSuffix(suffix) else { return false }
        let stamp = name.dropFirst(filePrefix.count).dropLast(suffix.count)
        return stamp.count == 8 && stamp.allSatisfy { $0.isASCII && $0.isNumber }
    }

    nonisolated static func writeFailureMessage(_ error: Error) -> String {
        let nsError = error as NSError
        let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
        let posixCode: Int32? = [nsError, underlying].compactMap { $0 }
            .first { $0.domain == NSPOSIXErrorDomain }
            .map { Int32($0.code) }
        let cocoaCode = nsError.domain == NSCocoaErrorDomain ? nsError.code : nil

        if cocoaCode == CocoaError.fileWriteOutOfSpace.rawValue || posixCode == ENOSPC {
            return "存储空间不足，自动备份未完成，请清理空间后重试。"
        }
        if cocoaCode == CocoaError.fileWriteNoPermission.rawValue
            || cocoaCode == CocoaError.fileReadNoPermission.rawValue
            || posixCode == EACCES || posixCode == EPERM {
            return "没有在自动备份文件夹中保存文件的权限，请重新选择文件夹。"
        }
        if cocoaCode == CocoaError.fileNoSuchFile.rawValue
            || cocoaCode == CocoaError.fileWriteVolumeReadOnly.rawValue
            || posixCode == ENOENT || posixCode == EROFS {
            return "无法保存到自动备份文件夹，可能已被删除或不允许保存，请重新选择文件夹。"
        }
        return "自动备份未完成（错误代码 \(nsError.code)），请稍后重试或重新选择文件夹。"
    }
}

/// 把失败结果包成 Error，便于放进 `Result`。
struct AutoBackupFailure: Error {
    let outcome: AutoBackupOutcome
    init(_ outcome: AutoBackupOutcome) { self.outcome = outcome }
}
