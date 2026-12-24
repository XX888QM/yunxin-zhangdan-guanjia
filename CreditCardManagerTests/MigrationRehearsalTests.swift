import SwiftData
import XCTest
@testable import CreditCardManager

/// 真实旧版 → 当前 V3 彩排用的自动化回归：磁盘 Store 迁移 + 旧版导出的 v1 JSON 回环。
/// Fixtures 必须作为测试 Bundle 资源（见 project.yml resources），缺失即失败，禁止 XCTSkip。
final class MigrationRehearsalTests: XCTestCase {
    private let rentPlanID = UUID(uuidString: "E98A37FD-0342-478C-A729-69536CE2D429")!
    private let broadbandPlanID = UUID(uuidString: "E91F436F-1D2E-422A-9191-FEED4783234B")!
    private let partialRentID = UUID(uuidString: "9B6BA801-82D9-4B66-BBAF-25ED47FC78A5")!
    private let editedRentID = UUID(uuidString: "511833C7-5677-4DFB-BB58-71BE02663CD4")!
    private let looseInspectionID = UUID(uuidString: "9150779B-E074-44CA-97FD-D26735B34085")!
    private let augRentID = UUID(uuidString: "8E88CD70-C252-4668-9F24-CC069C297E8F")!

    /// 固定时区，保证任意地区 Mac / 自托管 Runner 结果一致。
    private static let fixedTimeZone = TimeZone(identifier: "America/Los_Angeles")!

