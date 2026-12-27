import Foundation

#if !WIDGET_EXTENSION
import WidgetKit
#endif

struct WidgetBillSnapshot: Codable, Equatable, Identifiable {
    let id: UUID
    let name: String?
    let dueDate: Date
    let remainingAmount: Decimal?
    let amountPending: Bool

    func isPastPending(at date: Date, calendar: Calendar = .current) -> Bool {
        amountPending && dueDate < calendar.startOfDay(for: date)
    }
}

struct WidgetSnapshot: Codable, Equatable {
    let bills: [WidgetBillSnapshot]
    let showsAmounts: Bool
    /// App 写入快照的时间；旧快照没有该字段。超过 `staleDays` 天未更新时小组件提示打开 App。
    var generatedAt: Date? = nil
    /// 生成快照时超出 16 笔上限、未写入的逾期账单数，展示时补进笔数。
    var omittedOverdueCount: Int? = nil
    /// 这些未写入的逾期账单的剩余金额合计（隐藏金额时为 nil）；旧快照没有该字段时合计不显示，避免少算。
    var omittedOverdueAmount: Decimal? = nil
    /// 因候选上限没写入的未来账单里最早的还款日；落在展示窗口内时合计不显示，避免少算。
    var omittedUpcomingFrom: Date? = nil
    var omittedPastPendingCount: Int? = nil
    var omittedUpcomingByDay: [DailySummary]? = nil

    struct DailySummary: Codable, Equatable {
        let day: Date
        let count: Int
        let pendingCount: Int
        let remainingAmount: Decimal?
    }

    static let empty = WidgetSnapshot(bills: [], showsAmounts: false)
    static let staleDays = 3
    static let pastBillLimit = 16

    func display(
        at date: Date,
        calendar: Calendar = .current
    ) -> WidgetDisplaySnapshot {
        let today = calendar.startOfDay(for: date)
        guard let deadline = calendar.date(byAdding: .day, value: 7, to: today) else {
            return .empty
        }
        let isStale = generatedAt.map {
            (calendar.dateComponents([.day], from: calendar.startOfDay(for: $0), to: today).day ?? 0)
                >= Self.staleDays
        } ?? false
        let missingSummary = omittedUpcomingByDay == nil
            && (omittedUpcomingFrom.map { calendar.startOfDay(for: $0) <= deadline } ?? false)
        let generatedDay = calendar.startOfDay(for: generatedAt ?? date)
        let missingPastPendingCount = omittedPastPendingCount == nil
            && bills.filter { $0.dueDate < generatedDay }.count >= Self.pastBillLimit
        if isStale || missingSummary || missingPastPendingCount {
            return WidgetDisplaySnapshot(bills: [], sevenDayTotal: nil, sevenDayCount: 0, isStale: true)
        }
        // 逾期账单不能从小组件上消失，否则用户会以为已经没有要还的。
        let overdue = bills.filter { calendar.startOfDay(for: $0.dueDate) < today }
        let visible = bills.filter {
            let due = calendar.startOfDay(for: $0.dueDate)
            return due >= today && due <= deadline
        }
        // 合计包含逾期：只有逾期时不能显示「待还 ¥0」。
        let counted = overdue + visible
        let omittedCount = omittedOverdueCount ?? 0
        let pastPendingCount = omittedPastPendingCount ?? 0
        let summaries = (omittedUpcomingByDay ?? []).filter { $0.day <= deadline }
        let extraUpcoming = summaries.filter { $0.day >= today }.reduce(0) { $0 + $1.count }
        let extraPast = summaries.filter { $0.day < today }
        let total = counted.reduce(Decimal.zero) {
            $0 + ($1.remainingAmount ?? 0)
        } + (omittedOverdueAmount ?? 0) + summaries.reduce(Decimal.zero) { $0 + ($1.remainingAmount ?? 0) }
        let totalKnown = showsAmounts && pastPendingCount == 0
            && (omittedCount == 0 || omittedOverdueAmount != nil)
            && summaries.allSatisfy { $0.pendingCount == 0 && $0.remainingAmount != nil }
            && counted.allSatisfy { !$0.amountPending && $0.remainingAmount != nil }
        // 与 App 一致：没填金额的账单算「待补金额」，不算逾期。
        let overdueCount = overdue.filter { !$0.amountPending }.count + omittedCount
            + extraPast.reduce(0) { $0 + $1.count - $1.pendingCount }
        return WidgetDisplaySnapshot(
            bills: Array(counted.prefix(3)),
            sevenDayTotal: totalKnown ? total : nil,
            sevenDayCount: visible.count + extraUpcoming,
            overdueCount: overdueCount,
            totalCount: counted.count + omittedCount + pastPendingCount + extraUpcoming + extraPast.reduce(0) { $0 + $1.count },
            // 看全部计入的账单，不能只看展示的前 3 笔。
            hasOnlyReminderItems: !counted.isEmpty && totalKnown && total == 0
        )
    }
}

struct WidgetDisplaySnapshot: Equatable {
    let bills: [WidgetBillSnapshot]
    let sevenDayTotal: Decimal?
    let sevenDayCount: Int
    var overdueCount: Int = 0
    var isStale: Bool = false
    /// 逾期 + 未来 7 天的总笔数。
    var totalCount: Int = 0
    /// 计入的账单全是到期事项（金额已知为 0）：圆形组件写「待办」而不是「待还」。金额被隐私隐藏时分不出，为 false。
    var hasOnlyReminderItems: Bool = false

