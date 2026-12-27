import SwiftData
import UserNotifications
import XCTest
@testable import CreditCardManager

final class WidgetSnapshotStoreTests: XCTestCase {
    private var defaults: UserDefaults!
    private var defaultsSuiteName: String!
    private var calendar: Calendar!

    override func setUp() {
        super.setUp()
        defaultsSuiteName = "WidgetSnapshotStoreTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: defaultsSuiteName)!
        calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: defaultsSuiteName)
        defaults = nil
        defaultsSuiteName = nil
        super.tearDown()
    }

    @MainActor
    func testSnapshotSortsLimitsAndCountsAllSevenDayBills() {
        let now = date(20)
        let snapshot = WidgetSnapshotStore.makeSnapshot(
            bills: [
                bill("第三", due: date(23), amount: 30),
                bill("已还", due: date(21), amount: 10, paid: 10),
                bill("第一", due: date(20), amount: 10),
                bill("待补", due: date(21), amount: 0, pending: true),
                bill("第二", due: date(22), amount: 20),
                bill("第四", due: date(24), amount: 40),
                bill("第七天", due: date(27), amount: 50)
            ],
            preferences: .init(overdueFrequency: .dailyOnce, privacyMode: .full),
            now: now,
            calendar: calendar
        )

        let display = snapshot.display(at: now, calendar: calendar)
        XCTAssertEqual(display.bills.map(\.name), ["第一", "待补", "第二"])
        XCTAssertEqual(display.sevenDayCount, 6)
        XCTAssertNil(display.sevenDayTotal, "含待补金额时不能显示不完整合计")
    }

    @MainActor
    func testSnapshotMasksPrivacyModes() {
        let bills = [bill("房租", due: date(20), amount: 123)]
        let hiddenAmount = WidgetSnapshotStore.makeSnapshot(
            bills: bills,
            preferences: .init(overdueFrequency: .dailyOnce, privacyMode: .hideAmount),
            now: date(20), calendar: calendar
        )
        let hiddenAmountDisplay = hiddenAmount.display(at: date(20), calendar: calendar)
        XCTAssertEqual(hiddenAmountDisplay.bills[0].name, "房租")
        XCTAssertNil(hiddenAmountDisplay.bills[0].remainingAmount)
        XCTAssertNil(hiddenAmountDisplay.sevenDayTotal)

        let hiddenAll = WidgetSnapshotStore.makeSnapshot(
            bills: bills,
            preferences: .init(overdueFrequency: .dailyOnce, privacyMode: .hideNameAndAmount),
            now: date(20), calendar: calendar
        )
        let hiddenAllDisplay = hiddenAll.display(at: date(20), calendar: calendar)
        XCTAssertNil(hiddenAllDisplay.bills[0].name)
        XCTAssertNil(hiddenAllDisplay.bills[0].remainingAmount)
    }

    @MainActor
    func testCorruptDataFallsBackToEmptySnapshot() {
        defaults.set(Data("not json".utf8), forKey: WidgetSnapshotStore.dataKey)
        XCTAssertEqual(WidgetSnapshotStore.load(from: defaults), .empty)
    }

    @MainActor
    func testSnapshotRoundTripsThroughInjectedDefaults() {
        let source = WidgetSnapshot(
            bills: [WidgetBillSnapshot(
                id: UUID(), name: "房租", dueDate: date(21),
                remainingAmount: 6_500, amountPending: false
            )],
            showsAmounts: true
        )

        WidgetSnapshotStore.save(source, to: defaults)

        XCTAssertEqual(WidgetSnapshotStore.load(from: defaults), source)
    }

    @MainActor
    func testSavingNewSnapshotRemovesLegacySensitiveCache() {
        defaults.set(Data("old sensitive snapshot".utf8), forKey: WidgetSnapshotStore.legacyDataKey)

        WidgetSnapshotStore.save(.empty, to: defaults)

        XCTAssertNil(defaults.data(forKey: WidgetSnapshotStore.legacyDataKey))
    }

    @MainActor
    func testDeleteAllClearsDefaultAppGroupWidgetSnapshot() async throws {
        let appGroupDefaults = try XCTUnwrap(
            UserDefaults(suiteName: WidgetSnapshotStore.appGroupID)
        )
        let previousSnapshot = appGroupDefaults.object(forKey: WidgetSnapshotStore.dataKey)
        let previousLegacySnapshot = appGroupDefaults.object(forKey: WidgetSnapshotStore.legacyDataKey)
        defer {
            if let previousSnapshot {
                appGroupDefaults.set(previousSnapshot, forKey: WidgetSnapshotStore.dataKey)
            } else {
                appGroupDefaults.removeObject(forKey: WidgetSnapshotStore.dataKey)
            }
            if let previousLegacySnapshot {
                appGroupDefaults.set(previousLegacySnapshot, forKey: WidgetSnapshotStore.legacyDataKey)
            } else {
                appGroupDefaults.removeObject(forKey: WidgetSnapshotStore.legacyDataKey)
            }
        }

        let snapshot = WidgetSnapshot(
            bills: [WidgetBillSnapshot(
                id: UUID(),
                name: "待清除账单",
                dueDate: date(20),
                remainingAmount: 1_234,
                amountPending: false
            )],
            showsAmounts: true
        )
        WidgetSnapshotStore.save(snapshot, to: appGroupDefaults)
        appGroupDefaults.set(Data("legacy snapshot".utf8), forKey: WidgetSnapshotStore.legacyDataKey)
        XCTAssertEqual(WidgetSnapshotStore.load(from: appGroupDefaults), snapshot)
        appGroupDefaults.set(Data("legacy snapshot".utf8), forKey: WidgetSnapshotStore.legacyDataKey)

        let container = try ModelContainer(
            for: CreditCard.self, Bill.self, BillPlan.self, PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let card = CreditCard(
            bankName: "清空测试卡",
            nickname: "清空测试卡",
            statementDay: 20,
            dueDay: 8
        )
        let bill = Bill(
            billingMonth: date(20),
            amount: 1_234,
            dueDate: date(20),
            card: card
        )
        context.insert(card)
        context.insert(bill)
        try context.save()

        let scheduler = NotificationScheduler(center: WidgetDeletionNotificationCenter())
        try await LocalDataDeletion.deleteAll(
            bills: [bill],
            plans: [],
            cards: [card],
            modelContext: context,
            notificationScheduler: scheduler
        )

        XCTAssertNil(appGroupDefaults.data(forKey: WidgetSnapshotStore.dataKey))
        XCTAssertNil(appGroupDefaults.data(forKey: WidgetSnapshotStore.legacyDataKey))
        XCTAssertEqual(WidgetSnapshotStore.load(from: appGroupDefaults), .empty)
    }

    @MainActor
    func testDisplayWindowAdvancesWithoutOpeningApp() {
        let archive = WidgetSnapshotStore.makeSnapshot(
            bills: [
                bill("今天", due: date(20), amount: 10),
                bill("第七天", due: date(27), amount: 20),
                bill("明天进入范围", due: date(28), amount: 30)
            ],
            preferences: .init(overdueFrequency: .dailyOnce, privacyMode: .full),
            now: date(20),
            calendar: calendar
        )

        XCTAssertEqual(
            archive.display(at: date(20), calendar: calendar).bills.map(\.name),
            ["今天", "第七天"]
        )
        let nextDay = archive.display(at: date(21), calendar: calendar)
        // 昨天到期、App 没打开过的账单按逾期排在最前，不能从小组件上消失。
        XCTAssertEqual(nextDay.bills.map(\.name), ["今天", "第七天", "明天进入范围"])
        XCTAssertEqual(nextDay.overdueCount, 1)
        XCTAssertEqual(nextDay.sevenDayCount, 2)
        XCTAssertEqual(nextDay.sevenDayTotal, 60, "合计含逾期的 10")
        XCTAssertEqual(nextDay.totalCount, 3)
        XCTAssertFalse(nextDay.isStale)
        XCTAssertTrue(archive.display(at: date(23), calendar: calendar).isStale, "3 天没打开 App 提示更新")
    }

    @MainActor
    func testSnapshotKeepsOverdueBillsSoWidgetIsNotFalselyEmpty() {
        let archive = WidgetSnapshotStore.makeSnapshot(
            bills: [bill("上周逾期", due: date(13), amount: 10), bill("已还", due: date(14), amount: 5, paid: 5)],
            preferences: .init(overdueFrequency: .dailyOnce, privacyMode: .full),
            now: date(20),
            calendar: calendar
        )
        let display = archive.display(at: date(20), calendar: calendar)
        XCTAssertEqual(display.overdueCount, 1)
        XCTAssertEqual(display.bills.map(\.name), ["上周逾期"])
        XCTAssertFalse(display.isEmpty)
        XCTAssertEqual(display.sevenDayTotal, 10, "只有逾期时合计不能是 0")
        XCTAssertEqual(display.totalCount, 1)
    }

    func testReminderOnlyLabelConsidersAllCountedBillsNotJustFirstThree() {
        func item(_ day: Int, _ remaining: Decimal) -> WidgetBillSnapshot {
            WidgetBillSnapshot(id: UUID(), name: nil, dueDate: date(day), remainingAmount: remaining, amountPending: false)
        }
        let reminders = [item(21, 0), item(22, 0), item(23, 0)]
        let mixed = WidgetSnapshot(bills: reminders + [item(24, 3_000)], showsAmounts: true)
            .display(at: date(20), calendar: calendar)
        XCTAssertEqual(mixed.bills.count, 3)
        XCTAssertEqual(mixed.totalCount, 4)
        XCTAssertFalse(mixed.hasOnlyReminderItems, "第 4 笔还要还钱，不能显示「待办」")

        let onlyReminders = WidgetSnapshot(bills: reminders, showsAmounts: true)
            .display(at: date(20), calendar: calendar)
        XCTAssertTrue(onlyReminders.hasOnlyReminderItems)
    }

    private func bill(_ title: String, due: Date, amount: Decimal, paid: Decimal = 0, pending: Bool = false) -> Bill {
        Bill(billingMonth: due, amount: amount, paidAmount: paid, dueDate: due, title: title, amountPending: pending, card: nil)
    }

    private func date(_ day: Int) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 8, day: day))!
    }
}

