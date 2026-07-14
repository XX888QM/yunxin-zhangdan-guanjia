import SwiftData
import SwiftUI
import UserNotifications
import XCTest
@testable import CreditCardManager

@MainActor
final class NotificationSchedulerTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    func testPlansUseStableIdentifiersAndIncludesSevenDaysOfOverdueReminders() throws {
        let now = date(2026, 7, 1, 0)
        let dueDate = date(2026, 7, 20, 15)
        let billID = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!
        let scheduler = NotificationScheduler(
            center: FakeNotificationCenterClient(),
            calendar: calendar,
            now: { now }
        )

        let plans = scheduler.plans(for: BillReminderSnapshot(
            billID: billID,
            cardName: "日常卡",
            dueDate: dueDate,
            remainingAmount: 500
        ))

        XCTAssertEqual(Array(plans.prefix(4)).map(\.identifier), [
            "ccm.bill.AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE.day.7",
            "ccm.bill.AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE.day.3",
            "ccm.bill.AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE.day.1",
            "ccm.bill.AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE.day.0"
        ])
        XCTAssertEqual(Array(plans.prefix(4)).map(\.fireDate), [
            date(2026, 7, 13, 9),
            date(2026, 7, 17, 9),
            date(2026, 7, 19, 9),
            date(2026, 7, 20, 9)
        ])
        XCTAssertEqual(plans.count, 25)
        XCTAssertEqual(plans[4].identifier, "ccm.bill.AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE.od.1.9")
        XCTAssertEqual(plans.last?.identifier, "ccm.bill.AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE.od.7.20")
        XCTAssertEqual(plans.first?.body, "日常卡 7月20日到期，待缴¥500")
    }

    func testPendingAmountStillSchedulesWithoutShowingZeroYuan() {
        let snapshot = BillReminderSnapshot(
            billID: UUID(),
            cardName: "招商信用卡",
            dueDate: date(2026, 7, 18, 0),
            remainingAmount: 0,
            amountPending: true,
            reminderOffsets: [3],
            reminderHour: 9,
            reminderMinute: 30
        )
        let scheduler = NotificationScheduler(
            center: FakeNotificationCenterClient(),
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) }
        )
        let plans = scheduler.plans(for: snapshot)
        XCTAssertEqual(plans.count, 22)
        XCTAssertTrue(plans.allSatisfy { $0.body.contains("金额待填写") })
        XCTAssertTrue(plans.allSatisfy { !$0.body.contains("¥0") })
        XCTAssertEqual(calendar.component(.hour, from: plans[0].fireDate), 9)
        XCTAssertEqual(calendar.component(.minute, from: plans[0].fireDate), 30)
    }

    func testPaidOccurrenceSchedulesNothing() {
        let snapshot = BillReminderSnapshot(
            billID: UUID(), cardName: "房租", dueDate: date(2026, 7, 18, 0),
            remainingAmount: 0, amountPending: false, reminderOffsets: [7, 3, 1, 0],
            reminderHour: 9, reminderMinute: 0
        )
        let scheduler = NotificationScheduler(
            center: FakeNotificationCenterClient(),
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) }
        )
        XCTAssertTrue(scheduler.plans(for: snapshot).isEmpty)
    }

    func testPlansFilterPastDatesAndZeroRemainingAmount() {
        let now = date(2026, 7, 19, 10)
        let scheduler = NotificationScheduler(
            center: FakeNotificationCenterClient(),
            calendar: calendar,
            now: { now }
        )
        let dueDate = date(2026, 7, 20, 15)

        let future = scheduler.plans(for: BillReminderSnapshot(
            billID: UUID(),
            cardName: "日常卡",
            dueDate: dueDate,
            remainingAmount: 1
        ))
        let paid = scheduler.plans(for: BillReminderSnapshot(
            billID: UUID(),
            cardName: "日常卡",
            dueDate: dueDate,
            remainingAmount: 0
        ))

        XCTAssertEqual(future.first?.fireDate, date(2026, 7, 20, 9))
        XCTAssertEqual(future.count, 22)
        XCTAssertTrue(future.allSatisfy { $0.fireDate > now })
        XCTAssertTrue(paid.isEmpty)
    }

    func testOverdueRemindersRollForwardWhenBillIsStillUnpaidAfterSevenDays() {
        let now = date(2026, 7, 30, 8)
        let scheduler = NotificationScheduler(
            center: FakeNotificationCenterClient(),
            calendar: calendar,
            now: { now }
        )

        let plans = scheduler.plans(for: BillReminderSnapshot(
            billID: UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!,
            cardName: "房租",
            dueDate: date(2026, 7, 20, 9),
            remainingAmount: 6_500
        ))

        XCTAssertEqual(plans.count, 21)
        XCTAssertEqual(plans.first?.identifier, "ccm.bill.AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE.od.1.9")
        XCTAssertEqual(plans.first?.fireDate, date(2026, 7, 30, 9))
        XCTAssertEqual(plans.first?.body, "房租 已逾期10天，请尽快还款（待缴¥6500）")
        XCTAssertEqual(plans.last?.identifier, "ccm.bill.AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE.od.7.20")
        XCTAssertEqual(plans.last?.fireDate, date(2026, 8, 5, 20))
        XCTAssertEqual(plans.last?.body, "房租 已逾期16天，请尽快还款（待缴¥6500）")
    }

    func testSnapshotUsesBillRulesRemainingAmount() {
        let card = CreditCard(
            bankName: "云鑫银行",
            nickname: "日常卡",
            statementDay: 20,
            dueDay: 8
        )
        let bill = Bill(
            billingMonth: date(2026, 7, 1, 0),
            amount: 100,
            paidAmount: 40,
            dueDate: date(2026, 7, 20, 0),
            card: card
        )

        let snapshot = BillReminderSnapshot(bill: bill)

        XCTAssertEqual(snapshot.billID, bill.id)
        XCTAssertEqual(snapshot.cardName, "日常卡")
        XCTAssertEqual(snapshot.remainingAmount, 60)
    }

    func testSnapshotFallsBackFromEmptyNicknameToBankThenGenericName() {
        let card = CreditCard(
            bankName: "云鑫银行",
            nickname: "   ",
            statementDay: 20,
            dueDay: 8
        )
        let bill = Bill(
            billingMonth: date(2026, 7, 1, 0),
            amount: 100,
            dueDate: date(2026, 7, 20, 0),
            card: card
        )

        XCTAssertEqual(BillReminderSnapshot(bill: bill).cardName, "云鑫银行")

        card.bankName = "\n"
        XCTAssertEqual(BillReminderSnapshot(bill: bill).cardName, "账单")
    }

    func testRequestPermissionUsesOnlyAlertAndSound() async throws {
        let center = FakeNotificationCenterClient()
        let scheduler = NotificationScheduler(center: center)

        let granted = try await scheduler.requestPermission()

        XCTAssertTrue(granted)
        XCTAssertEqual(center.requestedOptions, [.alert, .sound])
    }

    func testReconcilePrioritizesPreDueRemindersWithinSixtyLimit() async {
        let now = date(2026, 7, 1, 0)
        let center = FakeNotificationCenterClient()
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { now }
        )
        let snapshots = (0..<17).map { index in
            BillReminderSnapshot(
                billID: UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", index))!,
                cardName: "卡\(index)",
                dueDate: calendar.date(byAdding: .day, value: index, to: date(2026, 7, 20, 9))!,
                remainingAmount: 100
            )
        }
        let expected = snapshots
            .flatMap(scheduler.plans(for:))
            .filter { $0.identifier.contains(".day.") }
            .sorted { ($0.fireDate, $0.identifier) < ($1.fireDate, $1.identifier) }
            .prefix(60)
            .map(\.identifier)

        let errors = await scheduler.reconcile(snapshots)

        XCTAssertTrue(errors.isEmpty)
        XCTAssertEqual(center.added.map(\.identifier), expected)
        XCTAssertEqual(center.added.count, 60)
        XCTAssertTrue(center.added.allSatisfy { $0.identifier.contains(".day.") })
    }

    func testReconcileReplacesEditedReminderAndCancelsPaidReminder() async throws {
        let now = date(2026, 7, 1, 0)
        let billID = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!
        let oldRequest = UNNotificationRequest(
            identifier: "ccm.bill.\(billID.uuidString).day.7",
            content: UNMutableNotificationContent(),
            trigger: UNCalendarNotificationTrigger(
                dateMatching: DateComponents(year: 2026, month: 7, day: 10, hour: 9),
                repeats: false
            )
        )
        let center = FakeNotificationCenterClient(pending: [oldRequest])
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { now }
        )

        _ = await scheduler.reconcile([BillReminderSnapshot(
            billID: billID,
            cardName: "日常卡",
            dueDate: date(2026, 7, 20, 9),
            remainingAmount: 100
        )])

        XCTAssertTrue(center.removedPendingIDs.contains(oldRequest.identifier))
        let replacement = try XCTUnwrap(
            center.added.first { $0.identifier == oldRequest.identifier }
        )
        XCTAssertEqual(
            (replacement.trigger as? UNCalendarNotificationTrigger)?.dateComponents.day,
            13
        )

        center.pending = center.added
        center.added.removeAll()
        _ = await scheduler.reconcile([BillReminderSnapshot(
            billID: billID,
            cardName: "日常卡",
            dueDate: date(2026, 7, 20, 9),
            remainingAmount: 0
        )])

        XCTAssertTrue(center.added.isEmpty)
        XCTAssertTrue(center.removedPendingIDs.contains(
            "ccm.bill.\(billID.uuidString).day.0"
        ))
    }

    func testConcurrentReconcileFinishesWithLatestSnapshots() async {
        let center = DelayedAddNotificationCenterClient()
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) }
        )
        let billID = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!
        let oldSnapshot = BillReminderSnapshot(
            billID: billID,
            cardName: "旧账单",
            dueDate: date(2026, 7, 20, 9),
            remainingAmount: 100
        )

        let oldReconcile = Task { await scheduler.reconcile([oldSnapshot]) }
        await center.waitUntilFirstAddStarts()
        let latestReconcile = Task { await scheduler.reconcile([]) }
        for _ in 0..<10 { await Task.yield() }
        center.resumeFirstAdd()

        _ = await oldReconcile.value
        _ = await latestReconcile.value
        XCTAssertTrue(center.pending.isEmpty)
    }

    func testCancelRemovesRequestThatFinishesAddingLate() async {
        let center = DelayedAddNotificationCenterClient()
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) }
        )
        let billID = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!
        let reconcile = Task { await scheduler.reconcile([BillReminderSnapshot(
            billID: billID,
            cardName: "已删除账单",
            dueDate: date(2026, 7, 20, 9),
            remainingAmount: 100
        )]) }

        await center.waitUntilFirstAddStarts()
        let cancellation = scheduler.cancel(billIDs: [billID])
        center.resumeFirstAdd()
        _ = await reconcile.value
        await cancellation.value

        XCTAssertTrue(center.pending.isEmpty)
    }

    func testCancelImmediatelyRemovesExistingBillWhilePreviousAddIsBlocked() async {
        let billID = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!
        let billPrefix = "ccm.bill.\(billID.uuidString)."
        let center = DelayedAddNotificationCenterClient()
        center.pending = [UNNotificationRequest(
            identifier: "\(billPrefix)day.7",
            content: UNMutableNotificationContent(),
            trigger: nil
        )]
        let scheduler = NotificationScheduler(center: center)
        let schedule = Task { try? await scheduler.scheduleTestNotification() }
        await center.waitUntilFirstAddStarts()

        let cancellation = scheduler.cancel(billIDs: [billID])
        XCTAssertTrue(center.pending.filter { $0.identifier.hasPrefix(billPrefix) }.isEmpty)

        center.resumeFirstAdd()
        _ = await schedule.value
        await cancellation.value
        XCTAssertTrue(center.pending.filter { $0.identifier.hasPrefix(billPrefix) }.isEmpty)
    }

    func testCancelAllImmediatelyRemovesExistingRequestsWhilePreviousAddIsBlocked() async {
        let center = DelayedAddNotificationCenterClient()
        center.pending = [UNNotificationRequest(
            identifier: "ccm.bill.existing.day.7",
            content: UNMutableNotificationContent(),
            trigger: nil
        )]
        let scheduler = NotificationScheduler(center: center)
        let schedule = Task { try? await scheduler.scheduleTestNotification() }
        await center.waitUntilFirstAddStarts()

        let cancellation = scheduler.cancelAll()
        XCTAssertTrue(center.pending.isEmpty)

        center.resumeFirstAdd()
        _ = await schedule.value
        await cancellation.value
        XCTAssertTrue(center.pending.isEmpty)
    }

    func testCancelAllRemovesTestNotificationThatFinishesAddingLate() async {
        let center = DelayedAddNotificationCenterClient()
        let scheduler = NotificationScheduler(center: center)

        let schedule = Task { try? await scheduler.scheduleTestNotification() }
        await center.waitUntilFirstAddStarts()
        let cancellation = scheduler.cancelAll()
        center.resumeFirstAdd()
        _ = await schedule.value
        await cancellation.value

        XCTAssertTrue(center.pending.isEmpty)
    }

    func testTestNotificationScheduledAfterQueuedCancelAllIsRetained() async {
        let center = DelayedAddNotificationCenterClient()
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) }
        )
        let billID = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!
        let reconcile = Task { await scheduler.reconcile([BillReminderSnapshot(
            billID: billID,
            cardName: "旧账单",
            dueDate: date(2026, 7, 20, 9),
            remainingAmount: 100
        )]) }

        await center.waitUntilFirstAddStarts()
        let cancellation = scheduler.cancelAll()
        let schedule = Task { try? await scheduler.scheduleTestNotification() }
        for _ in 0..<10 { await Task.yield() }
        center.resumeFirstAdd()

        _ = await reconcile.value
        await cancellation.value
        _ = await schedule.value
        XCTAssertEqual(center.pending.map(\.identifier), ["ccm.test"])
    }

    func testCancelBillRemovesPendingAndDeliveredIdentifiers() async {
        let center = FakeNotificationCenterClient()
        let scheduler = NotificationScheduler(center: center)
        let billID = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!

        await scheduler.cancel(billIDs: [billID]).value

        var expected = (0...10).map {
            "ccm.bill.\(billID.uuidString).day.\($0)"
        }
        for day in 1...7 {
            for hour in [9, 12, 20] {
                expected.append("ccm.bill.\(billID.uuidString).od.\(day).\(hour)")
            }
        }
        XCTAssertEqual(center.removedPendingIDs, expected + expected)
        XCTAssertEqual(center.removedDeliveredIDs, expected + expected)
    }

    func testCancelAllRemovesPendingAndDeliveredNotifications() async {
        let request = UNNotificationRequest(
            identifier: "ccm.bill.example.day.0",
            content: UNMutableNotificationContent(),
            trigger: nil
        )
        let center = FakeNotificationCenterClient(pending: [request])
        let scheduler = NotificationScheduler(center: center)

        await scheduler.cancelAll().value

        XCTAssertTrue(center.pending.isEmpty)
        XCTAssertEqual(center.removedPendingIDs, [request.identifier])
        XCTAssertTrue(center.didRemoveAllDelivered)
    }

    func testTestNotificationFiresAfterFiveSeconds() async throws {
        let center = FakeNotificationCenterClient()
        let scheduler = NotificationScheduler(center: center)

        try await scheduler.scheduleTestNotification()

        let request = try XCTUnwrap(center.added.first)
        XCTAssertEqual(request.content.title, "还款提醒测试")
        XCTAssertEqual(
            (request.trigger as? UNTimeIntervalNotificationTrigger)?.timeInterval,
            5
        )
    }

    func testTestNotificationPropagatesAddError() async {
        let center = FakeNotificationCenterClient()
        center.addError = FakeNotificationError.addFailed
        let scheduler = NotificationScheduler(center: center)

        do {
            try await scheduler.scheduleTestNotification()
            XCTFail("应该抛出通知添加错误")
        } catch {
            XCTAssertEqual(error as? FakeNotificationError, .addFailed)
        }
    }

    func testForegroundPresentationUsesBannerAndSound() {
        XCTAssertEqual(
            NotificationPresentationDelegate.presentationOptions,
            [.banner, .sound]
        )
    }

    func testInitialAndEveryActiveSceneReconcileOutstandingBills() async throws {
        let container = try ModelContainer(
            for: CreditCard.self,
            Bill.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let card = CreditCard(
            bankName: "云鑫银行",
            nickname: "日常卡",
            statementDay: 20,
            dueDay: 8
        )
        let unpaid = Bill(
            billingMonth: date(2026, 7, 1, 0),
            amount: 100,
            dueDate: date(2026, 7, 20, 9),
            card: card
        )
        let paid = Bill(
            billingMonth: date(2026, 7, 1, 0),
            amount: 100,
            paidAmount: 100,
            dueDate: date(2026, 7, 21, 9),
            card: card
        )
        context.insert(card)
        context.insert(unpaid)
        context.insert(paid)
        try context.save()
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) }
        )

        await NotificationLifecycle.reconcileIfActive(
            .active,
            modelContext: context,
            scheduler: scheduler
        )
        XCTAssertEqual(center.pending.count, 25)
        XCTAssertTrue(center.pending.allSatisfy { $0.identifier.contains(unpaid.id.uuidString) })

        center.consumeFirst(1)
        await NotificationLifecycle.reconcileIfActive(
            .background,
            modelContext: context,
            scheduler: scheduler
        )
        XCTAssertEqual(center.pending.count, 24)

        await NotificationLifecycle.reconcileIfActive(
            .active,
            modelContext: context,
            scheduler: scheduler
        )
        XCTAssertEqual(center.pending.count, 25)
    }

    func testActiveReconcileRefillsNearestSixtyAfterRequestsAreConsumed() async throws {
        let container = try ModelContainer(
            for: CreditCard.self,
            Bill.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let card = CreditCard(
            bankName: "云鑫银行",
            nickname: "60 条测试卡",
            statementDay: 20,
            dueDay: 8
        )
        context.insert(card)
        for index in 0..<17 {
            context.insert(Bill(
                billingMonth: date(2026, 7, 1, 0),
                amount: 100,
                dueDate: calendar.date(
                    byAdding: .day,
                    value: index,
                    to: date(2026, 7, 20, 9)
                )!,
                card: card
            ))
        }
        try context.save()
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) }
        )

        await NotificationLifecycle.reconcileIfActive(
            .active,
            modelContext: context,
            scheduler: scheduler
        )
        XCTAssertEqual(center.pending.count, 60)

        center.consumeFirst(7)
        XCTAssertEqual(center.pending.count, 53)
        await NotificationLifecycle.reconcileIfActive(
            .active,
            modelContext: context,
            scheduler: scheduler
        )
        XCTAssertEqual(center.pending.count, 60)
    }

    func testPermissionRestoreSchedulesOutstandingBillsOnNextActiveScene() async throws {
        let container = try ModelContainer(
            for: CreditCard.self,
            Bill.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let card = CreditCard(
            bankName: "云鑫银行",
            nickname: "权限恢复卡",
            statementDay: 20,
            dueDay: 8
        )
        context.insert(card)
        context.insert(Bill(
            billingMonth: date(2026, 7, 1, 0),
            amount: 100,
            dueDate: date(2026, 7, 20, 9),
            card: card
        ))
        try context.save()
        let center = StatefulNotificationCenterClient(status: .denied)
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) }
        )

        await NotificationLifecycle.reconcileIfActive(
            .active,
            modelContext: context,
            scheduler: scheduler
        )
        XCTAssertTrue(center.pending.isEmpty)

        center.status = .authorized
        await NotificationLifecycle.reconcileIfActive(
            .active,
            modelContext: context,
            scheduler: scheduler
        )
        XCTAssertEqual(center.pending.count, 25)
    }

    func testCardNameChangeUpdatesReminderBodyThroughCentralReconcile() async throws {
        let container = try ModelContainer(
            for: CreditCard.self,
            Bill.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let card = CreditCard(
            bankName: "云鑫银行",
            nickname: "旧卡名",
            statementDay: 20,
            dueDay: 8
        )
        context.insert(card)
        context.insert(Bill(
            billingMonth: date(2026, 7, 1, 0),
            amount: 100,
            dueDate: date(2026, 7, 20, 9),
            card: card
        ))
        try context.save()
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) }
        )
        let coordinator = NotificationCoordinator(
            modelContext: context,
            scheduler: scheduler
        )

        _ = await coordinator.reconcile()
        XCTAssertEqual(center.pending.count, 25)
        XCTAssertTrue(center.pending.allSatisfy { $0.content.body.contains("旧卡名") })

        card.nickname = "新卡名"
        try context.save()
        _ = await coordinator.reconcile()
        XCTAssertEqual(center.pending.count, 25)
        XCTAssertTrue(center.pending.allSatisfy { $0.content.body.contains("新卡名") })
        XCTAssertFalse(center.pending.contains { $0.content.body.contains("旧卡名") })
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int) -> Date {
        calendar.date(from: DateComponents(
            year: year,
            month: month,
            day: day,
            hour: hour
        ))!
    }
}