    var isEmpty: Bool { bills.isEmpty && overdueCount == 0 }
    var pastPendingCount: Int { max(0, totalCount - sevenDayCount - overdueCount) }

    var statusTitle: String {
        if overdueCount > 0 { return "已逾期 \(overdueCount) 笔" }
        if pastPendingCount > 0 { return "待填金额 \(pastPendingCount) 笔" }
        return "未来 7 天"
    }

    static let empty = WidgetDisplaySnapshot(bills: [], sevenDayTotal: nil, sevenDayCount: 0)
}

enum WidgetSnapshotStore {
    static let appGroupID = "group.com.yunxin.creditcardmanager"
    static let dataKey = "widget.snapshot.v2"
    static let legacyDataKey = "widget.snapshot.v1"

    static func load(from defaults: UserDefaults? = UserDefaults(suiteName: appGroupID)) -> WidgetSnapshot {
        defaults?.removeObject(forKey: legacyDataKey)
        guard let data = defaults?.data(forKey: dataKey),
              let snapshot = try? JSONDecoder().decode(WidgetSnapshot.self, from: data)
        else { return .empty }
        return snapshot
    }

    static func save(_ snapshot: WidgetSnapshot, to defaults: UserDefaults? = UserDefaults(suiteName: appGroupID)) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        defaults?.set(data, forKey: dataKey)
        defaults?.removeObject(forKey: legacyDataKey)
    }

#if !WIDGET_EXTENSION
    static func makeSnapshot(
        bills: [Bill],
        preferences: NotificationPreferences,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> WidgetSnapshot {
        let today = calendar.startOfDay(for: now)
        let candidateDeadline = calendar.date(byAdding: .day, value: 35, to: today) ?? .distantFuture
        let open = bills.filter {
            $0.isOpen
        }
        // 逾期账单（最多 16 笔，最近逾期的优先）+ 未来 35 天候选（最多 32 笔）。
        let allOverdue = open.filter { calendar.startOfDay(for: $0.dueDate) < today }
        let overdue = allOverdue.sorted { $0.dueDate > $1.dueDate }.prefix(WidgetSnapshot.pastBillLimit).reversed()
        let shownOverdueIDs = Set(overdue.map(\.id))
        let omittedOverdueBills = allOverdue.filter { !$0.amountPending && !shownOverdueIDs.contains($0.id) }
        let omittedOverdue = omittedOverdueBills.count
        let allUpcoming = open.filter {
            let due = calendar.startOfDay(for: $0.dueDate)
            return due >= today && due <= candidateDeadline
        }.sorted { $0.dueDate < $1.dueDate }
        // 近 8 天（今天展示的 7 天窗口加一天余量）全部写入，不受 32 笔上限；之后的再补到 32 笔。
        let upcoming = allUpcoming.prefix(32)
        let omittedUpcoming = allUpcoming.dropFirst(upcoming.count)
        let visible = Array(overdue) + Array(upcoming)

        let amountVisible = preferences.privacyMode == .full
        let nameVisible = preferences.privacyMode != .hideNameAndAmount
        let summaries = Dictionary(grouping: omittedUpcoming) { calendar.startOfDay(for: $0.dueDate) }
            .map { day, rows in
                let pendingCount = rows.filter(\.amountPending).count
                return WidgetSnapshot.DailySummary(
                    day: day,
                    count: rows.count,
                    pendingCount: pendingCount,
                    remainingAmount: amountVisible && pendingCount == 0
                        ? rows.reduce(Decimal.zero) { $0 + BillRules.remaining(amount: $1.amount, paid: $1.paidAmount) }
                        : nil
                )
            }.sorted { $0.day < $1.day }
        let candidates = visible.map {
            WidgetBillSnapshot(
                id: $0.id,
                name: nameVisible ? $0.displayName : nil,
                dueDate: $0.dueDate,
                remainingAmount: amountVisible && !$0.amountPending
                    ? BillRules.remaining(amount: $0.amount, paid: $0.paidAmount) : nil,
                amountPending: $0.amountPending
            )
        }
        return WidgetSnapshot(
            bills: Array(candidates),
            showsAmounts: amountVisible,
            generatedAt: now,
            omittedOverdueCount: omittedOverdue,
            omittedOverdueAmount: preferences.privacyMode == .full
                ? omittedOverdueBills.reduce(Decimal.zero) { $0 + BillRules.remaining(amount: $1.amount, paid: $1.paidAmount) }
                : nil,
            omittedUpcomingFrom: omittedUpcoming.first?.dueDate,
            omittedPastPendingCount: allOverdue.count - overdue.count - omittedOverdue,
            omittedUpcomingByDay: summaries
        )
    }

    static func refresh(bills: [Bill], preferences: NotificationPreferences) {
        save(makeSnapshot(bills: bills, preferences: preferences))
        WidgetCenter.shared.reloadAllTimelines()
    }

    static func clear(
        from defaults: UserDefaults? = UserDefaults(suiteName: appGroupID),
        reload: () -> Void = { WidgetCenter.shared.reloadAllTimelines() }
    ) {
        defaults?.removeObject(forKey: dataKey)
        defaults?.removeObject(forKey: legacyDataKey)
        reload()
    }
#endif
}
