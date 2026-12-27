import SwiftData
import XCTest
@testable import CreditCardManager

final class SchemaMigrationTests: XCTestCase {
    @MainActor
    func testSkippedInstallmentsKeepEveryDateAfterRestoringAcrossDaylightSavingTime() throws {
        func store() throws -> ModelContainer {
            try ModelContainer(for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
                               configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        }
        var beijing = Calendar(identifier: .gregorian)
        beijing.timeZone = BeijingTime.zone
        let first = try XCTUnwrap(beijing.date(from: DateComponents(year: 2026, month: 12, day: 25)))
        let after = try XCTUnwrap(beijing.date(from: DateComponents(year: 2028, month: 1, day: 1)))
        let expected = try (0..<19).map { try XCTUnwrap(beijing.date(byAdding: .month, value: $0, to: first)) }
        for city in ["America/Los_Angeles", "Europe/London", "America/New_York", "Asia/Shanghai"] {
            var old = beijing
            old.timeZone = try XCTUnwrap(TimeZone(identifier: city))
            let start = try XCTUnwrap(old.date(from: DateComponents(year: 2026, month: 7, day: 25)))
            let now = try XCTUnwrap(old.date(from: DateComponents(year: 2026, month: 12, day: 25, hour: 12)))
            let source = try store(), target = try store()
            let plan = BillPlan(title: "月供", kind: .life, category: .mortgage, amountMode: .fixed,
                                fixedAmount: 100, startDate: start, recurrenceUnit: .month, recurrenceInterval: 1,
                                occurrenceLimit: 24)
            source.mainContext.insert(plan)
            try BillPlanCoordinator(modelContext: source.mainContext, calendar: old, now: { now })
                .installNewPlan(plan, asOf: now, skipPastPeriods: true)
            let data = try BillBackupService.exportData(modelContext: source.mainContext, now: now)
            let backup = try BillBackupService.decode(data, systemTimeZone: beijing.timeZone)
            try BillBackupService.restore(backup, modelContext: target.mainContext)
            for db in [source, target] {
                let coordinator = BillPlanCoordinator(modelContext: db.mainContext, calendar: beijing,
                                                      now: { after }, systemTimeZone: beijing.timeZone)
                try coordinator.reconcile()
                try coordinator.reconcile()
                let bills = try db.mainContext.fetch(FetchDescriptor<Bill>()).sorted { $0.occurrenceIndex < $1.occurrenceIndex }
                XCTAssertEqual(bills.map(\.occurrenceIndex), Array(5..<24), city)
                XCTAssertEqual(bills.map { beijing.startOfDay(for: $0.dueDate) }, expected, city)
                XCTAssertEqual(bills.map { beijing.startOfDay(for: $0.scheduledDueDate) }, expected, city)
            }
        }
    }

    @MainActor
    func testManualDatesWithDifferentOriginAreNotShiftedAsDaylightSavingTime() throws {
        var beijing = Calendar(identifier: .gregorian)
        beijing.timeZone = BeijingTime.zone
        func day(_ n: Int, _ calendar: Calendar) throws -> Date {
            try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: n)))
        }
        for (origin, edit, destination, uncertain) in [
            ("Pacific/Auckland", "Pacific/Honolulu", "Asia/Shanghai", true),
            ("Pacific/Auckland", "Pacific/Honolulu", "Pacific/Honolulu", false),
            ("Pacific/Auckland", "Pacific/Auckland", "Pacific/Pago_Pago", true),
            ("Pacific/Kiritimati", "Pacific/Kiritimati", "Pacific/Honolulu", true),
            ("Pacific/Pago_Pago", "Pacific/Pago_Pago", "Pacific/Auckland", true),
            ("Pacific/Honolulu", "Pacific/Honolulu", "Pacific/Kiritimati", true),
            ("Pacific/Auckland", "Pacific/Auckland", "Asia/Shanghai", false),
            ("Asia/Tokyo", "Australia/Sydney", "Australia/Sydney", false),
            ("Asia/Shanghai", "Asia/Tokyo", "Asia/Shanghai", false),
            ("Asia/Shanghai", "Asia/Shanghai", "Asia/Tokyo", false)
        ] {
            var old = beijing, local = beijing
            old.timeZone = try XCTUnwrap(TimeZone(identifier: origin))
            local.timeZone = try XCTUnwrap(TimeZone(identifier: edit))
            let system = try XCTUnwrap(TimeZone(identifier: destination))
            let db = try ModelContainer(for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
                                        configurations: ModelConfiguration(isStoredInMemoryOnly: true))
            let ctx = db.mainContext
            let now = try day(15, beijing)
            let plan = BillPlan(title: "月供", kind: .life, category: .mortgage, amountMode: .fixed, fixedAmount: 100,
                                startDate: try day(25, old), recurrenceUnit: .month, recurrenceInterval: 1)
            ctx.insert(plan)
            try BillPlanCoordinator(modelContext: ctx, calendar: old, now: { now }).installNewPlan(plan, asOf: now)
            let bill = try XCTUnwrap(plan.bills.first { $0.occurrenceIndex == 0 })
            bill.dueDate = try day(27, local)
            bill.isEdited = true
            let payment = try PaymentRecordCoordinator(modelContext: ctx, calendar: local, now: { now })
                .add(to: bill, amount: 10, paidAt: day(12, local))
            let data = try BillBackupService.exportData(modelContext: ctx, now: now)
            let backup = try BillBackupService.decode(data, systemTimeZone: system)
            let target = try ModelContainer(for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
                                            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
            let preview = try BillBackupService.preflight(backup, modelContext: target.mainContext)
            XCTAssertEqual(preview.hasUncertainDates, uncertain, destination)
            XCTAssertEqual(try BillBackupService.restoreWithSummary(backup, modelContext: target.mainContext), preview)
            XCTAssertFalse(try BillBackupService.preflight(backup, modelContext: target.mainContext).hasUncertainDates)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(backup)) as? [String: Any])
            XCTAssertEqual(Set(json.keys), ["version", "exportedAt", "plans", "looseBills"])
            let record = try XCTUnwrap(backup.plans.first?.bills.first { $0.id == bill.id })
            XCTAssertEqual(beijing.startOfDay(for: record.dueDate), try day(27, beijing))
            XCTAssertEqual(beijing.startOfDay(for: try XCTUnwrap(record.payments?.first?.paidAt)), try day(12, beijing))
            let coordinator = BillPlanCoordinator(modelContext: ctx, calendar: beijing, now: { now }, systemTimeZone: system)
            try coordinator.reconcile()
            XCTAssertEqual(bill.dueDate, record.dueDate)
            XCTAssertEqual(payment.paidAt, record.payments?.first?.paidAt)
            try coordinator.reconcile()
            XCTAssertEqual(bill.dueDate, record.dueDate)
            XCTAssertEqual(payment.paidAt, record.payments?.first?.paidAt)
            XCTAssertEqual(bill.scheduledDueDate, try day(25, beijing))
        }
    }

    @MainActor
    func testLegacyMidnightKeepsItsDayOnAnotherDeviceAndAfterRestore() throws {
        var beijing = Calendar(identifier: .gregorian)
        beijing.timeZone = BeijingTime.zone
        for identifier in ["Asia/Tokyo", "Australia/Sydney", "Pacific/Auckland", "Pacific/Kiritimati", "Asia/Shanghai"] {
            var original = beijing
            original.timeZone = try XCTUnwrap(TimeZone(identifier: identifier))
            let container = try ModelContainer(
                for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
                configurations: ModelConfiguration(isStoredInMemoryOnly: true)
            )
            let context = container.mainContext
            let day = DateComponents(year: 2026, month: 12, day: 25)
            let start = try XCTUnwrap(original.date(from: day))
            let expected = try XCTUnwrap(beijing.date(from: day))
            let year = try (0..<12).map { try XCTUnwrap(beijing.date(byAdding: .month, value: $0, to: expected)) }
            let now = try XCTUnwrap(beijing.date(from: DateComponents(year: 2026, month: 12, day: 12)))
            let plan = BillPlan(title: "房租", kind: .life, category: .rent, amountMode: .fixed, fixedAmount: 100,
                                startDate: start, recurrenceUnit: .month, recurrenceInterval: 1)
            context.insert(plan)
            try BillPlanCoordinator(modelContext: context, calendar: original).installNewPlan(plan, asOf: now)
            let data = try BillBackupService.exportData(modelContext: context, now: now)
            for destination in [BeijingTime.zone, try XCTUnwrap(TimeZone(identifier: "Australia/Brisbane"))] {
                let restored = try BillBackupService.decode(data, systemTimeZone: destination)
                XCTAssertEqual(restored.plans.first?.startDate, expected, identifier)
                XCTAssertEqual(restored.plans.first?.bills.map(\.dueDate).sorted(), year, identifier)
            }
            let coordinator = BillPlanCoordinator(modelContext: context, calendar: beijing, now: { now }, systemTimeZone: BeijingTime.zone)
            try coordinator.reconcile()
            try coordinator.reconcile()
            XCTAssertEqual(plan.startDate, expected, identifier)
            XCTAssertEqual(plan.bills.map(\.dueDate).sorted(), year, identifier)
        }
    }

    @MainActor
    func testDiskStoreMigratesV1ToV3WithoutLosingDataOrRelationships() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("CreditCardManager.store")
        let cardID = UUID()
        let planID = UUID()
        let plannedBillID = UUID()
        let looseBillID = UUID()
        let startDate = date(2026, 1, 10)
        let dueDate = date(2026, 2, 12)

        do {
            let container = try ModelContainer(
                for: Schema(AppSchemaV1.models),
                configurations: [ModelConfiguration(url: storeURL)]
            )
            let context = container.mainContext
            let card = AppSchemaV1.CreditCard(
                id: cardID,
                bankName: "云鑫银行",
                nickname: "迁移卡",
                lastFour: "8888",
                creditLimit: 50_000,
                statementDay: 5,
                dueDay: 20,
                colorName: "purple"
            )
            let plan = AppSchemaV1.BillPlan(
                id: planID,
                title: "房租",
                kind: .life,
                category: .rent,
                amountMode: .fixed,
                fixedAmount: 6_500,
                startDate: startDate,
                recurrenceUnit: .month,
                recurrenceInterval: 1,
                reminderOffsets: [3, 0],
                reminderHour: 8,
                reminderMinute: 30,
                isActive: true,
                note: "迁移计划备注",
                bankCardNumber: "8888",
                payeeName: "房东",
                card: card
            )
            let planned = AppSchemaV1.Bill(
                id: plannedBillID,
                billingMonth: date(2026, 2, 1),
                amount: 6_500,
                paidAmount: 1_200,
                dueDate: dueDate,
                note: "账期备注",
                title: "二月房租",
                category: .rent,
                amountPending: false,
                isEdited: true,
                isSkipped: true,
                plan: plan,
                card: card
            )
            let loose = AppSchemaV1.Bill(
                id: looseBillID,
                billingMonth: date(2026, 3, 1),
                amount: 888,
                paidAmount: 88,
                dueDate: date(2026, 3, 20),
                note: "一次性账单",
                title: "旧账单",
                category: .creditCard,
                plan: nil,
                card: card
            )
            context.insert(card)
            context.insert(plan)
            context.insert(planned)
            context.insert(loose)
            try context.save()
        }

        let migrated = try ModelContainer(
            for: Schema(versionedSchema: AppSchemaV6.self),
            migrationPlan: AppSchemaMigrationPlan.self,
            configurations: [ModelConfiguration(url: storeURL)]
        )
        XCTAssertEqual(migrated.schema.version, AppSchemaV6.versionIdentifier)
        let context = migrated.mainContext
        let cards = try context.fetch(FetchDescriptor<CreditCard>())
        let plans = try context.fetch(FetchDescriptor<BillPlan>())
        let bills = try context.fetch(FetchDescriptor<Bill>())
        let card = try XCTUnwrap(cards.first { $0.id == cardID })
        let plan = try XCTUnwrap(plans.first { $0.id == planID })
        let planned = try XCTUnwrap(bills.first { $0.id == plannedBillID })
        let loose = try XCTUnwrap(bills.first { $0.id == looseBillID })

        XCTAssertEqual(cards.count, 1)
        XCTAssertEqual(plans.count, 1)
        XCTAssertEqual(bills.count, 2)
        XCTAssertEqual(card.bankName, "云鑫银行")
        XCTAssertEqual(card.nickname, "迁移卡")
        XCTAssertEqual(card.lastFour, "8888")
        XCTAssertEqual(card.creditLimit, 50_000)
        XCTAssertEqual(card.statementDay, 5)
        XCTAssertEqual(card.dueDay, 20)
        XCTAssertEqual(card.colorName, "purple")
        XCTAssertEqual(Set(card.bills.map(\.id)), [plannedBillID, looseBillID])
        XCTAssertEqual(plan.title, "房租")
        XCTAssertEqual(plan.kind, .life)
        XCTAssertEqual(plan.fixedAmount, 6_500)
        XCTAssertEqual(plan.amountMode, .fixed)
        XCTAssertEqual(plan.startDate, startDate)
        XCTAssertEqual(plan.recurrenceUnit, .month)
        XCTAssertEqual(plan.recurrenceInterval, 1)
        XCTAssertEqual(plan.reminderOffsets, [3, 0])
        XCTAssertEqual(plan.reminderHour, 8)
        XCTAssertEqual(plan.reminderMinute, 30)
        XCTAssertTrue(plan.isActive)
        XCTAssertEqual(plan.note, "迁移计划备注")
        XCTAssertEqual(plan.category, .rent)
        XCTAssertEqual(plan.bankCardNumber, "8888")
        XCTAssertEqual(plan.payeeName, "房东")
        XCTAssertEqual(plan.card?.id, cardID)
        XCTAssertEqual(plan.bills.map(\.id), [plannedBillID])
        // 历史账单被当作 legacy segment：新规则从最后一条历史账单次日、独立 baseIndex 继续。
        XCTAssertEqual(plan.scheduleEffectiveDate, date(2026, 2, 13))
        XCTAssertEqual(plan.scheduleBaseIndex, 1)
        XCTAssertEqual(planned.billingMonth, date(2026, 2, 1))
        XCTAssertEqual(planned.amount, 6_500)
        XCTAssertEqual(planned.paidAmount, 1_200)
        XCTAssertEqual(planned.dueDate, dueDate)
        XCTAssertEqual(planned.note, "账期备注")
        XCTAssertEqual(planned.title, "二月房租")
        XCTAssertEqual(planned.category, .rent)
        XCTAssertFalse(planned.amountPending)
        XCTAssertTrue(planned.isEdited)
        XCTAssertTrue(planned.isSkipped)
        XCTAssertEqual(planned.plan?.id, planID)
        XCTAssertEqual(planned.card?.id, cardID)
        XCTAssertEqual(planned.occurrenceIndex, 0)
        XCTAssertEqual(planned.scheduledDueDate, dueDate, "legacy 账单必须保留真实到期日，不得改写为当前规则日期")
        XCTAssertEqual(planned.occurrenceKey, "\(planID.uuidString):\(planned.occurrenceIndex)")
        XCTAssertEqual(loose.amount, 888)
        XCTAssertEqual(loose.paidAmount, 88)
        XCTAssertEqual(loose.billingMonth, date(2026, 3, 1))
        XCTAssertEqual(loose.dueDate, date(2026, 3, 20))
        XCTAssertEqual(loose.note, "一次性账单")
        XCTAssertEqual(loose.title, "旧账单")
        XCTAssertEqual(loose.category, .creditCard)
        XCTAssertFalse(loose.isSkipped)
        XCTAssertFalse(loose.isEdited)
        XCTAssertNil(loose.plan)
        XCTAssertEqual(loose.card?.id, cardID)
        XCTAssertEqual(loose.occurrenceIndex, -1)
        XCTAssertEqual(loose.occurrenceKey, Bill.legacyOccurrenceKey(id: looseBillID))
        XCTAssertEqual(Set(bills.map(\.occurrenceKey)).count, 2)
        let payments = try context.fetch(FetchDescriptor<PaymentRecord>())
        XCTAssertEqual(payments.count, 2)
        let plannedPayment = try XCTUnwrap(payments.first { $0.bill?.id == plannedBillID })
        XCTAssertEqual(plannedPayment.amount, 1_200)
        XCTAssertEqual(plannedPayment.source, .migratedAggregate)
        XCTAssertNil(plannedPayment.paidAt, "旧版没有还款日期，迁移不得伪造")
        XCTAssertEqual(planned.payments.map(\.id), [plannedPayment.id])
        let loosePayment = try XCTUnwrap(payments.first { $0.bill?.id == looseBillID })
        XCTAssertEqual(loosePayment.amount, 88)
        XCTAssertEqual(loosePayment.source, .migratedAggregate)
        XCTAssertNil(loosePayment.paidAt)
    }

    @MainActor
    func testDataEnteredInFirstVersionStillExportsAndRestoresUnchanged() throws {
        let longText = String(repeating: "长", count: 60)
        let cases: [(name: String, category: BillCategory, title: String, reference: String?, payee: String?)] = [
            ("名称超过 40 字", .custom, longText, nil, nil),
            ("卡号不足四位", .creditCard, "招商银行", "12", nil),
            ("卡号混有文字", .rent, "房租", "尾号12", nil),
            ("手机号填客服短号", .phone, "手机话费", "10086", nil),
            ("宽带账号超过 40 字", .broadband, "宽带费", longText, nil),
            ("收款人超过 40 字", .rent, "房租", "8888", longText)
        ]
        for item in cases {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let storeURL = directory.appendingPathComponent("default.store")
            do {
                let container = try ModelContainer(
                    for: Schema(AppSchemaV1.models), configurations: [ModelConfiguration(url: storeURL)]
                )
                let plan = AppSchemaV1.BillPlan(
                    title: item.title, kind: item.category == .creditCard ? .creditCard : .life,
                    category: item.category, amountMode: .fixed, fixedAmount: 100,
                    startDate: date(2026, 1, 10), recurrenceUnit: .month, recurrenceInterval: 1,
                    bankCardNumber: item.reference, payeeName: item.payee
                )
                container.mainContext.insert(plan)
                container.mainContext.insert(AppSchemaV1.Bill(
                    billingMonth: date(2026, 1, 1), amount: 100, paidAmount: 40, dueDate: date(2026, 1, 10),
                    title: item.title, category: item.category, plan: plan, card: nil
                ))
                try container.mainContext.save()
            }
            let migrated = try ModelContainer(
                for: Schema(versionedSchema: AppSchemaV6.self), migrationPlan: AppSchemaMigrationPlan.self,
                configurations: [ModelConfiguration(url: storeURL)]
            )
            let data: Data
            do {
                data = try BillBackupService.exportData(modelContext: migrated.mainContext, now: date(2026, 3, 1))
            } catch {
                XCTFail("\(item.name)：无法导出备份，\(error)")
                continue
            }
            let target = try ModelContainer(
                for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
                configurations: ModelConfiguration(isStoredInMemoryOnly: true)
            )
            let context = target.mainContext
            let summary = try BillBackupService.restoreWithSummary(BillBackupService.decode(data), modelContext: context)
            XCTAssertEqual(summary.added, 2, item.name)
            let plan = try XCTUnwrap(try context.fetch(FetchDescriptor<BillPlan>()).first, item.name)
            let bill = try XCTUnwrap(try context.fetch(FetchDescriptor<Bill>()).first, item.name)
            XCTAssertEqual(plan.title, item.title, item.name)
            XCTAssertEqual(plan.bankCardNumber, item.reference, item.name)
            XCTAssertEqual(plan.payeeName, item.payee, item.name)
            XCTAssertEqual(bill.title, item.title, item.name)
            XCTAssertEqual(bill.paidAmount, 40, item.name)
        }
    }

    func testCurrentSchemaVersionIsSixZeroZero() {
        XCTAssertEqual(AppSchemaV3.versionIdentifier, Schema.Version(3, 0, 0))
        XCTAssertEqual(AppSchemaV4.versionIdentifier, Schema.Version(4, 0, 0))
        XCTAssertEqual(AppSchemaV5.versionIdentifier, Schema.Version(5, 0, 0))
        XCTAssertEqual(AppSchemaV6.versionIdentifier, Schema.Version(6, 0, 0))
        XCTAssertEqual(Schema(versionedSchema: AppSchemaV6.self).version, Schema.Version(6, 0, 0))
    }

    @MainActor
    func testFreshStoreOpensAtSchemaVersionSixZeroZero() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("CreditCardManager.store")
        let container = try ModelContainer(
            for: Schema(versionedSchema: AppSchemaV6.self),
            migrationPlan: AppSchemaMigrationPlan.self,
            configurations: [ModelConfiguration(url: storeURL)]
        )
        XCTAssertEqual(container.schema.version, Schema.Version(6, 0, 0))
        XCTAssertEqual(try container.mainContext.fetchCount(FetchDescriptor<Bill>()), 0)
        XCTAssertEqual(try container.mainContext.fetchCount(FetchDescriptor<PaymentRecord>()), 0)
    }

    /// V1 用户改过计划日期/周期，历史账单不匹配当前规则，且旧 closest 算法会把两条历史账单
    /// 映射到同一 index。迁移必须把它们当作不可变 legacy segment：保留真实日期与关系、拿到唯一
    /// 稳定的 index/key，且不阻塞迁移后 reconcile 生成当前规则应有的账期。
    @MainActor
    func testV1EditedRuleMigratesLegacyBillsThenReconcilesCurrentRule() throws {
        var reconcileCalendar = Calendar(identifier: .gregorian)
        reconcileCalendar.timeZone = TimeZone(secondsFromGMT: 0)!

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("CreditCardManager.store")

        let planID = UUID()
        let billAID = UUID()  // 历史：2026-01-05
        let billBID = UUID()  // 历史：2026-02-05（旧 closest 会和 A 撞到同一 index）
        // 当前（已被用户改过的）规则：每 2 个月、从 1-15 起 → 1/15, 3/15, 5/15, 7/15, 9/15…
        let currentStart = date(2026, 1, 15)
        let billADue = date(2026, 1, 5)
        let billBDue = date(2026, 2, 5)

        do {
            let container = try ModelContainer(
                for: Schema(AppSchemaV1.models),
                configurations: [ModelConfiguration(url: storeURL)]
            )
            let context = container.mainContext
            let plan = AppSchemaV1.BillPlan(
                id: planID,
                title: "房租",
                kind: .life,
                category: .rent,
                amountMode: .fixed,
                fixedAmount: 1_000,
                startDate: currentStart,
                recurrenceUnit: .month,
                recurrenceInterval: 2,
                reminderOffsets: [3, 0],
                reminderHour: 9,
                reminderMinute: 0,
                isActive: true,
                note: nil,
                bankCardNumber: nil,
                payeeName: nil,
                card: nil
            )
            let billA = AppSchemaV1.Bill(
                id: billAID, billingMonth: date(2026, 1, 1), amount: 1_000,
                paidAmount: 200, dueDate: billADue, note: nil, title: "一月房租",
                category: .rent, plan: plan, card: nil
            )
            let billB = AppSchemaV1.Bill(
                id: billBID, billingMonth: date(2026, 2, 1), amount: 1_000,
                paidAmount: 0, dueDate: billBDue, note: nil, title: "二月房租",
                category: .rent, plan: plan, card: nil
            )
            context.insert(plan)
            context.insert(billA)
            context.insert(billB)
            try context.save()
        }

        let migrated = try ModelContainer(
            for: Schema(versionedSchema: AppSchemaV6.self),
            migrationPlan: AppSchemaMigrationPlan.self,
            configurations: [ModelConfiguration(url: storeURL)]
        )
        XCTAssertEqual(migrated.schema.version, AppSchemaV6.versionIdentifier)
        let context = migrated.mainContext

        // 迁移直后：两条历史账单被保留、日期不变、拿到互不冲突的顺序 index。
        let afterMigration = try context.fetch(FetchDescriptor<Bill>())
        let migratedA = try XCTUnwrap(afterMigration.first { $0.id == billAID })
        let migratedB = try XCTUnwrap(afterMigration.first { $0.id == billBID })
        XCTAssertEqual(afterMigration.count, 2)
        XCTAssertEqual(migratedA.dueDate, billADue)
        XCTAssertEqual(migratedA.scheduledDueDate, billADue, "历史真实日期不得被改写为当前规则日期")
        XCTAssertEqual(migratedA.amount, 1_000)
        XCTAssertEqual(migratedA.paidAmount, 200)
        XCTAssertEqual(migratedA.payments.count, 1)
        XCTAssertEqual(migratedA.payments.first?.amount, 200)
        XCTAssertEqual(migratedA.payments.first?.source, .migratedAggregate)
        XCTAssertNil(migratedA.payments.first?.paidAt)
        XCTAssertEqual(migratedA.plan?.id, planID)
        XCTAssertEqual(migratedB.dueDate, billBDue)
        XCTAssertEqual(migratedB.scheduledDueDate, billBDue)
        XCTAssertEqual(migratedB.paidAmount, 0)
        XCTAssertNotEqual(migratedA.occurrenceIndex, migratedB.occurrenceIndex, "两条历史账单不得落到同一 index")
        XCTAssertEqual(Set([migratedA.occurrenceIndex, migratedB.occurrenceIndex]), [0, 1])

        let plan = try XCTUnwrap(try context.fetch(FetchDescriptor<BillPlan>()).first { $0.id == planID })
        XCTAssertEqual(plan.scheduleBaseIndex, 2, "新 segment 从 legacy 段之后独立起算")

        // 迁移后 reconcile：必须补齐当前规则应有的账期（不被 legacy index 阻塞）。
        try BillPlanCoordinator(
            modelContext: context,
            calendar: reconcileCalendar,
            now: { self.date(2026, 7, 23) }
        ).reconcile()

        let afterReconcile = try context.fetch(FetchDescriptor<Bill>())
        let scheduledDates = Set(afterReconcile.map(\.scheduledDueDate))
        for expected in [date(2026, 3, 15), date(2026, 5, 15), date(2026, 7, 15), date(2026, 9, 15)] {
            XCTAssertTrue(scheduledDates.contains(expected), "缺少当前规则账期 \(expected)")
        }
        // 历史账单原封不动，且 occurrenceKey 全局唯一。
        XCTAssertEqual(afterReconcile.first { $0.id == billAID }?.dueDate, billADue)
        XCTAssertEqual(afterReconcile.first { $0.id == billBID }?.dueDate, billBDue)
        XCTAssertEqual(
            Set(afterReconcile.map(\.occurrenceKey)).count,
            afterReconcile.count,
            "occurrenceKey 必须全局唯一"
        )

        // 重新打开 Store，结果保持。
        let reopened = try ModelContainer(
            for: Schema(versionedSchema: AppSchemaV6.self),
            migrationPlan: AppSchemaMigrationPlan.self,
            configurations: [ModelConfiguration(url: storeURL)]
        )
        let reopenedBills = try reopened.mainContext.fetch(FetchDescriptor<Bill>())
        XCTAssertEqual(reopenedBills.count, afterReconcile.count)
        XCTAssertEqual(Set(reopenedBills.map(\.occurrenceKey)).count, reopenedBills.count)
        XCTAssertEqual(reopenedBills.first { $0.id == billAID }?.dueDate, billADue)
        XCTAssertEqual(reopenedBills.first { $0.id == billBID }?.dueDate, billBDue)
        XCTAssertEqual(try reopened.mainContext.fetchCount(FetchDescriptor<PaymentRecord>()), 1)
    }

    @MainActor
    func testDiskStoreMigratesV2AggregateToOneUnknownDatePaymentOnlyOnce() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("CreditCardManager.store")
        let billID = UUID()
        let zeroBillID = UUID()

        do {
            let v2 = try ModelContainer(
                for: Schema(versionedSchema: AppSchemaV2.self),
                configurations: [ModelConfiguration(url: storeURL)]
            )
            let paidBill = AppSchemaV2.Bill(
                id: billID,
                billingMonth: date(2026, 7, 1),
                amount: 1_000,
                paidAmount: 350,
                dueDate: date(2026, 7, 20),
                title: "V2 部分还款",
                category: .creditCard,
                card: nil
            )
            let zeroBill = AppSchemaV2.Bill(
                id: zeroBillID,
                billingMonth: date(2026, 8, 1),
                amount: 500,
                dueDate: date(2026, 8, 20),
                title: "V2 未还",
                category: .custom,
                card: nil
            )
            v2.mainContext.insert(paidBill)
            v2.mainContext.insert(zeroBill)
            try v2.mainContext.save()
        }

        var migratedPaymentID: UUID?
        do {
            let migrated = try ModelContainer(
                for: Schema(versionedSchema: AppSchemaV6.self),
                migrationPlan: AppSchemaMigrationPlan.self,
                configurations: [ModelConfiguration(url: storeURL)]
            )
            let bills = try migrated.mainContext.fetch(FetchDescriptor<Bill>())
            let payments = try migrated.mainContext.fetch(FetchDescriptor<PaymentRecord>())
            XCTAssertEqual(bills.count, 2)
            XCTAssertEqual(payments.count, 1, "只有 paidAmount > 0 的 V2 账单需生成历史累计")
            let payment = try XCTUnwrap(payments.first)
            migratedPaymentID = payment.id
            XCTAssertEqual(payment.amount, 350)
            XCTAssertEqual(payment.source, .migratedAggregate)
            XCTAssertNil(payment.paidAt)
            XCTAssertEqual(payment.bill?.id, billID)
            XCTAssertEqual(bills.first { $0.id == billID }?.payments.map(\.id), [payment.id])
            XCTAssertTrue(bills.first { $0.id == zeroBillID }?.payments.isEmpty == true)
        }

        let reopened = try ModelContainer(
            for: Schema(versionedSchema: AppSchemaV6.self),
            migrationPlan: AppSchemaMigrationPlan.self,
            configurations: [ModelConfiguration(url: storeURL)]
        )
        let reopenedPayments = try reopened.mainContext.fetch(FetchDescriptor<PaymentRecord>())
        XCTAssertEqual(reopenedPayments.map(\.id), [try XCTUnwrap(migratedPaymentID)])
        XCTAssertEqual(reopenedPayments.first?.bill?.id, billID)
    }

    @MainActor
    func testDiskStoreMigratesV3ToV4KeepingDataAndUnlimitedPlans() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("CreditCardManager.store")
        let planID = UUID()
        let billID = UUID()
        let paymentID = UUID()

        do {
            let container = try ModelContainer(
                for: Schema(versionedSchema: AppSchemaV3.self),
                configurations: [ModelConfiguration(url: storeURL)]
            )
            let context = container.mainContext
            let plan = AppSchemaV3.BillPlan(
                id: planID, title: "车贷", kind: .life, category: .carLoan,
                amountMode: .fixed, fixedAmount: 3_000, startDate: date(2026, 1, 10),
                recurrenceUnit: .month, recurrenceInterval: 1
            )
            let bill = AppSchemaV3.Bill(
                id: billID, billingMonth: date(2026, 1, 1), amount: 3_000, paidAmount: 1_000,
                dueDate: date(2026, 1, 10), category: .carLoan, occurrenceIndex: 0,
                occurrenceKey: AppSchemaV3.Bill.occurrenceKey(planID: planID, index: 0),
                plan: plan, card: nil
            )
            context.insert(plan)
            context.insert(bill)
            context.insert(AppSchemaV3.PaymentRecord(
                id: paymentID, amount: 1_000, paidAt: date(2026, 1, 9), bill: bill
            ))
            try context.save()
        }

        let migrated = try ModelContainer(
            for: Schema(versionedSchema: AppSchemaV6.self),
            migrationPlan: AppSchemaMigrationPlan.self,
            configurations: [ModelConfiguration(url: storeURL)]
        )
        XCTAssertEqual(migrated.schema.version, AppSchemaV6.versionIdentifier)
        let context = migrated.mainContext
        let plan = try XCTUnwrap(try context.fetch(FetchDescriptor<BillPlan>()).first)
        XCTAssertEqual(plan.id, planID)
        XCTAssertNil(plan.occurrenceLimit, "旧计划迁移后应为不限期")
        let bill = try XCTUnwrap(plan.bills.first)
        XCTAssertEqual(bill.id, billID)
        XCTAssertEqual(bill.paidAmount, 1_000)
        XCTAssertEqual(bill.payments.map(\.id), [paymentID])
    }

    @MainActor
    func testDiskStoreMigratesV4ToV5WithNewFieldsEmpty() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("CreditCardManager.store")
        let planID = UUID()
        let billID = UUID()

        do {
            let container = try ModelContainer(
                for: Schema(versionedSchema: AppSchemaV4.self),
                configurations: [ModelConfiguration(url: storeURL)]
            )
            let context = container.mainContext
            let plan = AppSchemaV4.BillPlan(
                id: planID, title: "招行信用卡", kind: .creditCard, category: .creditCard,
                amountMode: .perOccurrence, fixedAmount: nil, startDate: date(2026, 1, 10),
                recurrenceUnit: .month, recurrenceInterval: 1, occurrenceLimit: 12
            )
            let bill = AppSchemaV4.Bill(
                id: billID, billingMonth: date(2026, 1, 1), amount: 3_200, paidAmount: 0,
                dueDate: date(2026, 1, 10), category: .creditCard, occurrenceIndex: 0,
                occurrenceKey: AppSchemaV4.Bill.occurrenceKey(planID: planID, index: 0),
                plan: plan, card: nil
            )
            context.insert(plan)
            context.insert(bill)
            try context.save()
        }

        let migrated = try ModelContainer(
            for: Schema(versionedSchema: AppSchemaV6.self),
            migrationPlan: AppSchemaMigrationPlan.self,
            configurations: [ModelConfiguration(url: storeURL)]
        )
        XCTAssertEqual(migrated.schema.version, AppSchemaV6.versionIdentifier)
        let context = migrated.mainContext
        let plan = try XCTUnwrap(try context.fetch(FetchDescriptor<BillPlan>()).first)
        XCTAssertEqual(plan.id, planID)
        XCTAssertEqual(plan.occurrenceLimit, 12)
        XCTAssertNil(plan.dueDaysAfterStatement)
        XCTAssertNil(plan.graceDays)
        XCTAssertNil(plan.ownerName)
        let bill = try XCTUnwrap(plan.bills.first)
        XCTAssertEqual(bill.id, billID)
        XCTAssertEqual(bill.amount, 3_200)
        XCTAssertNil(bill.minimumPayment)
        XCTAssertNil(bill.completedAt)
    }

    @MainActor
    func testV5DiskMigrationKeepsPaymentHistoryAndPersistsStoppedScheduleAcrossReopens() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("CreditCardManager.store")
        let planID = UUID(), billID = UUID(), paymentID = UUID()
        let key = AppSchemaV5.Bill.occurrenceKey(planID: planID, index: 0)
        let stoppedAt = date(2026, 12, 20)
        let transitions = [
            StoppedTransition(index: 1, scheduledDate: date(2026, 12, 28)),
            StoppedTransition(index: 2, scheduledDate: date(2027, 1, 28))
        ]
        try autoreleasepool {
            let old = try ModelContainer(
                for: Schema(versionedSchema: AppSchemaV5.self), configurations: [ModelConfiguration(url: url)]
            )
            let card = AppSchemaV5.CreditCard(bankName: "银行", nickname: "日常", statementDay: 20, dueDay: 10)
            let plan = AppSchemaV5.BillPlan(
                id: planID, title: "日常", kind: .creditCard, category: .creditCard,
                amountMode: .perOccurrence, fixedAmount: nil, startDate: date(2027, 2, 10),
                recurrenceUnit: .month, recurrenceInterval: 1, isActive: false, card: card,
                scheduleBaseIndex: 3, occurrenceLimit: 12, dueDaysAfterStatement: 21
            )
            let bill = AppSchemaV5.Bill(
                id: billID, billingMonth: date(2026, 11, 1), amount: 100, paidAmount: 30,
                dueDate: date(2026, 11, 28), occurrenceIndex: 0, occurrenceKey: key,
                plan: plan, card: card, minimumPayment: 10
            )
            old.mainContext.insert(card)
            old.mainContext.insert(plan)
            old.mainContext.insert(bill)
            old.mainContext.insert(AppSchemaV5.PaymentRecord(
                id: paymentID, amount: 30, paidAt: date(2026, 11, 25), bill: bill
            ))
            try old.mainContext.save()
        }
        func open() throws -> ModelContainer {
            try ModelContainer(
                for: Schema(versionedSchema: AppSchemaV6.self), migrationPlan: AppSchemaMigrationPlan.self,
                configurations: [ModelConfiguration(url: url)]
            )
        }
        try autoreleasepool {
            let migrated = try open()
            let plan = try XCTUnwrap(migrated.mainContext.fetch(FetchDescriptor<BillPlan>()).first)
            XCTAssertFalse(plan.isActive)
            XCTAssertNil(plan.stoppedAt)
            XCTAssertNil(plan.stoppedTransitions)
            XCTAssertEqual(plan.id, planID)
            XCTAssertEqual(plan.scheduleBaseIndex, 3)
            XCTAssertEqual(plan.occurrenceLimit, 12)
            XCTAssertEqual(plan.dueDaysAfterStatement, 21)
            let bill = try XCTUnwrap(plan.bills.first)
            XCTAssertEqual(bill.id, billID)
            XCTAssertEqual(bill.occurrenceKey, key)
            XCTAssertEqual(bill.minimumPayment, 10)
            XCTAssertEqual(bill.paidAmount, 30)
            XCTAssertEqual(bill.payments.map(\.id), [paymentID])
            XCTAssertEqual(bill.card?.statementDay, 20)
            XCTAssertEqual(bill.card?.id, plan.card?.id)
            plan.stoppedAt = stoppedAt
            plan.stoppedTransitions = transitions
            try migrated.mainContext.save()
        }
        try autoreleasepool {
            let reopened = try open()
            let plan = try XCTUnwrap(reopened.mainContext.fetch(FetchDescriptor<BillPlan>()).first)
            XCTAssertEqual(plan.stoppedAt, stoppedAt)
            XCTAssertEqual(plan.stoppedTransitions, transitions)
            plan.stoppedAt = nil
            plan.stoppedTransitions = nil
            plan.isActive = true
            try reopened.mainContext.save()
        }
        let final = try open()
        let plan = try XCTUnwrap(final.mainContext.fetch(FetchDescriptor<BillPlan>()).first)
        XCTAssertTrue(plan.isActive)
        XCTAssertNil(plan.stoppedAt)
        XCTAssertNil(plan.stoppedTransitions)
        XCTAssertEqual(plan.bills.first?.payments.map(\.id), [paymentID])
    }

    func testDataStoreFailureClassificationDistinguishesKnownFailures() {
        XCTAssertEqual(
            DataStoreFailure.classify(CocoaError(.fileWriteOutOfSpace)).kind,
            .insufficientStorage
        )
        XCTAssertEqual(
            DataStoreFailure.classify(
                NSError(domain: NSCocoaErrorDomain, code: 134_110)
            ).kind,
            .migrationFailed
        )
        XCTAssertEqual(
            DataStoreFailure.classify(
                NSError(domain: "TestDatabaseError", code: 7)
            ).kind,
            .unknownDatabase
        )
    }

    private func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }
}
