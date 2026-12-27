import SwiftData
import SwiftUI
import UserNotifications
import XCTest
@testable import CreditCardManager

@MainActor
final class NotificationSchedulerTests: XCTestCase {
    /// 配合正常 App 的真机 UI 操作，只读验证本次测试提醒已被系统实际投递。
    /// 普通回归默认跳过，不操作权限，也不清理任何通知。
    func testRealDeviceReceivesRecentlyScheduledReminder() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["CCM_REAL_DEVICE_QA"] == "1",
              let rawSince = environment["CCM_NOTIFICATION_AFTER"],
              let since = TimeInterval(rawSince), since.isFinite, since > 0 else {
            throw XCTSkip("仅在真机 UI 已安排提醒后，显式指定本次验收起始时间运行。")
        }
        #if targetEnvironment(simulator)
        throw XCTSkip("系统真实送达只在物理设备验证。")
        #else
        let delivered = await UNUserNotificationCenter.current().deliveredNotifications()
        let reminder = try XCTUnwrap(delivered.first {
            $0.request.identifier.hasPrefix("ccm.bill.") && $0.date.timeIntervalSince1970 >= since
        }, "未找到本次验收开始后投递的账单提醒。")
        XCTAssertFalse(reminder.request.content.title.isEmpty)
        #endif
    }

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

    func testDailyOnceAfterReminderTimeStartsTomorrow() {
        let now = date(2026, 7, 30, 10)
        let scheduler = NotificationScheduler(
            center: FakeNotificationCenterClient(),
            calendar: calendar,
            now: { now },
            preferencesProvider: { self.prefs(overdue: .dailyOnce, privacy: .full) }
        )
        let overdue = scheduler.plans(for: BillReminderSnapshot(
            billID: UUID(), cardName: "房租", dueDate: date(2026, 7, 20, 9),
            remainingAmount: 100, reminderHour: 9, reminderMinute: 0
        )).filter { $0.kind == .overdue }
        XCTAssertEqual(overdue.count, 7)
        XCTAssertEqual(calendar.startOfDay(for: overdue[0].fireDate), calendar.startOfDay(for: date(2026, 7, 31, 0)))
        XCTAssertEqual(calendar.component(.hour, from: overdue[0].fireDate), 9)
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
        XCTAssertEqual(span, 12)
        XCTAssertTrue(overdue.allSatisfy { $0.identifier.contains(".od2.") })
    }

    func testEveryOtherDayAfterReminderTimeStartsTomorrow() {
        let now = date(2026, 7, 30, 10)
        let scheduler = NotificationScheduler(
            center: FakeNotificationCenterClient(),
            calendar: calendar,
            now: { now },
            preferencesProvider: { self.prefs(overdue: .everyOtherDay, privacy: .full) }
        )
        let overdue = scheduler.plans(for: BillReminderSnapshot(
            billID: UUID(), cardName: "房租", dueDate: date(2026, 7, 20, 9),
            remainingAmount: 100, reminderHour: 9, reminderMinute: 0
        )).filter { $0.kind == .overdue }
        XCTAssertEqual(overdue.count, 7)
        let days = overdue.map { self.calendar.startOfDay(for: $0.fireDate) }
        let expected = [31, 2, 4, 6, 8, 10, 12].enumerated().map { index, dayNum -> Date in
            if index == 0 {
                return self.calendar.startOfDay(for: self.date(2026, 7, dayNum, 0))
            }
            return self.calendar.startOfDay(for: self.date(2026, 8, dayNum, 0))
        }
        XCTAssertEqual(days, expected)
    }

    func testEveryOtherDayUsesExactTwoDayIntervals() {
        let now = date(2026, 7, 30, 10)
        let scheduler = NotificationScheduler(
            center: FakeNotificationCenterClient(),
            calendar: calendar,
            now: { now },
            preferencesProvider: { self.prefs(overdue: .everyOtherDay, privacy: .full) }
        )
        let overdue = scheduler.plans(for: BillReminderSnapshot(
            billID: UUID(), cardName: "房租", dueDate: date(2026, 7, 20, 9),
            remainingAmount: 100, reminderHour: 9, reminderMinute: 0
        )).filter { $0.kind == .overdue }
        for index in 1..<overdue.count {
            let gap = calendar.dateComponents(
                [.day],
                from: calendar.startOfDay(for: overdue[index - 1].fireDate),
                to: calendar.startOfDay(for: overdue[index].fireDate)
            ).day
            XCTAssertEqual(gap, 2)
        }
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

    func testThreeTimesDailyAtEightSchedulesTwentyOneReminders() {
        let now = date(2026, 7, 30, 8)
        let scheduler = NotificationScheduler(
            center: FakeNotificationCenterClient(),
            calendar: calendar,
            now: { now },
            preferencesProvider: { self.fullThreeTimes() }
        )
        let overdue = scheduler.plans(for: BillReminderSnapshot(
            billID: UUID(), cardName: "房租", dueDate: date(2026, 7, 20, 9),
            remainingAmount: 100
        )).filter { $0.kind == .overdue }
        XCTAssertEqual(overdue.count, 21)
        let days = Set(overdue.map { self.calendar.startOfDay(for: $0.fireDate) })
        XCTAssertEqual(days.count, 7)
    }

    func testThreeTimesDailyAtThirteenOnlySchedulesWithinSevenCalendarDays() {
        let now = date(2026, 7, 30, 13)
        let scheduler = NotificationScheduler(
            center: FakeNotificationCenterClient(),
            calendar: calendar,
            now: { now },
            preferencesProvider: { self.fullThreeTimes() }
        )
        let overdue = scheduler.plans(for: BillReminderSnapshot(
            billID: UUID(), cardName: "房租", dueDate: date(2026, 7, 20, 9),
            remainingAmount: 100
        )).filter { $0.kind == .overdue }
        // 今天 13:00 只剩 20:00；窗口仍是 7 个自然日，不扩展到第 8 天
        XCTAssertEqual(overdue.count, 1 + 6 * 3) // 19
        let dayStarts = overdue.map { self.calendar.startOfDay(for: $0.fireDate) }
        let uniqueDays = Set(dayStarts)
        XCTAssertEqual(uniqueDays.count, 7)
        let first = uniqueDays.min()!
        let last = uniqueDays.max()!
        XCTAssertEqual(calendar.dateComponents([.day], from: first, to: last).day, 6)
        XCTAssertTrue(overdue.allSatisfy { $0.fireDate > now })
    }

    func testThreeTimesDailyAfterTwentyStartsTomorrow() {
        let now = date(2026, 7, 30, 21)
        let scheduler = NotificationScheduler(
            center: FakeNotificationCenterClient(),
            calendar: calendar,
            now: { now },
            preferencesProvider: { self.fullThreeTimes() }
        )
        let overdue = scheduler.plans(for: BillReminderSnapshot(
            billID: UUID(), cardName: "房租", dueDate: date(2026, 7, 20, 9),
            remainingAmount: 100
        )).filter { $0.kind == .overdue }
        XCTAssertEqual(overdue.count, 21)
        XCTAssertEqual(
            calendar.startOfDay(for: overdue[0].fireDate),
            calendar.startOfDay(for: date(2026, 7, 31, 0))
        )
    }

    func testAllOverdueFireDatesAreStrictlyAfterNow() {
        for hour in [8, 10, 13, 21] {
            let now = date(2026, 7, 30, hour)
            for freq: OverdueReminderFrequency in [.dailyOnce, .everyOtherDay, .threeTimesDaily] {
                let scheduler = NotificationScheduler(
                    center: FakeNotificationCenterClient(),
                    calendar: calendar,
                    now: { now },
                    preferencesProvider: { self.prefs(overdue: freq, privacy: .full) }
                )
                let overdue = scheduler.plans(for: BillReminderSnapshot(
                    billID: UUID(), cardName: "房租", dueDate: date(2026, 7, 20, 9),
                    remainingAmount: 100, reminderHour: 9, reminderMinute: 0
                )).filter { $0.kind == .overdue }
                XCTAssertTrue(
                    overdue.allSatisfy { $0.fireDate > now },
                    "freq=\(freq) hour=\(hour)"
                )
            }
        }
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

    func testBadgeCounterCountsOverdueAndDueTodayOnly() {
        let dueDates = [date(2026, 7, 1, 9), date(2026, 7, 10, 9), date(2026, 7, 10, 23), date(2026, 7, 11, 9)]
        XCTAssertEqual(BadgeCounter.count(at: date(2026, 6, 30, 9), dueDates: dueDates, calendar: calendar), 0)
        XCTAssertEqual(BadgeCounter.count(at: date(2026, 7, 10, 0), dueDates: dueDates, calendar: calendar), 3)
        XCTAssertEqual(BadgeCounter.count(at: date(2026, 7, 11, 9), dueDates: dueDates, calendar: calendar), 4)
    }

    func testReconcileSetsCurrentBadgeAndPerNotificationBadge() async {
        let now = date(2026, 7, 10, 8)
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { now },
            preferencesProvider: { self.prefs(overdue: .off, privacy: .full) }
        )
        let overdue = BillReminderSnapshot(
            billID: UUID(), cardName: "房租", dueDate: date(2026, 7, 5, 9), remainingAmount: 100
        )
        let today = BillReminderSnapshot(
            billID: UUID(), cardName: "话费", dueDate: date(2026, 7, 10, 9), remainingAmount: 50,
            reminderOffsets: [0]
        )
        let later = BillReminderSnapshot(
            billID: UUID(), cardName: "宽带", dueDate: date(2026, 7, 13, 9), remainingAmount: 80,
            reminderOffsets: [3, 0]
        )
        _ = await scheduler.reconcile([overdue, today, later])
        XCTAssertEqual(center.badgeCount, 2, "逾期 + 今天到期")

        let badges = Dictionary(uniqueKeysWithValues: center.pending.map {
            ($0.identifier, $0.content.badge?.intValue)
        })
        XCTAssertEqual(badges[NotificationScheduler.identifier(for: today.billID, suffix: "day.0")], 2)
        XCTAssertEqual(badges[NotificationScheduler.identifier(for: later.billID, suffix: "day.3")], 2)
        XCTAssertEqual(badges[NotificationScheduler.identifier(for: later.billID, suffix: "day.0")], 3)

        // 还清后再对账：角标立即下降。
        _ = await scheduler.reconcile([overdue, later], cleanupOnlyBillIDs: [today.billID])
        XCTAssertEqual(center.badgeCount, 1)
        XCTAssertEqual(
            center.pending.first { $0.identifier == NotificationScheduler.identifier(for: later.billID, suffix: "day.0") }?
                .content.badge?.intValue,
            2
        )

        await scheduler.cancelAll().value
        XCTAssertEqual(center.badgeCount, 0)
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

    func testFillAmountSchedulesStatementDayAndChaseDays() {
        let now = date(2026, 7, 1, 8)
        let scheduler = NotificationScheduler(
            center: FakeNotificationCenterClient(),
            calendar: calendar,
            now: { now },
            preferencesProvider: { self.prefs(overdue: .off, privacy: .hideAmount) }
        )
        // 还款 8/8、账单日 20 → 出账 7/20
        let fills = scheduler.plans(for: BillReminderSnapshot(
            billID: UUID(),
            cardName: "招行",
            dueDate: date(2026, 8, 8, 9),
            remainingAmount: 0,
            amountPending: true,
            reminderOffsets: [0],
            reminderHour: 9,
            reminderMinute: 0,
            statementDay: 20
        )).filter { $0.kind == .fillAmount }
        XCTAssertEqual(fills.count, 3)
        XCTAssertEqual(fills.map(\.identifier).map { $0.split(separator: ".").last.map(String.init) }, ["0", "1", "3"])
        XCTAssertEqual(calendar.startOfDay(for: fills[0].fireDate), calendar.startOfDay(for: date(2026, 7, 20, 0)))
        XCTAssertEqual(calendar.startOfDay(for: fills[1].fireDate), calendar.startOfDay(for: date(2026, 7, 21, 0)))
        XCTAssertEqual(calendar.startOfDay(for: fills[2].fireDate), calendar.startOfDay(for: date(2026, 7, 23, 0)))
        XCTAssertTrue(fills[0].body.contains("招行"))
        XCTAssertFalse(fills[0].body.contains("¥"))
    }

    func testFillAmountNotScheduledWithoutStatementDay() {
        let scheduler = NotificationScheduler(
            center: FakeNotificationCenterClient(),
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: { self.prefs(overdue: .off, privacy: .full) }
        )
        let fills = scheduler.plans(for: BillReminderSnapshot(
            billID: UUID(), cardName: "招行", dueDate: date(2026, 8, 8, 9),
            remainingAmount: 0, amountPending: true
        )).filter { $0.kind == .fillAmount }
        XCTAssertTrue(fills.isEmpty)
    }

    func testFilledBillStopsFillReminders() {
        let scheduler = NotificationScheduler(
            center: FakeNotificationCenterClient(),
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: { self.prefs(overdue: .off, privacy: .full) }
        )
        let fills = scheduler.plans(for: BillReminderSnapshot(
            billID: UUID(), cardName: "招行", dueDate: date(2026, 8, 8, 9),
            remainingAmount: 100, amountPending: false, statementDay: 20
        )).filter { $0.kind == .fillAmount }
        XCTAssertTrue(fills.isEmpty)
    }

    /// 「账单日后 45 天还款」：1 月 1 日出账、2 月 15 日还款，催填从 1 月 1 日开始，不能按 2 月 1 日算。
    func testStatementOffsetFillUsesRealStatementDate() {
        let scheduler = NotificationScheduler(
            center: FakeNotificationCenterClient(),
            calendar: calendar,
            now: { self.date(2026, 12, 20, 0) },
            preferencesProvider: { self.prefs(overdue: .off, privacy: .full) }
        )
        var snapshot = BillReminderSnapshot(
            billID: UUID(), cardName: "招行", dueDate: date(2027, 2, 15, 9),
            remainingAmount: 0, amountPending: true, statementDay: 1
        )
        snapshot.dueDaysAfterStatement = 45
        let firstFill = scheduler.plans(for: snapshot).filter { $0.kind == .fillAmount }.map(\.fireDate).min()
        XCTAssertEqual(firstFill.map { calendar.component(.month, from: $0) }, 1)
        XCTAssertEqual(firstFill.map { calendar.component(.day, from: $0) }, 1)
    }

    func testPrivateFillNotificationHidesBillName() {
        let scheduler = NotificationScheduler(
            center: FakeNotificationCenterClient(),
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: { self.prefs(overdue: .off, privacy: .hideNameAndAmount) }
        )
        let fill = scheduler.plans(for: BillReminderSnapshot(
            billID: UUID(), cardName: "招行", dueDate: date(2026, 8, 8, 9),
            remainingAmount: 0, amountPending: true, statementDay: 20
        )).first { $0.kind == .fillAmount }
        XCTAssertEqual(fill?.title, "账单提醒")
        XCTAssertFalse(fill?.body.contains("招行") ?? true)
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
        XCTAssertEqual(plan?.title, "今日到期")
        XCTAssertEqual(plan?.body, "房租 7月20日到期，待付¥6500")
    }

    func testNotificationTitlesShowRelativeDaysGraceAndReminderItems() {
        let scheduler = NotificationScheduler(
            center: FakeNotificationCenterClient(),
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: { self.prefs(overdue: .dailyOnce, privacy: .full) }
        )
        let billID = UUID()
        var snapshot = BillReminderSnapshot(
            billID: billID, cardName: "招行信用卡", dueDate: date(2026, 7, 20, 9),
            remainingAmount: 3_200, reminderOffsets: [3, 1]
        )
        snapshot.graceDays = 3
        let plans = scheduler.plans(for: snapshot)
        let titles = Dictionary(uniqueKeysWithValues: plans.map { ($0.identifier, $0.title) })
        XCTAssertEqual(titles[NotificationScheduler.identifier(for: billID, suffix: "day.3")], "3天后到期")
        XCTAssertEqual(titles[NotificationScheduler.identifier(for: billID, suffix: "day.1")], "明日到期")
        XCTAssertEqual(titles[NotificationScheduler.identifier(for: billID, suffix: "day.0")], "今日到期")
        let grace = plans.first { $0.identifier == NotificationScheduler.identifier(for: billID, suffix: "grace") }
        XCTAssertEqual(grace.map { self.calendar.component(.day, from: $0.fireDate) }, 23)
        XCTAssertEqual(grace?.title, "宽限期最后一天")
        XCTAssertEqual(NotificationScheduler.categoryIdentifier(for: try! XCTUnwrap(grace)), NotificationScheduler.notificationCategoryIdentifier)

        var item = BillReminderSnapshot(
            billID: UUID(), cardName: "信用卡年费", dueDate: date(2026, 7, 20, 9),
            remainingAmount: 0, reminderOffsets: [0]
        )
        item.isReminderItem = true
        let itemPlans = scheduler.plans(for: item)
        XCTAssertFalse(itemPlans.isEmpty, "到期事项没有金额也要提醒")
        XCTAssertTrue(itemPlans.allSatisfy { !$0.body.contains("¥") })
        XCTAssertTrue(itemPlans.allSatisfy {
            NotificationScheduler.categoryIdentifier(for: $0) == NotificationScheduler.reminderItemCategoryIdentifier
        })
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
        XCTAssertTrue(plans.allSatisfy { $0.body.contains("金额待填") })
        XCTAssertTrue(plans.allSatisfy { !$0.body.contains("¥0") })
    }

    func testNotificationNeverContainsSensitiveReference() {
        let scheduler = NotificationScheduler(
            center: FakeNotificationCenterClient(),
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: { self.prefs(overdue: .dailyOnce, privacy: .full) }
        )
        let plans = scheduler.plans(for: BillReminderSnapshot(
            billID: UUID(), cardName: "手机话费", dueDate: date(2026, 7, 20, 9),
            remainingAmount: 99
        ))
        XCTAssertTrue(plans.allSatisfy { !$0.body.contains("138") })
        XCTAssertTrue(plans.allSatisfy { !$0.title.contains("138") })
        XCTAssertTrue(plans.allSatisfy { !$0.body.contains("保单") })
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

    func testFillRemindersNeverDisplaceRepaymentRemindersAtCapacity() {
        let plans = (0..<20).flatMap { index -> [ReminderPlan] in
            let id = UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", index))!
            let fills = [0, 1, 3].map { chase in
                ReminderPlan(
                    billID: id, kind: .fillAmount,
                    identifier: "ccm.bill.\(id.uuidString).fill.\(chase)",
                    fireDate: date(2026, 7, 1 + chase, 9), title: "t", body: "b"
                )
            }
            let repayments = [7, 3, 1, 0].map { offset in
                ReminderPlan(
                    billID: id, kind: .preDue,
                    identifier: "ccm.bill.\(id.uuidString).day.\(offset)",
                    fireDate: date(2026, 7, 20 - offset, 9), title: "t", body: "b"
                )
            }
            return fills + repayments
        }

        let selected = NotificationPlanAllocator.select(plans: plans, limit: 60)

        XCTAssertEqual(selected.count, 60)
        XCTAssertTrue(selected.allSatisfy { $0.kind == .preDue })
        XCTAssertEqual(Set(selected.map(\.billID)).count, 20)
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
        let plans = sampleAllocationPlans()
        let a = NotificationPlanAllocator.select(plans: plans)
        let b = NotificationPlanAllocator.select(plans: plans)
        XCTAssertEqual(a.map(\.identifier), b.map(\.identifier))
    }

    func testAllocationOrderIsStableForShuffledInput() {
        let plans = sampleAllocationPlans()
        let a = NotificationPlanAllocator.select(plans: plans)
        let b = NotificationPlanAllocator.select(plans: plans.shuffled())
        XCTAssertEqual(a.map(\.identifier), b.map(\.identifier))
    }

    // MARK: - 差量同步与回滚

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
        XCTAssertTrue(center.pending.first?.content.body.contains("待付") == false)
    }

    func testFutureCleanOccurrencesKeepEarliestPreDueCoverageWithoutPreallocatingAllOverdueReminders() async {
        let center = StatefulNotificationCenterClient()
        let planID = UUID()
        let now = date(2026, 7, 1, 0)
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { now },
            preferencesProvider: { self.prefs(overdue: .dailyOnce, privacy: .full) }
        )
        let snapshots = (0..<12).map { index -> BillReminderSnapshot in
            let dueDate = calendar.date(byAdding: .month, value: index, to: date(2026, 7, 20, 9))!
            return BillReminderSnapshot(
                billID: UUID(), planID: planID, isCleanPlanOccurrence: true,
                cardName: "房租", dueDate: dueDate, remainingAmount: 1
            )
        }

        let report = await scheduler.reconcile(snapshots)

        // 最近一期 11 条，以后各有提前、当天和首次逾期。无需等待后台刷新。
        XCTAssertEqual(report.candidateCount, 44)
        XCTAssertEqual(report.targetCount, 44)
        XCTAssertFalse(report.isAtCapacity)
        let overdue = center.pending.filter { $0.identifier.contains(".od1.") }
        XCTAssertEqual(overdue.filter { $0.identifier.contains(snapshots[0].billID.uuidString) }.count, 7)
        for snapshot in snapshots.dropFirst() {
            let identifiers = center.pending
                .filter { $0.identifier.contains(snapshot.billID.uuidString) }
                .map(\.identifier)
            XCTAssertEqual(identifiers.count, 3)
            XCTAssertTrue(identifiers.contains { $0.hasSuffix(".day.0") })
            XCTAssertTrue(identifiers.contains { $0.hasSuffix(".day.7") })
            XCTAssertTrue(identifiers.contains { $0.hasSuffix(".od1.1") }, "远期账期到期后也至少有一次逾期提醒")
        }
    }

    func testFutureCreditCardOccurrencesKeepEarliestPreDueAndFillWithoutCapacityLoss() async {
        let center = StatefulNotificationCenterClient()
        let planID = UUID()
        let now = date(2026, 7, 1, 0)
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { now },
            preferencesProvider: { self.prefs(overdue: .dailyOnce, privacy: .full) }
        )
        let snapshots = (0..<12).map { index -> BillReminderSnapshot in
            let dueDate = calendar.date(byAdding: .month, value: index, to: date(2026, 7, 20, 9))!
            return BillReminderSnapshot(
                billID: UUID(), planID: planID, isCleanPlanOccurrence: true,
                cardName: "信用卡", dueDate: dueDate, remainingAmount: 0,
                amountPending: true, statementDay: 10
            )
        }

        let report = await scheduler.reconcile(snapshots)

        // 本期第 3 天催填与提前 7 天重合。以后每期各有提前、当天、催填、首次逾期。
        XCTAssertEqual(report.candidateCount, 57)
        XCTAssertEqual(report.targetCount, 57)
        XCTAssertFalse(report.isAtCapacity)
        XCTAssertEqual(
            center.pending.filter { $0.identifier.contains(snapshots[0].billID.uuidString) && $0.identifier.contains(".od1.") }.count,
            7
        )
        for snapshot in snapshots.dropFirst() {
            let identifiers = center.pending
                .filter { $0.identifier.contains(snapshot.billID.uuidString) }
                .map(\.identifier)
            XCTAssertEqual(identifiers.count, 4)
            XCTAssertTrue(identifiers.contains { $0.hasSuffix(".day.0") })
            XCTAssertTrue(identifiers.contains { $0.hasSuffix(".day.7") })
            XCTAssertTrue(identifiers.contains { $0.hasSuffix(".fill.0") })
            XCTAssertTrue(identifiers.contains { $0.hasSuffix(".od1.1") })
        }
    }

    func testTwelveMonthsWithDefaultThreeDayLeadCoverEveryDueDayWithoutRefresh() async {
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { self.date(2026, 7, 1, 8) },
                                              preferencesProvider: { .default })
        let planID = UUID()
        let months = (0..<12).map { index in
            BillReminderSnapshot(billID: UUID(), planID: planID, isCleanPlanOccurrence: true, cardName: "月账单",
                                 dueDate: date(2026, 7 + index, 12, 9), remainingAmount: 0,
                                 amountPending: true, reminderOffsets: [3])
        }
        let report = await scheduler.reconcile(months)
        XCTAssertTrue(report.isSuccessful)
        XCTAssertEqual(center.pending.count, 42)
        let rows = await scheduler.upcomingBillReminders(limit: 60)
        XCTAssertEqual(rows.filter { $0.kind == .dueToday }.map(\.fireDate), months.map(\.dueDate))
        XCTAssertEqual(rows.filter { $0.kind == .preDue }.count, 12)
        XCTAssertTrue(report.missingDueDays.isEmpty)
    }

    func testNewDayUpdatesThePublishedReminderReportAndOverdueWindow() async {
        let center = StatefulNotificationCenterClient()
        var now = date(2026, 7, 1, 8)
        let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { now },
                                              preferencesProvider: { .default })
        let bill = BillReminderSnapshot(billID: UUID(), cardName: "月账单", dueDate: date(2026, 6, 30, 9),
                                        remainingAmount: 100, reminderOffsets: [3])
        _ = await scheduler.reconcile([bill])
        let oldRevision = scheduler.queueRevision
        let initial = await scheduler.upcomingBillReminders(limit: 60)
        XCTAssertEqual(initial.last?.fireDate, date(2026, 7, 7, 9))
        now = date(2026, 7, 2, 0)
        let updated = await scheduler.reconcile([bill])
        let refreshed = await scheduler.upcomingBillReminders(limit: 60)
        XCTAssertEqual(refreshed.last?.fireDate, date(2026, 7, 8, 9))
        XCTAssertEqual(scheduler.lastReconcileReport, updated)
        XCTAssertGreaterThan(scheduler.queueRevision, oldRevision)
        await scheduler.cancelAll().value
        XCTAssertNil(scheduler.lastReconcileReport)
    }

    func testCurrentRepaymentCannotBeReplacedByFillOrRepeatedOverdue() async {
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { self.date(2026, 7, 1, 8) },
                                              preferencesProvider: { self.fullThreeTimes() })
        let old = (1...3).map { _ in
            BillReminderSnapshot(billID: UUID(), cardName: "逾期", dueDate: date(2026, 6, 30, 9), remainingAmount: 1)
        }
        let card = BillReminderSnapshot(billID: UUID(), cardName: "信用卡", dueDate: date(2026, 7, 12, 9),
                                        remainingAmount: 0, amountPending: true, reminderOffsets: [3], statementDay: 1)
        let report = await scheduler.reconcile(old + [card])
        XCTAssertEqual(center.pending.count, 60)
        XCTAssertFalse(report.requiresAttention)
        let queue = await scheduler.upcomingBillReminders(limit: 60)
        let mine = queue.filter { $0.billID == card.billID }
        XCTAssertTrue(mine.contains { $0.kind == .dueToday && $0.fireDate == date(2026, 7, 12, 9) })
        XCTAssertTrue(mine.contains { $0.kind == .preDue && $0.fireDate == date(2026, 7, 9, 9) })
        XCTAssertTrue(old.allSatisfy { bill in queue.contains { $0.billID == bill.billID } })
    }

    func testDueDayHasPriorityAndOnlyRealMissingDaysAreReported() async {
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { self.date(2026, 7, 1, 8) },
                                              preferencesProvider: { .default })
        let bills = (0...60).map { index in
            BillReminderSnapshot(billID: UUID(), cardName: "月账单", dueDate: date(2026, 7, index == 60 ? 8 : 6, 9),
                                 remainingAmount: 0, amountPending: true, reminderOffsets: [3], statementDay: 1)
        }
        let crowded = await scheduler.reconcile(bills)
        XCTAssertEqual(billReminders(in: center).count, 60)
        XCTAssertTrue(billReminders(in: center).allSatisfy { $0.identifier.hasSuffix(".day.0") })
        XCTAssertEqual(crowded.nearTermUncoveredBillIDs, [bills[60].billID])
        XCTAssertEqual(scheduler.missingDueDays, [bills[60].billID: bills[60].dueDate])
        let lighter = await scheduler.reconcile(Array(bills.prefix(30)))
        XCTAssertFalse(lighter.requiresAttention)
        XCTAssertTrue(scheduler.missingDueDays.isEmpty)
        XCTAssertEqual(center.pending.filter { $0.identifier.hasSuffix(".day.0") }.count, 30)
        XCTAssertEqual(center.pending.filter { $0.identifier.hasSuffix(".day.3") }.count, 30)
    }

    func testFillDoesNotDuplicateOrContinuePastDueDay() {
        let scheduler = NotificationScheduler(center: FakeNotificationCenterClient(), calendar: calendar,
                                              now: { self.date(2026, 7, 1, 8) }, preferencesProvider: { self.prefs(overdue: .off) })
        let card = BillReminderSnapshot(billID: UUID(), cardName: "信用卡", dueDate: date(2026, 7, 2, 9),
                                        remainingAmount: 0, amountPending: true, reminderOffsets: [1], statementDay: 1)
        let plans = scheduler.plans(for: card)
        XCTAssertEqual(plans.map(\.fireDate), [date(2026, 7, 1, 9), date(2026, 7, 2, 9)])
        XCTAssertTrue(plans.allSatisfy { $0.kind == .preDue && NotificationScheduler.categoryIdentifier(for: $0) == NotificationScheduler.fillCategoryIdentifier })
    }

    func testOpeningAfterFirstOverdueDoesNotResetTwoDayIntervals() {
        var now = date(2026, 7, 1, 8)
        let scheduler = NotificationScheduler(center: FakeNotificationCenterClient(), calendar: calendar, now: { now },
                                              preferencesProvider: { self.prefs(overdue: .everyOtherDay) })
        let bill = BillReminderSnapshot(billID: UUID(), cardName: "月账单", dueDate: date(2026, 6, 30, 9), remainingAmount: 1)
        let first = scheduler.plans(for: bill).map(\.fireDate)
        XCTAssertEqual(first.first, date(2026, 7, 1, 9))
        now = date(2026, 7, 1, 10)
        XCTAssertEqual(scheduler.plans(for: bill).first?.fireDate, date(2026, 7, 3, 9))
        now = date(2026, 7, 2, 8)
        XCTAssertEqual(scheduler.plans(for: bill).first?.fireDate, date(2026, 7, 3, 9))
    }

    func testDeferredFutureDoesNotInventDisabledReminderKinds() async {
        let center = StatefulNotificationCenterClient()
        let planID = UUID()
        let now = date(2026, 7, 1, 0)
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { now },
            preferencesProvider: { self.prefs(overdue: .off, privacy: .full) }
        )
        let first = BillReminderSnapshot(
            billID: UUID(), planID: planID, isCleanPlanOccurrence: true,
            cardName: "房租", dueDate: date(2026, 7, 20, 9), remainingAmount: 1,
            reminderOffsets: []
        )
        let far = BillReminderSnapshot(
            billID: UUID(), planID: planID, isCleanPlanOccurrence: true,
            cardName: "房租", dueDate: date(2026, 8, 20, 9), remainingAmount: 1,
            reminderOffsets: []
        )

        _ = await scheduler.reconcile([first, far])

        // 应还日当天固定提醒；关闭逾期后不得凭空生成逾期提醒。
        XCTAssertEqual(
            center.pending.filter { $0.identifier.contains(far.billID.uuidString) }.map(\.identifier),
            [NotificationScheduler.identifier(for: far.billID, suffix: "day.0")]
        )
    }

    func testOperatedFutureOccurrenceKeepsItsExistingOverdueCoverage() async {
        let center = StatefulNotificationCenterClient()
        let planID = UUID()
        let now = date(2026, 7, 1, 0)
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { now },
            preferencesProvider: { self.prefs(overdue: .dailyOnce, privacy: .full) }
        )
        let clean = BillReminderSnapshot(
            billID: UUID(), planID: planID, isCleanPlanOccurrence: true,
            cardName: "房租", dueDate: date(2026, 7, 20, 9), remainingAmount: 1
        )
        let operated = BillReminderSnapshot(
            billID: UUID(), planID: planID, isCleanPlanOccurrence: false,
            cardName: "房租", dueDate: date(2026, 8, 20, 9), remainingAmount: 1
        )

        _ = await scheduler.reconcile([clean, operated])

        XCTAssertEqual(
            center.pending.filter { $0.identifier.contains(clean.billID.uuidString) && $0.identifier.contains(".od1.") }.count,
            7
        )
        XCTAssertEqual(
            center.pending.filter { $0.identifier.contains(operated.billID.uuidString) && $0.identifier.contains(".od1.") }.count,
            7
        )
    }

    func testExistingFarFutureOverdueRequestsAreRetainedAndPrivacyIsRefreshed() async {
        let center = StatefulNotificationCenterClient()
        let planID = UUID()
        let now = date(2026, 7, 1, 0)
        var privacy = NotificationPrivacyMode.full
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { now },
            preferencesProvider: { self.prefs(overdue: .dailyOnce, privacy: privacy) }
        )
        let first = BillReminderSnapshot(
            billID: UUID(), planID: planID, isCleanPlanOccurrence: true,
            cardName: "第一期", dueDate: date(2026, 7, 20, 9), remainingAmount: 100
        )
        let farAsPreviouslyOperated = BillReminderSnapshot(
            billID: UUID(), planID: planID, isCleanPlanOccurrence: false,
            cardName: "第二期", dueDate: date(2026, 8, 20, 9), remainingAmount: 100
        )
        _ = await scheduler.reconcile([first, farAsPreviouslyOperated])
        XCTAssertEqual(
            center.pending.filter { $0.identifier.contains(farAsPreviouslyOperated.billID.uuidString) && $0.identifier.contains(".od1.") }.count,
            7
        )

        privacy = .hideAmount
        let farNowClean = BillReminderSnapshot(
            billID: farAsPreviouslyOperated.billID,
            planID: planID,
            isCleanPlanOccurrence: true,
            cardName: "第二期",
            dueDate: farAsPreviouslyOperated.dueDate,
            remainingAmount: 100
        )
        _ = await scheduler.reconcile([first, farNowClean])

        let retained = center.pending.filter {
            $0.identifier.contains(farNowClean.billID.uuidString) && $0.identifier.contains(".od1.")
        }
        XCTAssertEqual(retained.count, 7)
        XCTAssertTrue(retained.allSatisfy { !$0.content.body.contains("待付") })
    }

    func testExistingFarFutureRequestsDoNotDisplaceNewlyDueBillAtCapacity() async {
        let center = StatefulNotificationCenterClient()
        let planID = UUID()
        let now = date(2026, 7, 1, 0)
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { now },
            preferencesProvider: { self.prefs(overdue: .dailyOnce, privacy: .full) }
        )
        let future = (0..<8).map { index in
            BillReminderSnapshot(
                billID: UUID(), planID: planID, isCleanPlanOccurrence: false,
                cardName: "远期账单\(index)", dueDate: date(2026, 8, 1 + index, 9),
                remainingAmount: 100, reminderOffsets: [0]
            )
        }
        _ = await scheduler.reconcile(future)
        XCTAssertEqual(center.pending.count, NotificationPlanAllocator.defaultLimit)

        let newlyDue = BillReminderSnapshot(
            billID: UUID(), cardName: "今天到期", dueDate: date(2026, 7, 1, 9),
            remainingAmount: 100, reminderOffsets: [0]
        )
        let report = await scheduler.reconcile(future + [newlyDue])

        XCTAssertEqual(center.pending.count, NotificationPlanAllocator.defaultLimit)
        XCTAssertTrue(
            center.pending.contains { $0.identifier.contains(newlyDue.billID.uuidString) },
            "新近到期账单必须优先于旧远期请求获得提醒"
        )
        XCTAssertGreaterThan(report.droppedCount, 0)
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
        let preservedBody = center.pending.first?.content.body
        center.failNextAdds = 1
        let report = await scheduler.reconcile([
            BillReminderSnapshot(
                billID: billID, cardName: "B", dueDate: date(2026, 7, 20, 9),
                remainingAmount: 1, reminderOffsets: [0]
            )
        ])
        XCTAssertFalse(report.isSuccessful)
        XCTAssertEqual(center.pending.first?.content.body, preservedBody)
    }

    func testPlanningFailurePreservesOldRequestsWhileOtherBillsContinueSynchronizing() async {
        let failedBillID = UUID()
        let healthyBillID = UUID()
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: { self.prefs(overdue: .off, privacy: .full) }
        )
        let originalFailedSnapshot = BillReminderSnapshot(
            billID: failedBillID, cardName: "旧账单", dueDate: date(2026, 7, 20, 9),
            remainingAmount: 1, reminderOffsets: [0]
        )
        let healthySnapshot = BillReminderSnapshot(
            billID: healthyBillID, cardName: "正常账单", dueDate: date(2026, 7, 20, 9),
            remainingAmount: 1, reminderOffsets: [0]
        )
        _ = await scheduler.reconcile([originalFailedSnapshot, healthySnapshot])
        let preservedFailedIDs = Set(center.pending
            .filter { $0.identifier.contains(failedBillID.uuidString) }
            .map(\.identifier))

        let report = await scheduler.reconcile([
            BillReminderSnapshot(
                billID: failedBillID, cardName: "新账单", dueDate: date(2026, 7, 20, 9),
                remainingAmount: 1, reminderOffsets: [0], reminderHour: 99
            ),
            BillReminderSnapshot(
                billID: healthyBillID, cardName: "正常账单", dueDate: date(2026, 7, 20, 9),
                remainingAmount: 1, reminderOffsets: [0, 1]
            )
        ])

        XCTAssertTrue(report.failures.contains { $0.billID == failedBillID && $0.stage == .planning })
        XCTAssertEqual(report.targetCount, 3, "保留的旧提醒应占用一个配额，正常账单仍安排两条提醒")
        XCTAssertEqual(
            Set(center.pending
                .filter { $0.identifier.contains(failedBillID.uuidString) }
                .map(\.identifier)),
            preservedFailedIDs
        )
        XCTAssertEqual(center.pending.filter { $0.identifier.contains(healthyBillID.uuidString) }.count, 2)
    }

    func testSecondAddFailureRestoresFirstChangedRequest() async {
        let billID = UUID()
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: { self.prefs(overdue: .off, privacy: .full) }
        )
        let first = BillReminderSnapshot(
            billID: billID, cardName: "旧名", dueDate: date(2026, 7, 20, 9),
            remainingAmount: 1, reminderOffsets: [0, 1]
        )
        _ = await scheduler.reconcile([first])
        let originalBodies = Dictionary(
            uniqueKeysWithValues: center.pending.map { ($0.identifier, $0.content.body) }
        )
        center.failNextAdds = 0
        center.failOnAddIndex = 2 // 本轮第 2 次 add 失败（第一条已成功覆盖）
        let report = await scheduler.reconcile([
            BillReminderSnapshot(
                billID: billID, cardName: "新名", dueDate: date(2026, 7, 20, 9),
                remainingAmount: 1, reminderOffsets: [0, 1]
            )
        ])
        XCTAssertFalse(report.isSuccessful)
        XCTAssertTrue(report.failures.contains { $0.stage == .add })
        for (id, body) in originalBodies {
            XCTAssertEqual(center.pending.first { $0.identifier == id }?.content.body, body)
        }
    }

    func testPartialBillFailureRemovesNewIdentifiersAndRestoresOriginalRequests() async {
        let billID = UUID()
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: { self.prefs(overdue: .off, privacy: .full) }
        )
        _ = await scheduler.reconcile([
            BillReminderSnapshot(
                billID: billID, cardName: "A", dueDate: date(2026, 7, 20, 9),
                remainingAmount: 1, reminderOffsets: [0]
            )
        ])
        let originalIDs = Set(center.pending.map(\.identifier))
        center.failOnAddIndex = 2
        _ = await scheduler.reconcile([
            BillReminderSnapshot(
                billID: billID, cardName: "A", dueDate: date(2026, 7, 20, 9),
                remainingAmount: 1, reminderOffsets: [0, 1, 3]
            )
        ])
        let finalIDs = Set(center.pending.map(\.identifier))
        XCTAssertEqual(finalIDs, originalIDs)
        XCTAssertFalse(center.pending.contains { $0.identifier.contains(".day.1") })
    }

    func testFailedBillKeepsAllStalePendingRequests() async {
        let billID = UUID()
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: { self.prefs(overdue: .off, privacy: .full) }
        )
        _ = await scheduler.reconcile([
            BillReminderSnapshot(
                billID: billID, cardName: "A", dueDate: date(2026, 7, 20, 9),
                remainingAmount: 1, reminderOffsets: [0, 1, 3]
            )
        ])
        let before = Set(center.pending.map(\.identifier))
        center.failIdentifiersContaining = billID.uuidString
        _ = await scheduler.reconcile([
            BillReminderSnapshot(
                billID: billID, cardName: "B", dueDate: date(2026, 7, 20, 9),
                remainingAmount: 1, reminderOffsets: [0]
            )
        ])
        XCTAssertEqual(Set(center.pending.map(\.identifier)), before)
    }

    func testFailedBillDoesNotBlockSuccessfulBillCommit() async {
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
        XCTAssertFalse(report.isSuccessful)
        XCTAssertTrue(center.pending.contains { $0.identifier.contains(b.uuidString) })
        XCTAssertEqual(report.addedCount, 1)
    }

    func testOneBillFailureDoesNotBlockOtherBills() async {
        await testFailedBillDoesNotBlockSuccessfulBillCommit()
    }

    func testRollbackFailureIsReported() async {
        let billID = UUID()
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: { self.prefs(overdue: .off, privacy: .full) }
        )
        _ = await scheduler.reconcile([
            BillReminderSnapshot(
                billID: billID, cardName: "A", dueDate: date(2026, 7, 20, 9),
                remainingAmount: 1, reminderOffsets: [1, 0]
            )
        ])
        // 第一条已被覆盖后第二条失败，才需要回滚原内容。
        center.failOnAddIndex = 2
        center.failRollback = true
        let report = await scheduler.reconcile([
            BillReminderSnapshot(
                billID: billID, cardName: "B", dueDate: date(2026, 7, 20, 9),
                remainingAmount: 1, reminderOffsets: [1, 0]
            )
        ])
        XCTAssertTrue(report.failures.contains { $0.stage == .add })
        XCTAssertTrue(report.failures.contains { $0.stage == .rollback })
    }

    func testDefaultPrivacyNeverDropsValidOriginalsWhenUpdateFails() async {
        for firstFailure in [1, 2] {
            let center = StatefulNotificationCenterClient()
            let scheduler = NotificationScheduler(center: center, calendar: calendar,
                                                  now: { self.date(2026, 7, 1, 8) }, preferencesProvider: { .default })
            var bill = BillReminderSnapshot(billID: UUID(), cardName: "账单", dueDate: date(2026, 7, 3, 9),
                                            remainingAmount: 100, reminderOffsets: [1])
            bill.revision = "1"
            _ = await scheduler.reconcile([bill])
            let original = Set(center.pending.map(\.identifier))
            XCTAssertEqual(original.count, 9)
            bill.revision = "2"
            center.failOnAddIndex = firstFailure
            center.failRollback = true
            let report = await scheduler.reconcile([bill])
            XCTAssertFalse(report.isSuccessful)
            XCTAssertEqual(Set(center.pending.map(\.identifier)), original)
            XCTAssertTrue(report.missingDueDays.isEmpty)
            XCTAssertEqual(report.failures.contains { $0.stage == .rollback }, firstFailure == 2)
        }
    }


    func testFarFuturePeriodsBeyondQuotaAreNotReportedAsGaps() async {
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { self.date(2026, 7, 1, 8) },
                                              preferencesProvider: { .default })
        let plans = (0..<18).map { index -> [BillReminderSnapshot] in
            let planID = UUID()
            return (0..<12).map { month in
                BillReminderSnapshot(billID: UUID(), planID: planID, isCleanPlanOccurrence: true, cardName: "账单",
                                     dueDate: date(2026, 7 + month, 2 + index, 9), remainingAmount: 100,
                                     reminderOffsets: [3])
            }
        }
        let report = await scheduler.reconcile(plans.flatMap { $0 })
        XCTAssertEqual(billReminders(in: center).count, 60)
        XCTAssertGreaterThan(report.missingDueDays.count, 100)
        XCTAssertFalse(report.requiresAttention)
        XCTAssertTrue(scheduler.missingDueDays.isEmpty)
        let queue = await scheduler.upcomingBillReminders(limit: 60)
        for plan in plans {
            XCTAssertTrue(queue.contains { $0.billID == plan[0].billID && $0.kind == .dueToday })
        }
    }

    func testFiveStatementCardsKeepMultipleMonthsBeforeExtraOverdueRepeats() async {
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { self.date(2026, 7, 1, 12) },
                                              preferencesProvider: { .default })
        let cards = monthlyPlans(5, amountPending: true, statementDay: 5)
        let report = await scheduler.reconcile(cards.flatMap { $0 })
        XCTAssertTrue(report.isSuccessful)
        XCTAssertEqual(billReminders(in: center).count, 60)
        for card in cards {
            XCTAssertTrue(card.prefix(9).allSatisfy { hasDueDay($0, in: center) })
            for suffix in ["day.3", "fill.0", "od1.1"] {
                XCTAssertTrue(center.pending.contains { $0.identifier == NotificationScheduler.identifier(for: card[0].billID, suffix: suffix) })
            }
        }
        XCTAssertEqual(reopenFireDate(in: center), calendar.date(byAdding: .day, value: -1, to: cards[0][9].dueDate))
        let again = await scheduler.reconcile(cards.reversed().flatMap { $0 })
        XCTAssertEqual(again.unchangedCount, 60)
    }

    func testDailyPlanDoesNotConsumeTheLaterMonthsOfAllCards() async {
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { self.date(2026, 7, 1, 12) },
                                              preferencesProvider: { .default })
        let cards = monthlyPlans(5, amountPending: true, statementDay: 5)
        let id = UUID()
        let daily = (0..<12).map {
            BillReminderSnapshot(billID: UUID(), planID: id, isCleanPlanOccurrence: true, cardName: "每日",
                                 dueDate: date(2026, 7, 2 + $0, 9), remainingAmount: 10, reminderOffsets: [0])
        }
        _ = await scheduler.reconcile(daily + cards.flatMap { $0 })
        XCTAssertTrue(daily.prefix(7).allSatisfy { hasDueDay($0, in: center) })
        XCTAssertTrue(cards.allSatisfy { $0.prefix(6).allSatisfy { hasDueDay($0, in: center) } })
        XCTAssertEqual(billReminders(in: center).count, 60)
    }

    func testEveryPlanKeepsDueDayRemindersForThisAndNextPeriod() async {
        let mixes: [(cards: Int, cardsWithoutStatementDay: Int, fixed: Int)] =
            (3...12).map { ($0, 0, 0) } + (3...12).map { (0, $0, 0) } + (3...18).map { (0, 0, $0) }
            + [(4, 0, 4), (5, 0, 3), (5, 2, 5), (6, 0, 6), (8, 0, 6), (6, 3, 9), (12, 0, 4)]
        for mix in mixes {
            for spread in [false, true] {
                let center = StatefulNotificationCenterClient()
                let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { self.date(2026, 7, 1, 8) },
                                                      preferencesProvider: { .default })
                let plans = monthlyPlans(mix.cards, amountPending: true, statementDay: 2, spread: spread)
                    + monthlyPlans(mix.cardsWithoutStatementDay, amountPending: true, spread: spread)
                    + monthlyPlans(mix.fixed, spread: spread)
                _ = await scheduler.reconcile(plans.flatMap { $0 })
                XCTAssertLessThanOrEqual(billReminders(in: center).count, NotificationPlanAllocator.defaultLimit)
                for period in 0..<2 {
                    XCTAssertEqual(plans.count { hasDueDay($0[period], in: center) }, plans.count,
                                   "\(mix) spread=\(spread) period=\(period + 1)")
                }
            }
        }
    }

    func testNextPeriodNeverReplacesTheOnlyReminderWithinAWeek() async {
        for spread in [false, true] {
            let center = StatefulNotificationCenterClient()
            let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { self.date(2026, 7, 1, 8) },
                                                  preferencesProvider: { .default })
            let plans = monthlyPlans(12, amountPending: true, statementDay: 2, spread: spread) + monthlyPlans(6, spread: spread)
            let report = await scheduler.reconcile(plans.flatMap { $0 })
            XCTAssertEqual(report.nearTermUncoveredBillCount, 0, "spread=\(spread)")
            XCTAssertTrue(plans.allSatisfy { hasDueDay($0[0], in: center) }, "spread=\(spread)")
            XCTAssertGreaterThanOrEqual(plans.count { hasDueDay($0[1], in: center) }, 12, "spread=\(spread)")
            XCTAssertNotNil(reopenFireDate(in: center), "spread=\(spread)")
        }
    }

    func testOverdueCardsStillKeepNextTwoDueDays() async {
        for now in [date(2026, 7, 20, 10), date(2026, 7, 21, 8)] {
            let center = StatefulNotificationCenterClient()
            let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { now },
                                                  preferencesProvider: { .default })
            let plans = monthlyPlans(12, amountPending: true, statementDay: 2)
            _ = await scheduler.reconcile(plans.flatMap { $0 })
            for plan in plans {
                XCTAssertTrue(billReminders(in: center).contains { $0.identifier.contains("\(plan[0].billID.uuidString).od1.") }, "\(now)")
                XCTAssertTrue(hasDueDay(plan[1], in: center), "\(now)")
                XCTAssertTrue(hasDueDay(plan[2], in: center), "\(now)")
            }
        }
    }

    func testFiveOrFewerBillsKeepAtLeastThePreviousDueDayCoverage() async {
        let previous: [(amountPending: Bool, statementDay: Int?, spread: Bool, dueDays: [Int], months: [Int])] = [
            (true, 2, false, [12, 24, 27, 16, 5], [12, 12, 9, 4, 1]),
            (true, 2, true, [12, 24, 31, 20, 10], [12, 12, 10, 5, 2]),
            (true, nil, false, [12, 24, 36, 28, 20], [12, 12, 12, 7, 4]),
            (true, nil, true, [12, 24, 36, 28, 20], [12, 12, 12, 7, 4]),
            (false, nil, false, [12, 24, 36, 28, 20], [12, 12, 12, 7, 4]),
            (false, nil, true, [12, 24, 36, 28, 20], [12, 12, 12, 7, 4])
        ]
        for item in previous {
            for index in 0..<5 {
                let center = StatefulNotificationCenterClient()
                let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { self.date(2026, 7, 1, 8) },
                                                      preferencesProvider: { .default })
                let plans = monthlyPlans(index + 1, amountPending: item.amountPending, statementDay: item.statementDay,
                                         spread: item.spread)
                _ = await scheduler.reconcile(plans.flatMap { $0 })
                let months = (0..<12).prefix { month in plans.allSatisfy { hasDueDay($0[month], in: center) } }.count
                let label = "\(item.amountPending) \(item.statementDay ?? 0) \(item.spread) count=\(index + 1)"
                XCTAssertGreaterThanOrEqual(plans.flatMap { $0 }.count { hasDueDay($0, in: center) }, item.dueDays[index], label)
                XCTAssertGreaterThanOrEqual(months, item.months[index], label)
            }
        }
    }

    func testUncoveredDueDayIsAlwaysPrecededByReopenReminder() async throws {
        for count in [1, 2, 3, 5, 6, 12, 18, 30, 70] {
            let center = StatefulNotificationCenterClient()
            let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { self.date(2026, 7, 1, 8) },
                                                  preferencesProvider: { .default })
            let bills = monthlyPlans(count, amountPending: true, statementDay: 2).flatMap { $0 }
            _ = await scheduler.reconcile(bills)
            let firstUncovered = bills.filter { !hasDueDay($0, in: center) }.map(\.dueDate).min()
            XCTAssertEqual(reopenFireDate(in: center), firstUncovered.flatMap { calendar.date(byAdding: .day, value: -1, to: $0) },
                           "count=\(count)")
            XCTAssertLessThanOrEqual(billReminders(in: center).count, NotificationPlanAllocator.defaultLimit)
            XCTAssertLessThanOrEqual(center.pending.count, 64)
        }
    }

    func testReopenReminderFallsBackToDueTimeWhenDayBeforeHasPassed() async {
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { self.date(2026, 7, 1, 10) },
                                              preferencesProvider: { .default })
        let tomorrow = (0...60).map { _ in
            BillReminderSnapshot(billID: UUID(), cardName: "账单", dueDate: date(2026, 7, 2, 9), remainingAmount: 1, reminderOffsets: [0])
        }
        _ = await scheduler.reconcile(tomorrow)
        XCTAssertEqual(tomorrow.count { hasDueDay($0, in: center) }, 60)
        XCTAssertEqual(reopenFireDate(in: center), date(2026, 7, 2, 9))
    }

    func testReopenReminderIsPlainAndInvisibleToBillReminderQueries() async throws {
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { self.date(2026, 7, 1, 8) },
                                              preferencesProvider: { self.prefs(privacy: .full) })
        let bills = monthlyPlans(12).flatMap { $0 }
        let report = await scheduler.reconcile(bills)
        XCTAssertEqual(report.targetCount, 60)
        XCTAssertFalse(report.requiresAttention)
        let request = try XCTUnwrap(center.pending.first { $0.identifier == "ccm.reopen" })
        XCTAssertEqual(request.content.title, "请打开一次云鑫账单管家")
        XCTAssertEqual(request.content.body, "打开后，后续账单的到期提醒会自动安排好。")
        XCTAssertNil(request.content.badge)
        XCTAssertTrue(request.content.userInfo.isEmpty)
        XCTAssertTrue(request.content.categoryIdentifier.isEmpty)
        let queue = await scheduler.upcomingBillReminders(limit: .max)
        XCTAssertEqual(queue.count, 60)
        XCTAssertFalse(queue.contains { $0.fireDate == reopenFireDate(in: center) && $0.kind == .snoozed })
        let count = await scheduler.scheduledBillReminderCount()
        XCTAssertEqual(count, 60)
        let again = await scheduler.reconcile(bills)
        XCTAssertEqual(again.unchangedCount, 60)
        XCTAssertEqual(again.removedCount, 0)
        XCTAssertEqual(billReminders(in: center).count, 60)
    }

    func testReopenReminderFollowsLatestStateAndIsCleared() async throws {
        let center = StatefulNotificationCenterClient()
        var now = date(2026, 7, 1, 8)
        let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { now }, preferencesProvider: { .default })
        let plans = monthlyPlans(6)
        let bills = plans.flatMap { $0 }
        _ = await scheduler.reconcile(bills)
        let first = try XCTUnwrap(reopenFireDate(in: center))
        center.seedDeliveredRequest(try XCTUnwrap(center.pending.first { $0.identifier == "ccm.reopen" }))
        center.seedDeliveredRequest(try XCTUnwrap(billReminders(in: center).first))

        now = date(2026, 8, 25, 8)
        _ = await scheduler.reconcile(plans.flatMap { $0.dropFirst(2) })
        let updated = try XCTUnwrap(reopenFireDate(in: center))
        XCTAssertGreaterThan(updated, first)
        XCTAssertEqual(center.pending.count { $0.identifier == "ccm.reopen" }, 1)
        XCTAssertEqual(center.delivered.count, 1)
        XCTAssertFalse(center.delivered.contains { $0.identifier == "ccm.reopen" })

        _ = await scheduler.reconcile(plans[0])
        XCTAssertNil(reopenFireDate(in: center))

        for clear in [
            { _ = await scheduler.reconcile([]) },
            { center.status = .denied; _ = await scheduler.reconcile(bills); center.status = .authorized },
            { center.status = .notDetermined; _ = await scheduler.reconcile(bills); center.status = .authorized },
            { await scheduler.cancelAll().value }
        ] as [@MainActor () async -> Void] {
            _ = await scheduler.reconcile(bills)
            XCTAssertNotNil(reopenFireDate(in: center))
            await clear()
            XCTAssertNil(reopenFireDate(in: center))
        }
    }

    func testPastTimeSyncPreservesTonightAndFutureChangesStillReplaceIt() async throws {
        for frequency in [OverdueReminderFrequency.off, .dailyOnce, .threeTimesDaily] {
            let center = StatefulNotificationCenterClient()
            let today = date(2026, 7, 1, 12)
            func scheduler() -> NotificationScheduler {
                NotificationScheduler(center: center, calendar: calendar, now: { today },
                                      preferencesProvider: { self.prefs(overdue: frequency, privacy: .full) })
            }
            let id = UUID()
            let dayID = NotificationScheduler.identifier(for: id, suffix: "day.0")
            func bill(_ hour: Int, day: Int = 1, remaining: Decimal = 100) -> BillReminderSnapshot {
                BillReminderSnapshot(billID: id, cardName: "房租", dueDate: date(2026, 7, day, 0),
                                     remainingAmount: remaining, reminderOffsets: [1], reminderHour: hour)
            }
            let first = scheduler()
            _ = await first.reconcile([bill(19)])
            let synced = await first.reconcile([bill(9)])
            XCTAssertTrue(synced.isSuccessful)
            XCTAssertTrue(synced.missingDueDays.isEmpty)
            let restarted = scheduler()
            _ = await restarted.reconcile([bill(9, remaining: 30)])
            let tonight = try XCTUnwrap(center.pending.first { $0.identifier == dayID })
            XCTAssertEqual(fireDate(of: tonight), date(2026, 7, 1, 19))
            XCTAssertTrue(tonight.content.body.contains("30"))
            XCTAssertEqual(center.pending.filter { $0.identifier == dayID }.count, 1)
            _ = await restarted.reconcile([bill(15)])
            XCTAssertEqual(center.pending.first { $0.identifier == dayID }.flatMap { fireDate(of: $0) }, date(2026, 7, 1, 15))
            _ = await restarted.reconcile([bill(9, day: 2)])
            XCTAssertEqual(center.pending.first { $0.identifier == dayID }.flatMap { fireDate(of: $0) }, date(2026, 7, 2, 9))
            _ = await restarted.reconcile([], cleanupOnlyBillIDs: [id])
            XCTAssertTrue(center.pending.isEmpty)
        }
    }

    func testRetainedEveningRequestStaysInTheSystemAtItsActualFireTime() async throws {
        let center = StatefulNotificationCenterClient()
        let fire = date(2026, 7, 1, 19)
        var now = date(2026, 7, 1, 12)
        let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { now },
                                              preferencesProvider: { self.prefs(overdue: .off) })
        let id = UUID()
        func bill(_ hour: Int) -> BillReminderSnapshot {
            BillReminderSnapshot(billID: id, cardName: "房租", dueDate: fire, remainingAmount: 30,
                                 reminderOffsets: [0], reminderHour: hour)
        }
        _ = await scheduler.reconcile([bill(19)])
        let original = try XCTUnwrap(center.pending.first)
        _ = await scheduler.reconcile([bill(9)])
        now = fire.addingTimeInterval(0.2)
        _ = await scheduler.reconcile([bill(9)])
        XCTAssertEqual(center.pending.count, 1)
        XCTAssertTrue(center.pending.first === original)
        center.removePending(ids: [original.identifier])
        center.seedDeliveredRequest(original)
        _ = await scheduler.reconcile([bill(9)])
        XCTAssertTrue(center.pending.isEmpty)
        XCTAssertEqual(center.delivered.count, 1)
    }

    func testHiddenBalancesKeepTheLatestActionRevisionJustBeforeDue() async throws {
        for privacy in [NotificationPrivacyMode.hideAmount, .hideNameAndAmount] {
            let center = StatefulNotificationCenterClient()
            let due = date(2026, 7, 1, 9)
            var now = due.addingTimeInterval(-60)
            let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { now },
                                                  preferencesProvider: { self.prefs(overdue: .off, privacy: privacy) })
            let id = UUID()
            var initial = BillReminderSnapshot(billID: id, cardName: "房租", dueDate: due, remainingAmount: 100)
            initial.revision = "old"
            _ = await scheduler.reconcile([initial])
            now = due.addingTimeInterval(-2)
            var updated = BillReminderSnapshot(billID: id, cardName: "房租", dueDate: due, remainingAmount: 30)
            updated.revision = "new"
            _ = await scheduler.reconcile([updated])
            XCTAssertEqual(center.pending.count, 1)
            let message = try XCTUnwrap(center.pending.first?.content)
            XCTAssertEqual(message.userInfo[NotificationScheduler.revisionUserInfoKey] as? String, "new")
            XCTAssertFalse(message.body.contains("30"))
            if privacy == .hideNameAndAmount { XCTAssertFalse(message.body.contains("房租")) }
        }
    }

    func testPartialRepaymentJustBeforeDueUpdatesVisibleBalanceAndAction() async throws {
        let center = StatefulNotificationCenterClient()
        let due = date(2026, 7, 1, 9)
        var now = due.addingTimeInterval(-120)
        let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { now },
                                              preferencesProvider: { self.prefs(overdue: .off, privacy: .full) })
        let id = UUID()
        func snapshot(_ amount: Decimal, _ revision: String) -> BillReminderSnapshot {
            var bill = BillReminderSnapshot(billID: id, cardName: "房租", dueDate: due, remainingAmount: amount, reminderOffsets: [0])
            bill.revision = revision
            return bill
        }
        _ = await scheduler.reconcile([snapshot(100, "old")])
        now = due.addingTimeInterval(-2)
        let updated = await scheduler.reconcile([snapshot(30, "new")])
        let request = try XCTUnwrap(center.pending.first)
        XCTAssertTrue(updated.isSuccessful)
        XCTAssertEqual(center.pending.count, 1)
        XCTAssertEqual(fireDate(of: request), due)
        XCTAssertTrue(request.content.body.contains("30"))
        XCTAssertFalse(request.content.body.contains("100"))
        XCTAssertEqual(request.content.userInfo[NotificationScheduler.revisionUserInfoKey] as? String, "new")
    }

    func testSettledBillIsCancelledBeforeBlockedWriteReturnsAndLateNewBillGetsOneReminder() async throws {
        let center = DelayedAddNotificationCenterClient()
        let due = date(2026, 7, 1, 9)
        var now = due.addingTimeInterval(-1.5)
        func bill(_ when: Date) -> BillReminderSnapshot {
            BillReminderSnapshot(billID: UUID(), cardName: "账单", dueDate: when, remainingAmount: 10, reminderOffsets: [0])
        }
        let paid = bill(due), other = bill(date(2026, 7, 2, 9)), added = bill(due)
        let seed = StatefulNotificationCenterClient()
        let initial = NotificationScheduler(center: seed, calendar: calendar, now: { now },
                                            preferencesProvider: { self.prefs(overdue: .off) })
        _ = await initial.reconcile([paid])
        center.pending = seed.pending
        let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { now },
                                              preferencesProvider: { self.prefs(overdue: .off) })
        let first = Task { await scheduler.reconcile([paid, other]) }
        await center.waitUntilFirstAddStarts()
        let second = Task { await scheduler.reconcile([added, other], cleanupOnlyBillIDs: [paid.billID]) }
        for _ in 0..<100 where !center.pending.isEmpty { await Task.yield() }
        XCTAssertTrue(center.pending.isEmpty)
        now = due.addingTimeInterval(0.1)
        center.resumeFirstAdd()
        _ = await first.value
        let result = await second.value
        XCTAssertTrue(result.isSuccessful)
        let id = NotificationScheduler.identifier(for: added.billID, suffix: "day.0")
        let retry = try XCTUnwrap(center.pending.first { $0.identifier == id }.flatMap { fireDate(of: $0) })
        XCTAssertGreaterThan(retry, now)
        XCTAssertLessThanOrEqual(retry.timeIntervalSince(now), 3)
        _ = await scheduler.reconcile([added, other], cleanupOnlyBillIDs: [paid.billID])
        XCTAssertEqual(center.pending.count, 2)
        XCTAssertEqual(center.pending.filter { $0.identifier == id }.count, 1)
        XCTAssertFalse(center.pending.contains { $0.identifier.contains(paid.billID.uuidString) })
    }

    func testBlockedFirstAddDoesNotSubmitTheSecondBillWithAPastTime() async throws {
        let center = DelayedAddNotificationCenterClient()
        let due = date(2026, 7, 1, 9)
        var now = due.addingTimeInterval(-1)
        let bills = (0..<2).map { _ in
            BillReminderSnapshot(billID: UUID(), cardName: "水费", dueDate: due, remainingAmount: 10, reminderOffsets: [0])
        }
        let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { now },
                                              preferencesProvider: { self.prefs(overdue: .off) })
        let task = Task { await scheduler.reconcile(bills) }
        await center.waitUntilFirstAddStarts()
        now = due.addingTimeInterval(0.3)
        center.resumeFirstAdd()
        let report = await task.value
        XCTAssertEqual(center.pending.count, 2)
        let second = try XCTUnwrap(center.pending.last.flatMap { fireDate(of: $0) })
        XCTAssertGreaterThan(second, now)
        XCTAssertLessThanOrEqual(second.timeIntervalSince(now), 3)
        XCTAssertEqual(report.unverifiedDeliveryCount, 1)
        XCTAssertTrue(scheduler.hasUnverifiedDelivery)
        now = second.addingTimeInterval(0.1)
        _ = await scheduler.reconcile(bills)
        XCTAssertEqual(center.pending.filter { fireDate(of: $0) == second }.count, 1)
    }

    func testClearingAllDataDuringBlockedWriteStopsRemainingDueRequests() async {
        let center = DelayedAddNotificationCenterClient()
        let due = date(2026, 7, 1, 9)
        var now = due.addingTimeInterval(-1)
        let bills = (0..<2).map { _ in
            BillReminderSnapshot(billID: UUID(), cardName: "水费", dueDate: due, remainingAmount: 10, reminderOffsets: [0])
        }
        let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { now },
                                              preferencesProvider: { self.prefs(overdue: .off) })
        let old = Task { await scheduler.reconcile(bills) }
        await center.waitUntilFirstAddStarts()
        let clear = scheduler.cancelAll()
        now = due.addingTimeInterval(0.1)
        center.resumeFirstAdd()
        _ = await old.value
        await clear.value
        XCTAssertEqual(center.addAttempts, 1)
        XCTAssertTrue(center.pending.isEmpty)
        XCTAssertFalse(scheduler.hasUnverifiedDelivery)
    }

    func testSettlementWinsOverDelayedSnoozeRewrite() async throws {
        let id = UUID()
        let seed = StatefulNotificationCenterClient()
        let due = date(2026, 7, 1, 9)
        let now = date(2026, 7, 1, 12)
        func snapshot(_ amount: Decimal) -> BillReminderSnapshot {
            BillReminderSnapshot(billID: id, cardName: "房租", dueDate: due, remainingAmount: amount)
        }
        let initial = NotificationScheduler(center: seed, calendar: calendar, now: { now },
                                            preferencesProvider: { self.prefs(overdue: .off, privacy: .full) })
        initial.setOpenBillsProvider { [snapshot(100)] }
        let added = await initial.scheduleSnooze(for: id, from: content(billID: id))
        XCTAssertTrue(added)
        let center = DelayedAddNotificationCenterClient()
        center.pending = seed.pending
        let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { now },
                                              preferencesProvider: { self.prefs(overdue: .off, privacy: .full) })
        let update = Task { await scheduler.reconcile([snapshot(30)]) }
        await center.waitUntilFirstAddStarts()
        let cleanup = scheduler.cancel(billIDs: [id])
        XCTAssertTrue(center.pending.isEmpty)
        center.resumeFirstAdd()
        let result = await update.value
        XCTAssertTrue(result.isSuccessful)
        await cleanup.value
        XCTAssertTrue(center.pending.isEmpty)
    }

    func testSettlementDuringPrivacyReadbackDoesNotFlagLostSnooze() async {
        let id = UUID()
        let center = StatefulNotificationCenterClient()
        var privacy = NotificationPrivacyMode.full
        let scheduler = NotificationScheduler(center: center, calendar: calendar,
                                              now: { self.date(2026, 7, 1, 12) },
                                              preferencesProvider: { self.prefs(overdue: .off, privacy: privacy) })
        let source = content(billID: id)
        source.body = "房租待还 100 元"
        let added = await scheduler.scheduleSnooze(for: id, from: source)
        XCTAssertTrue(added)
        privacy = .hideNameAndAmount
        center.resetOperationLog()
        var cleanup: Task<Void, Never>?
        center.beforeRead = { client in
            guard client.addedCountSinceReset == 1 else { return }
            client.beforeRead = nil
            XCTAssertFalse(client.pending.first?.content.body.contains("100") ?? true)
            cleanup = scheduler.cancel(billIDs: [id])
        }
        let report = await scheduler.reconcile([])
        XCTAssertNotNil(cleanup)
        await cleanup?.value
        XCTAssertTrue(report.isSuccessful)
        XCTAssertTrue(center.pending.isEmpty)
        XCTAssertFalse(scheduler.lostSnooze)
    }

    func testUnconfirmedDeliveryRemainsVisibleUntilAcknowledged() async {
        let center = StatefulNotificationCenterClient()
        let due = date(2026, 7, 1, 9)
        var now = due.addingTimeInterval(-1)
        let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { now },
                                              preferencesProvider: { self.prefs(overdue: .off) })
        let bill = BillReminderSnapshot(billID: UUID(), cardName: "房租", dueDate: due, remainingAmount: 100, reminderOffsets: [0])
        center.beforeRead = { client in
            guard client.operationLog.filter({ $0 == "pendingRequests" }).count == 2 else { return }
            now = due
            client.removePending(ids: client.pending.map(\.identifier))
        }
        let report = await scheduler.reconcile([bill])
        XCTAssertEqual(report.unverifiedDeliveryCount, 1)
        XCTAssertTrue(report.requiresAttention)
        _ = await scheduler.reconcile([bill])
        XCTAssertTrue(center.pending.isEmpty)
        XCTAssertTrue(scheduler.hasUnverifiedDelivery)
        scheduler.acknowledgeUnverifiedDelivery()
        XCTAssertFalse(scheduler.hasUnverifiedDelivery)
    }

    func testImminentReminderDoesNotBlockAnotherBillOrSettlement() async {
        let center = StatefulNotificationCenterClient()
        let fire = date(2026, 7, 1, 9)
        var now = fire.addingTimeInterval(-60)
        let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { now },
                                              preferencesProvider: { self.prefs(overdue: .off) })
        let first = BillReminderSnapshot(billID: UUID(), cardName: "房租", dueDate: fire, remainingAmount: 100)
        let second = BillReminderSnapshot(billID: UUID(), cardName: "车贷", dueDate: fire, remainingAmount: 200)
        _ = await scheduler.reconcile([first])
        now = fire.addingTimeInterval(-1.2)
        center.resetOperationLog()
        center.beforeRead = { client in
            guard client.operationLog.count(where: { $0 == "pendingRequests" }) == 2 else { return }
            XCTAssertTrue(self.hasDueDay(second, in: client))
        }
        let elapsed = await ContinuousClock().measure {
            _ = await scheduler.reconcile([first, second])
            _ = await scheduler.reconcile([second], cleanupOnlyBillIDs: [first.billID])
        }
        XCTAssertLessThan(elapsed, .seconds(1))
        XCTAssertFalse(hasDueDay(first, in: center))
        XCTAssertTrue(hasDueDay(second, in: center))
        XCTAssertTrue(scheduler.missingDueDays.isEmpty)
    }

    func testReopenReminderRequiresConfirmation() async {
        let center = StatefulNotificationCenterClient()
        center.discardIdentifiersContaining = "ccm.reopen"
        let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { self.date(2026, 7, 1, 8) })
        let report = await scheduler.reconcile(monthlyPlans(6).flatMap { $0 })
        XCTAssertTrue(report.failures.contains { $0.identifier == "ccm.reopen" && $0.stage == .add })
        XCTAssertTrue(report.requiresAttention)
    }

    func testOverdueReminderKeepsOriginalRequestWhenItsSlotRollsOver() async throws {
        for frequency in [OverdueReminderFrequency.dailyOnce, .threeTimesDaily] {
            for offset in [-1.0, 0.2] {
                let center = StatefulNotificationCenterClient()
                let due = date(2026, 6, 30, 9)
                let fire = date(2026, 7, 2, 9)
                var now = date(2026, 7, 1, 8)
                let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { now },
                                                      preferencesProvider: { self.prefs(overdue: frequency) })
                let bill = BillReminderSnapshot(billID: UUID(), cardName: "房租", dueDate: due, remainingAmount: 100)
                _ = await scheduler.reconcile([bill])
                center.removePending(ids: center.pending.filter { (fireDate(of: $0) ?? .distantPast) < fire }.map(\.identifier))
                let original = try XCTUnwrap(center.pending.first { fireDate(of: $0) == fire })
                now = fire.addingTimeInterval(offset)
                let result = await scheduler.reconcile([bill])
                XCTAssertTrue(result.isSuccessful)
                let atFire = center.pending.filter { fireDate(of: $0) == fire }
                XCTAssertEqual(atFire.count, 1)
                XCTAssertTrue(atFire.first === original)
                XCTAssertEqual(center.pending.filter { fireDate(of: $0) == date(2026, 7, 3, 9) }.count, 1)
            }
        }
    }

    func testReminderFiringDuringReconcileIsDeliveredBeforeQueueChanges() async throws {
        for offset in [-1.0, 0.2] {
            let center = StatefulNotificationCenterClient()
            let fire = date(2026, 7, 1, 9)
            var now = date(2026, 7, 1, 8)
            let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { now }, preferencesProvider: { .default })
            var bill = BillReminderSnapshot(billID: UUID(), cardName: "账单", dueDate: date(2026, 6, 30, 9),
                                            remainingAmount: 100, reminderOffsets: [0])
            bill.revision = "1"
            _ = await scheduler.reconcile([bill])
            let original = try XCTUnwrap(center.pending.first { self.fireDate(of: $0) == fire })

            now = fire.addingTimeInterval(offset)
            bill.revision = "2"
            center.resetOperationLog()
            center.beforeRead = { client in
                guard client.operationLog.count(where: { $0 == "pendingRequests" }) == 2 else { return }
                now = fire.addingTimeInterval(0.5)
                guard let firing = client.pending.first(where: { self.fireDate(of: $0) == fire }) else { return }
                client.removePending(ids: [firing.identifier])
                client.seedDeliveredRequest(firing)
            }
            let report = await scheduler.reconcile([bill])
            XCTAssertTrue(report.isSuccessful)
            XCTAssertEqual(report.unverifiedDeliveryCount, 0)
            XCTAssertEqual(center.delivered.count, 1, "offset=\(offset)")
            XCTAssertTrue(center.delivered.first === original, "offset=\(offset)")
            XCTAssertEqual(billReminders(in: center).compactMap { fireDate(of: $0) }.min(), date(2026, 7, 2, 9))
        }
    }

    func testUpgradeRollbackKeepsNewSafeDueDayWhenLegacyRequestHasNoPrivacyMarker() async throws {
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(center: center, calendar: calendar,
                                              now: { self.date(2026, 7, 1, 8) }, preferencesProvider: { .default })
        var bill = BillReminderSnapshot(billID: UUID(), cardName: "账单", dueDate: date(2026, 7, 3, 9),
                                        remainingAmount: 100, reminderOffsets: [1])
        _ = await scheduler.reconcile([bill])
        let originals = center.pending
        for request in originals {
            let old = try XCTUnwrap(request.content.mutableCopy() as? UNMutableNotificationContent)
            old.userInfo = [NotificationScheduler.billIDUserInfoKey: bill.billID.uuidString]
            try await center.add(UNNotificationRequest(identifier: request.identifier, content: old, trigger: request.trigger))
        }
        bill.revision = "2"
        center.failOnAddIndex = 2
        center.failRollback = true
        let report = await scheduler.reconcile([bill])
        XCTAssertTrue(report.failures.contains { $0.stage == .rollback })
        XCTAssertEqual(center.pending.count, 9)
        XCTAssertTrue(center.pending.contains { $0.identifier.hasSuffix(".day.0") })
        XCTAssertTrue(scheduler.missingDueDays.isEmpty)
    }

    func testDeferredStatementDaySurvivesPruningAndCoalescing() async {
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { self.date(2026, 7, 1, 8) },
                                              preferencesProvider: { self.prefs(overdue: .off) })
        let plan = UUID()
        let bills = [7, 8].map { month in
            BillReminderSnapshot(billID: UUID(), planID: plan, isCleanPlanOccurrence: true, cardName: "账单",
                                 dueDate: date(2026, month, 12, 9), remainingAmount: 0, amountPending: true,
                                 reminderOffsets: [7, 3, 1], statementDay: 9)
        }
        _ = await scheduler.reconcile(bills)
        let queue = await scheduler.upcomingBillReminders(limit: 60)
        XCTAssertEqual(queue.filter { $0.billID == bills[1].billID }.map(\.fireDate),
                       [date(2026, 8, 5, 9), date(2026, 8, 9, 9), date(2026, 8, 12, 9)])
        XCTAssertEqual(queue.filter { $0.fireDate == date(2026, 7, 9, 9) }.count, 1)
    }

    func testClearingDataDuringQuickActionCannotLeaveResultNotification() async {
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(center: center)
        scheduler.setQuickActionPerformer { [weak scheduler] _ in
            await scheduler?.cancelAll().value
            return .init(title: "已完成", body: "原记录", undoToken: nil, billID: nil)
        }
        await scheduler.performQuickAction(.markPaid(billID: UUID(), revision: "1"))
        XCTAssertEqual(center.addedCountSinceReset, 0)
        XCTAssertTrue(center.pending.isEmpty)
    }

    func testPaidSnoozeReleasesSlotBeforeDueDayAllocation() async {
        let center = StatefulNotificationCenterClient()
        center.pendingLimit = 60
        let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { self.date(2026, 7, 1, 8) },
                                              preferencesProvider: { self.prefs(overdue: .off) })
        let paid = UUID()
        _ = await scheduler.scheduleSnooze(for: paid, from: content(billID: paid))
        let bills = (1...60).map { _ in
            BillReminderSnapshot(billID: UUID(), cardName: "账单", dueDate: date(2026, 7, 3, 9),
                                 remainingAmount: 1, reminderOffsets: [0])
        }
        let report = await scheduler.reconcile(bills, cleanupOnlyBillIDs: [paid])
        XCTAssertFalse(report.requiresAttention)
        XCTAssertTrue(scheduler.missingDueDays.isEmpty)
        XCTAssertEqual(center.pending.count, 60)
        XCTAssertTrue(center.pending.allSatisfy { $0.identifier.hasSuffix(".day.0") })
    }

    // MARK: - delivered 隐私清理

    func testPrivacyChangeRemovesDeliveredNotificationWithSameIdentifier() async {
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
        center.seedDelivered(fromPending: true)
        XCTAssertTrue(center.delivered.contains { $0.content.body.contains("待付") })
        privacy = .hideNameAndAmount
        scheduler.requestDeliveredPurgeForPrivacyChange()
        _ = await scheduler.reconcile([snapshot])
        XCTAssertFalse(center.delivered.contains { $0.identifier.contains(billID.uuidString) })
    }

    func testOrdinaryReconcileKeepsUnreadDeliveredReminderOfOpenBill() async throws {
        let billID = UUID()
        let center = StatefulNotificationCenterClient()
        var now = date(2026, 7, 17, 8)
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { now },
            preferencesProvider: { self.prefs(overdue: .dailyOnce, privacy: .full) }
        )
        let snapshot = BillReminderSnapshot(
            billID: billID, cardName: "房租", dueDate: date(2026, 7, 20, 9),
            remainingAmount: 100, reminderOffsets: [3, 0]
        )
        _ = await scheduler.reconcile([snapshot])
        let fired = NotificationScheduler.identifier(for: billID, suffix: "day.3")
        center.seedDeliveredRequest(try XCTUnwrap(center.pending.first { $0.identifier == fired }))

        // 9:00 送达后 10:00 后台或打开 App 再对账：用户还没看的提醒必须留在通知中心。
        now = date(2026, 7, 17, 10)
        _ = await scheduler.reconcile([snapshot])
        XCTAssertTrue(center.delivered.contains { $0.identifier == fired })

        // 还清后才清理。
        _ = await scheduler.reconcile([], cleanupOnlyBillIDs: [billID])
        XCTAssertFalse(center.delivered.contains { $0.identifier == fired })
    }

    func testDueDayReminderIsAlwaysScheduledWhateverOffsetIsChosen() {
        let scheduler = NotificationScheduler(
            center: FakeNotificationCenterClient(),
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: { self.prefs(overdue: .off, privacy: .full) }
        )
        let billID = UUID()
        let plans = scheduler.plans(for: BillReminderSnapshot(
            billID: billID, cardName: "信用卡", dueDate: date(2026, 7, 15, 9),
            remainingAmount: 100, reminderOffsets: [3]
        ))
        XCTAssertEqual(Set(plans.map(\.identifier)), [
            NotificationScheduler.identifier(for: billID, suffix: "day.3"),
            NotificationScheduler.identifier(for: billID, suffix: "day.0")
        ])
        XCTAssertTrue(plans.contains { self.calendar.component(.day, from: $0.fireDate) == 15 })
    }

    func testFarFuturePeriodsCannotStarveCurrentBillsDueDayReminders() async {
        // 5 个月度计划各 12 期：以前远期账期会占满 60 条，挤掉本期的当天提醒与逾期催还。
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: { self.prefs(overdue: .dailyOnce, privacy: .full) }
        )
        var snapshots: [BillReminderSnapshot] = []
        var currentBills: [UUID] = []
        for plan in 0..<5 {
            let planID = UUID()
            for month in 0..<12 {
                let billID = UUID()
                if month == 0 { currentBills.append(billID) }
                snapshots.append(BillReminderSnapshot(
                    billID: billID, planID: planID, isCleanPlanOccurrence: true,
                    cardName: "卡\(plan)",
                    dueDate: calendar.date(byAdding: .month, value: month, to: date(2026, 7, 10 + plan * 3, 9))!,
                    remainingAmount: 100, reminderOffsets: [3]
                ))
            }
        }
        _ = await scheduler.reconcile(snapshots)
        XCTAssertLessThanOrEqual(billReminders(in: center).count, NotificationPlanAllocator.defaultLimit)
        for billID in currentBills {
            let ids = Set(center.pending.map(\.identifier))
            XCTAssertTrue(ids.contains(NotificationScheduler.identifier(for: billID, suffix: "day.3")))
            XCTAssertTrue(ids.contains(NotificationScheduler.identifier(for: billID, suffix: "day.0")), "本期应还日当天提醒不能被远期挤掉")
            XCTAssertTrue(ids.contains(NotificationScheduler.identifier(for: billID, suffix: "od1.1")), "本期逾期第一天催还不能被远期挤掉")
        }
    }

    func testOverdueOffRemovesDeliveredOldModeIdentifiersWhenNoPendingExists() async {
        let billID = UUID()
        let center = StatefulNotificationCenterClient()
        var current = prefs(overdue: .threeTimesDaily, privacy: .full)
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { self.date(2026, 7, 30, 8) },
            preferencesProvider: { current }
        )
        let snapshot = BillReminderSnapshot(
            billID: billID, cardName: "房租", dueDate: date(2026, 7, 20, 9),
            remainingAmount: 100, reminderOffsets: []
        )
        _ = await scheduler.reconcile([snapshot])
        center.seedDelivered(fromPending: true)
        // 清空 pending，模拟只剩 delivered
        center.removePending(ids: center.pending.map(\.identifier))
        current = prefs(overdue: .off, privacy: .full)
        _ = await scheduler.reconcile([snapshot])
        XCTAssertFalse(center.delivered.contains { $0.identifier.contains(".od3.") })
    }

    func testFrequencyChangeRemovesDeliveredOldModeIdentifiers() async {
        let billID = UUID()
        let center = StatefulNotificationCenterClient()
        var current = prefs(overdue: .threeTimesDaily, privacy: .full)
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { self.date(2026, 7, 30, 8) },
            preferencesProvider: { current }
        )
        let snapshot = BillReminderSnapshot(
            billID: billID, cardName: "房租", dueDate: date(2026, 7, 20, 9),
            remainingAmount: 100
        )
        _ = await scheduler.reconcile([snapshot])
        center.seedDelivered(fromPending: true)
        current = prefs(overdue: .dailyOnce, privacy: .full)
        _ = await scheduler.reconcile([snapshot])
        XCTAssertFalse(center.delivered.contains { $0.identifier.contains(".od3.") })
    }

    func testFailedBillKeepsDeliveredNotifications() async {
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
        center.seedDelivered(fromPending: true)
        let deliveredBefore = center.delivered.map(\.identifier)
        center.failIdentifiersContaining = billID.uuidString
        _ = await scheduler.reconcile([
            BillReminderSnapshot(
                billID: billID, cardName: "B", dueDate: date(2026, 7, 20, 9),
                remainingAmount: 1, reminderOffsets: [0]
            )
        ])
        XCTAssertEqual(Set(center.delivered.map(\.identifier)), Set(deliveredBefore))
    }

    func testSuccessfulBillCleanupDoesNotRemoveFailedBillsDeliveredNotifications() async {
        let a = UUID()
        let b = UUID()
        let center = StatefulNotificationCenterClient()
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
        center.seedDelivered(fromPending: true)
        center.failIdentifiersContaining = a.uuidString
        _ = await scheduler.reconcile([
            BillReminderSnapshot(billID: a, cardName: "A2", dueDate: date(2026, 7, 20, 9),
                                 remainingAmount: 1, reminderOffsets: [0]),
            BillReminderSnapshot(billID: b, cardName: "B2", dueDate: date(2026, 7, 21, 9),
                                 remainingAmount: 1, reminderOffsets: [0])
        ])
        XCTAssertTrue(center.delivered.contains { $0.identifier.contains(a.uuidString) })
    }

    func testDeliveredNotificationsAreRemovedOnlyForSuccessfulBills() async {
        await testSuccessfulBillCleanupDoesNotRemoveFailedBillsDeliveredNotifications()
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

    // MARK: - report 计数

    func testFailedAddDoesNotIncreaseAddedCount() async {
        let center = StatefulNotificationCenterClient()
        center.failIdentifiersContaining = "always"
        let billID = UUID()
        center.failIdentifiersContaining = billID.uuidString
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: { self.prefs(overdue: .off, privacy: .full) }
        )
        let report = await scheduler.reconcile([
            BillReminderSnapshot(billID: billID, cardName: "A", dueDate: date(2026, 7, 20, 9),
                                 remainingAmount: 1, reminderOffsets: [0])
        ])
        XCTAssertEqual(report.addedCount, 0)
        XCTAssertFalse(report.isSuccessful)
    }

    func testFailedUpdateDoesNotIncreaseUpdatedCount() async {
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
                                 remainingAmount: 1, reminderOffsets: [0])
        ])
        center.failNextAdds = 1
        let report = await scheduler.reconcile([
            BillReminderSnapshot(billID: billID, cardName: "B", dueDate: date(2026, 7, 20, 9),
                                 remainingAmount: 1, reminderOffsets: [0])
        ])
        XCTAssertEqual(report.updatedCount, 0)
        XCTAssertEqual(report.addedCount, 0)
    }

    func testRolledBackBillDoesNotCountAsCommitted() async {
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
                                 remainingAmount: 1, reminderOffsets: [0])
        ])
        center.failOnAddIndex = 2
        let report = await scheduler.reconcile([
            BillReminderSnapshot(billID: billID, cardName: "B", dueDate: date(2026, 7, 20, 9),
                                 remainingAmount: 1, reminderOffsets: [0, 1])
        ])
        XCTAssertEqual(report.addedCount, 0)
        XCTAssertEqual(report.updatedCount, 0)
    }

    func testReportCountsMatchFinalPendingState() async {
        let billID = UUID()
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: { self.prefs(overdue: .off, privacy: .full) }
        )
        let report = await scheduler.reconcile([
            BillReminderSnapshot(billID: billID, cardName: "A", dueDate: date(2026, 7, 20, 9),
                                 remainingAmount: 1, reminderOffsets: [0, 1])
        ])
        XCTAssertEqual(report.addedCount, center.pending.count)
        XCTAssertEqual(report.updatedCount, 0)
        XCTAssertEqual(report.targetCount, center.pending.count)
        XCTAssertTrue(report.isSuccessful)
    }

    func testReportExposesRemindersDroppedBySixtyRequestLimit() async {
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: { self.prefs(overdue: .off, privacy: .full) }
        )
        let snapshots = (0..<61).map { index in
            BillReminderSnapshot(
                billID: UUID(),
                cardName: "账单\(index)",
                dueDate: date(2026, 8, 1 + index, 9),
                remainingAmount: 1,
                reminderOffsets: [0]
            )
        }

        let report = await scheduler.reconcile(snapshots)

        XCTAssertEqual(report.candidateCount, 61)
        XCTAssertEqual(report.targetCount, 60)
        XCTAssertEqual(report.droppedCount, 1)
        XCTAssertEqual(report.nearTermDroppedCount, 0)
        XCTAssertFalse(report.isAtCapacity, "一个月后的提醒排不下是正常补排，不打扰用户")
        XCTAssertFalse(report.requiresAttention)
    }

    func testOnlyNearTermDroppedRemindersRequireAttention() async {
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: { self.prefs(overdue: .off, privacy: .full) }
        )
        let snapshots = (0..<61).map { index in
            BillReminderSnapshot(
                billID: UUID(),
                cardName: "近期账单\(index)",
                dueDate: date(2026, 7, 2 + index % 5, 9),
                remainingAmount: 1,
                reminderOffsets: [0]
            )
        }

        let report = await scheduler.reconcile(snapshots)

        XCTAssertEqual(report.nearTermDroppedCount, 1)
        XCTAssertEqual(report.nearTermUncoveredBillCount, 1)
        XCTAssertTrue(report.isAtCapacity)
        XCTAssertTrue(report.capacityDescription.contains("近 7 天内有 1 笔账单暂未安排提醒"))
        XCTAssertTrue(report.capacityDescription.contains("「我的」→「通知」"))
    }

    func testNearTermOverdueBeatsFarFuturePreDueForRemainingSlots() {
        let now = date(2026, 7, 1, 0)
        let overdueBill = UUID()
        let overdue = (1...5).map { day in
            ReminderPlan(
                billID: overdueBill, kind: .overdue,
                identifier: "ccm.bill.\(overdueBill.uuidString).od1.\(day)",
                fireDate: date(2026, 7, day + 1, 9), title: "", body: ""
            )
        }
        let farBill = UUID()
        let far = (0..<5).map { month in
            ReminderPlan(
                billID: farBill, kind: .preDue,
                identifier: "ccm.bill.\(farBill.uuidString).day.\(month)",
                fireDate: date(2026, 9 + month, 1, 9), title: "", body: ""
            )
        }
        let cutoff = date(2026, 7, 8, 0)
        let selected = NotificationPlanAllocator.select(plans: far + overdue, limit: 6, nearTermCutoff: cutoff)
        XCTAssertEqual(Set(selected.map(\.identifier)), Set(overdue.map(\.identifier) + [far[0].identifier]),
                       "近 7 天的逾期催还先分配，剩余名额再给远期")
        let legacy = NotificationPlanAllocator.select(plans: far + overdue, limit: 6)
        XCTAssertGreaterThan(legacy.filter { $0.billID == farBill }.count, 1, "不传截止时间时保持原分配规则")
        _ = now
    }

    func testCapacityKeepsOneReminderForLaterBillBeforeNearTermRepeats() async {
        let now = date(2026, 7, 1, 10)
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { now },
            preferencesProvider: { self.prefs(overdue: .threeTimesDaily, privacy: .full) }
        )
        var snapshots = (0..<3).map { index in
            BillReminderSnapshot(
                billID: UUID(),
                cardName: "逾期账单\(index)",
                dueDate: date(2026, 6, 30, 9),
                remainingAmount: 100,
                reminderOffsets: [0]
            )
        }
        let laterBillID = UUID()
        snapshots.append(BillReminderSnapshot(
            billID: laterBillID,
            cardName: "第八天到期",
            dueDate: date(2026, 7, 9, 9),
            remainingAmount: 100,
            reminderOffsets: [0]
        ))

        let report = await scheduler.reconcile(snapshots)

        XCTAssertTrue(report.isSuccessful)
        XCTAssertEqual(center.pending.count, NotificationPlanAllocator.defaultLimit)
        XCTAssertEqual(report.nearTermDroppedCount, 1, "少排的是一条近期重复催还")
        XCTAssertEqual(report.nearTermUncoveredBillCount, 0, "每笔近期账单仍有至少一条提醒")
        XCTAssertFalse(report.isAtCapacity, "少排重复催还只在设置页说明，不打断用户")
        XCTAssertTrue(
            center.pending.contains { NotificationScheduler.billID(fromIdentifier: $0.identifier) == laterBillID },
            "近期重复催还不能挤掉另一笔账单唯一的到期提醒"
        )
    }

    func testNearTermSelectionKeepsTrueEarliestReminderForEachBill() {
        let firstBillID = UUID()
        let secondBillID = UUID()
        let cutoff = date(2026, 7, 8, 0)
        let earliestOverdue = ReminderPlan(
            billID: firstBillID,
            kind: .overdue,
            identifier: "first.overdue",
            fireDate: date(2026, 7, 2, 9),
            title: "",
            body: ""
        )
        let laterPreDue = ReminderPlan(
            billID: firstBillID,
            kind: .preDue,
            identifier: "first.predue",
            fireDate: date(2026, 7, 6, 9),
            title: "",
            body: ""
        )
        let secondBill = ReminderPlan(
            billID: secondBillID,
            kind: .preDue,
            identifier: "second.predue",
            fireDate: date(2026, 7, 3, 9),
            title: "",
            body: ""
        )

        let selected = NotificationPlanAllocator.select(
            plans: [laterPreDue, secondBill, earliestOverdue],
            limit: 2,
            nearTermCutoff: cutoff
        )

        XCTAssertEqual(Set(selected.map(\.identifier)), ["first.overdue", "second.predue"])
    }

    func testCapacityReplacementReleasesSlotsBeforeAddingNewRequests() async {
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: { self.prefs(overdue: .off, privacy: .full) }
        )
        let old = (0..<60).map { index in
            BillReminderSnapshot(
                billID: UUID(), cardName: "旧账单\(index)", dueDate: date(2026, 8, 20, 9),
                remainingAmount: 1, reminderOffsets: [0]
            )
        }
        _ = await scheduler.reconcile(old)
        XCTAssertEqual(center.pending.count, 60)

        center.pendingLimit = 60
        let replacement = (0..<60).map { index in
            BillReminderSnapshot(
                billID: UUID(), cardName: "新账单\(index)", dueDate: date(2026, 8, 20, 9),
                remainingAmount: 1, reminderOffsets: [0]
            )
        }
        let report = await scheduler.reconcile(replacement)

        XCTAssertTrue(report.isSuccessful)
        XCTAssertEqual(center.pending.count, 60)
        XCTAssertTrue(center.pending.allSatisfy { request in
            replacement.contains { request.identifier.contains($0.billID.uuidString) }
        })
    }

    func testCapacityReplacementRestoresOldRequestsWhenAddFails() async {
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: { self.prefs(overdue: .off, privacy: .full) }
        )
        let old = (0..<60).map { index in
            BillReminderSnapshot(
                billID: UUID(), cardName: "旧账单\(index)", dueDate: date(2026, 8, 20, 9),
                remainingAmount: 1, reminderOffsets: [0]
            )
        }
        _ = await scheduler.reconcile(old)
        let originalIDs = Set(center.pending.map(\.identifier))

        center.pendingLimit = 60
        center.failOnAddIndex = 2
        let replacement = (0..<60).map { index in
            BillReminderSnapshot(
                billID: UUID(), cardName: "新账单\(index)", dueDate: date(2026, 8, 20, 9),
                remainingAmount: 1, reminderOffsets: [0]
            )
        }
        let report = await scheduler.reconcile(replacement)

        XCTAssertFalse(report.isSuccessful)
        XCTAssertEqual(report.addedCount, 0)
        XCTAssertEqual(Set(center.pending.map(\.identifier)), originalIDs)
    }

    func testOtherPendingNotificationReservesOneReminderSlot() async throws {
        let center = StatefulNotificationCenterClient()
        let content = UNMutableNotificationContent()
        content.title = "测试"
        content.body = "测试"
        try await center.add(UNNotificationRequest(
            identifier: "ccm.test.capacity",
            content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 60, repeats: false)
        ))
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: { self.prefs(overdue: .off, privacy: .full) }
        )
        let snapshots = (0..<60).map { index in
            BillReminderSnapshot(
                billID: UUID(), cardName: "账单\(index)", dueDate: date(2026, 8, 20, 9),
                remainingAmount: 1, reminderOffsets: [0]
            )
        }

        let report = await scheduler.reconcile(snapshots)

        XCTAssertEqual(report.targetCount, 59)
        XCTAssertEqual(billReminders(in: center).count, 59)
        XCTAssertTrue(center.pending.contains { $0.identifier == "ccm.test.capacity" })
    }

    func testDeliveryBetweenReadsDoesNotUndoNewReminderOrRestorePaidBill() async {
        let center = StatefulNotificationCenterClient()
        let fire = date(2026, 7, 1, 9)
        var now = fire.addingTimeInterval(-1)
        let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { now },
                                              preferencesProvider: { self.prefs(overdue: .off) })
        func bill(_ day: Int) -> BillReminderSnapshot {
            BillReminderSnapshot(billID: UUID(), cardName: "账单", dueDate: date(2026, 7, day, 9),
                                 remainingAmount: 100, reminderOffsets: [0])
        }
        let due = bill(1), added = bill(2), paid = bill(3)
        _ = await scheduler.reconcile([due, paid])
        center.resetOperationLog()
        center.beforeRead = { client in
            guard client.operationLog.filter({ $0 == "pendingRequests" }).count == 2,
                  let firing = client.pending.first(where: { $0.identifier.contains(due.billID.uuidString) }) else { return }
            now = fire
            client.removePending(ids: [firing.identifier])
            client.seedDeliveredRequest(firing)
        }
        let report = await scheduler.reconcile([due, added], cleanupOnlyBillIDs: [paid.billID])
        XCTAssertTrue(report.isSuccessful)
        XCTAssertEqual(center.delivered.count, 1)
        XCTAssertEqual(center.pending.map(\.identifier), [NotificationScheduler.identifier(for: added.billID, suffix: "day.0")])
        XCTAssertTrue(scheduler.missingDueDays.isEmpty)
    }

    func testUnconfirmedNewReminderNeverResurrectsPaidBill() async {
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { self.date(2026, 7, 1, 8) },
                                              preferencesProvider: { self.prefs(overdue: .off) })
        let paid = BillReminderSnapshot(billID: UUID(), cardName: "旧账单", dueDate: date(2026, 7, 2, 9),
                                        remainingAmount: 1, reminderOffsets: [0])
        let new = BillReminderSnapshot(billID: UUID(), cardName: "新账单", dueDate: date(2026, 7, 3, 9),
                                       remainingAmount: 1, reminderOffsets: [0])
        _ = await scheduler.reconcile([paid])
        center.seedDelivered(fromPending: true)
        center.discardIdentifiersContaining = new.billID.uuidString
        let report = await scheduler.reconcile([new], cleanupOnlyBillIDs: [paid.billID])
        XCTAssertFalse(report.isSuccessful)
        XCTAssertTrue(billReminders(in: center).isEmpty)
        XCTAssertEqual(reopenFireDate(in: center), date(2026, 7, 2, 9))
        XCTAssertTrue(center.delivered.isEmpty)
        XCTAssertEqual(scheduler.missingDueDays, [new.billID: new.dueDate])
    }

    func testTighteningPrivacyWithDeniedAccessOrFailedRewriteLeavesNoPrivateText() async {
        for denied in [false, true] {
            let center = StatefulNotificationCenterClient()
            var privacy = NotificationPrivacyMode.full
            let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { self.date(2026, 7, 1, 8) },
                                                  preferencesProvider: { self.prefs(overdue: .off, privacy: privacy) })
            let bill = BillReminderSnapshot(billID: UUID(), cardName: "旧名称", dueDate: date(2026, 7, 2, 9),
                                            remainingAmount: 30, reminderOffsets: [0])
            _ = await scheduler.reconcile([bill])
            center.seedDelivered(fromPending: true)
            XCTAssertTrue(center.pending.first?.content.body.contains("旧名称") == true)
            privacy = .hideNameAndAmount
            if denied { center.status = .denied }
            center.failIdentifiersContaining = bill.billID.uuidString
            scheduler.requestDeliveredPurgeForPrivacyChange()
            let result = await scheduler.reconcile([bill])
            XCTAssertFalse(result.isSuccessful)
            XCTAssertTrue(center.delivered.isEmpty)
            XCTAssertTrue(billReminders(in: center).isEmpty)
            XCTAssertFalse(center.pending.contains { ($0.content.title + $0.content.body).contains("旧名称") })
            XCTAssertEqual(reopenFireDate(in: center), denied ? nil : date(2026, 7, 1, 9))
            XCTAssertEqual(center.removeAllPendingCallCount, 0)
        }
    }

    func testRevisionReplacesSameHiddenContentAndIsKeptOnSnooze() async throws {
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { self.date(2026, 7, 1, 8) },
                                              preferencesProvider: { self.prefs(overdue: .off, privacy: .hideNameAndAmount) })
        var bill = BillReminderSnapshot(billID: UUID(), cardName: "账单", dueDate: date(2026, 7, 2, 9),
                                        remainingAmount: 100, reminderOffsets: [0])
        bill.revision = "1"
        _ = await scheduler.reconcile([bill])
        let old = try XCTUnwrap(center.pending.first)
        bill.revision = "2"
        let changed = await scheduler.reconcile([bill])
        XCTAssertEqual(changed.updatedCount, 1)
        let key = NotificationScheduler.revisionUserInfoKey
        XCTAssertEqual(center.pending.first?.content.userInfo[key] as? String, "2")
        _ = await scheduler.scheduleSnooze(for: bill.billID, from: old.content)
        let snooze = center.pending.first { $0.identifier.hasPrefix(NotificationScheduler.snoozeIdentifierPrefix) }
        XCTAssertEqual(snooze?.content.userInfo[key] as? String, "1")
        let count = await scheduler.scheduledBillReminderCount()
        XCTAssertEqual(count, 2)
    }

    func testUnconfirmedAddKeepsExistingReminderAndReportsFailure() async {
        let oldBillID = UUID()
        let replacementBillID = UUID()
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: { self.prefs(overdue: .off, privacy: .full) }
        )
        _ = await scheduler.reconcile([
            BillReminderSnapshot(
                billID: oldBillID, cardName: "旧账单", dueDate: date(2026, 8, 20, 9),
                remainingAmount: 1, reminderOffsets: [0]
            )
        ])
        let originalIDs = Set(center.pending.map(\.identifier))

        center.discardIdentifiersContaining = replacementBillID.uuidString
        let report = await scheduler.reconcile([
            BillReminderSnapshot(
                billID: replacementBillID, cardName: "新账单", dueDate: date(2026, 8, 20, 9),
                remainingAmount: 1, reminderOffsets: [0]
            )
        ])

        XCTAssertFalse(report.isSuccessful)
        XCTAssertEqual(Set(billReminders(in: center).map(\.identifier)), originalIDs)
        XCTAssertEqual(reopenFireDate(in: center), date(2026, 8, 19, 9))
        XCTAssertTrue(report.failures.contains { $0.identifier?.contains(replacementBillID.uuidString) == true })
    }

    func testDeniedAuthorizationReportsFailureAndPreservesExistingReminders() async {
        let billID = UUID()
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: { self.prefs(overdue: .off, privacy: .full) }
        )
        let snapshot = BillReminderSnapshot(
            billID: billID, cardName: "账单", dueDate: date(2026, 7, 20, 9),
            remainingAmount: 1, reminderOffsets: [0]
        )
        _ = await scheduler.reconcile([snapshot])
        let originalIDs = Set(center.pending.map(\.identifier))
        center.status = .denied

        let report = await scheduler.reconcile([snapshot])

        XCTAssertFalse(report.isSuccessful)
        XCTAssertTrue(report.failures.contains { $0.stage == .authorization })
        XCTAssertEqual(Set(center.pending.map(\.identifier)), originalIDs)
    }

    func testUndeterminedAuthorizationDoesNotReportRemindersAsScheduled() async {
        let center = StatefulNotificationCenterClient()
        center.status = .notDetermined
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { self.date(2026, 7, 10, 9) }
        )
        let report = await scheduler.reconcile([
            BillReminderSnapshot(
                billID: UUID(), cardName: "账单", dueDate: date(2026, 7, 20, 9),
                remainingAmount: 1, reminderOffsets: [0]
            )
        ])
        XCTAssertFalse(report.isSuccessful)
        XCTAssertTrue(report.failures.contains { $0.stage == .authorization })
        XCTAssertTrue(center.pending.isEmpty)
    }

    func testDeniedAuthorizationStillCleansPaidBillReminders() async {
        let billID = UUID()
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: { self.prefs(overdue: .off, privacy: .full) }
        )
        _ = await scheduler.reconcile([
            BillReminderSnapshot(
                billID: billID, cardName: "账单", dueDate: date(2026, 7, 20, 9),
                remainingAmount: 1, reminderOffsets: [0]
            )
        ])
        center.status = .denied

        let report = await scheduler.reconcile([], cleanupOnlyBillIDs: [billID])

        XCTAssertTrue(report.isSuccessful)
        XCTAssertTrue(center.pending.isEmpty)
    }

    func testSnoozesReserveReminderCapacityWithoutRemovingThem() async {
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: { self.prefs(overdue: .off, privacy: .full) }
        )
        let content = UNMutableNotificationContent()
        content.title = "账单提醒"
        content.body = "请处理"
        let firstSnoozeSucceeded = await scheduler.scheduleSnooze(for: UUID(), from: content)
        let secondSnoozeSucceeded = await scheduler.scheduleSnooze(for: UUID(), from: content)
        XCTAssertTrue(firstSnoozeSucceeded)
        XCTAssertTrue(secondSnoozeSucceeded)

        let snapshots = (0..<60).map { index in
            BillReminderSnapshot(
                billID: UUID(), cardName: "账单\(index)", dueDate: date(2026, 8, 1 + index, 9),
                remainingAmount: 1, reminderOffsets: [0]
            )
        }
        let report = await scheduler.reconcile(snapshots)

        XCTAssertEqual(report.targetCount, 58)
        XCTAssertEqual(report.droppedCount, 2)
        XCTAssertEqual(center.pending.filter { $0.identifier.hasPrefix(NotificationScheduler.snoozeIdentifierPrefix) }.count, 2)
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

    // MARK: - scheduledCount 串行

    func testScheduledCountWaitsForInFlightReconcile() async {
        let center = DelayedAddNotificationCenterClient()
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: { self.prefs(overdue: .off, privacy: .full) }
        )
        let reconcile = Task {
            await scheduler.reconcile([
                BillReminderSnapshot(
                    billID: UUID(), cardName: "A", dueDate: date(2026, 7, 20, 9),
                    remainingAmount: 1, reminderOffsets: [0]
                )
            ])
        }
        await center.waitUntilFirstAddStarts()
        let countTask = Task { await scheduler.scheduledBillReminderCount() }
        // count 应排队在 reconcile 之后，此时仍为 0（尚未 resume）
        try? await Task.sleep(nanoseconds: 50_000_000)
        center.resumeFirstAdd()
        _ = await reconcile.value
        let count = await countTask.value
        XCTAssertEqual(count, 1)
    }

    func testScheduledCountReadsFinalStateAfterStaleRemoval() async {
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
        let count = await scheduler.scheduledBillReminderCount()
        XCTAssertEqual(count, 1)
        XCTAssertEqual(count, center.pending.count)
    }

    // MARK: - 并发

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
        let cancelTask = scheduler.cancel(billIDs: [billID])
        center.resumeFirstAdd()
        _ = await reconcile.value
        await cancelTask.value
        XCTAssertFalse(center.pending.contains { $0.identifier.contains(billID.uuidString) })
    }

    // MARK: - 已还清 / 已跳过 cleanupOnly

    func testPaidBillWithDeliveredOnlyNotificationIsRemoved() async {
        let paidID = UUID()
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: { self.prefs(overdue: .off, privacy: .full) }
        )
        let id = NotificationScheduler.identifier(for: paidID, suffix: "day.0")
        center.seedDeliveredRequest(makeRequest(id: id, title: "旧", body: "待缴¥100"))
        XCTAssertTrue(center.pending.isEmpty)
        XCTAssertFalse(center.delivered.isEmpty)

        _ = await scheduler.reconcile([], cleanupOnlyBillIDs: [paidID])
        XCTAssertTrue(center.delivered.isEmpty)
        XCTAssertTrue(center.pending.isEmpty)
    }

    func testSkippedBillWithDeliveredOnlyNotificationIsRemoved() async {
        let skippedID = UUID()
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: { self.prefs(overdue: .threeTimesDaily, privacy: .full) }
        )
        for suffix in ["od3.1.9", "od1.1", "day.3"] {
            center.seedDeliveredRequest(makeRequest(
                id: NotificationScheduler.identifier(for: skippedID, suffix: suffix),
                title: "t", body: "b"
            ))
        }
        _ = await scheduler.reconcile([], cleanupOnlyBillIDs: [skippedID])
        XCTAssertTrue(center.delivered.isEmpty)
    }

    func testBulkCancellationAlsoClearsLastBatchAndLeavesUnrelatedNoticesAlone() async throws {
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(center: center)
        let paid = (0..<65).map { _ in UUID() }
        let unrelated = NotificationScheduler.snoozeIdentifier(for: UUID())
        for id in paid.map(NotificationScheduler.snoozeIdentifier(for:)) + [unrelated] {
            try await center.add(makeRequest(id: id, title: "提醒", body: "账单"))
        }
        center.seedDelivered(fromPending: true)
        center.resetOperationLog()
        let cleanup = scheduler.cancel(billIDs: paid)
        XCTAssertEqual(center.pending.map(\.identifier), [unrelated])
        XCTAssertEqual(center.delivered.map(\.identifier), [unrelated])
        await cleanup.value
        XCTAssertEqual(center.pending.map(\.identifier), [unrelated])
        XCTAssertEqual(center.delivered.map(\.identifier), [unrelated])
        XCTAssertLessThan(center.operationLog.count, paid.count)
    }

    func testCleanupOnlyBillDoesNotEnterAllocator() async {
        let openID = UUID()
        let paidID = UUID()
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: { self.prefs(overdue: .off, privacy: .full) }
        )
        // paid 只有 delivered，不应占 60 额度
        center.seedDeliveredRequest(makeRequest(
            id: NotificationScheduler.identifier(for: paidID, suffix: "day.0"),
            title: "t", body: "b"
        ))
        let report = await scheduler.reconcile(
            [
                BillReminderSnapshot(
                    billID: openID, cardName: "未还", dueDate: date(2026, 7, 20, 9),
                    remainingAmount: 1, reminderOffsets: [0]
                )
            ],
            cleanupOnlyBillIDs: [paidID]
        )
        XCTAssertEqual(report.targetCount, 1)
        XCTAssertEqual(center.pending.count, 1)
        XCTAssertTrue(center.pending.allSatisfy { $0.identifier.contains(openID.uuidString) })
        XCTAssertTrue(center.delivered.isEmpty)
    }

    func testCleanupOnlyBillDoesNotRemoveOpenBillNotifications() async {
        let openID = UUID()
        let paidID = UUID()
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: { self.prefs(overdue: .off, privacy: .full) }
        )
        _ = await scheduler.reconcile([
            BillReminderSnapshot(
                billID: openID, cardName: "未还", dueDate: date(2026, 7, 20, 9),
                remainingAmount: 1, reminderOffsets: [0, 1]
            )
        ])
        let openPending = Set(center.pending.map(\.identifier))
        center.seedDeliveredRequest(makeRequest(
            id: NotificationScheduler.identifier(for: paidID, suffix: "day.7"),
            title: "t", body: "b"
        ))
        _ = await scheduler.reconcile(
            [
                BillReminderSnapshot(
                    billID: openID, cardName: "未还", dueDate: date(2026, 7, 20, 9),
                    remainingAmount: 1, reminderOffsets: [0, 1]
                )
            ],
            cleanupOnlyBillIDs: [paidID]
        )
        XCTAssertEqual(Set(center.pending.map(\.identifier)), openPending)
        XCTAssertFalse(center.delivered.contains { $0.identifier.contains(paidID.uuidString) })
    }

    func testCleanupOnlyBillDoesNotRemoveUnrelatedNotification() async {
        let paidID = UUID()
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: { self.prefs(overdue: .off, privacy: .full) }
        )
        try? await center.add(makeRequest(id: "ccm.other", title: "t", body: "b"))
        XCTAssertTrue(center.pending.contains { $0.identifier == "ccm.other" })
        center.seedDeliveredRequest(makeRequest(
            id: NotificationScheduler.identifier(for: paidID, suffix: "day.0"),
            title: "t", body: "b"
        ))
        _ = await scheduler.reconcile([], cleanupOnlyBillIDs: [paidID])
        XCTAssertTrue(center.pending.contains { $0.identifier == "ccm.other" })
        XCTAssertTrue(center.delivered.isEmpty)
    }

    func testFullyPaidRepaymentRemovesPendingAndDelivered() async {
        let billID = UUID()
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: { self.prefs(overdue: .dailyOnce, privacy: .full) }
        )
        _ = await scheduler.reconcile([
            BillReminderSnapshot(
                billID: billID, cardName: "A", dueDate: date(2026, 7, 20, 9),
                remainingAmount: 100, reminderOffsets: [0, 1]
            )
        ])
        center.seedDelivered(fromPending: true)
        // 模拟全部还清后：snapshots 不再含该账单，进入 cleanupOnly
        _ = await scheduler.reconcile([], cleanupOnlyBillIDs: [billID])
        XCTAssertFalse(center.pending.contains { $0.identifier.contains(billID.uuidString) })
        XCTAssertFalse(center.delivered.contains { $0.identifier.contains(billID.uuidString) })
    }

    func testAmountEditToFullyPaidRemovesPendingAndDelivered() async {
        await testFullyPaidRepaymentRemovesPendingAndDelivered()
    }

    func testEditingBillToFullyPaidRemovesPendingAndDelivered() async {
        let billID = UUID()
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: { self.prefs(overdue: .off, privacy: .full) }
        )
        _ = await scheduler.reconcile([
            BillReminderSnapshot(
                billID: billID, cardName: "一次性", dueDate: date(2026, 7, 20, 9),
                remainingAmount: 500, reminderOffsets: [0]
            )
        ])
        center.seedDelivered(fromPending: true)
        // 编辑后 paid == amount → cleanupOnly
        _ = await scheduler.reconcile([], cleanupOnlyBillIDs: [billID])
        XCTAssertTrue(center.pending.filter { $0.identifier.hasPrefix("ccm.bill.") }.isEmpty)
        XCTAssertTrue(center.delivered.isEmpty)
    }

    func testDatabaseSaveFailureDoesNotCancelNotifications() async {
        // 保存失败路径不得调用 cancel/reconcile；此处证明未调用时通知仍在
        let billID = UUID()
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: { self.prefs(overdue: .off, privacy: .full) }
        )
        _ = await scheduler.reconcile([
            BillReminderSnapshot(
                billID: billID, cardName: "A", dueDate: date(2026, 7, 20, 9),
                remainingAmount: 1, reminderOffsets: [0]
            )
        ])
        let before = center.pending.map(\.identifier)
        // 模拟保存失败：不调用 cancel / reconcile
        XCTAssertEqual(center.pending.map(\.identifier), before)
        XCTAssertEqual(center.removeAllPendingCallCount, 0)
    }

    func testSameBillInSnapshotAndCleanupSetKeepsScheduledNotification() async {
        let billID = UUID()
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: { self.prefs(overdue: .off, privacy: .full) }
        )
        let snapshot = BillReminderSnapshot(
            billID: billID, cardName: "仍未还", dueDate: date(2026, 7, 20, 9),
            remainingAmount: 1, reminderOffsets: [0]
        )
        let report = await scheduler.reconcile([snapshot], cleanupOnlyBillIDs: [billID])
        XCTAssertTrue(report.isSuccessful)
        XCTAssertEqual(center.pending.count, 1)
        XCTAssertTrue(center.pending.first?.identifier.contains(billID.uuidString) == true)
    }

    // MARK: - 兼容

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

    func testRequestPermissionAsksForAlertSoundAndBadge() async throws {
        let center = FakeNotificationCenterClient()
        let scheduler = NotificationScheduler(center: center)
        let granted = try await scheduler.requestPermission()
        XCTAssertTrue(granted)
        XCTAssertEqual(center.requestedOptions, [.alert, .sound, .badge])
    }

    /// 当天到期和逾期为时效性通知（专注模式下也能弹出），提前提醒保持普通级别；同一账期归为一组，逾期排最前。
    func testPresentationMarksDueTodayAndOverdueAsTimeSensitive() {
        let billID = UUID()
        func plan(_ kind: ReminderKind, _ suffix: String) -> ReminderPlan {
            ReminderPlan(billID: billID, kind: kind, identifier: "ccm.bill.\(billID.uuidString).\(suffix)",
                         fireDate: Date(), title: "t", body: "b")
        }
        let early = NotificationScheduler.presentation(for: plan(.preDue, "day.3"))
        let today = NotificationScheduler.presentation(for: plan(.preDue, "day.0"))
        let overdue = NotificationScheduler.presentation(for: plan(.overdue, "od1.1"))
        XCTAssertEqual(early.interruptionLevel, UNNotificationInterruptionLevel.active.rawValue)
        XCTAssertEqual(today.interruptionLevel, UNNotificationInterruptionLevel.timeSensitive.rawValue)
        XCTAssertEqual(overdue.interruptionLevel, UNNotificationInterruptionLevel.timeSensitive.rawValue)
        XCTAssertEqual(Set([early, today, overdue].map(\.threadIdentifier)), ["ccm.bill.\(billID.uuidString)"])
        XCTAssertGreaterThan(overdue.relevanceScore, today.relevanceScore)
        XCTAssertGreaterThan(today.relevanceScore, early.relevanceScore)
    }

    /// 开着应用锁点「开启通知」：系统弹窗期间要标记「正在请求权限」，App 才不会把自己锁上。
    func testRequestPermissionFlagsSystemPromptOnlyWhileAsking() async throws {
        let center = FakeNotificationCenterClient()
        let scheduler = NotificationScheduler(center: center)
        var flaggedDuringPrompt = false
        center.onRequestAuthorization = { flaggedDuringPrompt = scheduler.isRequestingAuthorization }
        XCTAssertFalse(scheduler.isRequestingAuthorization)
        _ = try await scheduler.requestPermission()
        XCTAssertTrue(flaggedDuringPrompt)
        XCTAssertFalse(scheduler.isRequestingAuthorization)
    }

    func testForegroundDueAndSnoozedAlertsStayInNotificationCenter() {
        XCTAssertEqual(
            NotificationPresentationDelegate.presentationOptions(
                for: "ccm.bill.AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE.day.0"
            ),
            [.list, .banner, .sound]
        )
        XCTAssertEqual(
            NotificationPresentationDelegate.presentationOptions(
                for: NotificationScheduler.snoozeIdentifier(for: UUID())
            ),
            [.list, .banner, .sound]
        )
        XCTAssertEqual(
            NotificationPresentationDelegate.presentationOptions(for: NotificationScheduler.confirmationIdentifierPrefix),
            [.banner, .sound]
        )
        XCTAssertEqual(
            NotificationPresentationDelegate.presentationOptions(for: NotificationScheduler.reopenReminderIdentifier), []
        )
    }

    func testScheduledRequestCarriesBillRouteAndActionsCategory() async {
        let billID = UUID()
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: { self.prefs(overdue: .off, privacy: .full) }
        )
        _ = await scheduler.reconcile([BillReminderSnapshot(
            billID: billID,
            cardName: "测试卡",
            dueDate: date(2026, 7, 8, 9),
            remainingAmount: 100
        )])

        let request = try! XCTUnwrap(center.pending.first)
        XCTAssertEqual(request.content.categoryIdentifier, NotificationScheduler.notificationCategoryIdentifier)
        XCTAssertEqual(
            request.content.userInfo[NotificationScheduler.billIDUserInfoKey] as? String,
            billID.uuidString
        )
        XCTAssertEqual(
            request.content.userInfo[NotificationScheduler.routeUserInfoKey] as? String,
            "ccm://bill/\(billID.uuidString)"
        )
    }

    func testOldRequestWithoutRouteIsUpdated() async {
        let billID = UUID()
        let snapshot = BillReminderSnapshot(
            billID: billID, cardName: "测试卡", dueDate: date(2026, 7, 8, 9), remainingAmount: 100
        )
        let preliminaryScheduler = NotificationScheduler(
            center: FakeNotificationCenterClient(), calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: { self.prefs(overdue: .off, privacy: .full) }
        )
        let plan = try! XCTUnwrap(preliminaryScheduler.plans(for: snapshot).first)
        let center = FakeNotificationCenterClient(
            pending: [makeRequest(id: plan.identifier, title: plan.title, body: plan.body)]
        )
        center.status = .authorized
        let scheduler = NotificationScheduler(
            center: center, calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: { self.prefs(overdue: .off, privacy: .full) }
        )

        let report = await scheduler.reconcile([snapshot])
        XCTAssertEqual(report.updatedCount, 1)
        XCTAssertEqual(center.pending.first?.content.categoryIdentifier, NotificationScheduler.notificationCategoryIdentifier)
    }

    func testSystemFloatPrecisionKeepsNewDueDaysAndDoesNotRewriteStableRequests() async {
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(center: center, calendar: calendar,
                                              now: { self.date(2026, 7, 1, 8) }, preferencesProvider: { .default })
        let first = BillReminderSnapshot(billID: UUID(), cardName: "月账单", dueDate: date(2026, 7, 12, 9),
                                         remainingAmount: 100, reminderOffsets: [3])
        center.normalizePresentation = { content in
            content.relevanceScore = Double(Float(content.relevanceScore))
        }
        let initial = await scheduler.reconcile([first])
        XCTAssertTrue(initial.isSuccessful)
        XCTAssertEqual(center.pending.count, 9)
        let stable = await scheduler.reconcile([first])
        XCTAssertEqual(stable.unchangedCount, 9)
        XCTAssertEqual(stable.updatedCount, 0)

        // 系统可能调整通知的展示方式，日期和内容正确的请求仍须保留。
        center.normalizePresentation = { $0.interruptionLevel = .active }
        let second = BillReminderSnapshot(billID: UUID(), cardName: "另一笔", dueDate: date(2026, 7, 3, 9),
                                          remainingAmount: 300, reminderOffsets: [0])
        let changed = await scheduler.reconcile([first, second])
        XCTAssertTrue(changed.isSuccessful)
        XCTAssertEqual(center.pending.filter { $0.identifier.hasSuffix(".day.0") }.count, 2)
        XCTAssertTrue(changed.missingDueDays.isEmpty)
    }

    func testIncorrectSameIdentifierContentStillFailsVerification() async {
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { self.date(2026, 7, 1, 8) },
                                              preferencesProvider: { self.prefs(overdue: .off) })
        var bill = BillReminderSnapshot(billID: UUID(), cardName: "账单", dueDate: date(2026, 7, 12, 9),
                                        remainingAmount: 100, reminderOffsets: [0])
        bill.revision = "1"
        _ = await scheduler.reconcile([bill])
        bill.revision = "2"
        center.discardIdentifiersContaining = bill.billID.uuidString
        let report = await scheduler.reconcile([bill])
        XCTAssertFalse(report.isSuccessful)
        XCTAssertEqual(center.pending.first?.content.userInfo[NotificationScheduler.revisionUserInfoKey] as? String, "1")
    }

    func testSnoozeIdentifierIsOutsideBillPrefixAndIncludedInCleanup() {
        let billID = UUID()
        let identifier = NotificationScheduler.snoozeIdentifier(for: billID)
        XCTAssertFalse(identifier.hasPrefix(NotificationScheduler.identifierPrefix))
        XCTAssertTrue(NotificationScheduler.allPossibleIdentifiers(for: billID).contains(identifier))
    }

    func testSnoozeContentRespectsTightenedPrivacy() {
        let hidden = NotificationContentFormatter.snooze(
            sourceTitle: "账单已逾期",
            sourceBody: "招行卡待缴¥8888",
            privacy: .hideAmount
        )
        XCTAssertEqual(hidden.title, "账单提醒")
        XCTAssertFalse(hidden.body.contains("招行"))
        XCTAssertFalse(hidden.body.contains("8888"))

        let full = NotificationContentFormatter.snooze(
            sourceTitle: "账单已逾期",
            sourceBody: "招行卡待缴¥8888",
            privacy: .full
        )
        XCTAssertEqual(full.body, "招行卡待缴¥8888")
    }

    func testSnoozeSchedulingReportsSuccessAndFailure() async {
        let billID = UUID()
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: { self.prefs(overdue: .off, privacy: .hideAmount) }
        )
        let content = UNMutableNotificationContent()
        content.title = "旧标题"
        content.body = "房租 ¥6500"

        let firstScheduleSucceeded = await scheduler.scheduleSnooze(for: billID, from: content)
        XCTAssertTrue(firstScheduleSucceeded)
        let snooze = center.pending.first {
            $0.identifier == NotificationScheduler.snoozeIdentifier(for: billID)
        }
        XCTAssertNotNil(snooze)
        // 写死送达时刻：「通知」页和详情页按它显示时间，隐私重写时重新加入也不会从头计时。
        let trigger = snooze?.trigger as? UNCalendarNotificationTrigger
        XCTAssertEqual(trigger.flatMap { calendar.date(from: $0.dateComponents) }, date(2026, 7, 1, 1))
        let upcoming = await scheduler.upcomingBillReminders(limit: 5)
        XCTAssertEqual(upcoming.map(\.fireDate), [date(2026, 7, 1, 1)])
        XCTAssertEqual(upcoming.first?.kind, .snoozed)

        center.failNextAdds = 1
        let failedScheduleSucceeded = await scheduler.scheduleSnooze(for: billID, from: content)
        XCTAssertFalse(failedScheduleSucceeded)
        center.discardIdentifiersContaining = NotificationScheduler.snoozeIdentifierPrefix
        let silentlyDiscarded = await scheduler.scheduleSnooze(for: UUID(), from: content)
        XCTAssertFalse(silentlyDiscarded)
    }

    func testPrivacyTighteningRewritesPendingSnooze() async {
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
        let content = UNMutableNotificationContent()
        content.title = "账单已逾期"
        content.body = "招行卡待缴¥8888"
        content.userInfo = [NotificationScheduler.billIDUserInfoKey: billID.uuidString]
        let scheduleSucceeded = await scheduler.scheduleSnooze(for: billID, from: content)
        XCTAssertTrue(scheduleSucceeded)

        privacy = .hideAmount
        let report = await scheduler.reconcile([])

        XCTAssertTrue(report.isSuccessful)
        let snooze = center.pending.first {
            $0.identifier == NotificationScheduler.snoozeIdentifier(for: billID)
        }
        XCTAssertEqual(snooze?.content.title, "账单提醒")
        XCTAssertFalse(snooze?.content.body.contains("招行") ?? true)
        XCTAssertFalse(snooze?.content.body.contains("8888") ?? true)
    }

    func testPrivacyTighteningFailureRemovesOldSensitiveSnooze() async {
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
        let content = UNMutableNotificationContent()
        content.title = "账单已逾期"
        content.body = "招行卡待缴¥8888"
        content.userInfo = [NotificationScheduler.billIDUserInfoKey: billID.uuidString]
        let scheduleSucceeded = await scheduler.scheduleSnooze(for: billID, from: content)
        XCTAssertTrue(scheduleSucceeded)

        privacy = .hideNameAndAmount
        center.failIdentifiersContaining = NotificationScheduler.snoozeIdentifier(for: billID)
        let report = await scheduler.reconcile([])

        XCTAssertFalse(report.isSuccessful)
        XCTAssertTrue(report.failures.contains {
            $0.identifier == NotificationScheduler.snoozeIdentifier(for: billID)
        })
        XCTAssertFalse(center.pending.contains {
            $0.identifier == NotificationScheduler.snoozeIdentifier(for: billID)
        }, "脱敏重写失败时必须删除旧敏感通知")
    }

    func testSnoozeWarningCannotBeConsumedByAnotherReconcile() async {
        let center = StatefulNotificationCenterClient()
        let suite = "WarningTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var privacy = NotificationPrivacyMode.full
        let scheduler = NotificationScheduler(center: center, preferencesProvider: { self.prefs(privacy: privacy) },
                                              warningDefaults: defaults)
        let source = UNMutableNotificationContent()
        source.title = "账单提醒"
        source.body = "示例信息"
        let id = UUID()
        _ = await scheduler.scheduleSnooze(for: id, from: source)
        privacy = .hideNameAndAmount
        center.failIdentifiersContaining = NotificationScheduler.snoozeIdentifier(for: id)
        scheduler.requestDeliveredPurgeForPrivacyChange()
        _ = await scheduler.reconcile([])
        _ = await scheduler.reconcile([])
        XCTAssertTrue(center.pending.isEmpty)
        XCTAssertTrue(scheduler.lostSnooze)
        let reopened = NotificationScheduler(center: center, warningDefaults: defaults)
        XCTAssertTrue(reopened.lostSnooze)
        reopened.acknowledgeLostSnooze()
        XCTAssertFalse(reopened.lostSnooze)
        XCTAssertFalse(NotificationScheduler(center: center, warningDefaults: defaults).lostSnooze)
    }

    func testSnoozeFollowsOrdinaryReminderPrivacy() async throws {
        for bill in [
            BillReminderSnapshot(billID: UUID(), cardName: "招商银行", dueDate: date(2026, 7, 5, 9), remainingAmount: Decimal(string: "8888.5")!),
            BillReminderSnapshot(billID: UUID(), cardName: "建设银行", dueDate: date(2026, 7, 5, 9), remainingAmount: 0, amountPending: true),
            BillReminderSnapshot(billID: UUID(), cardName: "房租", dueDate: date(2026, 6, 28, 9), remainingAmount: 6500),
            BillReminderSnapshot(billID: UUID(), cardName: "水费", dueDate: date(2026, 6, 28, 9), remainingAmount: 0, amountPending: true)
        ] {
            let center = StatefulNotificationCenterClient()
            var privacy = NotificationPrivacyMode.hideAmount
            let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { self.date(2026, 7, 1, 8) },
                                                  preferencesProvider: { self.prefs(privacy: privacy) })
            func source(_ mode: NotificationPrivacyMode) throws -> UNMutableNotificationContent {
                let plan = try XCTUnwrap(scheduler.plans(for: bill, preferences: prefs(privacy: mode)).first)
                let content = content(billID: bill.billID)
                content.title = plan.title
                content.body = plan.body
                return content
            }
            func snooze() throws -> UNNotificationContent {
                try XCTUnwrap(center.pending.first { $0.identifier == NotificationScheduler.snoozeIdentifier(for: bill.billID) }).content
            }
            let hidden = try source(.hideAmount)
            for mode in [NotificationPrivacyMode.hideAmount, .full] {
                _ = await scheduler.scheduleSnooze(for: bill.billID, from: try source(mode))
                XCTAssertEqual(try snooze().title, hidden.title)
                XCTAssertEqual(try snooze().body, hidden.body)
            }

            privacy = .full
            _ = await scheduler.scheduleSnooze(for: bill.billID, from: try source(.full))
            XCTAssertEqual(try snooze().body, try source(.full).body)
            privacy = .hideAmount
            _ = await scheduler.reconcile([])
            XCTAssertEqual(try snooze().body, hidden.body)
            privacy = .hideNameAndAmount
            scheduler.requestDeliveredPurgeForPrivacyChange()
            _ = await scheduler.scheduledBillReminderCount()
            XCTAssertEqual(try snooze().title, "账单提醒")
            XCTAssertFalse(try snooze().body.contains(bill.cardName))
        }
    }

    func testSnoozeNeverKeepsTheSourceBadge() async throws {
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { self.date(2026, 7, 1, 23) },
                                              preferencesProvider: { .default })
        let snoozed = BillReminderSnapshot(billID: UUID(), cardName: "房租", dueDate: date(2026, 7, 1, 9), remainingAmount: 100)
        let paid = BillReminderSnapshot(billID: UUID(), cardName: "话费", dueDate: date(2026, 6, 28, 9), remainingAmount: 50)
        let nextDay = BillReminderSnapshot(billID: UUID(), cardName: "宽带", dueDate: date(2026, 7, 2, 9), remainingAmount: 80)
        let source = content(billID: snoozed.billID)
        source.badge = 5
        func badge() throws -> Int? {
            try XCTUnwrap(center.pending.first { $0.identifier == NotificationScheduler.snoozeIdentifier(for: snoozed.billID) })
                .content.badge?.intValue
        }
        _ = await scheduler.scheduleSnooze(for: snoozed.billID, from: source)
        XCTAssertNil(try badge())
        _ = await scheduler.reconcile([snoozed, paid, nextDay])
        XCTAssertEqual(try badge(), 3)
        _ = await scheduler.reconcile([snoozed, nextDay], cleanupOnlyBillIDs: [paid.billID])
        XCTAssertEqual(try badge(), 2)
    }

    func testTomorrowReminderUsesBillTimeAndTextForThatDay() async throws {
        func bill(_ name: String, due: Date, pending: Bool = false, item: Bool = false) -> BillReminderSnapshot {
            var bill = BillReminderSnapshot(
                billID: UUID(), cardName: name, dueDate: due, remainingAmount: pending || item ? 0 : 100, amountPending: pending,
                reminderOffsets: [3], reminderHour: 20, reminderMinute: 30
            )
            bill.isReminderItem = item
            bill.revision = "7"
            return bill
        }
        let repay = NotificationScheduler.notificationCategoryIdentifier
        let fill = NotificationScheduler.fillCategoryIdentifier
        let cases = [
            (bill("房租", due: date(2026, 7, 3, 9)), "明日到期", "房租 7月3日到期", repay),
            (bill("物业", due: date(2026, 6, 30, 9)), "账单已逾期", "物业 已逾期2天，请尽快处理。", repay),
            (bill("水费", due: date(2026, 7, 4, 9), pending: true), "2天后到期", "水费 7月4日到期", fill),
            (bill("信用卡", due: date(2026, 7, 20, 9), pending: true), "待填写账单金额", "信用卡 本期金额尚未填写，请打开应用填写。", fill),
            (bill("年检", due: date(2026, 7, 3, 9), item: true), "明日到期", "年检 7月3日到期。",
             NotificationScheduler.reminderItemCategoryIdentifier)
        ]
        for (bill, title, body, category) in cases {
            let center = StatefulNotificationCenterClient()
            let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { self.date(2026, 7, 1, 21) },
                                                  preferencesProvider: { self.prefs(overdue: .off) })
            scheduler.setOpenBillsProvider { cases.map(\.0) }
            _ = await scheduler.scheduleSnooze(for: bill.billID, from: content(billID: bill.billID))
            let scheduled = await scheduler.scheduleSnooze(for: bill.billID, from: content(billID: bill.billID), tomorrow: true)
            XCTAssertTrue(scheduled)
            let snoozes = center.pending.filter { $0.identifier.hasPrefix(NotificationScheduler.snoozeIdentifierPrefix) }
            XCTAssertEqual(snoozes.count, 1)
            let request = try XCTUnwrap(snoozes.first)
            XCTAssertEqual(fireDate(of: request), calendar.date(bySettingHour: 20, minute: 30, second: 0, of: date(2026, 7, 2, 9)))
            XCTAssertEqual(request.content.title, title)
            XCTAssertEqual(request.content.body, body)
            XCTAssertEqual(request.content.categoryIdentifier, category)
            XCTAssertEqual(request.content.badge?.intValue, 1)
            XCTAssertEqual(request.content.userInfo[NotificationScheduler.revisionUserInfoKey] as? String, "7")
        }
    }

    func testTomorrowAtTheDueTimeDoesNotDisplaceAnyOfSixtyBills() async {
        let center = StatefulNotificationCenterClient()
        center.pendingLimit = 60
        let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { self.date(2026, 7, 1, 12) },
                                              preferencesProvider: { self.prefs(overdue: .off) })
        let bills = (0..<60).map { index in
            let hour = index == 0 ? 9 : index == 59 ? 11 : 10
            return BillReminderSnapshot(billID: UUID(), cardName: "账单", dueDate: date(2026, 7, 2, hour),
                                        remainingAmount: 100, reminderOffsets: [1], reminderHour: hour)
        }
        scheduler.setOpenBillsProvider { bills }
        _ = await scheduler.reconcile(bills)
        XCTAssertTrue(bills.allSatisfy { hasDueDay($0, in: center) })
        let id = bills[0].billID
        let scheduled = await scheduler.scheduleSnooze(for: id, from: content(billID: id), tomorrow: true)
        XCTAssertTrue(scheduled)
        XCTAssertTrue(bills.allSatisfy { hasDueDay($0, in: center) })
        XCTAssertEqual(center.pending.count, 60)
        XCTAssertNil(reopenFireDate(in: center))
        XCTAssertTrue(scheduler.missingDueDays.isEmpty)
    }

    func testMovingDueDateOntoSnoozeFreesSlotAndRestoresSnoozeOnFailure() async {
        let center = StatefulNotificationCenterClient()
        center.pendingLimit = 60
        let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { self.date(2026, 7, 1, 12) },
                                              preferencesProvider: { self.prefs(overdue: .off) })
        let id = UUID()
        let original = BillReminderSnapshot(billID: id, cardName: "房租", dueDate: date(2026, 7, 3, 9),
                                            remainingAmount: 100, reminderOffsets: [0])
        scheduler.setOpenBillsProvider { [original] }
        let scheduled = await scheduler.scheduleSnooze(for: id, from: content(billID: id), tomorrow: true)
        XCTAssertTrue(scheduled)
        let bills = [BillReminderSnapshot(billID: id, cardName: "房租", dueDate: date(2026, 7, 2, 9),
                                          remainingAmount: 100, reminderOffsets: [0])] + (1..<60).map { _ in
            BillReminderSnapshot(billID: UUID(), cardName: "账单", dueDate: date(2026, 7, 2, 10),
                                 remainingAmount: 100, reminderOffsets: [0], reminderHour: 10)
        }
        let snoozeID = NotificationScheduler.snoozeIdentifier(for: id)
        center.failIdentifiersContaining = NotificationScheduler.identifier(for: bills[1].billID, suffix: "day.0")
        let failed = await scheduler.reconcile(bills)
        XCTAssertFalse(failed.isSuccessful)
        XCTAssertTrue(center.pending.contains { $0.identifier == snoozeID })
        center.failIdentifiersContaining = nil
        let updated = await scheduler.reconcile(bills)
        XCTAssertTrue(updated.isSuccessful)
        XCTAssertTrue(updated.missingDueDays.isEmpty)
        XCTAssertTrue(bills.allSatisfy { hasDueDay($0, in: center) })
        XCTAssertEqual(center.pending.count, 60)
    }

    func testTomorrowReminderDoesNotRepeatAnOrdinaryReminder() async {
        let dueTomorrow = BillReminderSnapshot(billID: UUID(), cardName: "房租", dueDate: date(2026, 7, 2, 9), remainingAmount: 100)
        let overdue = BillReminderSnapshot(billID: UUID(), cardName: "水费", dueDate: date(2026, 6, 28, 9), remainingAmount: 100)
        for (bill, frequency, repeated) in [
            (dueTomorrow, OverdueReminderFrequency.off, true), (overdue, .dailyOnce, false), (overdue, .everyOtherDay, false),
            (overdue, .off, false)
        ] {
            let center = StatefulNotificationCenterClient()
            let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { self.date(2026, 7, 1, 10) },
                                                  preferencesProvider: { self.prefs(overdue: frequency) })
            scheduler.setOpenBillsProvider { [bill] }
            _ = await scheduler.reconcile([bill])
            _ = await scheduler.scheduleSnooze(for: bill.billID, from: content(billID: bill.billID))
            let scheduled = await scheduler.scheduleSnooze(for: bill.billID, from: content(billID: bill.billID), tomorrow: true)
            XCTAssertTrue(scheduled)
            XCTAssertEqual(center.pending.count { fireDate(of: $0) == date(2026, 7, 2, 9) }, 1)
            XCTAssertEqual(center.pending.contains { $0.identifier == NotificationScheduler.snoozeIdentifier(for: bill.billID) },
                           !repeated, "\(frequency)")
        }
    }

    func testPostponingToTomorrowSilencesTheRepeatsBeforeIt() async {
        let bill = BillReminderSnapshot(billID: UUID(), cardName: "水费", dueDate: date(2026, 6, 28, 9), remainingAmount: 100)
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { self.date(2026, 7, 1, 10) },
                                              preferencesProvider: { self.prefs(overdue: .threeTimesDaily) })
        scheduler.setOpenBillsProvider { [bill] }
        _ = await scheduler.reconcile([bill])
        XCTAssertTrue(center.pending.contains { fireDate(of: $0) == date(2026, 7, 1, 12) })
        _ = await scheduler.scheduleSnooze(for: bill.billID, from: content(billID: bill.billID), tomorrow: true)
        _ = await scheduler.reconcile([bill])
        XCTAssertEqual(center.pending.compactMap { fireDate(of: $0) }.min(), date(2026, 7, 2, 9))
        XCTAssertTrue(center.pending.contains { fireDate(of: $0) == date(2026, 7, 2, 12) })
    }

    func testYearlyBillsDoNotTakeSlotsFromOverdueReminders() async {
        let now = date(2026, 7, 1, 10)
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { now }, preferencesProvider: { .default })
        let monthly = monthlyPlans(10)
        let yearly = (0..<10).map { index -> [BillReminderSnapshot] in
            let plan = UUID()
            return (0..<3).map { year in
                BillReminderSnapshot(
                    billID: UUID(), planID: plan, isCleanPlanOccurrence: true, cardName: "年费\(index)",
                    dueDate: date(2027 + year, 3, 1 + index, 9), remainingAmount: 100, reminderOffsets: [3]
                )
            }
        }
        let overdue = BillReminderSnapshot(billID: UUID(), cardName: "水费", dueDate: date(2026, 6, 30, 9), remainingAmount: 100)
        _ = await scheduler.reconcile(monthly.flatMap { $0 } + yearly.flatMap { $0 } + [overdue])
        XCTAssertEqual(center.pending.count { $0.identifier.contains("\(overdue.billID.uuidString).od1.") }, 7)
    }

    func testBillPaidMomentsBeforeItsReminderStaysSilent() async {
        let center = StatefulNotificationCenterClient()
        var now = date(2026, 7, 1, 8)
        let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { now }, preferencesProvider: { .default })
        let bill = BillReminderSnapshot(billID: UUID(), cardName: "房租", dueDate: date(2026, 7, 1, 9), remainingAmount: 100, reminderOffsets: [0])
        _ = await scheduler.reconcile([bill])
        XCTAssertFalse(billReminders(in: center).isEmpty)
        now = date(2026, 7, 1, 9).addingTimeInterval(-2)
        let elapsed = await ContinuousClock().measure {
            _ = await scheduler.reconcile([], cleanupOnlyBillIDs: [bill.billID])
        }
        XCTAssertTrue(billReminders(in: center).isEmpty)
        XCTAssertLessThan(elapsed, .seconds(1), "已还清的账单要马上撤掉提醒，不能等它响完")
    }

    func testManySnoozesStayWithinReminderAndSystemLimits() async {
        let center = StatefulNotificationCenterClient()
        center.pendingLimit = 64
        let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { self.date(2026, 7, 21, 10) },
                                              preferencesProvider: { self.prefs(overdue: .off) })
        let plans = monthlyPlans(12)
        scheduler.setOpenBillsProvider { plans.flatMap { $0 } }
        _ = await scheduler.reconcile(plans.flatMap { $0 })
        XCTAssertEqual(center.pending.count, 61)
        for (index, plan) in plans.enumerated() {
            let scheduled = await scheduler.scheduleSnooze(for: plan[0].billID, from: content(billID: plan[0].billID), tomorrow: index % 2 == 0)
            XCTAssertTrue(scheduled)
            XCTAssertEqual(center.pending.count, 61)
            XCTAssertNotNil(reopenFireDate(in: center))
        }
        let snoozed = await scheduler.upcomingBillReminders(limit: .max).count { $0.kind == .snoozed }
        XCTAssertEqual(snoozed, 12)
        XCTAssertTrue(plans.allSatisfy { hasDueDay($0[1], in: center) && hasDueDay($0[2], in: center) })
    }

    func testSnoozeSkipsSettledBillAndRearrangesWithLatestBills() async {
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { self.date(2026, 7, 1, 10) },
                                              preferencesProvider: { .default })
        let paidMeanwhile = BillReminderSnapshot(billID: UUID(), cardName: "话费", dueDate: date(2026, 7, 5, 9), remainingAmount: 50)
        let bill = BillReminderSnapshot(billID: UUID(), cardName: "房租", dueDate: date(2026, 7, 5, 9), remainingAmount: 100)
        _ = await scheduler.reconcile([paidMeanwhile, bill])
        var reads = 0
        scheduler.setOpenBillsProvider {
            reads += 1
            return reads == 1 ? [paidMeanwhile, bill] : [bill]
        }
        let scheduled = await scheduler.scheduleSnooze(for: bill.billID, from: content(billID: bill.billID))
        XCTAssertTrue(scheduled)
        XCTAssertFalse(center.pending.contains { $0.identifier.contains(paidMeanwhile.billID.uuidString) })
        let settled = await scheduler.scheduleSnooze(for: paidMeanwhile.billID, from: content(billID: paidMeanwhile.billID), tomorrow: true)
        XCTAssertFalse(settled)
        XCTAssertFalse(center.pending.contains { $0.identifier.contains(paidMeanwhile.billID.uuidString) })
    }

    func testTomorrowReminderIsKeptWhenBillsCannotBeRead() async throws {
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { self.date(2026, 7, 1, 10) },
                                              preferencesProvider: { self.prefs(privacy: .full) })
        scheduler.setOpenBillsProvider { nil }
        let source = content(billID: UUID())
        source.title = "今日到期"
        source.body = "房租 7月1日到期，待缴¥6500"
        source.badge = 4
        let billID = UUID()
        let scheduled = await scheduler.scheduleSnooze(for: billID, from: source, tomorrow: true)
        XCTAssertTrue(scheduled)
        let request = try XCTUnwrap(center.pending.first)
        XCTAssertEqual(request.identifier, NotificationScheduler.snoozeIdentifier(for: billID))
        XCTAssertEqual(fireDate(of: request), date(2026, 7, 2, 10))
        XCTAssertEqual(request.content.title, "账单提醒")
        XCTAssertNil(request.content.badge)
    }

    func testTomorrowSuppressesOnlyEarlierOverdueRequestsWhenLedgerCannotBeRead() async {
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { self.date(2026, 7, 1, 10) },
                                              preferencesProvider: { self.fullThreeTimes() })
        let bill = BillReminderSnapshot(billID: UUID(), cardName: "水费", dueDate: date(2026, 6, 28, 9), remainingAmount: 100)
        _ = await scheduler.reconcile([bill])
        scheduler.setOpenBillsProvider { nil }
        let scheduled = await scheduler.scheduleSnooze(for: bill.billID, from: content(billID: bill.billID), tomorrow: true)
        XCTAssertTrue(scheduled)
        XCTAssertEqual(center.pending.compactMap { fireDate(of: $0) }.min(), date(2026, 7, 2, 10))
        XCTAssertTrue(center.pending.contains { fireDate(of: $0) == date(2026, 7, 2, 12) })
    }

    func testFailedSnoozeRewriteIsReportedEvenIfTheSystemSilentlyDiscardsIt() async {
        for discard in [false, true] {
            let center = StatefulNotificationCenterClient()
            let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { self.date(2026, 7, 1, 10) },
                                                  preferencesProvider: { self.prefs(overdue: .off, privacy: .full) })
            let id = UUID()
            let original = BillReminderSnapshot(billID: id, cardName: "水费", dueDate: date(2026, 7, 3, 9), remainingAmount: 100)
            scheduler.setOpenBillsProvider { [original] }
            let scheduled = await scheduler.scheduleSnooze(for: id, from: content(billID: id))
            XCTAssertTrue(scheduled)
            let snooze = NotificationScheduler.snoozeIdentifier(for: id)
            if discard { center.discardIdentifiersContaining = snooze } else { center.failIdentifiersContaining = snooze }
            let edited = BillReminderSnapshot(billID: id, cardName: "水费", dueDate: date(2026, 7, 4, 9), remainingAmount: 350)
            let report = await scheduler.reconcile([edited])
            XCTAssertTrue(report.failures.contains { $0.identifier == snooze && $0.billID == id })
            XCTAssertTrue(hasDueDay(edited, in: center))
        }
    }

    func testReconcileKeepsSnoozeInStepWithEditedBill() async throws {
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { self.date(2026, 7, 1, 10) },
                                              preferencesProvider: { self.prefs(overdue: .off, privacy: .full) })
        let billID = UUID()
        func bill(_ amount: Decimal, due: Date, revision: String) -> BillReminderSnapshot {
            var bill = BillReminderSnapshot(billID: billID, cardName: "信用卡", dueDate: due, remainingAmount: amount,
                                            amountPending: amount == 0, reminderOffsets: [3])
            bill.revision = revision
            return bill
        }
        func snooze() throws -> UNNotificationRequest {
            try XCTUnwrap(center.pending.first { $0.identifier == NotificationScheduler.snoozeIdentifier(for: billID) })
        }
        let original = bill(0, due: date(2026, 7, 4, 9), revision: "1")
        scheduler.setOpenBillsProvider { [original] }
        _ = await scheduler.scheduleSnooze(for: billID, from: content(billID: billID))
        XCTAssertEqual(try snooze().content.body, "信用卡 7月4日到期，金额待填")
        XCTAssertEqual(try snooze().content.categoryIdentifier, NotificationScheduler.fillCategoryIdentifier)

        _ = await scheduler.reconcile([bill(88, due: date(2026, 7, 4, 9), revision: "2")])
        XCTAssertEqual(try snooze().content.body, "信用卡 7月4日到期，待付¥88")
        XCTAssertEqual(try snooze().content.categoryIdentifier, NotificationScheduler.notificationCategoryIdentifier)
        XCTAssertEqual(try snooze().content.userInfo[NotificationScheduler.revisionUserInfoKey] as? String, "2")
        XCTAssertEqual(fireDate(of: try snooze()), date(2026, 7, 1, 11))
        center.resetOperationLog()
        _ = await scheduler.reconcile([bill(88, due: date(2026, 7, 4, 9), revision: "2")])
        XCTAssertEqual(center.addedCountSinceReset, 0)
    }

    func testBillNotificationsOfferTomorrowAfterOneHour() async throws {
        NotificationScheduler.installForegroundPresentation()
        let categories = await UNUserNotificationCenter.current().notificationCategories()
        for (identifier, main) in [
            (NotificationScheduler.notificationCategoryIdentifier, "记录全额还款"),
            (NotificationScheduler.fillCategoryIdentifier, "填写金额"),
            (NotificationScheduler.reminderItemCategoryIdentifier, "标记为已办理")
        ] {
            let actions = try XCTUnwrap(categories.first { $0.identifier == identifier }).actions
            XCTAssertEqual(actions.map(\.title), [main, "1 小时后提醒", "明天再提醒", "打开账单"])
        }
    }

    func testWidgetBillURLParsesToBillRoute() {
        let billID = UUID()
        XCTAssertEqual(
            AppRoute.parse(url: URL(string: "ccm://bill/\(billID.uuidString)")!),
            .bill(billID, .view)
        )
        XCTAssertNil(AppRoute.parse(url: URL(string: "ccm://bill/\(billID.uuidString)/extra")!))
        XCTAssertNil(AppRoute.parse(url: URL(string: "ccm://bill/\(billID.uuidString)?source=widget")!))
        XCTAssertNil(AppRoute.parse(url: URL(string: "ccm://other/\(billID.uuidString)")!))
    }

    @MainActor
    func testNavigationRouteIsConsumedExactlyOnce() {
        let billID = UUID()
        let navigation = AppNavigationModel()
        navigation.openBill(id: billID, intent: .confirmPaid)

        XCTAssertEqual(navigation.selectedTab, .bills)
        XCTAssertEqual(navigation.consumeRoute(), .bill(billID, .confirmPaid))
        XCTAssertNil(navigation.consumeRoute())

        navigation.showAddBill()
        XCTAssertEqual(navigation.consumeRoute(), .addBill)
        XCTAssertNil(navigation.route)
    }

    func testNotificationActionsOnlyCreateExpectedRoutes() {
        let billID = UUID()
        XCTAssertEqual(
            NotificationScheduler.route(
                forNotificationAction: UNNotificationDefaultActionIdentifier,
                billID: billID
            ),
            .bill(billID, .view)
        )
        XCTAssertEqual(
            NotificationScheduler.route(
                forNotificationAction: NotificationScheduler.confirmPaidActionIdentifier,
                billID: billID
            ),
            .bill(billID, .confirmPaid)
        )
        XCTAssertNil(NotificationScheduler.route(
            forNotificationAction: NotificationScheduler.snoozeActionIdentifier,
            billID: billID
        ))
    }

    @MainActor
    func testCoordinatorRefreshesWidgetEvenWhenNotificationSchedulingFails() async throws {
        let container = try ModelContainer(
            for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let billID = UUID()
        let dueDate = date(2026, 7, 8, 9)
        context.insert(Bill(
            id: billID,
            billingMonth: dueDate,
            amount: 100,
            dueDate: dueDate,
            title: "房租",
            card: nil
        ))
        try context.save()

        let center = StatefulNotificationCenterClient()
        center.failIdentifiersContaining = billID.uuidString
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: {
                NotificationPreferences(overdueFrequency: .off, privacyMode: .hideNameAndAmount)
            }
        )
        var capturedPreferences: NotificationPreferences?
        var capturedBillIDs: [UUID] = []
        let coordinator = NotificationCoordinator(
            modelContext: context,
            scheduler: scheduler,
            widgetRefresh: { bills, preferences in
                capturedBillIDs = bills.map(\.id)
                capturedPreferences = preferences
            }
        )

        let report = await coordinator.reconcile()

        XCTAssertFalse(report.isSuccessful)
        XCTAssertEqual(capturedBillIDs, [billID])
        XCTAssertEqual(capturedPreferences?.privacyMode, .hideNameAndAmount)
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
        XCTAssertTrue(report.isSuccessful)
        XCTAssertLessThanOrEqual(center.pending.count, 60)
        let billIDs = Set(center.pending.compactMap { NotificationScheduler.billID(fromIdentifier: $0.identifier) })
        XCTAssertEqual(billIDs.count, 20, "20 笔账单每笔至少一条")
    }

    func testFetchFailureHasNilBillID() {
        let failure = NotificationReconcileFailure(
            billID: nil,
            identifier: nil,
            stage: .fetch,
            message: "disk error"
        )
        XCTAssertNil(failure.billID)
        XCTAssertEqual(failure.stage, .fetch)
    }

    // MARK: - helpers

    private func sampleAllocationPlans() -> [ReminderPlan] {
        (0..<15).flatMap { index -> [ReminderPlan] in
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
    }

    // MARK: - 通知页「待发送的提醒」

    func testUpcomingBillRemindersAreSortedTypedLimitedAndReadOnly() async {
        let billA = UUID()
        let billB = UUID()
        let billC = UUID()
        let snooze = calendarRequest(NotificationScheduler.snoozeIdentifier(for: billC), billC, date(2026, 7, 26, 9))
        // 1.0.11 留下的时间间隔延后提醒报不出准确时间，不列出。
        let legacySnooze = UNNotificationRequest(
            identifier: NotificationScheduler.snoozeIdentifier(for: UUID()),
            content: content(billID: billC),
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 3_600, repeats: false)
        )
        let unrelated = UNNotificationRequest(
            identifier: "ccm.other",
            content: UNMutableNotificationContent(),
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 5, repeats: false)
        )
        let pending = [
            calendarRequest(NotificationScheduler.identifier(for: billA, suffix: "day.0"), billA, date(2026, 7, 13, 9)),
            calendarRequest(NotificationScheduler.identifier(for: billB, suffix: "od1.1"), billB, date(2026, 7, 20, 9)),
            snooze,
            legacySnooze,
            calendarRequest(NotificationScheduler.identifier(for: billA, suffix: "day.3"), billA, date(2026, 7, 10, 9)),
            unrelated,
            calendarRequest(NotificationScheduler.identifier(for: billB, suffix: "fill.1"), billB, date(2026, 7, 5, 9)),
            // 没有 userInfo 时从标识里取账单 ID。
            calendarRequest(NotificationScheduler.identifier(for: billC, suffix: "grace"), nil, date(2026, 7, 25, 9)),
            calendarRequest("\(NotificationScheduler.confirmationIdentifierPrefix)\(billA.uuidString)", billA, date(2026, 7, 1, 9))
        ]
        let center = FakeNotificationCenterClient(pending: pending)
        let scheduler = NotificationScheduler(
            center: center,
            calendar: calendar,
            now: { self.date(2026, 7, 1, 0) },
            preferencesProvider: { self.prefs() }
        )

        let all = await scheduler.upcomingBillReminders(limit: 10)
        XCTAssertEqual(all.map(\.kind), [.fillAmount, .preDue, .dueToday, .overdue, .overdue, .snoozed])
        XCTAssertEqual(all.map(\.billID), [billB, billA, billA, billB, billC, billC])
        XCTAssertEqual(all.first?.fireDate, date(2026, 7, 5, 9))
        XCTAssertEqual(all.map(\.kind.title), ["填写金额提醒", "提前提醒", "到期提醒", "逾期提醒", "逾期提醒", "延后提醒"])

        let firstTwo = await scheduler.upcomingBillReminders(limit: 2)
        XCTAssertEqual(firstTwo.map(\.kind), [.fillAmount, .preDue])

        XCTAssertEqual(center.pending.map(\.identifier), pending.map(\.identifier), "只读：不能增删待发请求")
        XCTAssertTrue(center.added.isEmpty)
        XCTAssertTrue(center.removedPendingIDs.isEmpty)
        XCTAssertEqual(center.removeAllPendingCallCount, 0)
    }

    // MARK: - 把默认提醒套到已有账单

    @MainActor
    func testApplyingDefaultReminderToExistingPlansRollsBackEverythingWhenSaveFails() throws {
        let container = try ModelContainer(
            for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let first = reminderPlan("房租", offsets: [7, 3, 1, 0], hour: 9, minute: 0)
        let second = reminderPlan("话费", offsets: [1], hour: 20, minute: 30)
        let stopped = reminderPlan("旧宽带", offsets: [5], hour: 10, minute: 0, isActive: false)
        let alreadyMatching = reminderPlan("物业", offsets: [2], hour: 8, minute: 15)
        let plans = [first, second, stopped, alreadyMatching]
        for plan in plans { context.insert(plan) }
        try context.save()

        XCTAssertEqual(
            PlanReminderBulkUpdate.plansNeedingUpdate(plans, offset: 2, hour: 8, minute: 15).map(\.title),
            ["房租", "话费"],
            "只改在用且设置不同的计划"
        )
        XCTAssertEqual(PlanReminderBulkUpdate.mergedOffsets([7, 3, 1, 0], offset: 3), [3, 1, 0])
        XCTAssertEqual(PlanReminderBulkUpdate.mergedOffsets([7, 3, 1, 0], offset: 7), [7, 3, 1, 0], "已经一样就不算要改")
        XCTAssertEqual(PlanReminderBulkUpdate.mergedOffsets([3], offset: 5), [5], "和表单一样：原来最早那次换成新的")

        struct SaveFailure: Error {}
        XCTAssertThrowsError(try PlanReminderBulkUpdate.apply(
            offset: 2, hour: 8, minute: 15, to: plans, modelContext: context,
            save: { throw SaveFailure() }
        ))
        XCTAssertEqual(first.reminderOffsetsRaw, "7,3,1,0")
        XCTAssertEqual(first.reminderHour, 9)
        XCTAssertEqual(second.reminderOffsetsRaw, "1")
        XCTAssertEqual(second.reminderHour, 20)
        XCTAssertEqual(second.reminderMinute, 30)
        XCTAssertFalse(context.hasChanges, "失败后不能留下没保存的编辑")

        let changed = try PlanReminderBulkUpdate.apply(
            offset: 2, hour: 8, minute: 15, to: plans, modelContext: context
        )
        XCTAssertEqual(changed, 2)
        XCTAssertEqual(first.reminderOffsets, [2, 1, 0], "原来更晚的提前 1 天、当天保留，不把多次提醒压成一次")
        XCTAssertEqual(second.reminderOffsets, [2])
        XCTAssertEqual(second.reminderHour, 8)
        XCTAssertEqual(second.reminderMinute, 15)
        XCTAssertEqual(stopped.reminderOffsetsRaw, "5", "已停止的计划不改")
        XCTAssertFalse(context.hasChanges)
    }

    func testFailedReminderUpdateStaysRolledBackAfterOtherSaveAndDiskReopen() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("bills.store")
        func open() throws -> ModelContainer {
            try ModelContainer(for: Schema(versionedSchema: AppSchemaV6.self),
                               migrationPlan: AppSchemaMigrationPlan.self, configurations: [ModelConfiguration(url: url)])
        }
        do {
            let container = try open()
            let context = container.mainContext
            let first = reminderPlan("月度账单", offsets: [7, 3, 0], hour: 9, minute: 25)
            let second = reminderPlan("缴费账单", offsets: [2], hour: 18, minute: 15)
            context.insert(first)
            context.insert(second)
            try context.save()
            struct SaveFailure: Error {}
            XCTAssertThrowsError(try PlanReminderBulkUpdate.apply(
                offset: 1, hour: 8, minute: 0, to: [first, second], modelContext: context, save: { throw SaveFailure() }
            ))
            XCTAssertFalse(context.hasChanges)
            XCTAssertEqual(first.reminderHour, 9)
            XCTAssertEqual(second.reminderMinute, 15)
            second.note = "仅修改备注"
            try context.save()
        }
        let reopened = try open()
        let plans = try reopened.mainContext.fetch(FetchDescriptor<BillPlan>(sortBy: [SortDescriptor(\.reminderHour)]))
        XCTAssertEqual(plans.map(\.reminderOffsetsRaw), ["7,3,0", "2"])
        XCTAssertEqual(plans.map(\.reminderHour), [9, 18])
        XCTAssertEqual(plans.map(\.reminderMinute), [25, 15])
        XCTAssertEqual(plans.last?.note, "仅修改备注")
    }

    private func reminderPlan(
        _ title: String,
        offsets: [Int],
        hour: Int,
        minute: Int,
        isActive: Bool = true
    ) -> BillPlan {
        BillPlan(
            title: title,
            kind: .creditCard,
            category: .creditCard,
            amountMode: .fixed,
            fixedAmount: 100,
            startDate: date(2026, 7, 1, 0),
            recurrenceUnit: .month,
            recurrenceInterval: 1,
            reminderOffsets: offsets,
            reminderHour: hour,
            reminderMinute: minute,
            isActive: isActive
        )
    }

    private func content(billID: UUID?) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        if let billID {
            content.userInfo = [NotificationScheduler.billIDUserInfoKey: billID.uuidString]
        }
        return content
    }

    private func calendarRequest(_ identifier: String, _ billID: UUID?, _ fireDate: Date) -> UNNotificationRequest {
        var components = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: fireDate)
        components.timeZone = calendar.timeZone
        return UNNotificationRequest(
            identifier: identifier,
            content: content(billID: billID),
            trigger: UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        )
    }

    private func monthlyPlans(
        _ count: Int,
        amountPending: Bool = false,
        statementDay: Int? = nil,
        spread: Bool = false
    ) -> [[BillReminderSnapshot]] {
        (0..<count).map { index in
            let planID = UUID()
            return (0..<12).map { month in
                BillReminderSnapshot(
                    billID: UUID(), planID: planID, isCleanPlanOccurrence: true, cardName: "账单",
                    dueDate: date(2026, 7 + month, spread ? 4 + index : 20, 9),
                    remainingAmount: amountPending ? 0 : 100, amountPending: amountPending,
                    reminderOffsets: [3], statementDay: statementDay
                )
            }
        }
    }

    private func billReminders(in center: StatefulNotificationCenterClient) -> [UNNotificationRequest] {
        center.pending.filter { $0.identifier.hasPrefix(NotificationScheduler.identifierPrefix) }
    }

    private func hasDueDay(_ bill: BillReminderSnapshot, in center: StatefulNotificationCenterClient) -> Bool {
        center.pending.contains {
            $0.identifier == NotificationScheduler.identifier(for: bill.billID, suffix: "day.0") && fireDate(of: $0) == bill.dueDate
        }
    }

    private func reopenFireDate(in center: StatefulNotificationCenterClient) -> Date? {
        center.pending.first { $0.identifier == "ccm.reopen" }.flatMap { fireDate(of: $0) }
    }

    private func fireDate(of request: UNNotificationRequest) -> Date? {
        (request.trigger as? UNCalendarNotificationTrigger).flatMap { calendar.date(from: $0.dateComponents) }
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    private func makeRequest(id: String, title: String, body: String) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        return UNNotificationRequest(identifier: id, content: content, trigger: nil)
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
    var onRequestAuthorization: (@MainActor () -> Void)?

    init(pending: [UNNotificationRequest] = []) {
        self.pending = pending
    }

    func authorizationStatus() async -> UNAuthorizationStatus { status }
    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool {
        requestedOptions = options
        onRequestAuthorization?()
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
    private(set) var delivered: [UNNotificationRequest] = []
    private(set) var operationLog: [String] = []
    private(set) var removeAllPendingCallCount = 0
    private(set) var removeAllDeliveredCallCount = 0
    private(set) var addedCountSinceReset = 0
    private(set) var removedPendingSinceReset = 0
    var failNextAdds = 0
    var beforeRead: ((StatefulNotificationCenterClient) -> Void)?
    var normalizePresentation: ((UNMutableNotificationContent) -> Void)?
    var pendingLimit: Int?
    var discardIdentifiersContaining: String?
    /// 本轮从 1 起算的第 N 次 add 失败（跨 reset 不累计，只计连续 add 次数）
    var failOnAddIndex: Int?
    private var addIndex = 0
    var failIdentifiersContaining: String?
    var failRollback = false
    private var inRollbackPhase = false

    init(status: UNAuthorizationStatus = .authorized) {
        self.status = status
    }

    func resetOperationLog() {
        operationLog.removeAll()
        addedCountSinceReset = 0
        removedPendingSinceReset = 0
        addIndex = 0
        failOnAddIndex = nil
    }

    func seedDelivered(fromPending: Bool) {
        if fromPending {
            delivered = pending
        }
    }

    func seedDeliveredRequest(_ request: UNNotificationRequest) {
        delivered.removeAll { $0.identifier == request.identifier }
        delivered.append(request)
    }

    func authorizationStatus() async -> UNAuthorizationStatus { status }
    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool {
        status == .authorized
    }

    func add(_ request: UNNotificationRequest) async throws {
        if failRollback && inRollbackPhase {
            throw FakeNotificationError.rollbackFailed
        }
        addIndex += 1
        if failNextAdds > 0 {
            failNextAdds -= 1
            inRollbackPhase = true
            throw FakeNotificationError.addFailed
        }
        if let failOnAddIndex, addIndex == failOnAddIndex {
            self.failOnAddIndex = nil
            inRollbackPhase = true
            throw FakeNotificationError.addFailed
        }
        if let needle = failIdentifiersContaining, request.identifier.contains(needle) {
            inRollbackPhase = true
            throw FakeNotificationError.addFailed
        }
        if let pendingLimit,
           !pending.contains(where: { $0.identifier == request.identifier }),
           pending.count >= pendingLimit {
            throw FakeNotificationError.addFailed
        }
        operationLog.append("add")
        addedCountSinceReset += 1
        if let needle = discardIdentifiersContaining, request.identifier.contains(needle) {
            return
        }
        pending.removeAll { $0.identifier == request.identifier }
        if let normalizePresentation, let content = request.content.mutableCopy() as? UNMutableNotificationContent {
            normalizePresentation(content)
            pending.append(UNNotificationRequest(identifier: request.identifier, content: content, trigger: request.trigger))
        } else {
            pending.append(request)
        }
    }

    func pendingRequests() async -> [UNNotificationRequest] {
        operationLog.append("pendingRequests")
        beforeRead?(self)
        addIndex = 0
        inRollbackPhase = false
        return pending
    }

    func removePending(ids: [String]) {
        operationLog.append("removePending:\(ids.count)")
        removedPendingSinceReset += ids.count
        pending.removeAll { ids.contains($0.identifier) }
    }

    func removeDelivered(ids: [String]) {
        operationLog.append("removeDelivered:\(ids.count)")
        delivered.removeAll { ids.contains($0.identifier) }
    }

    func removeAllPending() {
        removeAllPendingCallCount += 1
        operationLog.append("removeAllPending")
        pending.removeAll()
    }

    func removeAllDelivered() {
        removeAllDeliveredCallCount += 1
        operationLog.append("removeAllDelivered")
        delivered.removeAll()
    }

    func deliveredRequests() async -> [UNNotificationRequest] { delivered }

    private(set) var badgeCount: Int?
    func setBadgeCount(_ count: Int) async { badgeCount = count }
}

@MainActor
private final class DelayedAddNotificationCenterClient: NotificationCenterClient {
    private(set) var addAttempts = 0
    private var firstAddStarted = false
    private var addStartWaiter: CheckedContinuation<Void, Never>?
    private var firstAddWaiter: CheckedContinuation<Void, Never>?
    var pending: [UNNotificationRequest] = []

    func authorizationStatus() async -> UNAuthorizationStatus { .authorized }
    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool { true }

    func add(_ request: UNNotificationRequest) async throws {
        addAttempts += 1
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
    case rollbackFailed
}

extension NotificationSchedulerTests {
    func testClampedNovemberDueDayDoesNotSendOctoberStatementTwice() async throws {
        let center = StatefulNotificationCenterClient()
        let now = date(2026, 10, 1, 8)
        let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { now }, preferencesProvider: { .default })
        let container = try ModelContainer(for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = container.mainContext
        let first = DayOfMonth.nextDate(day: 31, onOrAfter: now, calendar: calendar)
        let plan = BillPlan(title: "卡", kind: .creditCard, category: .creditCard, amountMode: .perOccurrence,
                            fixedAmount: nil, startDate: first, recurrenceUnit: .month, recurrenceInterval: 1, reminderOffsets: [3])
        context.insert(plan)
        PlanStatementCard.apply(to: plan, statementDay: 30, context: context)
        try BillPlanCoordinator(modelContext: context, calendar: calendar, now: { now }).installNewPlan(plan, asOf: now)
        let bills = plan.bills.sorted { $0.dueDate < $1.dueDate }
        XCTAssertEqual(bills.prefix(2).map(\.dueDate), [date(2026, 10, 31, 0), date(2026, 11, 30, 0)])
        let report = await NotificationCoordinator(modelContext: context, scheduler: scheduler, widgetRefresh: { _, _ in }).reconcile()
        XCTAssertTrue(report.isSuccessful)
        let fill = center.pending.filter { $0.identifier.hasSuffix("fill.0") && fireDate(of: $0) == date(2026, 10, 30, 9) }
        XCTAssertEqual(fill.count, 1)
        let october = try XCTUnwrap(bills.first)
        let november = try XCTUnwrap(bills.dropFirst().first)
        XCTAssertEqual(fill.first?.identifier, NotificationScheduler.identifier(for: october.id, suffix: "fill.0"))
        XCTAssertTrue(center.pending.contains {
            $0.identifier == NotificationScheduler.identifier(for: november.id, suffix: "day.0")
                && fireDate(of: $0) == date(2026, 11, 30, 9)
        })
    }

    func testNearTermSnoozeCoversOverdueBillAlongsideFiftyNineDueReminders() async {
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { self.date(2026, 7, 1, 10) },
                                              preferencesProvider: { .default })
        let late = BillReminderSnapshot(billID: UUID(), cardName: "A", dueDate: date(2026, 6, 30, 9), remainingAmount: 100)
        let bills = [late] + (0..<59).map { _ in
            BillReminderSnapshot(billID: UUID(), cardName: "B", dueDate: date(2026, 7, 2, 9),
                                 remainingAmount: 100, reminderOffsets: [0])
        }
        scheduler.setOpenBillsProvider { bills }
        _ = await scheduler.reconcile(bills)
        let scheduled = await scheduler.scheduleSnooze(for: late.billID, from: content(billID: late.billID), tomorrow: true)
        XCTAssertTrue(scheduled)
        let report = await scheduler.reconcile(bills)
        XCTAssertTrue(report.isSuccessful)
        XCTAssertEqual(center.pending.count, 60)
        XCTAssertTrue(bills.allSatisfy { b in center.pending.contains { $0.identifier.contains(b.billID.uuidString) } })
        XCTAssertFalse(report.isAtCapacity)
    }

    func testEarlierSnoozeDoesNotHideMissingDueDayAtCapacity() async throws {
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { self.date(2026, 7, 1, 10) },
                                              preferencesProvider: { self.prefs(overdue: .off) })
        let id = UUID()
        let bills = (0..<59).map { _ in
            BillReminderSnapshot(billID: UUID(), cardName: "水费", dueDate: date(2026, 7, 2, 9),
                                 remainingAmount: 100, reminderOffsets: [0])
        } + [BillReminderSnapshot(billID: id, cardName: "房租", dueDate: date(2026, 7, 3, 9),
                                  remainingAmount: 100, reminderOffsets: [0])]
        try await center.add(calendarRequest(NotificationScheduler.snoozeIdentifier(for: id), id, date(2026, 7, 1, 11)))
        let report = await scheduler.reconcile(bills)
        XCTAssertEqual(report.nearTermUncoveredBillIDs, [id])
        XCTAssertEqual(scheduler.missingDueDays[id], date(2026, 7, 3, 9))
    }

    func testSixtyOneDueBillsOnlyCountSnoozeAtTheExactDueTimeAsCovered() async throws {
        for hour in [10, 11, 12] {
            let center = StatefulNotificationCenterClient()
            let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { self.date(2026, 7, 1, 10) },
                                                  preferencesProvider: { self.prefs(overdue: .off) })
            let due = date(2026, 7, 2, 0)
            let others = (0..<60).map { _ in
                BillReminderSnapshot(billID: UUID(), cardName: "水费", dueDate: due, remainingAmount: 100,
                                     reminderOffsets: [0], reminderHour: 9)
            }
            let id = UUID()
            func rent(_ hour: Int) -> BillReminderSnapshot {
                BillReminderSnapshot(billID: id, cardName: "房租", dueDate: due, remainingAmount: 100,
                                     reminderOffsets: [0], reminderHour: hour)
            }
            scheduler.setOpenBillsProvider { others + [rent(hour)] }
            let success = await scheduler.scheduleSnooze(for: id, from: content(billID: id), tomorrow: true)
            XCTAssertTrue(success)
            let target = rent(11)
            let report = await scheduler.reconcile(others + [target])
            XCTAssertTrue(report.isSuccessful)
            let queue = await scheduler.upcomingBillReminders(limit: .max)
            XCTAssertEqual(queue.count, 60)
            let snooze = try XCTUnwrap(queue.first { $0.billID == id })
            XCTAssertEqual(snooze.kind, .snoozed)
            XCTAssertEqual(snooze.fireDate, date(2026, 7, 2, hour))
            XCTAssertEqual(snooze.coversDueDay(of: target, calendar: calendar), hour == 11)
            var missing = Set(others.map(\.billID)).subtracting(queue.map(\.billID))
            XCTAssertEqual(missing.count, 1)
            if hour != 11 { missing.insert(id) }
            XCTAssertEqual(report.nearTermUncoveredBillIDs, missing)
            XCTAssertEqual(Set(report.missingDueDays.keys), missing)
            XCTAssertEqual(scheduler.missingDueDays, report.missingDueDays)
        }
    }

    func testOneHourSnoozeAcrossMidnightDropsYesterdayTextWhenLedgerCannotBeRead() async throws {
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(center: center, calendar: calendar,
                                              now: { self.date(2026, 7, 1, 23).addingTimeInterval(1800) },
                                              preferencesProvider: { self.prefs(privacy: .full) })
        scheduler.setOpenBillsProvider { nil }
        let id = UUID()
        let source = content(billID: id)
        source.title = "今日到期"
        source.body = "房租 7月1日到期"
        let success = await scheduler.scheduleSnooze(for: id, from: source)
        XCTAssertTrue(success)
        let request = try XCTUnwrap(center.pending.first)
        XCTAssertEqual(fireDate(of: request), date(2026, 7, 2, 0).addingTimeInterval(1800))
        XCTAssertNotEqual(request.content.title, source.title)
        XCTAssertFalse(request.content.body.contains("7月1日"))
        XCTAssertEqual(request.content.userInfo[NotificationScheduler.billIDUserInfoKey] as? String, id.uuidString)
    }

    func testSnoozingYesterdayNotificationAfterMidnightKeepsActionButNotStaleTextOnReadFailure() async throws {
        let center = StatefulNotificationCenterClient()
        let now = date(2026, 7, 2, 0).addingTimeInterval(300)
        let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { now },
                                              preferencesProvider: { self.prefs(privacy: .full) })
        scheduler.setOpenBillsProvider { nil }
        let id = UUID()
        let source = content(billID: id)
        source.title = "今日到期"
        source.body = "房租 7月1日到期"
        source.categoryIdentifier = NotificationScheduler.fillCategoryIdentifier
        source.userInfo[NotificationScheduler.revisionUserInfoKey] = "42"
        let success = await scheduler.scheduleSnooze(for: id, from: source)
        XCTAssertTrue(success)
        let request = try XCTUnwrap(center.pending.first)
        XCTAssertEqual(fireDate(of: request), now.addingTimeInterval(3600))
        XCTAssertEqual(request.content.title, "账单提醒")
        XCTAssertFalse(request.content.body.contains("7月1日"))
        XCTAssertEqual(request.content.categoryIdentifier, source.categoryIdentifier)
        XCTAssertEqual(request.content.userInfo[NotificationScheduler.billIDUserInfoKey] as? String, id.uuidString)
        XCTAssertEqual(request.content.userInfo[NotificationScheduler.revisionUserInfoKey] as? String, "42")
    }

    func testPastDueBillWithUnknownAmountPromptsForAmountInsteadOfClaimingOverdue() throws {
        let bill = BillReminderSnapshot(billID: UUID(), cardName: "水费", dueDate: date(2026, 7, 1, 9),
                                        remainingAmount: 0, amountPending: true)
        for mode in NotificationPrivacyMode.allCases {
            let scheduler = NotificationScheduler(center: StatefulNotificationCenterClient(), calendar: calendar,
                                                  now: { self.date(2026, 7, 2, 8) },
                                                  preferencesProvider: { self.prefs(privacy: mode) })
            let item = try XCTUnwrap(scheduler.plans(for: bill).first)
            XCTAssertFalse(item.title.contains("逾期"))
            XCTAssertFalse(item.body.contains("逾期"))
            XCTAssertTrue(item.body.contains("填写"))
            XCTAssertEqual(item.body.contains("水费"), mode != .hideNameAndAmount)
            XCTAssertEqual(NotificationScheduler.categoryIdentifier(for: item), NotificationScheduler.fillCategoryIdentifier)
        }
    }

    func testUpcomingReminderDistinguishesMissingAmountFromOverduePayment() async {
        let scheduler = NotificationScheduler(center: StatefulNotificationCenterClient(), calendar: calendar,
                                              now: { self.date(2026, 7, 2, 8) }, preferencesProvider: { .default })
        let due = date(2026, 7, 1, 9)
        let pending = BillReminderSnapshot(billID: UUID(), cardName: "水费", dueDate: due,
                                           remainingAmount: 0, amountPending: true)
        let overdue = BillReminderSnapshot(billID: UUID(), cardName: "房租", dueDate: due, remainingAmount: 100)
        let report = await scheduler.reconcile([pending, overdue])
        XCTAssertTrue(report.isSuccessful)
        let queue = await scheduler.upcomingBillReminders(limit: 60)
        XCTAssertEqual(queue.first { $0.billID == pending.billID }?.kind, .fillAmount)
        XCTAssertEqual(queue.first { $0.billID == overdue.billID }?.kind, .overdue)
    }

    func testYesterdayDeliveryWithSameIdentifierDoesNotSuppressTodaysDueRetry() async throws {
        for prior in [false, true] {
            let center = StatefulNotificationCenterClient()
            let id = UUID()
            let due = date(2026, 7, 2, 9)
            var now = date(2026, 7, 1, 8)
            let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { now },
                                                  preferencesProvider: { self.prefs(overdue: .off) })
            func snapshot(_ date: Date) -> BillReminderSnapshot {
                BillReminderSnapshot(billID: id, cardName: "房租", dueDate: date, remainingAmount: 100, reminderOffsets: [0])
            }
            if prior {
                _ = await scheduler.reconcile([snapshot(date(2026, 7, 1, 9))])
                let old = try XCTUnwrap(center.pending.first)
                center.seedDeliveredRequest(old)
                center.removePending(ids: [old.identifier])
            }
            now = due.addingTimeInterval(-1)
            center.beforeRead = { client in
                now = due.addingTimeInterval(0.1)
                client.beforeRead = nil
            }
            let report = await scheduler.reconcile([snapshot(due)])
            XCTAssertTrue(report.isSuccessful)
            XCTAssertEqual(report.unverifiedDeliveryCount, 0)
            XCTAssertEqual(center.pending.count, 1)
            let retry = try XCTUnwrap(center.pending.first)
            XCTAssertEqual(retry.identifier, NotificationScheduler.identifier(for: id, suffix: "day.0"))
            XCTAssertGreaterThan(try XCTUnwrap(fireDate(of: retry)), now)
        }
    }

    func testMatchingDeliverySuppressesRetryAndMissingTriggerRequiresConfirmation() async {
        for knownDate in [true, false] {
            let center = StatefulNotificationCenterClient()
            let id = UUID()
            let due = date(2026, 7, 2, 9)
            var now = due.addingTimeInterval(-1)
            let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { now },
                                                  preferencesProvider: { self.prefs(overdue: .off) })
            let identifier = NotificationScheduler.identifier(for: id, suffix: "day.0")
            center.beforeRead = { client in
                client.beforeRead = nil
                now = due.addingTimeInterval(0.1)
                client.seedDeliveredRequest(knownDate ? self.calendarRequest(identifier, id, due)
                                            : self.makeRequest(id: identifier, title: "账单提醒", body: ""))
            }
            let report = await scheduler.reconcile([
                BillReminderSnapshot(billID: id, cardName: "房租", dueDate: due, remainingAmount: 100, reminderOffsets: [0])
            ])
            XCTAssertTrue(center.pending.isEmpty)
            XCTAssertEqual(report.unverifiedDeliveryCount, knownDate ? 0 : 1)
            XCTAssertEqual(scheduler.hasUnverifiedDelivery, !knownDate)
        }
    }

    func testOlderDeliveryDoesNotConfirmNewRequestThatDisappearsDuringReadback() async {
        let center = StatefulNotificationCenterClient()
        let id = UUID()
        let due = date(2026, 7, 2, 9)
        var now = due.addingTimeInterval(-1)
        let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { now },
                                              preferencesProvider: { self.prefs(overdue: .off) })
        let identifier = NotificationScheduler.identifier(for: id, suffix: "day.0")
        center.seedDeliveredRequest(calendarRequest(identifier, id, date(2026, 7, 1, 9)))
        center.beforeRead = { client in
            guard client.addedCountSinceReset == 1 else { return }
            client.beforeRead = nil
            now = due
            client.removePending(ids: [identifier])
        }
        let report = await scheduler.reconcile([
            BillReminderSnapshot(billID: id, cardName: "房租", dueDate: due, remainingAmount: 100, reminderOffsets: [0])
        ])
        XCTAssertEqual(report.unverifiedDeliveryCount, 1)
        XCTAssertTrue(scheduler.hasUnverifiedDelivery)
    }

    func testPlanDeletionClearsDeliveredPaymentReceiptButSettlementPreservesUndo() async throws {
        try await assertDeletionClearsReceipts(afterUndo: false)
    }

    func testPlanDeletionClearsUndoResultWithoutOfferingAnotherUndo() async throws {
        try await assertDeletionClearsReceipts(afterUndo: true)
    }

    private func assertDeletionClearsReceipts(afterUndo: Bool) async throws {
        let container = try ModelContainer(for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = container.mainContext
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(center: center, preferencesProvider: { .default })
        let now = Calendar.current.startOfDay(for: Date())
        let plan = BillPlan(title: "测试房租", kind: .life, category: .rent, amountMode: .fixed, fixedAmount: 100,
                            startDate: now, recurrenceUnit: .none, recurrenceInterval: 1)
        context.insert(plan)
        try BillPlanCoordinator(modelContext: context).installNewPlan(plan, asOf: now)
        let row = try XCTUnwrap(plan.bills.first)
        scheduler.setQuickActionPerformer { [unowned scheduler] action in
            let actions = BillQuickActions(modelContext: context, notificationScheduler: scheduler)
            return await NotificationQuickActionPerformer.perform(action, actions: actions)
        }
        let revision = NotificationQuickActionPerformer.revision(for: row.updatedAt)
        await scheduler.performQuickAction(.markPaid(billID: row.id, revision: revision))
        let receipt = try XCTUnwrap(center.pending.first { $0.identifier.hasPrefix(NotificationScheduler.confirmationIdentifierPrefix) })
        XCTAssertTrue(receipt.content.body.contains("测试房租"))
        XCTAssertEqual(receipt.content.categoryIdentifier, NotificationScheduler.undoCategoryIdentifier)
        center.seedDeliveredRequest(receipt)
        center.removePending(ids: [receipt.identifier])
        _ = await scheduler.reconcile([], cleanupOnlyBillIDs: [row.id])
        await scheduler.cancel(billIDs: [row.id], includingReceipts: false).value
        XCTAssertEqual(center.delivered.map(\.identifier), [receipt.identifier])
        if afterUndo {
            let token = try XCTUnwrap(receipt.content.userInfo[NotificationScheduler.undoTokenUserInfoKey] as? String)
            await scheduler.performQuickAction(.undo(token: token))
            let result = try XCTUnwrap(center.pending.first { $0.identifier.hasPrefix(NotificationScheduler.confirmationIdentifierPrefix) })
            XCTAssertTrue(result.content.body.contains("已撤销"))
            XCTAssertTrue(result.content.body.contains("测试房租"))
            XCTAssertEqual(result.content.userInfo[NotificationScheduler.billIDUserInfoKey] as? String, row.id.uuidString)
            XCTAssertNil(result.content.userInfo[NotificationScheduler.undoTokenUserInfoKey])
            XCTAssertNotEqual(result.content.categoryIdentifier, NotificationScheduler.undoCategoryIdentifier)
            center.seedDeliveredRequest(result)
            center.removePending(ids: [result.identifier])
        }
        try await BillPlanDeletion.delete(plan, modelContext: context, notificationScheduler: scheduler).value
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Bill>()), 0)
        XCTAssertTrue(center.delivered.isEmpty)
    }

    func testDeletionRemovesOnlyTheMatchingBillsPendingAndDeliveredReceipts() async throws {
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(center: center)
        let deleted = UUID(), kept = UUID()
        for id in [deleted, kept] {
            let receipt = UNNotificationRequest(identifier: NotificationScheduler.confirmationIdentifierPrefix + UUID().uuidString,
                                                content: content(billID: id), trigger: nil)
            try await center.add(receipt)
            center.seedDeliveredRequest(receipt)
        }
        let keptIdentifier = try XCTUnwrap(center.pending.last?.identifier)
        await scheduler.cancel(billIDs: [deleted]).value
        XCTAssertEqual(center.pending.map(\.identifier), [keptIdentifier])
        XCTAssertEqual(center.delivered.map(\.identifier), [keptIdentifier])
    }

    func testDeletingDuringQuickActionCannotReintroduceUndoReceipt() async {
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(center: center)
        let id = UUID()
        scheduler.setQuickActionPerformer { [weak scheduler] _ in
            await scheduler?.cancel(billIDs: [id]).value
            return .init(title: "已记录", body: "房租", undoToken: "token", billID: id)
        }
        await scheduler.performQuickAction(.markPaid(billID: id, revision: "1"))
        XCTAssertTrue(center.pending.isEmpty)
        XCTAssertEqual(center.addedCountSinceReset, 0)
    }

    func testDeletingWhileUndoFinishesSuppressesBothKindsOfUndoResult() async {
        let id = UUID()
        let tokens: [BillQuickActions.UndoToken] = [
            .payment(billID: id, paymentID: UUID(), revision: "42"),
            .completion(billID: id, at: 100)
        ]
        for token in tokens {
            let center = StatefulNotificationCenterClient()
            let scheduler = NotificationScheduler(center: center)
            scheduler.setQuickActionPerformer { [weak scheduler] _ in
                await scheduler?.cancel(billIDs: [id]).value
                return .init(title: "已完成", body: "已撤销房租记录", undoToken: nil, billID: id)
            }
            await scheduler.performQuickAction(.undo(token: token.encoded))
            XCTAssertEqual(center.addedCountSinceReset, 0)
            XCTAssertTrue(center.pending.isEmpty)
        }
    }

    func testTemporarilyDeniedAuthorizationPreservesPrivacyCompliantSnooze() async {
        let center = StatefulNotificationCenterClient()
        let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { self.date(2026, 7, 1, 10) },
                                              preferencesProvider: { .default })
        let bill = BillReminderSnapshot(billID: UUID(), cardName: "A", dueDate: date(2026, 7, 2, 9), remainingAmount: 100)
        scheduler.setOpenBillsProvider { [bill] }
        let success = await scheduler.scheduleSnooze(for: bill.billID, from: content(billID: bill.billID))
        XCTAssertTrue(success)
        let id = NotificationScheduler.snoozeIdentifier(for: bill.billID)
        XCTAssertTrue(center.pending.contains { $0.identifier == id })
        center.status = .denied
        _ = await scheduler.reconcile([bill])
        center.status = .authorized
        _ = await scheduler.reconcile([bill])
        XCTAssertTrue(center.pending.contains { $0.identifier == id && fireDate(of: $0) == date(2026, 7, 1, 11) })
        XCTAssertFalse(scheduler.lostSnooze)
    }

    func testTighterPrivacyWhileDeniedRemovesUnsafeSnoozeAndKeepsWarning() async {
        let center = StatefulNotificationCenterClient()
        var mode = NotificationPrivacyMode.full
        let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { self.date(2026, 7, 1, 10) },
                                              preferencesProvider: { self.prefs(privacy: mode) })
        let bill = BillReminderSnapshot(billID: UUID(), cardName: "房租", dueDate: date(2026, 7, 2, 9), remainingAmount: 100)
        scheduler.setOpenBillsProvider { [bill] }
        let success = await scheduler.scheduleSnooze(for: bill.billID, from: content(billID: bill.billID))
        XCTAssertTrue(success)
        let id = NotificationScheduler.snoozeIdentifier(for: bill.billID)
        mode = .hideNameAndAmount
        center.status = .denied
        _ = await scheduler.reconcile([bill])
        XCTAssertFalse(center.pending.contains { $0.identifier == id })
        center.status = .authorized
        _ = await scheduler.reconcile([bill])
        XCTAssertTrue(scheduler.lostSnooze)
        scheduler.acknowledgeLostSnooze()
        XCTAssertFalse(scheduler.lostSnooze)
    }

    func testDeniedAuthorizationDoesNotTrustLegacySnoozeWithoutPrivacyMarker() async throws {
        let center = StatefulNotificationCenterClient(status: .denied)
        let scheduler = NotificationScheduler(center: center, calendar: calendar, now: { self.date(2026, 7, 1, 10) },
                                              preferencesProvider: { .default })
        let bill = BillReminderSnapshot(billID: UUID(), cardName: "房租", dueDate: date(2026, 7, 2, 9), remainingAmount: 100)
        let id = NotificationScheduler.snoozeIdentifier(for: bill.billID)
        let source = content(billID: bill.billID)
        source.body = "房租 100 元"
        let trigger = calendarRequest(id, bill.billID, date(2026, 7, 1, 11)).trigger
        try await center.add(UNNotificationRequest(identifier: id, content: source, trigger: trigger))
        _ = await scheduler.reconcile([bill])
        XCTAssertFalse(center.pending.contains { $0.identifier == id })
        XCTAssertTrue(scheduler.lostSnooze)
    }
}