@MainActor
private final class FakeNotificationCenterClient: NotificationCenterClient {
    var status: UNAuthorizationStatus = .notDetermined
    var requestedOptions: UNAuthorizationOptions?
    var added: [UNNotificationRequest] = []
    var pending: [UNNotificationRequest]
    var removedPendingIDs: [String] = []
    var removedDeliveredIDs: [String] = []
    var didRemoveAllDelivered = false
    var addError: Error?

    init(pending: [UNNotificationRequest] = []) {
        self.pending = pending
    }

    func authorizationStatus() async -> UNAuthorizationStatus { status }

    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool {
        requestedOptions = options
        return true
    }

    func add(_ request: UNNotificationRequest) async throws {
        if let addError { throw addError }
        added.append(request)
    }

    func pendingRequests() async -> [UNNotificationRequest] { pending }

    func removePending(ids: [String]) {
        removedPendingIDs.append(contentsOf: ids)
        pending.removeAll { ids.contains($0.identifier) }
    }

    func removeDelivered(ids: [String]) {
        removedDeliveredIDs.append(contentsOf: ids)
    }

    func removeAllPending() {
        removedPendingIDs.append(contentsOf: pending.map(\.identifier))
        pending.removeAll()
    }

    func removeAllDelivered() {
        didRemoveAllDelivered = true
    }
}

