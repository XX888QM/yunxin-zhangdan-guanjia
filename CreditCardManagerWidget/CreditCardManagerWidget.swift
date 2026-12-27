import SwiftUI
import WidgetKit

@main
struct CreditCardManagerWidgetBundle: WidgetBundle {
    init() { BeijingTime.useAsDefault() }

    var body: some Widget { CreditCardManagerWidget() }
}

struct CreditCardManagerWidget: Widget {
    let kind = "CreditCardManagerWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: Provider()) { entry in
            WidgetView(date: entry.date, snapshot: entry.snapshot)
        }
        .configurationDisplayName("账单提醒")
        .description("查看逾期账单和未来 7 天的到期安排")
        .supportedFamilies([
            .systemSmall, .systemMedium,
            .accessoryRectangular, .accessoryInline, .accessoryCircular
        ])
    }
}

private struct Entry: TimelineEntry {
    let date: Date
    let snapshot: WidgetDisplaySnapshot
}

private struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> Entry {
        Entry(date: .now, snapshot: .preview)
    }

    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
        let now = Date()
        let snapshot = context.isPreview
            ? WidgetDisplaySnapshot.preview
            : WidgetSnapshotStore.load().display(at: now)
        completion(Entry(date: now, snapshot: snapshot))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        let archive = WidgetSnapshotStore.load()
        let calendar = Calendar.current
        let now = Date()
        let today = calendar.startOfDay(for: now)
        var entries = [Entry(date: now, snapshot: archive.display(at: now, calendar: calendar))]
        for offset in 1...7 {
            guard let date = calendar.date(byAdding: .day, value: offset, to: today) else { continue }
            entries.append(Entry(date: date, snapshot: archive.display(at: date, calendar: calendar)))
        }
        completion(Timeline(entries: entries, policy: .atEnd))
    }
}

