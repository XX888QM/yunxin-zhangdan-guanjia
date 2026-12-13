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

        XCTAssertEqual(outcome, .succeeded(fileName: "云鑫账单备份-20261111.json"))
        let file = backupDirectory.appendingPathComponent("云鑫账单备份-20261111.json")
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
        let file = backupDirectory.appendingPathComponent("云鑫账单备份-20261111.json")
        service.runNow(makeData: { original }, now: now)
        try service.setFolder(folder)
        let empty = try ModelContainer(
            for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let makeData = { try BillBackupService.exportData(modelContext: empty.mainContext, now: now, allowEmpty: false) }
        guard case .failed(let message) = service.runNow(makeData: makeData, now: now) else {
            return XCTFail("重选同一文件夹不能用空账本覆盖旧备份")
        }
        XCTAssertTrue(message.contains("暂无账单"))
        let next = await service.runIfNeededInBackground(makeData: makeData, now: day(2026, 11, 12, hour: 9))
        guard case .failed = next else { return XCTFail("空账本不得在次日轮换备份") }
        XCTAssertNil(service.lastAutoBackupAt)
        XCTAssertEqual(try Data(contentsOf: file), original)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: backupDirectory.path), [file.lastPathComponent])
        XCTAssertNoThrow(try BillBackupService.exportData(modelContext: empty.mainContext, now: now))
    }

    func testClockRollbackKeepsJustWrittenBackupAndFourLatestOtherDates() throws {
        let service = try enabledService()
        for date in [11, 12, 13, 14, 15, 7] {
            let outcome = service.runNow(makeData: { Data([UInt8(date)]) }, now: day(2026, 11, date, hour: 9))
            guard case .succeeded = outcome else { return XCTFail("写入失败") }
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: backupDirectory.path)
        XCTAssertEqual(names.sorted(), ["07", "12", "13", "14", "15"].map { "云鑫账单备份-202611\($0).json" })
        XCTAssertEqual(try Data(contentsOf: backupDirectory.appendingPathComponent("云鑫账单备份-20261107.json")), Data([7]))
    }

    func testRotationKeepsFiveNewestAndLeavesUnrelatedFiles() throws {
        let service = try enabledService()
        try FileManager.default.createDirectory(at: backupDirectory, withIntermediateDirectories: true)
        let unrelated = [
            "云鑫账单备份-手动.json",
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
        let managed = names.filter(AutoBackupService.isManagedBackupFileName).sorted()
        XCTAssertEqual(managed, (3...7).map { "云鑫账单备份-2026110\($0).json" })
        for name in unrelated {
            XCTAssertTrue(names.contains(name), "不应删除无关文件 \(name)")
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("云鑫账单备份-20200101.json").path))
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

        XCTAssertEqual(outcome, .failed(message: "备份数据生成失败，未写入文件：备注超长"))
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
        XCTAssertTrue(FileManager.default.fileExists(atPath: backupDirectory.appendingPathComponent("云鑫账单备份-20261111.json").path), "关闭不删已写出的备份")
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
