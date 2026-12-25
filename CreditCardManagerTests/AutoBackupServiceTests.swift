import Foundation
import SwiftData
import XCTest
@testable import CreditCardManager

@MainActor
final class AutoBackupServiceTests: XCTestCase {
    private var folder: URL!
    private var suiteName: String!
    private var defaults: UserDefaults!

    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }()

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("AutoBackupServiceTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        suiteName = "AutoBackupServiceTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
        defaults.removePersistentDomain(forName: suiteName)
    }

    func testFirstRunWritesDatedFileAndRecordsSuccess() throws {
        let service = try enabledService()
        let now = day(2026, 11, 11, hour: 9)
        XCTAssertTrue(service.shouldRun(now: now))

        let outcome = service.runIfNeeded(makeData: { Data("v1".utf8) }, now: now)

        let name = "云鑫账单备份-20261111-\(service.deviceTag).json"
        XCTAssertEqual(outcome, .succeeded(fileName: name))
        let file = backupDirectory.appendingPathComponent(name)
        XCTAssertEqual(try Data(contentsOf: file), Data("v1".utf8))
        XCTAssertEqual(service.lastAutoBackupAt, now)
        XCTAssertNil(service.lastFailureMessage)
        XCTAssertEqual(service.folderDisplayName, folder.lastPathComponent)
        XCTAssertEqual(AutoBackupService(defaults: defaults, calendar: calendar).lastAutoBackupAt, now)
    }

    func testSameDayDoesNotRunAgainButNextDayDoes() throws {
        let service = try enabledService()
        service.runIfNeeded(makeData: { Data("first".utf8) }, now: day(2026, 11, 11, hour: 8))

        var calls = 0
        let again = service.runIfNeeded(makeData: { calls += 1; return Data() }, now: day(2026, 11, 11, hour: 23))
        XCTAssertEqual(again, .skipped)
        XCTAssertEqual(calls, 0, "跳过时不应生成备份数据")

        XCTAssertTrue(service.shouldRun(now: day(2026, 11, 12, hour: 0)))
    }

    func testEmptyLedgerCannotOverwriteOrRotateBackupsAfterReselectingFolder() async throws {
        let service = try enabledService()
        let now = day(2026, 11, 11, hour: 9)
        let original = Data("existing".utf8)
        let file = backupDirectory.appendingPathComponent("云鑫账单备份-20261111-\(service.deviceTag).json")
        service.runNow(makeData: { original }, now: now)
        try service.setFolder(folder)
        let empty = try ModelContainer(
            for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let makeData = { try BillBackupService.exportData(modelContext: empty.mainContext, now: now, allowEmpty: false) }
        XCTAssertEqual(service.runNow(makeData: makeData, now: now), .skipped, "重选同一文件夹不能用空账本覆盖旧备份")
        let next = await service.runIfNeededInBackground(makeData: makeData, now: day(2026, 11, 12, hour: 9))
        XCTAssertEqual(next, .skipped, "空账本不得在次日轮换备份")
        XCTAssertNil(service.lastAutoBackupAt)
        XCTAssertNil(service.lastFailureMessage, "没有账单时只是暂停，不能当成备份失败提示用户")
        XCTAssertEqual(try Data(contentsOf: file), original)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: backupDirectory.path), [file.lastPathComponent])
        XCTAssertNoThrow(try BillBackupService.exportData(modelContext: empty.mainContext, now: now))
    }

    func testBackupFinishingAfterAutoBackupIsTurnedOffIsNotCountedAsSuccess() async throws {
        let service = try enabledService()
        let writing = Task {
            await service.runIfNeededInBackground(makeData: { Data("x".utf8) }, now: day(2026, 11, 11, hour: 9))
        }
        await Task.yield()
        service.disable()

        let outcome = await writing.value

        XCTAssertEqual(outcome, .skipped, "写到一半被关闭（如清空全部数据），写完不能再记成刚备份过")
        XCTAssertNil(service.lastAutoBackupAt)
        XCTAssertEqual(try backupContents(), ["x"], "已写出的备份文件保留")
    }

    func testReenablingAutoBackupCannotReviveClearedBackupHistory() async throws {
        let service = try enabledService()
        let session = AppSession(defaults: defaults)
        let now = day(2026, 11, 11, hour: 9)
        let other = folder.appendingPathComponent("other", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        session.recordSuccessfulBackup(at: now)

        let outcome = await service.runIfNeededInBackground(makeData: {
            service.disable()
            session.clearBackupHistory()
            try service.setFolder(other)
            XCTAssertEqual(service.runNow(makeData: { throw BackupError.emptyAutomaticBackup }, now: now), .skipped)
            return Data("old".utf8)
        }, now: now)
        if case .succeeded = outcome { session.recordSuccessfulBackup(at: now) }

        XCTAssertEqual(outcome, .skipped)
        XCTAssertNil(session.lastSuccessfulBackupAt)
        XCTAssertNil(service.lastAutoBackupAt)
        XCTAssertTrue(service.shouldRun(now: now))
        XCTAssertEqual(try backupContents(), ["old"])
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: other.path).isEmpty)
    }

    func testClockRollbackKeepsJustWrittenBackupAndFourLatestOtherDates() throws {
        let service = try enabledService()
        for date in [11, 12, 13, 14, 15, 7] {
            let outcome = service.runNow(makeData: { Data([UInt8(date)]) }, now: day(2026, 11, date, hour: 9))
            guard case .succeeded = outcome else { return XCTFail("写入失败") }
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: backupDirectory.path)
        XCTAssertEqual(names.sorted(), ["07", "12", "13", "14", "15"].map { "云鑫账单备份-202611\($0)-\(service.deviceTag).json" })
        let latest = backupDirectory.appendingPathComponent("云鑫账单备份-20261107-\(service.deviceTag).json")
        XCTAssertEqual(try Data(contentsOf: latest), Data([7]))
    }

    func testRotationKeepsFiveNewestAndLeavesUnrelatedFiles() throws {
        let service = try enabledService()
        try FileManager.default.createDirectory(at: backupDirectory, withIntermediateDirectories: true)
        let unrelated = [
            "云鑫账单备份-手动.json",
            "云鑫账单备份-20200101.json",
            "云鑫账单备份-20200101-另一台.json",
            BackupExport.defaultFileName(now: day(2020, 1, 1, hour: 9)) + ".json",
            "云鑫账单备份-20200101.json.bak",
            "云鑫账单备份-2020010.json",
            "notes.txt",
        ]
        for name in unrelated {
            try Data("keep".utf8).write(to: backupDirectory.appendingPathComponent(name))
        }
        try Data("keep".utf8).write(to: folder.appendingPathComponent("云鑫账单备份-20200101.json"))

        for offset in 0..<7 {
            let outcome = service.runNow(makeData: { Data("\(offset)".utf8) }, now: day(2026, 11, 1 + offset, hour: 10))
            guard case .succeeded = outcome else { return XCTFail("第 \(offset) 次备份失败：\(outcome)") }
        }

        let names = try FileManager.default.contentsOfDirectory(atPath: backupDirectory.path)
        let managed = names.filter { AutoBackupService.isManagedBackupFileName($0, deviceTag: service.deviceTag) }.sorted()
        XCTAssertEqual(managed, (3...7).map { "云鑫账单备份-2026110\($0)-\(service.deviceTag).json" })
        for name in unrelated {
            XCTAssertTrue(names.contains(name), "不应删除无关文件 \(name)")
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("云鑫账单备份-20200101.json").path))
    }

    func testPhonesSharingOneFolderNeverOverwriteOrRotateEachOthersBackups() throws {
        let otherSuite = "AutoBackupServiceTests.\(UUID().uuidString)"
        let otherDefaults = try XCTUnwrap(UserDefaults(suiteName: otherSuite))
        defer { otherDefaults.removePersistentDomain(forName: otherSuite) }
        let oldPhone = try enabledService()
        let newPhone = AutoBackupService(defaults: otherDefaults, calendar: calendar)
        try newPhone.setFolder(folder)
        try FileManager.default.createDirectory(at: backupDirectory, withIntermediateDirectories: true)
        try Data("legacy".utf8).write(to: backupDirectory.appendingPathComponent("云鑫账单备份-20261101.json"))

        for date in 1...3 {
            oldPhone.runNow(makeData: { Data("old\(date)".utf8) }, now: day(2026, 11, date, hour: 9))
        }
        for date in 3...9 {
            newPhone.runNow(makeData: { Data("new\(date)".utf8) }, now: day(2026, 11, date, hour: 9))
        }

        XCTAssertEqual(
            try backupContents(),
            ["legacy", "new5", "new6", "new7", "new8", "new9", "old1", "old2", "old3"],
            "只轮换本机写的备份，别的手机和旧版本留下的一律保留"
        )
    }

    func testSettingsCopiedToNewPhoneStillBackUpToSeparateFiles() throws {
        let now = day(2026, 11, 11, hour: 9)
        let oldPhone = AutoBackupService(defaults: defaults, calendar: calendar, deviceID: "旧手机")
        try oldPhone.setFolder(folder)
        oldPhone.runNow(makeData: { Data("old".utf8) }, now: now)

        for content in ["new", "newer"] {
            AutoBackupService(defaults: defaults, calendar: calendar, deviceID: "新手机")
                .runNow(makeData: { Data(content.utf8) }, now: now)
        }

        XCTAssertEqual(try backupContents(), ["newer", "old"], "整机迁移会带走本机设置，新手机仍要用自己的文件名")
    }

    func testManualExportNameContainsLocalDate() throws {
        let earlyMorning = try XCTUnwrap(Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 0, minute: 30)))
        XCTAssertEqual(BackupExport.defaultFileName(now: earlyMorning), "云鑫账单备份-2026-12-03")
    }

    func testFolderMovedToRecentlyDeletedIsUnavailableUntilPutBack() throws {
        let service = try enabledService()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AutoBackupServiceTests-\(UUID().uuidString)", isDirectory: true)
        let trashed = root.appendingPathComponent(".Trash", isDirectory: true)
            .appendingPathComponent(folder.lastPathComponent, isDirectory: true)
        try FileManager.default.createDirectory(at: trashed.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.moveItem(at: folder, to: trashed)

        let outcome = service.runIfNeeded(makeData: { Data("x".utf8) }, now: day(2026, 11, 11, hour: 9))

        guard case .failed(let message) = outcome else { return XCTFail("不能写进「最近删除」并报成功：\(outcome)") }
        XCTAssertTrue(message.contains("重新选择文件夹"))
        XCTAssertEqual(service.lastFailureMessage, message)
        XCTAssertNil(service.lastAutoBackupAt)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: trashed.path), [])

        try FileManager.default.moveItem(at: trashed, to: folder)
        service.runIfNeeded(makeData: { Data("ok".utf8) }, now: day(2026, 11, 11, hour: 10))
        XCTAssertNil(service.lastFailureMessage, "放回原处后应自动恢复备份")
        XCTAssertEqual(try backupContents(), ["ok"])
    }

    func testMissingFolderFailsWithMessageAndDoesNotRecreateIt() throws {
        let service = try enabledService()
        try FileManager.default.removeItem(at: folder)

        let outcome = service.runIfNeeded(makeData: { Data("x".utf8) }, now: day(2026, 11, 11, hour: 9))

        guard case .failed(let message) = outcome else { return XCTFail("应失败：\(outcome)") }
        XCTAssertTrue(message.contains("文件夹"))
        XCTAssertEqual(service.lastFailureMessage, message)
        XCTAssertNil(service.lastAutoBackupAt)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        XCTAssertTrue(service.shouldRun(now: day(2026, 11, 11, hour: 10)), "失败后应允许当天重试")
    }

    func testMakeDataFailureWritesNothing() throws {
        struct ExportFailure: LocalizedError {
            var errorDescription: String? { "备注超长" }
        }
        let service = try enabledService()

        let outcome = service.runNow(makeData: { throw ExportFailure() }, now: day(2026, 11, 11, hour: 9))

        XCTAssertEqual(outcome, .failed(message: "备份未完成：备注超长"))
        let names = (try? FileManager.default.contentsOfDirectory(atPath: backupDirectory.path)) ?? []
        XCTAssertTrue(names.isEmpty)
        XCTAssertNil(service.lastAutoBackupAt)
    }

    func testFailureClearedBySuccessAndDisableClearsState() throws {
        let service = try enabledService()
        service.runNow(makeData: { throw CocoaError(.fileWriteUnknown) }, now: day(2026, 11, 11, hour: 9))
        XCTAssertNotNil(service.lastFailureMessage)
        service.runNow(makeData: { Data("ok".utf8) }, now: day(2026, 11, 11, hour: 10))
        XCTAssertNil(service.lastFailureMessage)

        service.disable()

        XCTAssertFalse(service.isEnabled)
        XCTAssertNil(service.folderDisplayName)
        XCTAssertNil(service.lastAutoBackupAt)
        XCTAssertFalse(service.shouldRun(now: day(2026, 11, 12, hour: 9)))
        XCTAssertEqual(service.runIfNeeded(makeData: { Data() }, now: day(2026, 11, 12, hour: 9)), .skipped)
        XCTAssertNil(defaults.data(forKey: AutoBackupService.bookmarkKey))
        XCTAssertEqual(try backupContents(), ["ok"], "关闭不删已写出的备份")
        XCTAssertFalse(AutoBackupService(defaults: defaults, calendar: calendar).isEnabled)
    }

    func testWriteFailureMessagesAreChinese() {
        XCTAssertTrue(AutoBackupService.writeFailureMessage(CocoaError(.fileWriteOutOfSpace)).contains("存储空间不足"))
        XCTAssertTrue(AutoBackupService.writeFailureMessage(CocoaError(.fileWriteNoPermission)).contains("权限"))
        XCTAssertTrue(AutoBackupService.writeFailureMessage(NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))).contains("存储空间不足"))
    }

    // MARK: - Helpers

    private var backupDirectory: URL {
        folder.appendingPathComponent(AutoBackupService.subfolderName, isDirectory: true)
    }

    private func backupContents() throws -> [String] {
        try FileManager.default.contentsOfDirectory(at: backupDirectory, includingPropertiesForKeys: nil)
            .map { String(decoding: try Data(contentsOf: $0), as: UTF8.self) }
            .sorted()
    }

    private func enabledService() throws -> AutoBackupService {
        let service = AutoBackupService(defaults: defaults, calendar: calendar)
        try service.setFolder(folder)
        XCTAssertTrue(service.isEnabled)
        return service
    }

    private func day(_ year: Int, _ month: Int, _ day: Int, hour: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }
}