private enum FakeNotificationError: Error {
    case addFailed
}

@MainActor
private final class DelayedAddNotificationCenterClient: NotificationCenterClient {
    private var firstAddStarted = false
    private var addStartWaiter: CheckedContinuation<Void, Never>?
    private var firstAddWaiter: CheckedContinuation<Void, Never>?
    var pending: [UNNotificationRequest] = []

    func authorizationStatus() async -> UNAuthorizationStatus { .authorized }

    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool { true }

    func add(_ request: UNNotificationRequest) async throws {
        if !firstAddStarted {
            firstAddStarted = true
            addStartWaiter?.resume()
            addStartWaiter = nil
            await withCheckedContinuation { firstAddWaiter = $0 }
        }
        pending.removeAll { $0.identifier == request.identifier }
        pending.append(request)
    }

    func pendingRequests() async -> [UNNotificationRequest] { pending }

    func removePending(ids: [String]) {
        pending.removeAll { ids.contains($0.identifier) }
    }

    func removeDelivered(ids: [String]) {}
    func removeAllPending() { pending.removeAll() }
    func removeAllDelivered() {}

    func waitUntilFirstAddStarts() async {
        guard !firstAddStarted else { return }
        await withCheckedContinuation { addStartWaiter = $0 }
    }

    func resumeFirstAdd() {
        firstAddWaiter?.resume()
        firstAddWaiter = nil
    }
}

@MainActor
private final class StatefulNotificationCenterClient: NotificationCenterClient {
    var status: UNAuthorizationStatus
    private(set) var pending: [UNNotificationRequest] = []

    init(status: UNAuthorizationStatus = .authorized) {
        self.status = status
    }

    func authorizationStatus() async -> UNAuthorizationStatus { status }
    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool {
        status == .authorized
    }

    func add(_ request: UNNotificationRequest) async throws {
        guard status == .authorized else { throw FakeNotificationError.addFailed }
        pending.removeAll { $0.identifier == request.identifier }
        pending.append(request)
    }

    func pendingRequests() async -> [UNNotificationRequest] { pending }
    func removePending(ids: [String]) {
        pending.removeAll { ids.contains($0.identifier) }
    }
    func removeDelivered(ids: [String]) {}
    func removeAllPending() { pending.removeAll() }
    func removeAllDelivered() {}

    func consumeFirst(_ count: Int) {
        pending.removeFirst(min(count, pending.count))
    }
}
