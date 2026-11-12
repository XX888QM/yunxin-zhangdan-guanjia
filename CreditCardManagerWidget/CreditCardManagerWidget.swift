import SwiftUI
import WidgetKit

@main
struct CreditCardManagerWidgetBundle: WidgetBundle {
    var body: some Widget { CreditCardManagerWidget() }
}

struct CreditCardManagerWidget: Widget {
    let kind = "CreditCardManagerWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: Provider()) { entry in
            WidgetView(date: entry.date, snapshot: entry.snapshot)
        }
        .configurationDisplayName("账单提醒")
        .description("查看未来 7 天待还账单")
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
            if isLockScreen {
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
                MediumWidgetView(
                    date: date,
                    snapshot: snapshot,
                    compact: dynamicTypeSize.isAccessibilitySize
                )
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
                Text("\(first.name ?? "账单") \(dueText(from: date, to: first.dueDate))到期")
                    .privacySensitive()
            } else {
                Text(snapshot.isStale ? "请打开 App 更新账单" : "7 天内无待还账单")
            }
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                VStack(spacing: 0) {
                    Text("\(snapshot.overdueCount > 0 ? snapshot.overdueCount : snapshot.sevenDayCount)")
                        .font(.title2.bold())
                        .privacySensitive()
                    Text(snapshot.overdueCount > 0 ? "逾期" : "待还")
                        .font(.caption2)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(snapshot.overdueCount > 0
                ? "已逾期\(snapshot.overdueCount)笔"
                : "未来七天待还\(snapshot.sevenDayCount)笔")
            .widgetURL(first.map(billURL))
        default:
            VStack(alignment: .leading, spacing: 1) {
                Label(snapshot.overdueCount > 0
                      ? "已逾期 \(snapshot.overdueCount) 笔"
                      : "7 天内 \(snapshot.sevenDayCount) 笔待还",
                      systemImage: snapshot.overdueCount > 0 ? "exclamationmark.circle.fill" : "creditcard.fill")
                    .font(.headline)
                    .widgetAccentable()
                    .privacySensitive()
                if let first {
                    Text("\(first.name ?? "账单") · \(dueText(from: date, to: first.dueDate))")
                        .lineLimit(1)
                        .privacySensitive()
                    let amount = amountText(first)
                    if !amount.isEmpty {
                        Text(amount)
                            .lineLimit(1)
                            .privacySensitive()
                    }
                } else {
                    Text(snapshot.isStale ? "请打开 App 更新账单" : "暂无待还账单")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .widgetURL(first.map(billURL))
        }
    }
}

private struct WidgetBackground: View {
    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.07, green: 0.10, blue: 0.23),
                    Color(red: 0.13, green: 0.20, blue: 0.40)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            RadialGradient(
                colors: [.blue.opacity(0.32), .clear],
                center: .topTrailing,
                startRadius: 0,
                endRadius: 150
            )
        }
    }
}

private struct WidgetHeader: View {
    let count: Int
    let compact: Bool
    var overdueCount = 0

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "creditcard.fill")
                .font(.caption.weight(.bold))
                .frame(width: 26, height: 26)
                .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
            if compact {
                Text("未来 7 天")
                    .font(.caption.weight(.bold))
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    Text("未来 7 天")
                        .font(.caption.weight(.bold))
                    Text(overdueCount > 0 ? "已逾期 \(overdueCount) 笔" : "账单提醒")
                        .font(.caption2.weight(overdueCount > 0 ? .bold : .regular))
                        .foregroundStyle(overdueCount > 0 ? .red : .white.opacity(0.66))
                }
            }
            Spacer(minLength: 4)
            if !compact {
                Text("\(count)笔")
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(.white.opacity(0.13), in: Capsule())
                    .privacySensitive()
            }
        }
        .foregroundStyle(.white)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(overdueCount > 0
            ? "已逾期\(overdueCount)笔，未来七天共\(count)笔"
            : "未来七天账单提醒，共\(count)笔")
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
                WidgetHeader(count: snapshot.sevenDayCount, compact: compact, overdueCount: snapshot.overdueCount)
                Spacer(minLength: 0)
                Text(summaryTitle(snapshot))
                    .font(compact ? .headline : .title3.bold())
                    .foregroundStyle(.white)
                    .minimumScaleFactor(0.7)
                    .lineLimit(1)
                    .privacySensitive()
                HStack(spacing: 6) {
                    Text(first.name ?? "待处理账单")
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    DueBadge(date: date, bill: first)
                }
                .foregroundStyle(.white)
                .privacySensitive()
            }
        }
        .accessibilityLabel("\(rowAccessibility(date: date, bill: first))，共\(snapshot.sevenDayCount)笔")
    }
}

