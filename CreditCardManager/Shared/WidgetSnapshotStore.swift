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
}

struct WidgetSnapshot: Codable, Equatable {
    let bills: [WidgetBillSnapshot]
    let showsAmounts: Bool

    static let empty = WidgetSnapshot(bills: [], showsAmounts: false)

    func display(
        at date: Date,
        calendar: Calendar = .current
    ) -> WidgetDisplaySnapshot {
        let today = calendar.startOfDay(for: date)
        guard let deadline = calendar.date(byAdding: .day, value: 7, to: today) else {
            return .empty
        }
        let visible = bills.filter {
            let due = calendar.startOfDay(for: $0.dueDate)
            return due >= today && due <= deadline
        }
        let total = visible.reduce(Decimal.zero) {
            $0 + ($1.remainingAmount ?? 0)
        }
        return WidgetDisplaySnapshot(
            bills: Array(visible.prefix(3)),
            sevenDayTotal: showsAmounts && !visible.contains(where: \.amountPending) ? total : nil,
            sevenDayCount: visible.count
        )
    }
}

struct WidgetDisplaySnapshot: Equatable {
    let bills: [WidgetBillSnapshot]
    let sevenDayTotal: Decimal?
    let sevenDayCount: Int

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
        let visible = bills.filter {
            let due = calendar.startOfDay(for: $0.dueDate)
            return !$0.isSkipped && ($0.amountPending || BillRules.remaining(amount: $0.amount, paid: $0.paidAmount) > 0)
                && due >= today && due <= candidateDeadline
        }.sorted { $0.dueDate < $1.dueDate }.prefix(32)

        let amountVisible = preferences.privacyMode == .full
        let nameVisible = preferences.privacyMode != .hideNameAndAmount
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
            showsAmounts: amountVisible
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
