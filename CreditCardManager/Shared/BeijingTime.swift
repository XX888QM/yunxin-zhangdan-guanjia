import Foundation

enum BeijingTime {
    static let zone = TimeZone(identifier: "Asia/Shanghai")!

    static var isLocal: Bool { NSTimeZone.system.secondsFromGMT() == zone.secondsFromGMT() }

    static func useAsDefault() {
        NSTimeZone.default = zone
    }

    static func day(_ date: Date, from system: TimeZone) -> Date {
        guard date.timeIntervalSinceReferenceDate > 0,
              system.secondsFromGMT(for: date) != zone.secondsFromGMT(for: date) else { return date }
        var local = Calendar(identifier: .gregorian)
        local.timeZone = system
        var beijing = local
        beijing.timeZone = zone
        guard local.startOfDay(for: date) == date, beijing.startOfDay(for: date) != date else { return date }
        return beijing.date(from: local.dateComponents([.year, .month, .day], from: date)) ?? date
    }
}
