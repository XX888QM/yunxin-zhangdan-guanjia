import SwiftData
import UserNotifications
import XCTest
@testable import CreditCardManager

@MainActor
final class PendingAmountFillTests: XCTestCase {
    func testLegacyEditCannotOverwriteANotificationOrLeaveAReminderAfterSettlement() async throws {
        let (container, bills) = try makePlan(category: .creditCard, amounts: [nil])
        let context = container.mainContext
        let bill = bills[0]
        bill.plan = nil
        bill.occurrenceKey = Bill.legacyOccurrenceKey(id: bill.id)
        try context.save()
        let version = BillDraftVersion(bill)
        let center = UITestNotificationCenterClient(status: .authorized)
        let scheduler = NotificationScheduler(center: center)
        _ = await NotificationQuickActionPerformer.perform(
            .fillAmount(billID: bill.id, text: "100", revision: NotificationQuickActionPerformer.revision(for: bill.updatedAt)),
            actions: BillQuickActions(modelContext: context, notificationScheduler: scheduler)
        )
        XCTAssertFalse(version.isCurrent(bill))
        XCTAssertEqual(bill.amount, 100)
        try PaymentRecordCoordinator(modelContext: context).add(to: bill, amount: 70, paidAt: Date())
        let identifier = NotificationScheduler.identifier(for: bill.id, suffix: "day.0")
        try await center.add(UNNotificationRequest(identifier: identifier, content: UNMutableNotificationContent(), trigger: nil))
        try BillEditTransaction.perform(bill: bill, modelContext: context) { bill.amount = 70 }
        let failure = NotificationReconcileReport(failures: [
            NotificationReconcileFailure(billID: nil, identifier: nil, stage: .fetch, message: "读取失败")
        ])
        let coordinator = NotificationCoordinator(modelContext: context, scheduler: scheduler)
        let report = await coordinator.reconcile(afterSaving: bill) { _ in failure }
        let pending = await center.pendingRequests()
        XCTAssertEqual(report, failure)
        XCTAssertFalse(pending.contains { $0.identifier == identifier })
    }

    func testDraftCannotOverwriteAmountFilledByNotification() async throws {
        let (container, bills) = try makePlan(category: .creditCard, amounts: [nil])
        let bill = bills[0]
        let version = BillDraftVersion(bill)
        XCTAssertTrue(version.canFill(bill, amountSaved: false))
        let scheduler = NotificationScheduler(center: UITestNotificationCenterClient(status: .authorized))
        _ = await NotificationQuickActionPerformer.perform(
            .fillAmount(billID: bill.id, text: "200", revision: NotificationQuickActionPerformer.revision(for: bill.updatedAt)),
            actions: BillQuickActions(modelContext: container.mainContext, notificationScheduler: scheduler)
        )
        XCTAssertEqual(bill.amount, 200)
        XCTAssertFalse(version.isCurrent(bill))
        XCTAssertFalse(version.canFill(bill, amountSaved: false))
        XCTAssertFalse(BillDraftVersion(bill).canFill(bill, amountSaved: false))
    }

    func testDraftRejectsChangesAndAllowsRetryOnlyForItsOwnSave() throws {
        let (container, bills) = try makePlan(category: .creditCard, amounts: [nil])
        let bill = bills[0]
        let original = BillDraftVersion(bill)
        bill.dueDate = bill.dueDate.addingTimeInterval(86_400)
        XCTAssertFalse(original.canFill(bill, amountSaved: false))
        bill.dueDate = original.dueDate
        bill.updatedAt = original.updatedAt.addingTimeInterval(1)
        XCTAssertFalse(original.canFill(bill, amountSaved: false))
        try BillEditTransaction.perform(bill: bill, modelContext: container.mainContext) {
            bill.amount = 100
            bill.amountPending = false
        }
        let saved = BillDraftVersion(bill)
        XCTAssertTrue(saved.canFill(bill, amountSaved: true))
        bill.updatedAt = bill.updatedAt.addingTimeInterval(1)
        XCTAssertFalse(saved.canFill(bill, amountSaved: true))
    }