private struct MediumWidgetView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let date: Date
    let snapshot: WidgetDisplaySnapshot
    let compact: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            WidgetHeader(count: snapshot.sevenDayCount, compact: compact, overdueCount: snapshot.overdueCount)
            ForEach(visibleBills) { bill in
                BillRow(date: date, bill: bill)
            }
            if !compact {
                Spacer(minLength: 0)
                Summary(snapshot: snapshot, shownCount: visibleBills.count)
            }
        }
    }

    private var visibleBills: [WidgetBillSnapshot] {
        let limit = if compact {
            1
        } else if dynamicTypeSize >= .xxLarge {
            2
        } else {
            3
        }
        return Array(snapshot.bills.prefix(limit))
    }
}

private struct BillRow: View {
    let date: Date
    let bill: WidgetBillSnapshot

    var body: some View {
        Link(destination: billURL(bill)) {
            HStack(spacing: 8) {
                Image(systemName: bill.amountPending ? "exclamationmark" : "calendar")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(bill.amountPending ? .orange : .cyan)
                    .frame(width: 22, height: 22)
                    .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 7))
                Text(bill.name ?? "账单")
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 2)
                DueBadge(date: date, bill: bill)
                Text(amountText(bill))
                    .font(.caption2.weight(.bold))
                    .lineLimit(1)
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
        let color = dueColor(from: date, to: bill.dueDate)
        Text(dueText(from: date, to: bill.dueDate))
            .font(.caption2.weight(.bold))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(color.opacity(0.16), in: Capsule())
    }
}

private struct Summary: View {
    let snapshot: WidgetDisplaySnapshot
    let shownCount: Int

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "sparkles")
            Text(summaryFooter(snapshot, shownCount: shownCount))
        }
        .font(.caption2)
        .foregroundStyle(.white.opacity(0.68))
        .privacySensitive()
    }
}

private struct EmptyWidgetView: View {
    var isStale = false

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: isStale ? "arrow.clockwise.circle.fill" : "checkmark.circle.fill")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(isStale ? .orange : .green)
                .shadow(color: (isStale ? Color.orange : .green).opacity(0.3), radius: 8)
            Text(isStale ? "账单可能已过期" : "未来 7 天已清空")
                .font(.headline)
                .foregroundStyle(.white)
            Text(isStale ? "请打开 App 更新" : "暂无待还账单")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.66))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(isStale ? "账单数据较久未更新，请打开 App" : "未来七天没有待还账单")
    }
}

private func billURL(_ bill: WidgetBillSnapshot) -> URL {
    URL(string: "ccm://bill/\(bill.id.uuidString)")!
}

private func summaryTitle(_ snapshot: WidgetDisplaySnapshot) -> String {
    if let total = snapshot.sevenDayTotal {
        return "待还 \(currency(total))"
    }
    return "\(snapshot.totalCount) 笔待处理"
}

private func summaryFooter(_ snapshot: WidgetDisplaySnapshot, shownCount: Int) -> String {
    if snapshot.totalCount > shownCount {
        return "另有 \(snapshot.totalCount - shownCount) 笔，打开 App 查看"
    }
    return snapshot.sevenDayTotal.map { "合计 \(currency($0))" } ?? "金额已按隐私设置隐藏"
}

private func amountText(_ bill: WidgetBillSnapshot) -> String {
    if bill.amountPending { return "待补" }
    return bill.remainingAmount.map(currency) ?? ""
}

private func currency(_ amount: Decimal) -> String {
    let text = NSDecimalNumber(decimal: amount).stringValue
    let digits: Int
    if let point = text.firstIndex(of: ".") {
        digits = max(2, text.distance(from: text.index(after: point), to: text.endIndex))
    } else {
        digits = 2
    }
    return "¥\(amount.formatted(.number.grouping(.automatic).precision(.fractionLength(0...digits))))"
}

private func dueText(from date: Date, to dueDate: Date) -> String {
    let calendar = Calendar.current
    let days = calendar.dateComponents(
        [.day],
        from: calendar.startOfDay(for: date),
        to: calendar.startOfDay(for: dueDate)
    ).day ?? 0
    return switch days {
    case ..<0: "逾期\(-days)天"
    case 0: "今天"
    case 1: "明天"
    default: "\(days)天后"
    }
}

private func dueColor(from date: Date, to dueDate: Date) -> Color {
    let calendar = Calendar.current
    let days = calendar.dateComponents(
        [.day],
        from: calendar.startOfDay(for: date),
        to: calendar.startOfDay(for: dueDate)
    ).day ?? 0
    if days < 0 { return .red }
    if days <= 1 { return .orange }
    if days <= 3 { return .yellow }
    return .cyan
}

private func rowAccessibility(date: Date, bill: WidgetBillSnapshot) -> String {
    let name = bill.name ?? "账单"
    let amount = bill.amountPending ? "金额待补" : bill.remainingAmount.map(currency) ?? "金额已隐藏"
    let due = dueText(from: date, to: bill.dueDate)
    return "\(name)，\(due.hasPrefix("逾期") ? due : due + "到期")，\(amount)"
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