    private var fixedCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = Self.fixedTimeZone
        return calendar
    }

    private enum FixtureError: Error, CustomStringConvertible {
        case missing(String)

        var description: String {
            switch self {
            case .missing(let name):
                "缺少测试 Bundle fixture: \(name)。请确认 project.yml resources 已包含该文件并重新 xcodegen generate。"
            }
        }
    }

    // MARK: - Real disk store migration

    @MainActor
    func testRealDiskStoreMigratesAndReconcilesWithoutLosingHistory() throws {
        let source = try fixtureURL(named: "pre-schema-v2-rehearsal.store")
        try withTemporaryDirectory { directory in
            let storeURL = directory.appendingPathComponent("default.store")
            try FileManager.default.copyItem(at: source, to: storeURL)

            let expectedAfterCount = 34
            var occurrenceKeysAfter: Set<String> = []
            var editedDueDateBefore = Date.distantPast
            var partialPaidAmountBefore: Decimal = -1
            var partialNoteBefore: String?
            var partialCategoryBefore: BillCategory = .custom
            var editedNoteBefore: String?

            try autoreleasepool {
                let container = try ModelContainer(
                    for: Schema(versionedSchema: AppSchemaV5.self),
                    migrationPlan: AppSchemaMigrationPlan.self,
                    configurations: [ModelConfiguration(url: storeURL)]
                )
                let context = container.mainContext
                let plans = try context.fetch(FetchDescriptor<BillPlan>())
                let bills = try context.fetch(FetchDescriptor<Bill>())

                XCTAssertEqual(plans.count, 2, "迁移直后计划数应为 2")
                XCTAssertEqual(bills.count, 9, "迁移直后应保留旧库 9 条（含旧版 reconcile 补齐）")
                assertUniqueNonEmptyOccurrenceKeys(bills)

                let partial = try XCTUnwrap(bills.first { $0.id == partialRentID })
                XCTAssertEqual(partial.amount, 3_500)
                XCTAssertEqual(partial.paidAmount, 1_500)
                XCTAssertEqual(partial.note, "5 月房租，先付一半")
                XCTAssertEqual(partial.category, .rent)

                let edited = try XCTUnwrap(bills.first { $0.id == editedRentID })
                XCTAssertEqual(day(edited.dueDate), "2026-07-17")
                XCTAssertTrue(edited.isEdited)
                XCTAssertEqual(edited.note, "7 月房租，房东同意延两天")

                let loose = try XCTUnwrap(bills.first { $0.id == looseInspectionID })
                XCTAssertNil(loose.plan)
                XCTAssertEqual(loose.occurrenceKey, "legacy:\(looseInspectionID.uuidString)")
                XCTAssertEqual(loose.amount, 380)

                // 用普通值快照，避免 reconcile 后拿同一 Model 对象和自己比
                editedDueDateBefore = edited.dueDate
                partialPaidAmountBefore = partial.paidAmount
                partialNoteBefore = partial.note
                partialCategoryBefore = partial.category
                editedNoteBefore = edited.note

                try BillPlanCoordinator(
                    modelContext: context,
                    calendar: fixedCalendar,
                    now: { self.date(2026, 7, 24) }
                ).reconcile()

                let after = try context.fetch(FetchDescriptor<Bill>())
                let afterPlans = try context.fetch(FetchDescriptor<BillPlan>())
                XCTAssertEqual(afterPlans.count, 2, "reconcile 后计划数仍为 2")
                XCTAssertEqual(after.count, expectedAfterCount, "reconcile 后账单数应包含前瞻期")
                assertUniqueNonEmptyOccurrenceKeys(after)
                occurrenceKeysAfter = Set(after.map(\.occurrenceKey))

                let editedAfter = try XCTUnwrap(after.first { $0.id == editedRentID })
                let partialAfter = try XCTUnwrap(after.first { $0.id == partialRentID })
                XCTAssertEqual(editedAfter.dueDate, editedDueDateBefore, "改期账单 dueDate 不得被改写")
                XCTAssertEqual(editedAfter.note, editedNoteBefore)
                XCTAssertEqual(partialAfter.paidAmount, partialPaidAmountBefore)
                XCTAssertEqual(partialAfter.note, partialNoteBefore)
                XCTAssertEqual(partialAfter.category, partialCategoryBefore)

                let rentBills = after.filter { $0.plan?.id == rentPlanID }
                XCTAssertEqual(rentBills.count, 17)
                XCTAssertEqual(
                    Set(rentBills.filter { $0.dueDate <= self.date(2026, 7, 24) }.map { self.day($0.dueDate) }),
                    ["2026-03-15", "2026-04-15", "2026-05-15", "2026-06-15", "2026-07-17"],
                    "已有房租账期不得被前瞻生成改写"
                )
                XCTAssertEqual(rentBills.filter { $0.dueDate > self.date(2026, 7, 24) }.count, BillPlanCoordinator.futureOccurrenceCount)

                let broadbandBills = after.filter { $0.plan?.id == broadbandPlanID }
                XCTAssertEqual(broadbandBills.count, 16)
                XCTAssertEqual(
                    Set(broadbandBills.filter { $0.dueDate <= self.date(2026, 7, 24) }.map { self.day($0.dueDate) }),
                    ["2026-03-10", "2026-04-10", "2026-05-10", "2026-07-10"],
                    "已有宽带账期不得被前瞻生成改写"
                )
                XCTAssertEqual(broadbandBills.filter { $0.dueDate > self.date(2026, 7, 24) }.count, BillPlanCoordinator.futureOccurrenceCount)
                XCTAssertEqual(after.filter { $0.plan == nil }.count, 1, "应恰好 1 条一次性账单")

                let allGeneratedSummary = BillRules.dashboardSummary(
                    snapshots: after.map {
                        DashboardBillSnapshot(
                            amount: $0.amount,
                            paid: $0.paidAmount,
                            dueDate: $0.dueDate,
                            amountPending: $0.amountPending,
                            skipped: $0.isSkipped
                        )
                    },
                    now: date(2026, 7, 24),
                    calendar: fixedCalendar
                )
                XCTAssertEqual(allGeneratedSummary.allOutstanding, Decimal(56_680), "完整账期列表应包含前瞻未来期")

                let nextMonth = try XCTUnwrap(fixedCalendar.date(byAdding: .month, value: 1, to: date(2026, 7, 1)))
                let homeDashboardSummary = BillRules.dashboardSummary(
                    snapshots: after.filter { !$0.isSkipped && $0.dueDate < nextMonth }.map {
                        DashboardBillSnapshot(
                            amount: $0.amount,
                            paid: $0.paidAmount,
                            dueDate: $0.dueDate,
                            amountPending: $0.amountPending,
                            skipped: $0.isSkipped
                        )
                    },
                    now: date(2026, 7, 24),
                    calendar: fixedCalendar
                )
                XCTAssertEqual(homeDashboardSummary.allOutstanding, Decimal(13_240), "首页仅统计本月及逾期，不能被前瞻期膨胀")
                XCTAssertEqual(homeDashboardSummary.overdueOutstanding, Decimal(12_860), "逾期待还不得被前瞻期改变")
            }

            // 旧 ModelContainer 已离开作用域后再打开，避免同一 Store 被两个容器持有
            try autoreleasepool {
                let reopened = try ModelContainer(
                    for: Schema(versionedSchema: AppSchemaV5.self),
                    migrationPlan: AppSchemaMigrationPlan.self,
                    configurations: [ModelConfiguration(url: storeURL)]
                )
                let reopenedBills = try reopened.mainContext.fetch(FetchDescriptor<Bill>())
                let reopenedPlans = try reopened.mainContext.fetch(FetchDescriptor<BillPlan>())
                XCTAssertEqual(reopenedPlans.count, 2)
                XCTAssertEqual(reopenedBills.count, expectedAfterCount)
                assertUniqueNonEmptyOccurrenceKeys(reopenedBills)
                XCTAssertEqual(Set(reopenedBills.map(\.occurrenceKey)), occurrenceKeysAfter)
            }
        }
    }

    // MARK: - v1 backup import / v3 export restore

    @MainActor
    func testRealV1BackupImportExportRoundTrip() throws {
        let data = try fixtureData(named: "rehearsal-v1-backup.json")
        let document = try BillBackupService.decode(data, systemTimeZone: BeijingTime.zone)
        XCTAssertEqual(document.version, 1)
        XCTAssertEqual(document.plans.count, 2)
        XCTAssertEqual(document.looseBills.count, 1)

        try withTemporaryDirectory { directory in
            let storeURL = directory.appendingPathComponent("import.store")
            let expectedAfterReconcileCount = 34

            var sourcePlanCount = 0
            var sourceBillCount = 0
            var sourceBillSnapshots: [BillValueSnapshot] = []
            var sourceOccurrenceKeys: Set<String> = []
            var v3Document: BillBackupDocumentModel!

            try autoreleasepool {
                let container = try ModelContainer(
                    for: Schema(versionedSchema: AppSchemaV5.self),
                    configurations: [ModelConfiguration(url: storeURL)]
                )
                let context = container.mainContext
                let firstAdded = try BillBackupService.restore(document, modelContext: context)
                // 2 plans + 7 plan bills + 1 loose = 10
                XCTAssertEqual(firstAdded, 10, "v1 首次导入新增条数应为 10")

                let imported = try context.fetch(FetchDescriptor<Bill>())
                XCTAssertEqual(imported.count, 8, "v1 导入后账单应为 8 条")
                let edited = try XCTUnwrap(imported.first { $0.id == editedRentID })
                XCTAssertEqual(day(edited.dueDate), "2026-07-17")
                XCTAssertEqual(edited.note, "7 月房租，房东同意延两天")
                let partial = try XCTUnwrap(imported.first { $0.id == partialRentID })
                XCTAssertEqual(partial.paidAmount, 1_500)
                let loose = try XCTUnwrap(imported.first { $0.id == looseInspectionID })
                XCTAssertEqual(loose.title, "车辆年检")

                let editedDueDateBefore = edited.dueDate
                let partialPaidAmountBefore = partial.paidAmount
                let partialNoteBefore = partial.note
                let partialCategoryBefore = partial.category
                let editedNoteBefore = edited.note
                let looseNoteBefore = loose.note
                let looseAmountBefore = loose.amount

                let now = { self.date(2026, 7, 24) }
                try BillPlanCoordinator(modelContext: context, calendar: fixedCalendar, now: now).reconcile()

                let afterReconcile = try context.fetch(FetchDescriptor<Bill>())
                let afterPlans = try context.fetch(FetchDescriptor<BillPlan>())
                XCTAssertEqual(afterPlans.count, 2)
                XCTAssertEqual(afterReconcile.count, expectedAfterReconcileCount, "v1 导入 + reconcile 后账单数应包含前瞻期")
                assertUniqueNonEmptyOccurrenceKeys(afterReconcile)

                let editedAfter = try XCTUnwrap(afterReconcile.first { $0.id == editedRentID })
                let partialAfter = try XCTUnwrap(afterReconcile.first { $0.id == partialRentID })
                let looseAfter = try XCTUnwrap(afterReconcile.first { $0.id == looseInspectionID })
                XCTAssertEqual(editedAfter.dueDate, editedDueDateBefore, "历史改期日期不得变化")
                XCTAssertEqual(editedAfter.note, editedNoteBefore)
                XCTAssertEqual(partialAfter.paidAmount, partialPaidAmountBefore)
                XCTAssertEqual(partialAfter.note, partialNoteBefore)
                XCTAssertEqual(partialAfter.category, partialCategoryBefore)
                XCTAssertEqual(looseAfter.note, looseNoteBefore)
                XCTAssertEqual(looseAfter.amount, looseAmountBefore)

                XCTAssertNotNil(
                    afterReconcile.first { $0.id == augRentID },
                    "v1 备份中的 8 月房租应保留"
                )
                // 当前规则账期未被历史 index 阻塞：房租未来账期 + 宽带 9 月
                XCTAssertTrue(
                    afterReconcile.contains {
                        $0.plan?.id == rentPlanID && day($0.dueDate) >= "2026-08-15"
                    },
                    "导入不得阻塞房租当前规则账期"
                )
                XCTAssertTrue(
                    afterReconcile.contains {
                        $0.plan?.id == broadbandPlanID && day($0.dueDate) == "2026-09-10"
                    },
                    "导入不得阻塞宽带当前规则账期（2026-09-10）"
                )
                let futureRentBills = afterReconcile.filter {
                    $0.plan?.id == rentPlanID && $0.dueDate > self.date(2026, 7, 24)
                }
                // 8 月账期来自旧备份，属于用户已有未来数据，不能因为前瞻窗口而删除或改写。
                // 当前规则 segment 从其后一天开始，因此新生成的 12 期从 2026-09-15 起算。
                let preservedAugustRent = try XCTUnwrap(futureRentBills.first { $0.id == augRentID })
                XCTAssertEqual(day(preservedAugustRent.dueDate), "2026-08-15")
                let generatedFutureRent = futureRentBills.filter { $0.id != augRentID }
                XCTAssertEqual(generatedFutureRent.count, BillPlanCoordinator.futureOccurrenceCount)
                XCTAssertEqual(
                    Set(generatedFutureRent.map { day($0.dueDate) }),
                    Set([
                        "2026-09-15", "2026-10-15", "2026-11-15", "2026-12-15",
                        "2027-01-15", "2027-02-15", "2027-03-15", "2027-04-15",
                        "2027-05-15", "2027-06-15", "2027-07-15", "2027-08-15"
                    ])
                )
                XCTAssertEqual(futureRentBills.count, BillPlanCoordinator.futureOccurrenceCount + 1)
                XCTAssertEqual(
                    afterReconcile.filter {
                        $0.plan?.id == broadbandPlanID && $0.dueDate > self.date(2026, 7, 24)
                    }.count,
                    BillPlanCoordinator.futureOccurrenceCount
                )

                let secondAdded = try BillBackupService.restore(document, modelContext: context)
                XCTAssertEqual(secondAdded, 0, "同一份 v1 备份重复导入不得新增")
                XCTAssertEqual(try context.fetchCount(FetchDescriptor<Bill>()), expectedAfterReconcileCount)
                XCTAssertEqual(try context.fetchCount(FetchDescriptor<BillPlan>()), 2)

                sourcePlanCount = try context.fetchCount(FetchDescriptor<BillPlan>())
                sourceBillCount = try context.fetchCount(FetchDescriptor<Bill>())
                let sourceBills = try context.fetch(FetchDescriptor<Bill>())
                sourceBillSnapshots = sourceBills.map(BillValueSnapshot.init)
                sourceOccurrenceKeys = Set(sourceBills.map(\.occurrenceKey))

                let exported = try BillBackupService.exportData(modelContext: context, now: date(2026, 7, 24))
                v3Document = try BillBackupService.decode(exported, systemTimeZone: BeijingTime.zone)
                XCTAssertEqual(v3Document.version, BillBackupService.currentVersion)
            }

            let freshURL = directory.appendingPathComponent("v3-restore.store")
            try autoreleasepool {
                let fresh = try ModelContainer(
                    for: Schema(versionedSchema: AppSchemaV5.self),
                    configurations: [ModelConfiguration(url: freshURL)]
                )
                let restoredCount = try BillBackupService.restore(v3Document, modelContext: fresh.mainContext)
                XCTAssertEqual(restoredCount, sourcePlanCount + sourceBillCount, "v3 恢复应写入与原库相同条数的计划+账单")

                let restoredPlans = try fresh.mainContext.fetch(FetchDescriptor<BillPlan>())
                let restoredBills = try fresh.mainContext.fetch(FetchDescriptor<Bill>())
                XCTAssertEqual(restoredPlans.count, sourcePlanCount, "恢复后计划数量与原库完全相同")
                XCTAssertEqual(restoredBills.count, sourceBillCount, "恢复后账单数量与原库完全相同")

                let restoredSnapshots = restoredBills.map(BillValueSnapshot.init)
                XCTAssertEqual(
                    Set(restoredSnapshots),
                    Set(sourceBillSnapshots),
                    "恢复后金额、已还、日期、备注、occurrenceKey 须与原库完全相同"
                )
                XCTAssertEqual(
                    Set(restoredBills.map(\.occurrenceKey)),
                    sourceOccurrenceKeys,
                    "occurrenceKey 集合须与原库完全相同"
                )
                assertUniqueNonEmptyOccurrenceKeys(restoredBills)
            }
        }
    }

    // MARK: - Helpers

    private struct BillValueSnapshot: Hashable {
        let id: UUID
        let amount: Decimal
        let paidAmount: Decimal
        let dueDay: String
        let note: String?
        let occurrenceKey: String

        init(_ bill: Bill) {
            id = bill.id
            amount = bill.amount
            paidAmount = bill.paidAmount
            let formatter = DateFormatter()
            formatter.calendar = {
                var calendar = Calendar(identifier: .gregorian)
                calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
                return calendar
            }()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(identifier: "America/Los_Angeles")!
            formatter.dateFormat = "yyyy-MM-dd"
            dueDay = formatter.string(from: bill.dueDate)
            note = bill.note
            occurrenceKey = bill.occurrenceKey
        }
    }

    private func fixtureURL(named name: String) throws -> URL {
        let bundle = Bundle(for: MigrationRehearsalTests.self)
        if let bundled = bundle.url(forResource: name, withExtension: nil)
            ?? bundle.url(
                forResource: (name as NSString).deletingPathExtension,
                withExtension: (name as NSString).pathExtension
            ) {
            return bundled
        }
        XCTFail("缺少测试 Bundle fixture: \(name)（必须作为资源复制进 Bundle，禁止 XCTSkip / 源码旁路）")
        throw FixtureError.missing(name)
    }

    private func fixtureData(named name: String) throws -> Data {
        try Data(contentsOf: try fixtureURL(named: name))
    }

    private func withTemporaryDirectory(_ body: (URL) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ccm-rehearsal-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try body(directory)
    }

    private func assertUniqueNonEmptyOccurrenceKeys(_ bills: [Bill], file: StaticString = #filePath, line: UInt = #line) {
        let keys = bills.map(\.occurrenceKey)
        XCTAssertFalse(keys.contains { $0.isEmpty }, "不允许空 occurrenceKey", file: file, line: line)
        XCTAssertEqual(Set(keys).count, keys.count, "occurrenceKey 必须全部唯一", file: file, line: line)
        XCTAssertEqual(keys.count, bills.count, file: file, line: line)
    }

    private func assertExactPlanPeriods(
        bills: [Bill],
        planID: UUID,
        expectedDays: Set<String>,
        label: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let actual = Set(bills.filter { $0.plan?.id == planID }.map { day($0.dueDate) })
        XCTAssertEqual(
            actual,
            expectedDays,
            "\(label) 账期 dueDate 集合必须精确匹配，不得多生成其他计划账期",
            file: file,
            line: line
        )
    }

    private func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
        fixedCalendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    private func day(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = fixedCalendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = Self.fixedTimeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
}
