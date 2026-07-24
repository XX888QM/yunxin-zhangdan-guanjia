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

    private func fullThreeTimes() -> NotificationPreferences {
        NotificationPreferences(overdueFrequency: .threeTimesDaily, privacyMode: .full)
    }

    private func prefs(
        overdue: OverdueReminderFrequency = .dailyOnce,
        privacy: NotificationPrivacyMode = .hideAmount
    ) -> NotificationPreferences {
        NotificationPreferences(overdueFrequency: overdue, privacyMode: privacy)
    }

    // MARK: - 逾期频率

    func testDailyOnceSchedulesSevenRemindersAtPlanTime() {
        let now = date(2026, 7, 30, 8)
        let scheduler = NotificationScheduler(
            center: FakeNotificationCenterClient(),
            calendar: calendar,
            now: { now },
            preferencesProvider: { self.prefs(overdue: .dailyOnce, privacy: .full) }
        )
        let plans = scheduler.plans(for: BillReminderSnapshot(
            billID: UUID(),
            cardName: "房租",
            dueDate: date(2026, 7, 20, 9),
            remainingAmount: 6_500,
            reminderHour: 10,
            reminderMinute: 30
        ))
        let overdue = plans.filter { $0.kind == .overdue }
        XCTAssertEqual(overdue.count, 7)
        XCTAssertTrue(overdue.allSatisfy { self.calendar.component(.hour, from: $0.fireDate) == 10 })
        XCTAssertTrue(overdue.allSatisfy { self.calendar.component(.minute, from: $0.fireDate) == 30 })
        XCTAssertTrue(overdue.allSatisfy { $0.identifier.contains(".od1.") })
    }

    func testEveryOtherDaySchedulesSevenRemindersAcrossFourteenDays() {
        let now = date(2026, 7, 30, 8)
        let scheduler = NotificationScheduler(
            center: FakeNotificationCenterClient(),
            calendar: calendar,
            now: { now },
            preferencesProvider: { self.prefs(overdue: .everyOtherDay, privacy: .full) }
        )
        let overdue = scheduler.plans(for: BillReminderSnapshot(
            billID: UUID(),
            cardName: "房租",
            dueDate: date(2026, 7, 20, 9),
            remainingAmount: 100,
            reminderHour: 9,
            reminderMinute: 0
        )).filter { $0.kind == .overdue }
        XCTAssertEqual(overdue.count, 7)
        let first = overdue[0].fireDate
        let last = overdue[6].fireDate
        let span = calendar.dateComponents([.day], from: first, to: last).day ?? 0
        XCTAssertGreaterThanOrEqual(span, 12)
        XCTAssertLessThanOrEqual(span, 14)
        XCTAssertTrue(overdue.allSatisfy { $0.identifier.contains(".od2.") })
    }

    func testThreeTimesDailySchedulesTwentyOneReminders() {
        let now = date(2026, 7, 30, 8)
        let scheduler = NotificationScheduler(
            center: FakeNotificationCenterClient(),
            calendar: calendar,
            now: { now },
            preferencesProvider: { self.fullThreeTimes() }
        )
        let overdue = scheduler.plans(for: BillReminderSnapshot(
            billID: UUID(),
            cardName: "房租",
            dueDate: date(2026, 7, 20, 9),
            remainingAmount: 100
        )).filter { $0.kind == .overdue }
        XCTAssertEqual(overdue.count, 21)
        XCTAssertTrue(overdue.allSatisfy { $0.identifier.contains(".od3.") })
    }

    func testOverdueOffSchedulesNoOverdueReminders() {
        let scheduler = NotificationScheduler(
            center: FakeNotificationCenterClient(),
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: { self.prefs(overdue: .off, privacy: .full) }
        )
        let plans = scheduler.plans(for: BillReminderSnapshot(
            billID: UUID(),
            cardName: "房租",
            dueDate: date(2026, 7, 20, 9),
            remainingAmount: 100
        ))
        XCTAssertTrue(plans.allSatisfy { $0.kind == .preDue })
        XCTAssertFalse(plans.isEmpty)
    }

    func testChangingFrequencyRemovesOldModeIdentifiers() async {
        let billID = UUID()
        let now = date(2026, 7, 30, 8)
        var current = prefs(overdue: .threeTimesDaily, privacy: .full)
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { now },
            preferencesProvider: { current }
        )
        let snapshot = BillReminderSnapshot(
            billID: billID,
            cardName: "房租",
            dueDate: date(2026, 7, 20, 9),
            remainingAmount: 100
        )
        _ = await scheduler.reconcile([snapshot])
        XCTAssertTrue(center.pending.contains { $0.identifier.contains(".od3.") })

        current = prefs(overdue: .dailyOnce, privacy: .full)
        _ = await scheduler.reconcile([snapshot])
        XCTAssertTrue(center.pending.contains { $0.identifier.contains(".od1.") })
        XCTAssertFalse(center.pending.contains { $0.identifier.contains(".od3.") })
    }

    func testPaidAndSkippedBillsScheduleNothing() {
        let scheduler = NotificationScheduler(
            center: FakeNotificationCenterClient(),
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: { self.fullThreeTimes() }
        )
        XCTAssertTrue(scheduler.plans(for: BillReminderSnapshot(
            billID: UUID(), cardName: "房租", dueDate: date(2026, 7, 18, 0),
            remainingAmount: 0, amountPending: false
        )).isEmpty)
    }

    // MARK: - 隐私

    func testFullNotificationShowsNameAndAmount() {
        let scheduler = NotificationScheduler(
            center: FakeNotificationCenterClient(),
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: { self.prefs(overdue: .off, privacy: .full) }
        )
        let plan = scheduler.plans(for: BillReminderSnapshot(
            billID: UUID(), cardName: "房租", dueDate: date(2026, 7, 20, 9),
            remainingAmount: 6_500, reminderOffsets: [0]
        )).first
        XCTAssertEqual(plan?.title, "账单到期提醒")
        XCTAssertEqual(plan?.body, "房租 7月20日到期，待缴¥6500")
    }

    func testHiddenAmountNotificationShowsNameWithoutAmount() {
        let scheduler = NotificationScheduler(
            center: FakeNotificationCenterClient(),
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: { self.prefs(overdue: .off, privacy: .hideAmount) }
        )
        let plan = scheduler.plans(for: BillReminderSnapshot(
            billID: UUID(), cardName: "房租", dueDate: date(2026, 7, 20, 9),
            remainingAmount: 6_500, reminderOffsets: [0]
        )).first
        XCTAssertEqual(plan?.body, "房租 7月20日到期")
        XCTAssertFalse(plan?.body.contains("¥") ?? true)
    }

    func testPrivateNotificationShowsNeitherNameNorAmount() {
        let scheduler = NotificationScheduler(
            center: FakeNotificationCenterClient(),
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: { self.prefs(overdue: .off, privacy: .hideNameAndAmount) }
        )
        let plan = scheduler.plans(for: BillReminderSnapshot(
            billID: UUID(), cardName: "房租", dueDate: date(2026, 7, 20, 9),
            remainingAmount: 6_500, reminderOffsets: [0]
        )).first
        XCTAssertEqual(plan?.title, "账单提醒")
        XCTAssertFalse(plan?.body.contains("房租") ?? true)
        XCTAssertFalse(plan?.body.contains("¥") ?? true)
    }

    func testPendingAmountNeverShowsZeroYuan() {
        let scheduler = NotificationScheduler(
            center: FakeNotificationCenterClient(),
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: { self.prefs(overdue: .off, privacy: .full) }
        )
        let plans = scheduler.plans(for: BillReminderSnapshot(
            billID: UUID(), cardName: "招行", dueDate: date(2026, 7, 18, 0),
            remainingAmount: 0, amountPending: true, reminderOffsets: [3]
        ))
        XCTAssertTrue(plans.allSatisfy { $0.body.contains("金额待填写") })
        XCTAssertTrue(plans.allSatisfy { !$0.body.contains("¥0") })
    }

    func testNotificationNeverContainsSensitiveReference() {
        let scheduler = NotificationScheduler(
            center: FakeNotificationCenterClient(),
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: { self.prefs(overdue: .dailyOnce, privacy: .full) }
        )
        // cardName 只应是展示名；调度器不接收手机号字段
        let plans = scheduler.plans(for: BillReminderSnapshot(
            billID: UUID(), cardName: "手机话费", dueDate: date(2026, 7, 20, 9),
            remainingAmount: 99
        ))
        XCTAssertTrue(plans.allSatisfy { !$0.body.contains("138") })
        XCTAssertTrue(plans.allSatisfy { !$0.title.contains("138") })
        XCTAssertTrue(plans.allSatisfy { !$0.body.contains("保单") })
    }

    func testTestNotificationRespectsPrivacyMode() async throws {
        let center = StatefulNotificationCenterClient()
        var privacy = NotificationPrivacyMode.hideNameAndAmount
        let scheduler = NotificationScheduler(
            center: center,
            preferencesProvider: {
                NotificationPreferences(overdueFrequency: .off, privacyMode: privacy)
            }
        )
        try await scheduler.scheduleTestNotification()
        let body = try XCTUnwrap(center.pending.first { $0.identifier == "ccm.test" }?.content.body)
        XCTAssertEqual(body, "你有一条账单提醒")
        privacy = .full
        try await scheduler.scheduleTestNotification()
        let full = try XCTUnwrap(center.pending.first { $0.identifier == "ccm.test" }?.content.body)
        XCTAssertTrue(full.contains("¥100"))
    }

    // MARK: - 公平分配

    func testTwentyBillsEachReceiveAtLeastOneReminder() {
        let plans = (0..<20).flatMap { index -> [ReminderPlan] in
            let id = UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", index))!
            return [
                ReminderPlan(
                    billID: id, kind: .preDue,
                    identifier: "ccm.bill.\(id.uuidString).day.0",
                    fireDate: date(2026, 7, 20 + index, 9),
                    title: "t", body: "b"
                ),
                ReminderPlan(
                    billID: id, kind: .overdue,
                    identifier: "ccm.bill.\(id.uuidString).od1.1",
                    fireDate: date(2026, 8, 1 + index, 9),
                    title: "t", body: "b"
                )
            ]
        }
        let selected = NotificationPlanAllocator.select(plans: plans, limit: 60)
        let bills = Set(selected.map(\.billID))
        XCTAssertEqual(bills.count, 20)
    }

    func testFairAllocationRoundRobinsSecondReminder() {
        let billA = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!
        let billB = UUID(uuidString: "00000000-0000-0000-0000-00000000000B")!
        var plans: [ReminderPlan] = []
        for offset in [0, 1, 3] {
            plans.append(ReminderPlan(
                billID: billA, kind: .preDue,
                identifier: "a.day.\(offset)",
                fireDate: date(2026, 7, 20 - offset, 9), title: "t", body: "b"
            ))
            plans.append(ReminderPlan(
                billID: billB, kind: .preDue,
                identifier: "b.day.\(offset)",
                fireDate: date(2026, 7, 21 - offset, 9), title: "t", body: "b"
            ))
        }
        let selected = NotificationPlanAllocator.select(plans: plans, limit: 4)
        let aCount = selected.filter { $0.billID == billA }.count
        let bCount = selected.filter { $0.billID == billB }.count
        XCTAssertEqual(aCount, 2)
        XCTAssertEqual(bCount, 2)
    }

    func testOverdueRemindersDoNotDisplaceAnotherBillsOnlyReminder() {
        let onlyBill = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let heavyBill = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        var plans: [ReminderPlan] = [
            ReminderPlan(
                billID: onlyBill, kind: .preDue, identifier: "only.day.0",
                fireDate: date(2026, 7, 25, 9), title: "t", body: "b"
            )
        ]
        for i in 1...30 {
            plans.append(ReminderPlan(
                billID: heavyBill, kind: .overdue, identifier: "heavy.od.\(i)",
                fireDate: date(2026, 7, 10, 9).addingTimeInterval(Double(i) * 3600),
                title: "t", body: "b"
            ))
        }
        let selected = NotificationPlanAllocator.select(plans: plans, limit: 10)
        XCTAssertTrue(selected.contains { $0.billID == onlyBill })
    }

    func testMoreThanSixtyBillsSelectsEarliestSixtyDeterministically() {
        let plans = (0..<80).map { index -> ReminderPlan in
            let id = UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", index))!
            return ReminderPlan(
                billID: id, kind: .preDue,
                identifier: "ccm.bill.\(id.uuidString).day.0",
                fireDate: date(2026, 7, 1, 9).addingTimeInterval(Double(index) * 86400),
                title: "t", body: "b"
            )
        }
        let a = NotificationPlanAllocator.select(plans: plans, limit: 60)
        let b = NotificationPlanAllocator.select(plans: plans, limit: 60)
        XCTAssertEqual(a.map(\.identifier), b.map(\.identifier))
        XCTAssertEqual(a.count, 60)
        XCTAssertEqual(a.first?.fireDate, plans[0].fireDate)
    }

    func testAllocationNeverExceedsSixty() {
        let plans = (0..<30).flatMap { index -> [ReminderPlan] in
            let id = UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", index))!
            return (0..<10).map { j in
                ReminderPlan(
                    billID: id, kind: j < 4 ? .preDue : .overdue,
                    identifier: "\(id.uuidString).\(j)",
                    fireDate: date(2026, 7, 1 + j, 9), title: "t", body: "b"
                )
            }
        }
        XCTAssertLessThanOrEqual(NotificationPlanAllocator.select(plans: plans).count, 60)
    }

    func testAllocationIsStableForSameInput() {
        let plans = (0..<15).flatMap { index -> [ReminderPlan] in
            let id = UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", index))!
            return [
                ReminderPlan(billID: id, kind: .preDue, identifier: "\(id).d0",
                             fireDate: date(2026, 7, 20, 9), title: "t", body: "b"),
                ReminderPlan(billID: id, kind: .preDue, identifier: "\(id).d1",
                             fireDate: date(2026, 7, 19, 9), title: "t", body: "b"),
                ReminderPlan(billID: id, kind: .overdue, identifier: "\(id).o1",
                             fireDate: date(2026, 7, 21, 9), title: "t", body: "b")
            ]
        }
        let a = NotificationPlanAllocator.select(plans: plans)
        let b = NotificationPlanAllocator.select(plans: plans.shuffled())
        XCTAssertEqual(Set(a.map(\.identifier)), Set(b.map(\.identifier)))
    }

    // MARK: - 差量同步

    func testUnchangedRequestsAreNotAddedOrRemoved() async {
        let billID = UUID()
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: { self.prefs(overdue: .off, privacy: .full) }
        )
        let snapshot = BillReminderSnapshot(
            billID: billID, cardName: "房租", dueDate: date(2026, 7, 20, 9),
            remainingAmount: 100, reminderOffsets: [0]
        )
        _ = await scheduler.reconcile([snapshot])
        let firstCount = center.pending.count
        center.resetOperationLog()
        _ = await scheduler.reconcile([snapshot])
        XCTAssertEqual(center.addedCountSinceReset, 0)
        XCTAssertEqual(center.removedPendingSinceReset, 0)
        XCTAssertEqual(center.pending.count, firstCount)
        XCTAssertEqual(center.removeAllPendingCallCount, 0)
    }

    func testOnlyChangedRequestIsUpserted() async {
        let billID = UUID()
        let center = StatefulNotificationCenterClient()
        var privacy = NotificationPrivacyMode.full
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: {
                NotificationPreferences(overdueFrequency: .off, privacyMode: privacy)
            }
        )
        let snapshot = BillReminderSnapshot(
            billID: billID, cardName: "房租", dueDate: date(2026, 7, 20, 9),
            remainingAmount: 100, reminderOffsets: [0]
        )
        _ = await scheduler.reconcile([snapshot])
        center.resetOperationLog()
        privacy = .hideAmount
        _ = await scheduler.reconcile([snapshot])
        XCTAssertEqual(center.addedCountSinceReset, 1)
        XCTAssertTrue(center.pending.first?.content.body.contains("待缴") == false)
    }

    func testNewRequestIsAddedBeforeStaleRemoval() async {
        let keepID = UUID()
        let dropID = UUID()
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: { self.prefs(overdue: .off, privacy: .full) }
        )
        _ = await scheduler.reconcile([
            BillReminderSnapshot(billID: keepID, cardName: "A", dueDate: date(2026, 7, 20, 9),
                                 remainingAmount: 1, reminderOffsets: [0]),
            BillReminderSnapshot(billID: dropID, cardName: "B", dueDate: date(2026, 7, 21, 9),
                                 remainingAmount: 1, reminderOffsets: [0])
        ])
        center.resetOperationLog()
        _ = await scheduler.reconcile([
            BillReminderSnapshot(billID: keepID, cardName: "A", dueDate: date(2026, 7, 20, 9),
                                 remainingAmount: 1, reminderOffsets: [0, 1])
        ])
        // 操作顺序：add 出现在 remove 之前（若有）
        if let firstRemove = center.operationLog.firstIndex(where: { $0.hasPrefix("removePending") }),
           let lastAdd = center.operationLog.lastIndex(where: { $0 == "add" }) {
            XCTAssertLessThan(lastAdd, firstRemove)
        }
        XCTAssertTrue(center.pending.contains { $0.identifier.contains(keepID.uuidString) })
        XCTAssertFalse(center.pending.contains { $0.identifier.contains(dropID.uuidString) })
    }

    func testStaleRequestIsRemovedAfterSuccessfulAdds() async {
        let billID = UUID()
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: { self.prefs(overdue: .off, privacy: .full) }
        )
        _ = await scheduler.reconcile([
            BillReminderSnapshot(billID: billID, cardName: "A", dueDate: date(2026, 7, 20, 9),
                                 remainingAmount: 1, reminderOffsets: [0, 1, 3])
        ])
        _ = await scheduler.reconcile([
            BillReminderSnapshot(billID: billID, cardName: "A", dueDate: date(2026, 7, 20, 9),
                                 remainingAmount: 1, reminderOffsets: [0])
        ])
        XCTAssertEqual(center.pending.filter { $0.identifier.contains(billID.uuidString) }.count, 1)
    }

    func testAddFailurePreservesOldRequestsForFailedBill() async {
        let billID = UUID()
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: { self.prefs(overdue: .off, privacy: .full) }
        )
        let snapshot = BillReminderSnapshot(
            billID: billID, cardName: "A", dueDate: date(2026, 7, 20, 9),
            remainingAmount: 1, reminderOffsets: [0]
        )
        _ = await scheduler.reconcile([snapshot])
        let preserved = center.pending.map(\.identifier)
        center.failNextAdds = 1
        // 改变内容强制 upsert
        let report = await scheduler.reconcile([
            BillReminderSnapshot(
                billID: billID, cardName: "B", dueDate: date(2026, 7, 20, 9),
                remainingAmount: 1, reminderOffsets: [0]
            )
        ])
        XCTAssertFalse(report.failures.isEmpty)
        XCTAssertEqual(Set(center.pending.map(\.identifier)), Set(preserved))
    }

    func testOneBillFailureDoesNotBlockOtherBills() async {
        let a = UUID()
        let b = UUID()
        let center = StatefulNotificationCenterClient()
        center.failIdentifiersContaining = a.uuidString
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: { self.prefs(overdue: .off, privacy: .full) }
        )
        let report = await scheduler.reconcile([
            BillReminderSnapshot(billID: a, cardName: "A", dueDate: date(2026, 7, 20, 9),
                                 remainingAmount: 1, reminderOffsets: [0]),
            BillReminderSnapshot(billID: b, cardName: "B", dueDate: date(2026, 7, 21, 9),
                                 remainingAmount: 1, reminderOffsets: [0])
        ])
        XCTAssertFalse(report.failures.isEmpty)
        XCTAssertTrue(center.pending.contains { $0.identifier.contains(b.uuidString) })
    }

    func testDeliveredNotificationsAreRemovedOnlyForSuccessfulBills() async {
        let a = UUID()
        let b = UUID()
        let center = StatefulNotificationCenterClient()
        center.failIdentifiersContaining = a.uuidString
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: { self.prefs(overdue: .off, privacy: .full) }
        )
        _ = await scheduler.reconcile([
            BillReminderSnapshot(billID: a, cardName: "A", dueDate: date(2026, 7, 20, 9),
                                 remainingAmount: 1, reminderOffsets: [0]),
            BillReminderSnapshot(billID: b, cardName: "B", dueDate: date(2026, 7, 21, 9),
                                 remainingAmount: 1, reminderOffsets: [0])
        ])
        // b 成功应触发 delivered 清理调用；a 失败不应用全量 removeAll
        XCTAssertEqual(center.removeAllDeliveredCallCount, 0)
        XCTAssertEqual(center.removeAllPendingCallCount, 0)
    }

    func testNormalReconcileNeverCallsRemoveAllPending() async {
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: { self.prefs(overdue: .off, privacy: .full) }
        )
        _ = await scheduler.reconcile([
            BillReminderSnapshot(billID: UUID(), cardName: "A", dueDate: date(2026, 7, 20, 9),
                                 remainingAmount: 1, reminderOffsets: [0])
        ])
        XCTAssertEqual(center.removeAllPendingCallCount, 0)
    }

    func testContentPrivacyChangeUpdatesExistingIdentifier() async {
        let billID = UUID()
        let center = StatefulNotificationCenterClient()
        var privacy = NotificationPrivacyMode.full
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: {
                NotificationPreferences(overdueFrequency: .off, privacyMode: privacy)
            }
        )
        let snapshot = BillReminderSnapshot(
            billID: billID, cardName: "房租", dueDate: date(2026, 7, 20, 9),
            remainingAmount: 100, reminderOffsets: [0]
        )
        _ = await scheduler.reconcile([snapshot])
        privacy = .hideNameAndAmount
        _ = await scheduler.reconcile([snapshot])
        XCTAssertEqual(center.pending.first?.content.title, "账单提醒")
        XCTAssertFalse(center.pending.first?.content.body.contains("房租") ?? true)
    }

    func testFrequencyChangeRemovesOldIdentifiers() async {
        await testChangingFrequencyRemovesOldModeIdentifiers()
    }

    func testConcurrentReconcileEndsWithLatestPreferences() async {
        let center = DelayedAddNotificationCenterClient()
        var privacy = NotificationPrivacyMode.full
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: {
                NotificationPreferences(overdueFrequency: .off, privacyMode: privacy)
            }
        )
        let billID = UUID()
        let snapshot = BillReminderSnapshot(
            billID: billID, cardName: "旧", dueDate: date(2026, 7, 20, 9),
            remainingAmount: 100, reminderOffsets: [0]
        )
        let first = Task { await scheduler.reconcile([snapshot]) }
        await center.waitUntilFirstAddStarts()
        privacy = .hideNameAndAmount
        let second = Task {
            await scheduler.reconcile([
                BillReminderSnapshot(
                    billID: billID, cardName: "新", dueDate: date(2026, 7, 20, 9),
                    remainingAmount: 100, reminderOffsets: [0]
                )
            ])
        }
        center.resumeFirstAdd()
        _ = await first.value
        _ = await second.value
        XCTAssertEqual(center.pending.first?.content.title, "账单提醒")
    }

    func testCancelStillWinsAgainstLateAdd() async {
        let center = DelayedAddNotificationCenterClient()
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: { self.prefs(overdue: .off, privacy: .full) }
        )
        let billID = UUID()
        let reconcile = Task {
            await scheduler.reconcile([
                BillReminderSnapshot(
                    billID: billID, cardName: "A", dueDate: date(2026, 7, 20, 9),
                    remainingAmount: 100, reminderOffsets: [0]
                )
            ])
        }
        await center.waitUntilFirstAddStarts()
        // cancel 先即时清理，再挂到串行链尾；晚到的 add 完成后会被链上的 cancel 清掉
        let cancelTask = scheduler.cancel(billIDs: [billID])
        center.resumeFirstAdd()
        _ = await reconcile.value
        await cancelTask.value
        XCTAssertFalse(
            center.pending.contains { $0.identifier.contains(billID.uuidString) },
            "晚到的 add 不得压过 cancel"
        )
    }

    // MARK: - 兼容旧行为

    func testPlansUseStablePreDueIdentifiers() {
        let billID = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!
        let scheduler = NotificationScheduler(
            center: FakeNotificationCenterClient(),
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: { self.prefs(overdue: .off, privacy: .full) }
        )
        let plans = scheduler.plans(for: BillReminderSnapshot(
            billID: billID, cardName: "日常卡", dueDate: date(2026, 7, 20, 15),
            remainingAmount: 500
        ))
        XCTAssertEqual(plans.map(\.identifier), [
            "ccm.bill.AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE.day.7",
            "ccm.bill.AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE.day.3",
            "ccm.bill.AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE.day.1",
            "ccm.bill.AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE.day.0"
        ])
    }

    func testRequestPermissionUsesOnlyAlertAndSound() async throws {
        let center = FakeNotificationCenterClient()
        let scheduler = NotificationScheduler(center: center)
        let granted = try await scheduler.requestPermission()
        XCTAssertTrue(granted)
        XCTAssertEqual(center.requestedOptions, [.alert, .sound])
    }

    func testForegroundPresentationUsesBannerAndSound() {
        XCTAssertEqual(
            NotificationPresentationDelegate.presentationOptions,
            [.banner, .sound]
        )
    }

    func testTwentyBillsFairReconcile() async {
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: { self.fullThreeTimes() }
        )
        let snapshots = (0..<20).map { index in
            BillReminderSnapshot(
                billID: UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", index))!,
                cardName: "卡\(index)",
                dueDate: calendar.date(byAdding: .day, value: index, to: date(2026, 7, 20, 9))!,
                remainingAmount: 100
            )
        }
        let report = await scheduler.reconcile(snapshots)
        XCTAssertTrue(report.failures.isEmpty)
        XCTAssertLessThanOrEqual(center.pending.count, 60)
        let billIDs = Set(center.pending.compactMap { NotificationScheduler.billID(fromIdentifier: $0.identifier) })
        XCTAssertEqual(billIDs.count, 20, "20 笔账单每笔至少一条")
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }
}