@MainActor
private final class WidgetDeletionNotificationCenter: NotificationCenterClient {
    func authorizationStatus() async -> UNAuthorizationStatus { .authorized }
    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool { true }
    func add(_ request: UNNotificationRequest) async throws {}
    func pendingRequests() async -> [UNNotificationRequest] { [] }
    func removePending(ids: [String]) {}
    func removeDelivered(ids: [String]) {}
    func removeAllPending() {}
    func removeAllDelivered() {}
}

extension WidgetSnapshotStoreTests {
    @MainActor
    func testUpcomingOverflowEntersSevenDayWindowWithoutOpeningApp() {
        let rows = (0..<33).map { _ in bill("房租", due: date(29), amount: 10) }
        let snapshot = WidgetSnapshotStore.makeSnapshot(
            bills: rows, preferences: .default, now: date(20), calendar: calendar
        )
        XCTAssertEqual(snapshot.bills.count, 32)
        XCTAssertEqual(snapshot.omittedUpcomingByDay?.count, 1)
        XCTAssertNil(snapshot.omittedUpcomingByDay?.first?.remainingAmount)
        WidgetSnapshotStore.save(snapshot, to: defaults)
        let archive = WidgetSnapshotStore.load(from: defaults)
        XCTAssertEqual(archive, snapshot)
        XCTAssertEqual(archive.display(at: date(21), calendar: calendar).totalCount, 0)
        let result = archive.display(at: date(22), calendar: calendar)
        XCTAssertFalse(result.isStale)
        XCTAssertEqual(result.totalCount, 33)
        XCTAssertEqual(result.sevenDayCount, 33)
        XCTAssertNil(result.sevenDayTotal)
    }