    func testPaidBillAllowsCurrentEditAndRetryButNotAnOldDraft() throws {
        let (container, bills) = try makePlan(category: .creditCard, amounts: [100])
        let bill = bills[0]
        let context = container.mainContext
        try PaymentRecordCoordinator(modelContext: context).add(to: bill, amount: 100, paidAt: Date())
        let original = BillDraftVersion(bill)
        XCTAssertFalse(bill.isOpen)
        XCTAssertTrue(original.isCurrent(bill))
        XCTAssertFalse(original.canFill(bill, amountSaved: true))
        try BillEditTransaction.perform(bill: bill, modelContext: context) {
            bill.note = "已核对"
            bill.updatedAt = original.updatedAt.addingTimeInterval(1)
        }
        XCTAssertFalse(original.isCurrent(bill))
        let saved = BillDraftVersion(bill)
        XCTAssertTrue(saved.isCurrent(bill))
        bill.dueDate = bill.dueDate.addingTimeInterval(86_400)
        XCTAssertFalse(saved.isCurrent(bill))
    }

    func testEditKeepsBlankPendingAndRejectsNewZeroAmounts() throws {
        let (container, bills) = try makePlan(category: .creditCard, amounts: [nil, 75, 0])
        defer { withExtendedLifetime(container) {} }
        let unchanged = try XCTUnwrap(BillInputRules.editedAmount("  ", for: bills[0]))
        XCTAssertTrue(unchanged.pending)
        XCTAssertEqual(unchanged.amount, 0)
        XCTAssertNil(BillInputRules.editedAmount("0", for: nil))
        XCTAssertNil(BillInputRules.editedAmount("￥０.００", for: bills[0]))
        XCTAssertNil(BillInputRules.editedAmount("0", for: bills[1]))
        XCTAssertNil(BillInputRules.editedAmount("", for: bills[1]))
        XCTAssertNil(BillInputRules.editedAmount("¥", for: bills[0]))
        XCTAssertNil(BillInputRules.editedAmount("0.001", for: bills[0]))
        let filled = try XCTUnwrap(BillInputRules.editedAmount("¥3,280", for: bills[0]))
        XCTAssertFalse(filled.pending)
        XCTAssertEqual(filled.amount, 3_280)
        XCTAssertEqual(BillInputRules.editedAmount("0", for: bills[2])?.pending, false)
        let reminder = Bill(billingMonth: Date(), amount: 0, dueDate: Date(), category: .reminder, card: nil)
        XCTAssertEqual(BillInputRules.editedAmount("", for: reminder)?.amount, 0)
    }

    func testOccurrenceReminderChecksDueKindTimeAndBillIndependentlyOfNextReminder() throws {
        let calendar = Calendar.current
        let now = calendar.startOfDay(for: Date())
        let due = try XCTUnwrap(calendar.date(bySettingHour: 9, minute: 0, second: 0, of: now))
        let id = UUID()
        let bill = BillReminderSnapshot(billID: id, cardName: "", dueDate: now, remainingAmount: 100)
        let expected = UpcomingBillReminder(billID: id, fireDate: due, kind: .dueToday)
        let early = UpcomingBillReminder(billID: id, fireDate: due.addingTimeInterval(-3600), kind: .preDue)
        let unrelated = [
            early,
            UpcomingBillReminder(billID: UUID(), fireDate: due, kind: .dueToday),
            UpcomingBillReminder(billID: id, fireDate: due, kind: .fillAmount),
            UpcomingBillReminder(billID: id, fireDate: due.addingTimeInterval(60), kind: .dueToday),
            UpcomingBillReminder(billID: id, fireDate: due.addingTimeInterval(86_400), kind: .overdue)
        ]
        let partial = OccurrenceReminderStatus(snapshot: bill, upcoming: unrelated, overdueFrequency: .off, now: now)
        XCTAssertEqual(partial.next, early)
        XCTAssertEqual(partial.due, .missing)
        XCTAssertFalse(partial.overdueRemindersOff)
        let covered = OccurrenceReminderStatus(snapshot: bill, upcoming: [early, expected], overdueFrequency: .off, now: now)
        XCTAssertEqual(covered.next, early)
        XCTAssertEqual(covered.due, .scheduled(due))
        let past = OccurrenceReminderStatus(snapshot: bill, upcoming: [expected], overdueFrequency: .off, now: due)
        XCTAssertNil(past.next)
        XCTAssertEqual(past.due, .passed)
        XCTAssertTrue(past.overdueRemindersOff)
    }