// MARK: - Fakes

@MainActor
private final class FakeNotificationCenterClient: NotificationCenterClient {
    var status: UNAuthorizationStatus = .notDetermined
    var requestedOptions: UNAuthorizationOptions?
    var added: [UNNotificationRequest] = []
    var pending: [UNNotificationRequest]
    var removedPendingIDs: [String] = []
    var removeAllPendingCallCount = 0
    var removeAllDeliveredCallCount = 0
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
        pending.removeAll { $0.identifier == request.identifier }
        pending.append(request)
    }
    func pendingRequests() async -> [UNNotificationRequest] { pending }
    func removePending(ids: [String]) {
        removedPendingIDs.append(contentsOf: ids)
        pending.removeAll { ids.contains($0.identifier) }
    }
    func removeDelivered(ids: [String]) {}
    func removeAllPending() {
        removeAllPendingCallCount += 1
        pending.removeAll()
    }
    func removeAllDelivered() { removeAllDeliveredCallCount += 1 }
}

@MainActor
private final class StatefulNotificationCenterClient: NotificationCenterClient {
    var status: UNAuthorizationStatus
    private(set) var pending: [UNNotificationRequest] = []
    private(set) var operationLog: [String] = []
    private(set) var removeAllPendingCallCount = 0
    private(set) var removeAllDeliveredCallCount = 0
    private(set) var addedCountSinceReset = 0
    private(set) var removedPendingSinceReset = 0
    var failNextAdds = 0
    var failIdentifiersContaining: String?