    @MainActor
    func testOmittedPastPendingBillCountsAsOpenWithoutOverdueOrIncompleteTotal() {
        let rows = (0..<16).map { _ in bill("房租", due: date(19), amount: 10) }
            + [bill("待填", due: date(18), amount: 0, pending: true)]
        let snapshot = WidgetSnapshotStore.makeSnapshot(
            bills: rows,
            preferences: .init(overdueFrequency: .dailyOnce, privacyMode: .full),
            now: date(20), calendar: calendar
        )
        XCTAssertEqual(snapshot.bills.count, 16)
        let result = snapshot.display(at: date(20), calendar: calendar)
        XCTAssertEqual(result.totalCount, 17)
        XCTAssertEqual(result.overdueCount, 16)
        XCTAssertEqual(result.sevenDayCount, 0)
        XCTAssertNil(result.sevenDayTotal)
    }

    @MainActor
    func testDailyOverflowIncludesRemainingAmountsUntilPendingBillEntersWindow() {
        let rows = (0..<32).map { _ in bill("房租", due: date(20), amount: 10) }
            + [
                bill("部分还款", due: date(21), amount: 80, paid: 30),
                bill("待填", due: date(28), amount: 0, pending: true)
            ]
        let snapshot = WidgetSnapshotStore.makeSnapshot(
            bills: rows,
            preferences: .init(overdueFrequency: .dailyOnce, privacyMode: .full),
            now: date(20), calendar: calendar
        )
        XCTAssertEqual(snapshot.bills.count, 32)
        XCTAssertEqual(snapshot.omittedUpcomingByDay?.count, 2)
        let today = snapshot.display(at: date(20), calendar: calendar)
        XCTAssertEqual(today.totalCount, 33)
        XCTAssertEqual(today.sevenDayTotal, 370)
        let later = snapshot.display(at: date(22), calendar: calendar)
        XCTAssertEqual(later.totalCount, 34)
        XCTAssertEqual(later.overdueCount, 33)
        XCTAssertEqual(later.sevenDayCount, 1)
        XCTAssertNil(later.sevenDayTotal)
    }