private struct WidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let date: Date
    let snapshot: WidgetDisplaySnapshot

    var body: some View {
        Group {
            if isLockScreen && snapshot.isStale {
                if family == .accessoryCircular {
                    ZStack {
                        AccessoryWidgetBackground()
                        Text("待更新")
                            .font(.caption2.bold())
                            .minimumScaleFactor(0.7)
                            .lineLimit(1)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("请打开应用更新账单")
                } else {
                    Text("请打开应用更新账单")
                }
            } else if isLockScreen {
                LockScreenWidgetView(family: family, date: date, snapshot: snapshot)
            } else if snapshot.bills.isEmpty {
                EmptyWidgetView(isStale: snapshot.isStale)
            } else if family == .systemSmall {
                SmallWidgetView(
                    date: date,
                    snapshot: snapshot,
                    compact: dynamicTypeSize.isAccessibilitySize
                )
            } else {
                // 辅助大字号也会被下面钳到 xxxLarge：中号照 xxxLarge 排两行，不丢表头笔数和「另有 N 笔」。
                MediumWidgetView(date: date, snapshot: snapshot)
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .containerBackground(for: .widget) {
            if isLockScreen { Color.clear } else { WidgetBackground() }
        }
    }

    private var isLockScreen: Bool {
        [.accessoryRectangular, .accessoryInline, .accessoryCircular].contains(family)
    }
}

/// 锁屏小组件：系统单色渲染，不用自定义背景；名称和金额标记隐私，设备锁定时可被系统遮盖。
/// 笔数一律用 totalCount（逾期 + 未来 7 天），和桌面小组件、合计口径一致。
private struct LockScreenWidgetView: View {
    let family: WidgetFamily
    let date: Date
    let snapshot: WidgetDisplaySnapshot

    var body: some View {
        let first = snapshot.bills.first
        switch family {
        case .accessoryInline:
            if snapshot.overdueCount > 0 {
                Text("已逾期 \(snapshot.overdueCount) 笔，请尽快处理")
                    .privacySensitive()
            } else if let first {
                Text("\(first.name ?? "账单") \(dueSentence(from: date, bill: first))")
                    .privacySensitive()
            } else {
                Text("未来 7 天暂无待办")
            }
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                VStack(spacing: 0) {
                    Text("\(circularCount)")
                        .font(.title2.bold())
                        .widgetAccentable()
                        .privacySensitive()
                    Text(circularLabel)
                        .font(.caption2)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(snapshot.totalCount > 0 ? rectangularTitle : "未来 7 天暂无待办")
            .widgetURL(first.map(billURL))
        default:
            // 大字号下三行超出 76pt 高：放不下就合成两行（逾期天数在前，名字可被截断）。
            ViewThatFits(in: .vertical) {
                rectangular(first: first, showsAmount: true)
                rectangular(first: first, showsAmount: false)
            }
            .widgetURL(first.map(billURL))
        }
    }

    private func rectangular(first: WidgetBillSnapshot?, showsAmount: Bool) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Label(rectangularTitle,
                  systemImage: snapshot.overdueCount > 0 ? "exclamationmark.circle.fill" : "creditcard.fill")
                .font(.headline)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .widgetAccentable()
                .privacySensitive()
            if let first {
                Text("\(dueText(from: date, bill: first)) · \(first.name ?? "账单")")
                    .lineLimit(1)
                    .privacySensitive()
                let amount = amountText(first, at: date)
                if showsAmount, !amount.isEmpty {
                    Text(amount)
                        .lineLimit(1)
                        .widgetAccentable()
                        .privacySensitive()
                }
            } else {
                Text("暂无待办")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var rectangularTitle: String {
        if snapshot.overdueCount > 0 || snapshot.pastPendingCount > 0 { return snapshot.statusTitle }
        return snapshot.totalCount > 0 ? "未来 7 天 \(snapshot.totalCount) 笔" : "未来 7 天"
    }

    private var circularCount: Int {
        if snapshot.overdueCount > 0 { return snapshot.overdueCount }
        return snapshot.pastPendingCount > 0 ? snapshot.pastPendingCount : snapshot.totalCount
    }

    private var circularLabel: String {
        if snapshot.overdueCount > 0 { return "逾期" }
        if snapshot.pastPendingCount > 0 { return "待填" }
        return snapshot.hasOnlyReminderItems ? "待办" : "待还"
    }
}

/// 小组件背景永远是深色墨蓝，直接写死规范里的深色版状态色，不跟随系统深浅色。
private enum WidgetColor {
    static let overdue = Color(hex: 0xFF6961)
    static let soon = Color(hex: 0xFF9F0A)
    static let paid = Color(hex: 0x30D158)
    static let ink = [Color(hex: 0x142E50), Color(hex: 0x1E436D)]
}

private extension Color {
    init(hex: UInt32) {
        self.init(
            red: Double(hex >> 16 & 0xFF) / 255,
            green: Double(hex >> 8 & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}

private struct WidgetBackground: View {
    var body: some View {
        LinearGradient(colors: WidgetColor.ink, startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

private struct WidgetHeader: View {
    let snapshot: WidgetDisplaySnapshot
    let compact: Bool
    /// 小号放不下图标、标题和笔数三样，只在有空间时显示图标。
    var showsIcon = true

    var body: some View {
        let overdue = snapshot.overdueCount
        HStack(spacing: 8) {
            if showsIcon {
                Image(systemName: "creditcard.fill")
                    .font(.caption.weight(.bold))
                    .frame(width: 26, height: 26)
                    .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
            }
            Text(snapshot.statusTitle)
                .font(.caption.weight(.bold))
                .foregroundStyle(overdue > 0 ? WidgetColor.overdue : .white)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .widgetAccentable()
            Spacer(minLength: 4)
            if !compact {
                Text("\(snapshot.totalCount)笔")
                    .font(.caption2.weight(.bold))
                    .fixedSize()
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(.white.opacity(0.13), in: Capsule())
                    .privacySensitive()
            }
        }
        .foregroundStyle(.white)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(snapshot.statusTitle)，共\(snapshot.totalCount)笔待处理")
        .privacySensitive()
    }
}

private struct SmallWidgetView: View {
    let date: Date
    let snapshot: WidgetDisplaySnapshot
    let compact: Bool

    var body: some View {
        let first = snapshot.bills[0]
        Link(destination: billURL(first)) {
            VStack(alignment: .leading, spacing: 7) {
                WidgetHeader(snapshot: snapshot, compact: compact, showsIcon: compact)
                Spacer(minLength: 0)
                VStack(alignment: .leading, spacing: 0) {
                    // 「合计待还」单独一行，大字号下金额才放得下。
                    if let total = payableTotal(snapshot) {
                        Text("合计待还")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.7))
                        Text(currency(total))
                    } else {
                        Text("\(snapshot.totalCount) 笔待处理")
                    }
                }
                .font(compact ? .headline : .title3.bold())
                .foregroundStyle(.white)
                .minimumScaleFactor(0.6)
                .lineLimit(1)
                .widgetAccentable()
                .privacySensitive()
                // 大字号下名字和「逾期2天」挤一行，名字只剩「建…」：放不下就分两行。
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        Text(first.name ?? "待处理账单")
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .fixedSize()
                        Spacer(minLength: 2)
                        DueBadge(date: date, bill: first)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(first.name ?? "待处理账单")
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                        DueBadge(date: date, bill: first)
                    }
                }
                .foregroundStyle(.white)
                .privacySensitive()
            }
        }
        .accessibilityLabel("\(rowAccessibility(date: date, bill: first))，共\(snapshot.totalCount)笔")
    }
}

private struct MediumWidgetView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let date: Date
    let snapshot: WidgetDisplaySnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            WidgetHeader(snapshot: snapshot, compact: false)
            ForEach(visibleBills) { bill in
                BillRow(date: date, bill: bill)
            }
            Spacer(minLength: 0)
            if let footer = summaryFooter(snapshot, shownCount: visibleBills.count) {
                Summary(text: footer)
            }
        }
    }

    private var visibleBills: [WidgetBillSnapshot] {
        Array(snapshot.bills.prefix(dynamicTypeSize >= .xxLarge ? 2 : 3))
    }
}

private struct BillRow: View {
    let date: Date
    let bill: WidgetBillSnapshot

    var body: some View {
        Link(destination: billURL(bill)) {
            HStack(spacing: 8) {
                Image(systemName: bill.amountPending ? "pencil" : "calendar")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(bill.amountPending ? WidgetColor.soon : dueColor(from: date, to: bill.dueDate))
                    .frame(width: 22, height: 22)
                    .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 7))
                Text(bill.name ?? "账单")
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 2)
                DueBadge(date: date, bill: bill)
                Text(amountText(bill, at: date))
                    .font(.caption2.weight(.bold))
                    .lineLimit(1)
                    .fixedSize()
                    .widgetAccentable()
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            .privacySensitive()
        }
        .accessibilityLabel(rowAccessibility(date: date, bill: bill))
    }
}

private struct DueBadge: View {
    let date: Date
    let bill: WidgetBillSnapshot

    var body: some View {
        let color = bill.isPastPending(at: date) ? WidgetColor.soon : dueColor(from: date, to: bill.dueDate)
        Text(dueText(from: date, bill: bill))
            .font(.caption2.weight(.bold))
            .foregroundStyle(color)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(color.opacity(0.16), in: Capsule())
    }
}

private struct Summary: View {
    let text: String

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "list.bullet")
            Text(text)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .widgetAccentable()
        }
        .font(.caption2)
        .foregroundStyle(.white.opacity(0.7))
        .privacySensitive()
    }
}