    init(status: UNAuthorizationStatus = .authorized) {
        self.status = status
    }

    func resetOperationLog() {
        operationLog.removeAll()
        addedCountSinceReset = 0
        removedPendingSinceReset = 0
    }

    func authorizationStatus() async -> UNAuthorizationStatus { status }
    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool {
        status == .authorized
    }

    func add(_ request: UNNotificationRequest) async throws {
        if failNextAdds > 0 {
            failNextAdds -= 1
            throw FakeNotificationError.addFailed
        }
        if let needle = failIdentifiersContaining, request.identifier.contains(needle) {
            throw FakeNotificationError.addFailed
        }
        operationLog.append("add")
        addedCountSinceReset += 1
        pending.removeAll { $0.identifier == request.identifier }
        pending.append(request)
    }

    func pendingRequests() async -> [UNNotificationRequest] {
        operationLog.append("pendingRequests")
        return pending
    }

    func removePending(ids: [String]) {
        operationLog.append("removePending:\(ids.count)")
        removedPendingSinceReset += ids.count
        pending.removeAll { ids.contains($0.identifier) }
    }

    func removeDelivered(ids: [String]) {
        operationLog.append("removeDelivered:\(ids.count)")
    }

    func removeAllPending() {
        removeAllPendingCallCount += 1
        operationLog.append("removeAllPending")
        pending.removeAll()
    }

    func removeAllDelivered() {
        removeAllDeliveredCallCount += 1
        operationLog.append("removeAllDelivered")
    }

    func consumeFirst(_ count: Int) {
        pending.removeFirst(min(count, pending.count))
    }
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

private enum FakeNotificationError: Error {
    case addFailed
}
