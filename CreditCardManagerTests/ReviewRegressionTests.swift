import SwiftData
import UserNotifications
import XCTest
@testable import CreditCardManager

final class ReviewRegressionTests: XCTestCase {
    /// 逗号、句点同时出现时，靠后的是小数点。
    func testAmountNormalizationHandlesBothSeparatorOrders() {
        XCTAssertEqual(NotificationQuickActionPerformer.normalizedAmountText("1.230,00"), "1230.00")
        XCTAssertEqual(NotificationQuickActionPerformer.normalizedAmountText("1,230.50"), "1230.50")
        XCTAssertEqual(NotificationQuickActionPerformer.normalizedAmountText("¥12,345"), "12345")
        XCTAssertEqual(NotificationQuickActionPerformer.normalizedAmountText("3280.5元"), "3280.5")
        XCTAssertNil(BillInputRules.decimal(from: NotificationQuickActionPerformer.normalizedAmountText("1.2.3,45")), "乱写的金额必须被拒")
        XCTAssertNil(BillInputRules.decimal(from: NotificationQuickActionPerformer.normalizedAmountText("1,23,4.5")))
    }

    /// 11 月 29 日识别「11 月 15 日还款」的旧短信：是今年已过的还款日，不能推到明年，也不能预填金额。
    func testOldSmsDueDateIsNotPushedToNextYear() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 29, hour: 10))!
        let parsed = BillTextParser.parse("【招商银行】您尾号1234信用卡本期账单金额3,200.50元，最后还款日11月15日。", now: now, calendar: calendar)
        XCTAssertEqual(parsed.dueDate, calendar.date(from: DateComponents(year: 2026, month: 11, day: 15)))
        let prefill = CardPrefill.make(from: parsed, currentTitle: "", today: now, calendar: calendar)
        XCTAssertNil(prefill.amountText, "旧账单的金额不能填进新计划")
        // 账单日写了年份、还款日没写：按账单日推，5 月的旧账单在 11 月识别仍是今年 5 月、已过期，不预填金额。
        let may = BillTextParser.parse("账单日2026年5月5日，本期应还3,200.50元，还款日5月25日", now: now, calendar: calendar)
        XCTAssertEqual(may.dueDate, calendar.date(from: DateComponents(year: 2026, month: 5, day: 25)))
        XCTAssertNil(CardPrefill.make(from: may, currentTitle: "", today: now, calendar: calendar).amountText)
        // 年底看明年初的还款日仍取明年。
        let december = calendar.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 10))!
        let next = BillTextParser.parse("本期账单金额100元，还款日1月5日", now: december, calendar: calendar)
        XCTAssertEqual(next.dueDate, calendar.date(from: DateComponents(year: 2027, month: 1, day: 5)))
    }

    /// 逾期超过 16 笔：笔数补上了，合计也要补上省略的那些。
    func testWidgetTotalIncludesOmittedOverdueAmount() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let today = calendar.date(from: DateComponents(year: 2026, month: 11, day: 29, hour: 10))!
        let bills = (1...16).map { i in
            WidgetBillSnapshot(id: UUID(), name: "账单\(i)", dueDate: calendar.date(byAdding: .day, value: -i, to: today)!,
                               remainingAmount: 100, amountPending: false)
        }
        let snapshot = WidgetSnapshot(bills: bills, showsAmounts: true, generatedAt: today,
                                      omittedOverdueCount: 1, omittedOverdueAmount: 100, omittedPastPendingCount: 0)
        let display = snapshot.display(at: today, calendar: calendar)
        XCTAssertEqual(display.totalCount, 17)
        XCTAssertEqual(display.sevenDayTotal, 1_700)
        // 未来账单因上限没写入、且落在 7 天窗口内：合计不显示，不能少算。
        let truncated = WidgetSnapshot(bills: Array(bills.prefix(3)), showsAmounts: true, generatedAt: today,
                                       omittedUpcomingFrom: calendar.date(byAdding: .day, value: 2, to: today))
        XCTAssertNil(truncated.display(at: today, calendar: calendar).sevenDayTotal)
        // 旧快照没有省略金额：宁可不显示合计，也不能少算。
        let legacy = WidgetSnapshot(bills: bills, showsAmounts: true, generatedAt: today, omittedOverdueCount: 1)
        XCTAssertNil(legacy.display(at: today, calendar: calendar).sevenDayTotal)
    }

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
        let container = try ModelContainer(for: Schema(versionedSchema: AppSchemaV6.self),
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
        let reopened = try ModelContainer(for: Schema(versionedSchema: AppSchemaV6.self),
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
        try ModelContainer(for: Schema(versionedSchema: AppSchemaV6.self),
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
