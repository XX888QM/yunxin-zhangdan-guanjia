import SwiftData
import UserNotifications
import XCTest
@testable import CreditCardManager

final class ReviewRegressionTests: XCTestCase {
    func testMonthlyBudgetUsesDecimalCentsWithoutFloatingPointRemainders() throws {
        let target = BudgetPreference.amount(from: 100.05)
        XCTAssertEqual(target, try XCTUnwrap(Decimal(string: "100.05")))
        let due = try XCTUnwrap(Decimal(string: "100.06"))
        XCTAssertEqual(due - target, try XCTUnwrap(Decimal(string: "0.01")))
        XCTAssertEqual(BudgetPreference.amount(from: 100.5), try XCTUnwrap(Decimal(string: "100.5")))
        XCTAssertEqual(BudgetPreference.amount(from: .infinity), 0)
        XCTAssertEqual(BudgetPreference.amount(from: .nan), 0)
        XCTAssertEqual(BudgetPreference.amount(from: -1), 0)
    }

    @MainActor
    func testFailedBillEditRestoresAllFieldsAndSubsequentDiskSave() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("review.store")
        let container = try ModelContainer(for: Schema(versionedSchema: AppSchemaV5.self),
                                           configurations: [ModelConfiguration(url: url)])
        let context = container.mainContext
        context.autosaveEnabled = false
        let date = Date(timeIntervalSince1970: 1_780_000_000)
        let card = CreditCard(bankName: "原卡", nickname: "原卡", statementDay: 20, dueDay: 10)
        let bill = Bill(billingMonth: date, amount: 0, dueDate: date, note: "原备注",
                        amountPending: true, createdAt: date, updatedAt: date, card: card)
        context.insert(card)
        context.insert(bill)
        try context.save()

        XCTAssertThrowsError(try BillEditTransaction.perform(bill: bill, modelContext: context, changes: {
            bill.card = nil
            bill.billingMonth = date.addingTimeInterval(86_400)
            bill.amount = 200
            bill.amountPending = false
            bill.dueDate = date.addingTimeInterval(172_800)
            bill.note = "失败编辑"
            bill.isEdited = true
            bill.updatedAt = Date()
        }, save: { throw ReviewFailure.save }))
        XCTAssertEqual(bill.card?.id, card.id)
        XCTAssertEqual(bill.billingMonth, date)
        XCTAssertEqual(bill.amount, 0)
        XCTAssertTrue(bill.amountPending)
        XCTAssertEqual(bill.dueDate, date)
        XCTAssertEqual(bill.note, "原备注")
        XCTAssertFalse(bill.isEdited)
        XCTAssertEqual(bill.updatedAt, date)

