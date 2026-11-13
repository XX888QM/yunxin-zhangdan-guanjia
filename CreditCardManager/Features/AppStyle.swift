import SwiftUI
import UIKit

// 1.0.12 共享样式与格式：先只新增，后续界面包再逐步替换各页面里自带的那一份。
// 名字刻意避开各文件现有的 private currency / BillStatus.title，避免同名歧义。

/// 状态色：浅色、深色下与背景的文字对比度都 ≥ 4.5:1（系统橙在白底只有约 2.2:1）。
/// 颜色必须和文字或图标一起出现，不能只靠颜色区分状态。
enum AppStatusColor {
    static let overdue = adaptive(light: 0xD70015, dark: 0xFF6961)
    static let soon = adaptive(light: 0xC93400, dark: 0xFF9F0A)
    static let paid = adaptive(light: 0x1F7A35, dark: 0x30D158)

    private static func adaptive(light: UInt32, dark: UInt32) -> Color {
        Color(UIColor { $0.userInterfaceStyle == .dark ? rgb(dark) : rgb(light) })
    }

    private static func rgb(_ hex: UInt32) -> UIColor {
        UIColor(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}

/// 一种状态怎么显示：文字 + 颜色 + 图标，三者一起用。
struct BillStatusStyle: Equatable {
    let title: String
    let tint: Color
    let symbol: String
}

extension BillStatus {
    /// 只看金额状态的说法；需要「今天到期 / 还剩 N 天 / 还差 ¥X / 已跳过」时用 `Bill.statusStyle`。
    var statusStyle: BillStatusStyle {
        switch self {
        case .overdue: BillStatusStyle(title: "已逾期", tint: AppStatusColor.overdue, symbol: "exclamationmark.circle.fill")
        case .pendingAmount: BillStatusStyle(title: "金额待填", tint: AppStatusColor.soon, symbol: "pencil.circle")
        case .partial: BillStatusStyle(title: "还了一部分", tint: AppStatusColor.soon, symbol: "circle.lefthalf.filled")
        case .unpaid: BillStatusStyle(title: "待还", tint: .secondary, symbol: "circle")
        case .paid: BillStatusStyle(title: "已还清", tint: AppStatusColor.paid, symbol: "checkmark.circle.fill")
        }
    }
}

extension Bill {
    /// 单期完整状态：已跳过、到期事项（已办 / 已逾期 / 待办）、临期（≤3 天）和还差多少都在这里定。
    func statusStyle(now: Date = Date(), calendar: Calendar = .current) -> BillStatusStyle {
        if isSkipped {
            return BillStatusStyle(title: "已跳过", tint: .secondary, symbol: "forward.end")
        }
        let days = calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: now),
            to: calendar.startOfDay(for: dueDate)
        ).day ?? 0
        let soon: BillStatusStyle? = switch days {
        case 0: BillStatusStyle(title: "今天到期", tint: AppStatusColor.soon, symbol: "clock.fill")
        case 1...3: BillStatusStyle(title: "还剩 \(days) 天", tint: AppStatusColor.soon, symbol: "clock.fill")
        default: nil
        }
        if isReminderItem {
            if completedAt != nil {
                return BillStatusStyle(title: "已办", tint: AppStatusColor.paid, symbol: "checkmark.circle.fill")
            }
            if days < 0 { return BillStatus.overdue.statusStyle }
            return soon ?? BillStatusStyle(title: "待办", tint: .secondary, symbol: "circle")
        }
        let status = BillRules.status(
            amount: amount,
            paid: paidAmount,
            dueDate: dueDate,
            now: now,
            calendar: calendar,
            amountPending: amountPending
        )
        let remaining = BillRules.remaining(amount: amount, paid: paidAmount)
        switch status {
        case .partial:
            return BillStatusStyle(
                title: "还差 \(AppFormat.currency(remaining))",
                tint: AppStatusColor.soon,
                symbol: "circle.lefthalf.filled"
            )
        case .overdue where paidAmount > 0 && remaining > 0:
            // 行里写的是整期金额：还过一部分时要把还差多少说出来，和「还清这期 ¥X」按钮对得上。
            let overdue = status.statusStyle
            return BillStatusStyle(
                title: "\(overdue.title) · 还差 \(AppFormat.currency(remaining))",
                tint: overdue.tint,
                symbol: overdue.symbol
            )
        case .unpaid:
            return soon ?? status.statusStyle
        default:
            return status.statusStyle
        }
    }
}

/// 表单保存、详情页主按钮：全宽、至少 50 高、圆角 12、主题色底白字；文字始终一行，放不下时缩小字号而不折行。
struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(.white)
            .lineLimit(1)
            // ponytail: 辅助大字号下长标题（「还清 11月20日 周五这期 ¥6,500」）要缩到一半才放得下一行。
            .minimumScaleFactor(0.5)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(isEnabled ? Color.accentColor : Color.gray, in: RoundedRectangle(cornerRadius: 12))
            .opacity(configuration.isPressed ? 0.8 : 1)
            .contentShape(RoundedRectangle(cornerRadius: 12))
    }
}

/// 全 App 统一的金额、日期写法；不依赖系统地区设置。
enum AppFormat {
    /// 「¥3,280」「¥3,280.50」：带千分位，有分时才显示两位小数；历史上多于两位的小数原样保留。
    static func currency(_ amount: Decimal) -> String {
        let hasFraction = NSDecimalNumber(decimal: amount).stringValue.contains(".")
        let digits = hasFraction ? BillInputRules.displayFractionDigits(for: amount) : 0
        return amount.formatted(
            .currency(code: "CNY")
                .precision(.fractionLength(digits))
                .locale(Locale(identifier: "zh_CN"))
        )
    }

    /// 「11月15日 周六」；不在今年时写成「2027年1月5日」。
    static func dueDate(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day, .weekday], from: date)
        let monthDay = "\(parts.month ?? 0)月\(parts.day ?? 0)日"
        guard parts.year == calendar.component(.year, from: now) else {
            return "\(parts.year ?? 0)年\(monthDay)"
        }
        let weekdays = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]
        return "\(monthDay) \(weekdays[((parts.weekday ?? 1) - 1 + 7) % 7])"
    }
}