    func testUpcomingListNeverShowsRevokedExpiredPaidOrUnmatchedReminders() {
        let now = Date()
        let due = now.addingTimeInterval(60)
        let bill = Bill(billingMonth: now, amount: 100, dueDate: due, card: nil)
        let request = UpcomingBillReminder(billID: bill.id, fireDate: due, kind: .dueToday)
        let other = UpcomingBillReminder(billID: UUID(), fireDate: due, kind: .dueToday)
        let old = UpcomingBillReminder(billID: bill.id, fireDate: now, kind: .preDue)
        let saved = [old, request, other]
        XCTAssertEqual(ReminderSettingsView.visibleRows(saved, bills: [bill], authorization: .authorized, now: now)
            .map(\.reminder), [request])
        XCTAssertTrue(ReminderSettingsView.visibleRows(saved, bills: [bill], authorization: .denied, now: now).isEmpty)
        XCTAssertTrue(ReminderSettingsView.visibleRows(saved, bills: [bill], authorization: .notDetermined, now: now).isEmpty)
        XCTAssertTrue(ReminderSettingsView.visibleRows(saved, bills: [bill], authorization: .authorized, now: due).isEmpty)
        bill.paidAmount = 100
        XCTAssertTrue(ReminderSettingsView.visibleRows(saved, bills: [bill], authorization: .authorized, now: now).isEmpty)
    }

    func testOccurrenceTimelineAdvancesAtEachReminderAndUnscheduledDueTime() throws {
        let calendar = Calendar.current
        let due = try XCTUnwrap(calendar.date(bySettingHour: 9, minute: 0, second: 0, of: Date()))
        let id = UUID()
        let snapshot = BillReminderSnapshot(billID: id, cardName: "", dueDate: due, remainingAmount: 12)
        let early = UpcomingBillReminder(billID: id, fireDate: due.addingTimeInterval(-3600), kind: .preDue)
        let later = UpcomingBillReminder(billID: id, fireDate: due.addingTimeInterval(3600), kind: .snoozed)
        let other = UpcomingBillReminder(billID: UUID(), fireDate: due.addingTimeInterval(-60), kind: .preDue)
        let queue = [early, other, later]
        func status(_ now: Date) -> OccurrenceReminderStatus {
            OccurrenceReminderStatus(snapshot: snapshot, upcoming: queue, overdueFrequency: .dailyOnce, now: now)
        }
        let dates = OccurrenceReminderStatus.timelineDates(snapshot: snapshot, upcoming: queue)
        XCTAssertEqual(dates, [.distantPast, early.fireDate, due, later.fireDate])
        XCTAssertEqual(status(early.fireDate.addingTimeInterval(-1)).next, early)
        XCTAssertEqual(status(early.fireDate).next, later)
        XCTAssertEqual(status(early.fireDate).due, .missing)
        XCTAssertEqual(status(due).due, .passed)
        XCTAssertNil(status(later.fireDate).next)
        let covered = queue + [UpcomingBillReminder(billID: id, fireDate: due, kind: .dueToday)]
        XCTAssertEqual(OccurrenceReminderStatus.timelineDates(snapshot: snapshot, upcoming: covered), dates)
    }

