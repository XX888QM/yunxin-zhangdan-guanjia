import SwiftUI
import UIKit

enum AppStyle {
    static let canvas = adaptive(light: 0xF2F5F9, dark: 0x0D121B)
    static let surface = adaptive(light: 0xFFFFFF, dark: 0x1A2331)
    static let ink = adaptive(light: 0x15283D, dark: 0xF2F5FA)
    static let secondary = adaptive(light: 0x53667C, dark: 0xB2BFD0)
    static let accent = adaptive(light: 0x125CBD, dark: 0x89BCFF)
    static let tintSurface = adaptive(light: 0xE7F0FF, dark: 0x203955)
    static let line = adaptive(light: 0xDDE5EF, dark: 0x36465B)
    static let navy = adaptive(light: 0x142E50, dark: 0x1A3458)
    static let buttonFill = adaptive(light: 0x125CBD, dark: 0x1764C5)
    static let radius: CGFloat = 18

    static func adaptive(light: UInt32, dark: UInt32) -> Color {
        Color(UIColor { traits in
            let rgb = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(
                red: CGFloat((rgb >> 16) & 0xFF) / 255,
                green: CGFloat((rgb >> 8) & 0xFF) / 255,
                blue: CGFloat(rgb & 0xFF) / 255,
                alpha: 1
            )
        })
    }
}

extension View {
    func appPanel(_ inset: CGFloat = 16) -> some View {
        let shape = RoundedRectangle(cornerRadius: AppStyle.radius, style: .continuous)
        return padding(inset)
            .background(AppStyle.surface, in: shape)
            .overlay(shape.strokeBorder(AppStyle.line.opacity(0.6), lineWidth: 0.6).allowsHitTesting(false))
    }

    func appListStyle() -> some View {
        scrollContentBackground(.hidden)
            .background(AppStyle.canvas)
            .listSectionSpacing(16)
    }

    @ViewBuilder
    func solidTopEdge() -> some View {
        if #available(iOS 26.0, *) {
            scrollEdgeEffectStyle(.hard, for: .top)
        } else {
            self
        }
    }
}

struct AppIcon: View {
    let name: String
    let size: CGFloat

    init(_ name: String, size: CGFloat = 20) {
        self.name = name
        self.size = size
    }

    var body: some View {
        Image("Lucide-\(name)")
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

struct AppIconTile: View {
    let name: String
    let color: Color
    let size: CGFloat

    init(_ name: String, color: Color = AppStyle.accent, size: CGFloat = 36) {
        self.name = name
        self.color = color
        self.size = size
    }

    var body: some View {
        AppIcon(name, size: size * 0.54)
            .foregroundStyle(color)
            .frame(width: size, height: size)
            .background(color.opacity(0.105), in: RoundedRectangle(cornerRadius: size * 0.3, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// 状态色：浅色、深色下与背景的文字对比度都 ≥ 4.5:1（系统橙在白底只有约 2.2:1）。
/// 颜色必须和文字或图标一起出现，不能只靠颜色区分状态。
enum AppStatusColor {
    static let overdue = AppStyle.adaptive(light: 0xB62337, dark: 0xFF8891)
    static let soon = AppStyle.adaptive(light: 0x99460B, dark: 0xFFBD76)
    static let paid = AppStyle.adaptive(light: 0x08715D, dark: 0x66D7B8)
}

/// 一种状态怎么显示：文字 + 颜色 + 图标，三者一起用。
struct BillStatusStyle: Equatable {
    let title: String
    let tint: Color
    let symbol: String
    var iconName: String {
        switch symbol {
        case "exclamationmark.circle.fill": "circle-alert"
        case "checkmark.circle.fill": "circle-check"
        case "clock.fill": "clock"
        case "forward.end": "skip-forward"
        case "pencil.circle": "pencil"
        case "circle.lefthalf.filled": "circle-percent"
        case "pause.circle": "circle-pause"
        default: "circle"
        }
    }
}

extension BillStatus {
    /// 只看金额状态的说法；需要具体到期日、待还余额或跳过状态时用 `Bill.statusStyle`。
    var statusStyle: BillStatusStyle {
        switch self {
        case .overdue: BillStatusStyle(title: "已逾期", tint: AppStatusColor.overdue, symbol: "exclamationmark.circle.fill")
        case .pendingAmount: BillStatusStyle(title: "金额待填", tint: AppStatusColor.soon, symbol: "pencil.circle")
        case .partial: BillStatusStyle(title: "部分还款", tint: AppStatusColor.soon, symbol: "circle.lefthalf.filled")
        case .unpaid: BillStatusStyle(title: "待还款", tint: AppStyle.secondary, symbol: "circle")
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
        case 0: BillStatusStyle(title: "今日到期", tint: AppStatusColor.soon, symbol: "clock.fill")
        case 1...3: BillStatusStyle(title: "距到期 \(days) 天", tint: AppStatusColor.soon, symbol: "clock.fill")
        default: nil
        }
        if isReminderItem {
            if completedAt != nil {
                return BillStatusStyle(title: "已办理", tint: AppStatusColor.paid, symbol: "checkmark.circle.fill")
            }
            if days < 0 { return BillStatus.overdue.statusStyle }
            return soon ?? BillStatusStyle(title: "待办理", tint: AppStyle.secondary, symbol: "circle")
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
                title: "剩余应还 \(AppFormat.currency(remaining))",
                tint: AppStatusColor.soon,
                symbol: "circle.lefthalf.filled"
            )
        case .overdue where paidAmount > 0 && remaining > 0:
            // 行里写的是整期金额：还过一部分时要把还差多少说出来，和「还清这期 ¥X」按钮对得上。
            let overdue = status.statusStyle
            return BillStatusStyle(
                title: "\(overdue.title) · 剩余应还 \(AppFormat.currency(remaining))",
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

struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        ActionLabel(configuration: configuration, primary: true)
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        ActionLabel(configuration: configuration, primary: false)
    }
}

private struct ActionLabel: View {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.dynamicTypeSize) private var typeSize
    let configuration: ButtonStyleConfiguration
    let primary: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let destructive = configuration.role == .destructive
        let fill = destructive ? Color(red: 0.72, green: 0.12, blue: 0.18) : AppStyle.buttonFill
        configuration.label
            .font(.callout.weight(.semibold))
            .foregroundStyle(primary ? .white : (destructive ? AppStatusColor.overdue : AppStyle.accent))
            .multilineTextAlignment(.center)
            .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
            .minimumScaleFactor(0.85)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(primary ? fill : (destructive ? AppStatusColor.overdue.opacity(0.1) : AppStyle.tintSurface), in: shape)
            .contentShape(shape)
            .opacity(enabled ? (configuration.isPressed ? 0.78 : 1) : 0.48)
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
