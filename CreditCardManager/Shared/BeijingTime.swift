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
        guard let month = calendar.dateInterval(of: .month, for: billingMonth) else { return fallback }
        let elapsed = billingMonth.timeIntervalSince(month.start)
        let gap = elapsed >= 18 * 3600 && elapsed <= 20 * 3600 ? -elapsed : month.end.timeIntervalSince(billingMonth)
        guard gap <= 6 * 3600, gap.truncatingRemainder(dividingBy: 900) == 0 else { return fallback }
        let offset = zone.secondsFromGMT(for: billingMonth) + Int(gap)
        return TimeZone(secondsFromGMT: offset) ?? fallback
    }

    static func day(
        _ date: Date, from source: TimeZone, manualIn system: TimeZone? = nil, midnightOnly: Bool = false,
        onAmbiguity: () -> Void = {}
    ) -> Date {
        guard date.timeIntervalSinceReferenceDate > 0, source != zone || system != nil else { return date }
        var local = Calendar(identifier: .gregorian)
        var beijing = local
        beijing.timeZone = zone
        guard beijing.startOfDay(for: date) != date else { return date }
        local.timeZone = source
        if let system, system != source {
            if local.startOfDay(for: date) != date {
                local.timeZone = system
            } else if abs(system.secondsFromGMT(for: date) - source.secondsFromGMT(for: date)) == 86_400 {
                onAmbiguity()
            }
        }
        if local.startOfDay(for: date) != date {
            guard let nextDay = beijing.dateInterval(of: .day, for: date)?.end else { return date }
            let gap = nextDay.timeIntervalSince(date)
            if system != nil {
                guard midnightOnly, gap > 0, gap < 4 * 3600,
                      gap.truncatingRemainder(dividingBy: 1800) == 0 || gap == 45 * 60 else { return date }
                return nextDay
            }
            let offset = source.secondsFromGMT(for: date)
            let difference = offset - zone.secondsFromGMT(for: date)
            guard difference > 0, source == TimeZone(secondsFromGMT: offset), gap > 0, gap <= 6 * 3600,
                  [1800.0, 3600.0].contains(abs(gap - Double(difference))) else { return date }
            return nextDay
        }
        return beijing.date(from: local.dateComponents([.year, .month, .day], from: date)) ?? date
    }
}