private struct EmptyWidgetView: View {
    var isStale = false

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: isStale ? "arrow.clockwise.circle.fill" : "checkmark.circle.fill")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(isStale ? WidgetColor.soon : WidgetColor.paid)
                .widgetAccentable()
            Text(isStale ? "账单数据待更新" : "未来 7 天暂无待办")
                .font(.headline)
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .minimumScaleFactor(0.8)
            if isStale {
                Text("请打开应用更新")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.7))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(isStale ? "账单数据待更新，请打开应用" : "未来七天暂无待办事项")
    }
}

private func billURL(_ bill: WidgetBillSnapshot) -> URL {
    URL(string: "ccm://bill/\(bill.id.uuidString)")!
}

/// 合计含逾期；隐私隐藏金额、有金额待填或合计为 0（只有到期事项）时返回 nil。
private func payableTotal(_ snapshot: WidgetDisplaySnapshot) -> Decimal? {
    snapshot.sevenDayTotal.flatMap { $0 > 0 ? $0 : nil }
}

private func summaryFooter(_ snapshot: WidgetDisplaySnapshot, shownCount: Int) -> String? {
    let extra = snapshot.totalCount - shownCount
    if let total = payableTotal(snapshot) {
        let text = "合计待还 \(currency(total))"
        return extra > 0 ? "\(text) · 另有 \(extra) 笔" : text
    }
    if extra > 0 { return "另有 \(extra) 笔，打开应用查看" }
    // 走到这里时所有账单都已列出，可以据此判断合计为什么没有显示。
    if snapshot.bills.contains(where: \.amountPending) { return "部分账单金额待填" }
    if snapshot.bills.contains(where: { $0.remainingAmount == nil }) { return "金额已按隐私设置隐藏" }
    return nil
}