        bill.updatedAt = date.addingTimeInterval(1)
        try context.save()
        let reopened = try ModelContainer(for: Schema(versionedSchema: AppSchemaV5.self),
                                          configurations: [ModelConfiguration(url: url)])
        let stored = try XCTUnwrap(reopened.mainContext.fetch(FetchDescriptor<Bill>()).first)
        XCTAssertEqual(stored.amount, 0)
        XCTAssertEqual(stored.note, "原备注")
        XCTAssertEqual(stored.card?.id, card.id)
        XCTAssertTrue(stored.amountPending)
        XCTAssertEqual(stored.billingMonth, date)
        XCTAssertEqual(stored.dueDate, date)
        XCTAssertFalse(stored.isEdited)
    }

    func testInputBoundsMatchBackupLimits() throws {
        XCTAssertTrue(BillInputRules.isAllowedAmount(BillInputRules.maximumAmount))
        XCTAssertFalse(BillInputRules.isAllowedAmount(BillInputRules.maximumAmount + 1))
        XCTAssertFalse(BillInputRules.isAllowedAmount(.nan))
        XCTAssertFalse(BillInputRules.isAllowedAmount(-1))
        XCTAssertNil(try BillInputRules.validatedNote(" \n "))
        XCTAssertEqual(try BillInputRules.validatedNote(String(repeating: "字", count: 1_000))?.count, 1_000)
        XCTAssertThrowsError(try BillInputRules.validatedNote(String(repeating: "字", count: 1_001)))
        let draft = BillDraft(amountText: "1000000000000", paidAmountText: "0", dueDate: Date(),
                              billingMonth: Date(), note: "")
        XCTAssertThrowsError(try draft.validated(card: nil))
    }

    func testAmountParserRejectsPartialNumbersAcrossFormEntrypoints() {
        let locale = Locale(identifier: "zh_CN")
        for input in ["100abc", "100元", "12.3.4", "100 200", ""] {
            XCTAssertNil(BillInputRules.decimal(from: input, locale: locale), input)
        }
        XCTAssertEqual(BillInputRules.decimal(from: " 100.25 \n", locale: locale), Decimal(string: "100.25"))
        XCTAssertEqual(BillInputRules.decimal(from: "0", locale: locale), 0)
    }

    @MainActor
    func testInvalidBillEditDoesNotPersistAndValidNoteRoundTrips() throws {
        let container = try memoryContainer()
        let context = container.mainContext
        let bill = Bill(billingMonth: Date(), amount: 100, dueDate: Date(), note: "原备注", card: nil)
        context.insert(bill)
        try context.save()
        var saveCalled = false
        XCTAssertThrowsError(try BillEditTransaction.perform(bill: bill, modelContext: context, changes: {
            bill.amount = 200
            bill.note = String(repeating: "字", count: 1_001)
        }, save: { saveCalled = true }))
        XCTAssertFalse(saveCalled)
        XCTAssertEqual(bill.amount, 100)
        XCTAssertEqual(bill.note, "原备注")
        try BillEditTransaction.perform(bill: bill, modelContext: context) {
            bill.note = String(repeating: "字", count: 1_000)
        }
        let data = try BillBackupService.exportData(modelContext: context, now: Date())
        let decoded = try BillBackupService.decode(data)
        XCTAssertEqual(decoded.looseBills.first?.note?.count, 1_000)
        let destination = try memoryContainer()
        XCTAssertEqual(try BillBackupService.restore(decoded, modelContext: destination.mainContext), 1)
        XCTAssertEqual(try destination.mainContext.fetch(FetchDescriptor<Bill>()).first?.note, bill.note)
        bill.note = String(repeating: "字", count: 1_001) // 模拟旧版本已经保存的不合法数据。
        try context.save()
        XCTAssertThrowsError(try BillBackupService.exportData(modelContext: context, now: Date()))
    }

    @MainActor
    func testExportRejectsOversizeOtherwiseValidBackup() throws {
        let container = try memoryContainer()
        let context = container.mainContext
        context.autosaveEnabled = false
        let note = String(repeating: "😀", count: 1_000)
        for _ in 0..<2_500 {
            context.insert(Bill(billingMonth: Date(), amount: 1, dueDate: Date(), note: note, card: nil))
        }
        try context.save()
        XCTAssertThrowsError(try BillBackupService.exportData(modelContext: context, now: Date())) { error in
            guard case BackupError.backupTooLarge = error else {
                return XCTFail("Expected size guard, got \(error)")
            }
        }
    }

    @MainActor
    func testClearEmptyDatabaseRemovesOrphanAndTestNotifications() async throws {
        let container = try memoryContainer()
        let center = ReviewNotificationCenter()
        let scheduler = NotificationScheduler(center: center)
        try await LocalDataDeletion.deleteAll(bills: [], plans: [], cards: [],
                                             modelContext: container.mainContext, notificationScheduler: scheduler)
        XCTAssertTrue(center.pending.isEmpty)
        XCTAssertTrue(center.delivered.isEmpty)
    }

    /// 首页、本月明细、账单页筛选共用的「已逾期」口径：金额待填不算逾期。
    @MainActor
    func testOverdueExcludesAmountPendingAndSettledBills() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = calendar.date(from: DateComponents(year: 2026, month: 8, day: 20, hour: 10))!
        let yesterday = calendar.date(byAdding: .day, value: -1, to: now)!
        func bill(_ amount: Decimal, paid: Decimal = 0, pending: Bool = false, due: Date,
                  category: BillCategory = .creditCard) -> Bill {
            Bill(billingMonth: due, amount: amount, paidAmount: paid, dueDate: due,
                 category: category, amountPending: pending, card: nil)
        }
        XCTAssertTrue(bill(500, due: yesterday).isOverdue(now: now, calendar: calendar))
        XCTAssertFalse(bill(0, pending: true, due: yesterday).isOverdue(now: now, calendar: calendar))
        XCTAssertFalse(bill(500, paid: 500, due: yesterday).isOverdue(now: now, calendar: calendar))
        XCTAssertFalse(bill(500, due: now).isOverdue(now: now, calendar: calendar), "今天到期不算逾期")
        XCTAssertTrue(bill(0, due: yesterday, category: .reminder).isOverdue(now: now, calendar: calendar))
    }

    /// 逾期提醒关闭时，已到/已过还款日的账单没有待发提醒属正常，不提示「没排上」。
    func testOverdueOffExpectsNoReminderOnlyFromDueDay() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = calendar.date(from: DateComponents(year: 2026, month: 8, day: 20, hour: 22))!
        let yesterday = calendar.date(byAdding: .day, value: -1, to: now)!
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: now)!
        let off = OverdueReminderFrequency.off
        XCTAssertTrue(off.expectsNoReminder(dueDate: yesterday, reminderHour: 9, reminderMinute: 0, now: now, calendar: calendar))
        XCTAssertTrue(off.expectsNoReminder(dueDate: now, reminderHour: 9, reminderMinute: 0, now: now, calendar: calendar), "今天到期、当天提醒已过")
        XCTAssertFalse(off.expectsNoReminder(dueDate: now, reminderHour: 23, reminderMinute: 0, now: now, calendar: calendar), "今天到期、当天提醒未到：查不到就是真没排上")
        XCTAssertFalse(off.expectsNoReminder(dueDate: tomorrow, reminderHour: 9, reminderMinute: 0, now: now, calendar: calendar))
        XCTAssertFalse(OverdueReminderFrequency.dailyOnce.expectsNoReminder(dueDate: yesterday, reminderHour: 9, reminderMinute: 0, now: now, calendar: calendar))
    }

    @MainActor
    private func memoryContainer() throws -> ModelContainer {
        try ModelContainer(for: Schema(versionedSchema: AppSchemaV5.self),
                           configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
    }
}

private enum ReviewFailure: Error { case save }

@MainActor
private final class ReviewNotificationCenter: NotificationCenterClient {
    var pending = ["ccm.test", "ccm.bill.orphan.day.0", "ccm.snooze.orphan"]
    var delivered = ["ccm.test", "ccm.bill.orphan.day.0"]
    func authorizationStatus() async -> UNAuthorizationStatus { .authorized }
    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool { true }
    func add(_ request: UNNotificationRequest) async throws { pending.append(request.identifier) }
    func pendingRequests() async -> [UNNotificationRequest] { [] }
    func removePending(ids: [String]) { pending.removeAll { ids.contains($0) } }
    func removeDelivered(ids: [String]) { delivered.removeAll { ids.contains($0) } }
    func removeAllPending() { pending.removeAll() }
    func removeAllDelivered() { delivered.removeAll() }
}