    func testPendingPastDueLineDoesNotReportOverdueDebt() throws {
        let now = Date()
        let due = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: -1, to: now))
        let bill = Bill(billingMonth: due, amount: 0, dueDate: due, amountPending: true, card: nil)
        let pending = BillOccurrenceDetailView.dueLine(for: bill, now: now)
        XCTAssertTrue(pending.contains("已过到期日"))
        XCTAssertFalse(pending.contains("已逾期"))
        bill.amountPending = false
        bill.amount = 10
        XCTAssertTrue(BillOccurrenceDetailView.dueLine(for: bill, now: now).contains("已逾期 1 天"))
        bill.isSkipped = true
        XCTAssertFalse(BillOccurrenceDetailView.dueLine(for: bill, now: now).contains("已逾期"))
    }

    func testSameAsLastUsesNearestEarlierFilledPeriod() throws {
        let (container, bills) = try makePlan(category: .utilities, amounts: [120, 135, nil, nil])
        _ = container
        XCTAssertNil(PendingAmountFillSheet.sameAsLastAmount(for: bills[0]), "第一期没有上期")
        XCTAssertEqual(PendingAmountFillSheet.sameAsLastAmount(for: bills[1]), 120)
        XCTAssertEqual(PendingAmountFillSheet.sameAsLastAmount(for: bills[2]), 135)
        // 上一期还没填时，往前找最近一期已填的。
        XCTAssertEqual(PendingAmountFillSheet.sameAsLastAmount(for: bills[3]), 135)
    }

    func testSameAsLastNeverOffersCreditCardOrBuyNowPayLater() throws {
        for category in [BillCategory.creditCard, .buyNowPayLater, .mortgage, .custom] {
            let (container, bills) = try makePlan(category: category, amounts: [3_280, nil])
            _ = container
            XCTAssertNil(
                PendingAmountFillSheet.sameAsLastAmount(for: bills[1]),
                "\(category) 每期金额不一样，不能给「同上期」"
            )
        }
        for category in PendingAmountFillSheet.sameAsLastCategories {
            let (container, bills) = try makePlan(category: category, amounts: [99, nil])
            _ = container
            XCTAssertEqual(PendingAmountFillSheet.sameAsLastAmount(for: bills[1]), 99, "\(category)")
        }
    }

    func testSameAsLastIgnoresZeroAndLegacyBills() throws {
        let (container, bills) = try makePlan(category: .phone, amounts: [0, nil])
        _ = container
        XCTAssertNil(PendingAmountFillSheet.sameAsLastAmount(for: bills[1]), "金额为 0 的上期不算")
        let legacy = Bill(billingMonth: Date(), amount: 0, dueDate: Date(), category: .phone, amountPending: true, card: nil)
        XCTAssertNil(PendingAmountFillSheet.sameAsLastAmount(for: legacy), "没有计划的单独账单没有上期")
    }

    func testFillTextAcceptsYuanSignFullWidthAndThousandsSeparators() {
        XCTAssertEqual(PendingAmountFillSheet.parsedAmount("¥3,280"), 3_280)
        XCTAssertEqual(PendingAmountFillSheet.parsedAmount("￥3,280.50"), Decimal(string: "3280.5"))
        XCTAssertEqual(PendingAmountFillSheet.parsedAmount("３２８０"), 3_280)
        XCTAssertEqual(PendingAmountFillSheet.parsedAmount(" 1,234,567元 "), 1_234_567)
        XCTAssertEqual(PendingAmountFillSheet.parsedAmount("100.5"), Decimal(string: "100.5"))
        XCTAssertNil(PendingAmountFillSheet.parsedAmount("三千"))
        XCTAssertNil(PendingAmountFillSheet.parsedAmount(""))
    }

    /// `amounts[i] == nil` 表示该期金额待填。返回容器以免测试期间被释放。
    private func makePlan(category: BillCategory, amounts: [Decimal?]) throws -> (ModelContainer, [Bill]) {
        let container = try ModelContainer(
            for: CreditCard.self,
            Bill.self,
            BillPlan.self,
            PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let plan = BillPlan(
            title: "测试计划",
            kind: .life,
            category: category,
            amountMode: .perOccurrence,
            fixedAmount: nil,
            startDate: Date(),
            recurrenceUnit: .month,
            recurrenceInterval: 1
        )
        context.insert(plan)
        let bills = amounts.enumerated().map { index, amount in
            let due = Calendar.current.date(byAdding: .month, value: index, to: Date())!
            let bill = Bill(
                billingMonth: due,
                amount: amount ?? 0,
                dueDate: due,
                category: category,
                amountPending: amount == nil,
                occurrenceIndex: index,
                occurrenceKey: Bill.occurrenceKey(planID: plan.id, index: index),
                plan: plan,
                card: nil
            )
            context.insert(bill)
            return bill
        }
        try context.save()
        return (container, bills)
    }
}