/// 列表行显示的金额：没填金额写「金额待填」，到期事项（剩余 0）不显示金额。
private func amountText(_ bill: WidgetBillSnapshot, at date: Date) -> String {
    if bill.amountPending { return bill.isPastPending(at: date) ? "" : "待填金额" }
    guard let remaining = bill.remainingAmount, remaining > 0 else { return "" }
    return currency(remaining)
}

/// 与 App 的 AppFormat.currency 一致：「¥3,280」「¥3,280.50」，有分时至少两位小数。
private func currency(_ amount: Decimal) -> String {
    let text = NSDecimalNumber(decimal: amount).stringValue
    let digits = text.firstIndex(of: ".").map { max(2, text.distance(from: text.index(after: $0), to: text.endIndex)) } ?? 0
    return "¥\(amount.formatted(.number.grouping(.automatic).precision(.fractionLength(digits))))"
}

private func dueDays(from date: Date, to dueDate: Date) -> Int {
    let calendar = Calendar.current
    return calendar.dateComponents(
        [.day],
        from: calendar.startOfDay(for: date),
        to: calendar.startOfDay(for: dueDate)
    ).day ?? 0
}

private func dueText(from date: Date, bill: WidgetBillSnapshot) -> String {
    if bill.isPastPending(at: date) { return "待填金额" }
    let days = dueDays(from: date, to: bill.dueDate)
    return switch days {
    case ..<0: "逾期\(-days)天"
    case 0: "今日"
    case 1: "明日"
    default: "\(days)天后"
    }
}

/// 「今天到期」「3天后到期」；逾期时直接写「逾期2天」。
private func dueSentence(from date: Date, bill: WidgetBillSnapshot) -> String {
    let due = dueText(from: date, bill: bill)
    return dueDays(from: date, to: bill.dueDate) < 0 ? due : due + "到期"
}

/// 逾期红、3 天内橙，其余白色 70%。
private func dueColor(from date: Date, to dueDate: Date) -> Color {
    let days = dueDays(from: date, to: dueDate)
    if days < 0 { return WidgetColor.overdue }
    if days <= 3 { return WidgetColor.soon }
    return .white.opacity(0.7)
}

private func rowAccessibility(date: Date, bill: WidgetBillSnapshot) -> String {
    let amount: String? = if bill.amountPending {
        bill.isPastPending(at: date) ? nil : "待填金额"
    } else if let remaining = bill.remainingAmount {
        remaining > 0 ? currency(remaining) : nil
    } else {
        "金额已隐藏"
    }
    return [bill.name ?? "账单", dueSentence(from: date, bill: bill), amount]
        .compactMap { $0 }
        .joined(separator: "，")
}

private extension WidgetDisplaySnapshot {
    static let preview = WidgetDisplaySnapshot(
        bills: [
            WidgetBillSnapshot(
                id: UUID(),
                name: "招商信用卡",
                dueDate: Date().addingTimeInterval(86_400),
                remainingAmount: 1_280,
                amountPending: false
            ),
            WidgetBillSnapshot(
                id: UUID(),
                name: "房租",
                dueDate: Date().addingTimeInterval(3 * 86_400),
                remainingAmount: 6_500,
                amountPending: false
            )
        ],
        sevenDayTotal: 7_780,
        sevenDayCount: 2,
        totalCount: 2
    )
}
