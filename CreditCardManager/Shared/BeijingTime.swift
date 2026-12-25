import Foundation

enum BeijingTime {
    static let zone = TimeZone(identifier: "Asia/Shanghai")!

    static var isLocal: Bool { NSTimeZone.system.secondsFromGMT() == zone.secondsFromGMT() }

    static func useAsDefault() {
        NSTimeZone.default = zone
    }

    static func sourceZone(for billingMonth: Date?, fallback: TimeZone) -> TimeZone {
        guard let billingMonth, billingMonth.timeIntervalSinceReferenceDate > 0 else { return fallback }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        guard let nextMonth = calendar.dateInterval(of: .month, for: billingMonth)?.end else { return fallback }
        let gap = nextMonth.timeIntervalSince(billingMonth)
        guard gap > 0, gap <= 6 * 3600, gap.truncatingRemainder(dividingBy: 900) == 0 else { return fallback }
        let offset = zone.secondsFromGMT(for: billingMonth) + Int(gap)
        return TimeZone(secondsFromGMT: offset) ?? fallback
    }

    static func day(_ date: Date, from system: TimeZone) -> Date {
        guard date.timeIntervalSinceReferenceDate > 0,
              system.secondsFromGMT(for: date) != zone.secondsFromGMT(for: date) else { return date }
        var local = Calendar(identifier: .gregorian)
        local.timeZone = system
        var beijing = local
        beijing.timeZone = zone
        guard beijing.startOfDay(for: date) != date else { return date }
        if local.startOfDay(for: date) != date {
            let offset = system.secondsFromGMT(for: date)
            let difference = offset - zone.secondsFromGMT(for: date)
            guard difference > 0, system == TimeZone(secondsFromGMT: offset),
                  let nextDay = beijing.dateInterval(of: .day, for: date)?.end else { return date }
            let gap = nextDay.timeIntervalSince(date)
            guard gap > 0, gap <= 6 * 3600,
                  [1800.0, 3600.0].contains(abs(gap - Double(difference))) else { return date }
            return nextDay
        }
        return beijing.date(from: local.dateComponents([.year, .month, .day], from: date)) ?? date
    }
}