    @MainActor
    func testStaleSnapshotWithOpenBillsHidesDetailsAndTotal() {
        let snapshot = WidgetSnapshotStore.makeSnapshot(
            bills: [bill("房租", due: date(20), amount: 123)],
            preferences: .init(overdueFrequency: .dailyOnce, privacyMode: .full),
            now: date(20), calendar: calendar
        )
        XCTAssertEqual(snapshot.display(at: date(22), calendar: calendar).sevenDayTotal, 123)
        let stale = snapshot.display(at: date(23), calendar: calendar)
        XCTAssertTrue(stale.isStale)
        XCTAssertTrue(stale.bills.isEmpty)
        XCTAssertNil(stale.sevenDayTotal)
    }

    func testLegacySnapshotRequestsRefreshOnlyWhenOmittedBillsEnterWindow() throws {
        let snapshot = WidgetSnapshot(
            bills: [WidgetBillSnapshot(
                id: UUID(), name: "房租", dueDate: date(20), remainingAmount: 100, amountPending: false
            )],
            showsAmounts: true, generatedAt: date(20), omittedUpcomingFrom: date(28)
        )
        let archive = try JSONDecoder().decode(WidgetSnapshot.self, from: JSONEncoder().encode(snapshot))
        XCTAssertEqual(archive.display(at: date(20), calendar: calendar).sevenDayTotal, 100)
        let later = archive.display(at: date(21), calendar: calendar)
        XCTAssertTrue(later.isStale)
        XCTAssertNil(later.sevenDayTotal)
    }

    func testLegacySnapshotAtPastBillLimitRequiresRefreshBasedOnGenerationDay() throws {
        let past = (0..<16).map { _ in
            WidgetBillSnapshot(id: UUID(), name: "房租", dueDate: date(19), remainingAmount: 10, amountPending: false)
        }
        let legacy = WidgetSnapshot(
            bills: past, showsAmounts: true, generatedAt: date(20),
            omittedOverdueCount: 0, omittedOverdueAmount: 0
        )
        let archive = try JSONDecoder().decode(WidgetSnapshot.self, from: JSONEncoder().encode(legacy))
        let stale = archive.display(at: date(20), calendar: calendar)
        XCTAssertTrue(stale.isStale)
        XCTAssertNil(stale.sevenDayTotal)
        var complete = legacy
        complete.omittedPastPendingCount = 0
        XCTAssertEqual(complete.display(at: date(20), calendar: calendar).sevenDayTotal, 160)

        var notFullWhenGenerated = legacy
        notFullWhenGenerated.generatedAt = date(19).addingTimeInterval(3_600)
        XCTAssertFalse(notFullWhenGenerated.display(at: date(20), calendar: calendar).isStale)
    }

    func testPastPendingBillHasPendingTitleWhenCrossingMidnight() {
        let pending = WidgetBillSnapshot(
            id: UUID(), name: "信用卡", dueDate: date(20), remainingAmount: nil, amountPending: true
        )
        let upcoming = WidgetBillSnapshot(
            id: UUID(), name: "房租", dueDate: date(22), remainingAmount: 100, amountPending: false
        )
        let archive = WidgetSnapshot(bills: [pending, upcoming], showsAmounts: true, generatedAt: date(20))
        XCTAssertFalse(pending.isPastPending(at: date(20), calendar: calendar))
        XCTAssertEqual(archive.display(at: date(20), calendar: calendar).statusTitle, "未来 7 天")
        let tomorrow = archive.display(at: date(21), calendar: calendar)
        XCTAssertTrue(pending.isPastPending(at: date(21), calendar: calendar))
        XCTAssertEqual(tomorrow.overdueCount, 0)
        XCTAssertEqual(tomorrow.pastPendingCount, 1)
        XCTAssertEqual(tomorrow.totalCount, 2)
        XCTAssertEqual(tomorrow.statusTitle, "待填金额 1 笔")
    }
}
