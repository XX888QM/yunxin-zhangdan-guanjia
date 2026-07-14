import SwiftData
import SwiftUI
import UIKit
import UserNotifications

struct HomeView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Query(sort: \Bill.dueDate) private var bills: [Bill]

    let notificationScheduler: NotificationScheduler

    @State private var notificationStatus: UNAuthorizationStatus = .notDetermined

    private var currentMonthBills: [Bill] {
        bills.filter {
            Calendar.current.isDate($0.billingMonth, equalTo: Date(), toGranularity: .month)
        }
    }

    private var outstandingTotal: Decimal {
        currentMonthBills.reduce(Decimal.zero) {
            $0 + BillRules.remaining(amount: $1.amount, paid: $1.paidAmount)
        }
    }

    private var paidTotal: Decimal {
        currentMonthBills.reduce(Decimal.zero) { $0 + $1.paidAmount }
    }

    private var nextBill: Bill? {
        let today = Calendar.current.startOfDay(for: Date())
        return bills.first {
            BillRules.remaining(amount: $0.amount, paid: $0.paidAmount) > 0
                && Calendar.current.startOfDay(for: $0.dueDate) >= today
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if notificationStatus == .denied {
                    notificationWarning
                }

                Group {
                    if bills.isEmpty {
                        ContentUnavailableView {
                            Label("还没有账单", systemImage: "chart.pie")
                        } description: {
                            Text("添加账单后，这里会显示待还合计和还款日")
                        }
                        .accessibilityIdentifier("home.empty")
                    } else {
                        List {
                            Section {
                                VStack(spacing: 12) {
                                    if dynamicTypeSize.isAccessibilitySize {
                                        VStack(spacing: 12) {
                                            summaryCards
                                        }
                                    } else {
                                        HStack(spacing: 12) {
                                            summaryCards
                                        }
                                    }
                                    if let nextBill {
                                        Label(
                                            "\(cardName(for: nextBill)) · \(dueDescription(for: nextBill))",
                                            systemImage: "calendar.badge.clock"
                                        )
                                        .font(.subheadline)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.horizontal, 4)
                                        .accessibilityIdentifier("home.nextDue")
                                    }
                                }
                                .listRowInsets(EdgeInsets())
                                .listRowBackground(Color.clear)
                            }

                            Section("近期账单") {
                                ForEach(bills) { bill in
                                    HomeBillRow(bill: bill)
                                }
                            }
                        }
                        .listStyle(.insetGrouped)
                    }
                }
            }
            .navigationTitle("首页")
            .onAppear { refreshNotificationStatus() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { refreshNotificationStatus() }
            }
        }
    }

    private var notificationWarning: some View {
        HStack(spacing: 12) {
            Text("通知未开启")
                .font(.subheadline.weight(.semibold))
                .accessibilityIdentifier("home.notification.denied")
            Spacer()
            Button("前往系统设置") {
                guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                openURL(url)
            }
            .accessibilityIdentifier("home.notification.openSystemSettings")
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(.orange.opacity(0.15))
    }

    private func refreshNotificationStatus() {
        Task { notificationStatus = await notificationScheduler.authorizationStatus() }
    }

    @ViewBuilder
    private var summaryCards: some View {
        SummaryCard(
            title: "本月待还",
            amount: outstandingTotal,
            systemImage: "clock",
            identifier: "home.total.outstanding"
        )
        SummaryCard(
            title: "本月已还",
            amount: paidTotal,
            systemImage: "checkmark.circle",
            identifier: "home.total.paid"
        )
    }

    private func dueDescription(for bill: Bill) -> String {
        let calendar = Calendar.current
        let days = calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: Date()),
            to: calendar.startOfDay(for: bill.dueDate)
        ).day ?? 0
        return days == 0 ? "今天还款" : "还有 \(days) 天还款"
    }
}

private struct SummaryCard: View {
    let title: String
    let amount: Decimal
    let systemImage: String
    let identifier: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: systemImage)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text(currency(amount))
                .font(.title2.bold())
                .minimumScaleFactor(0.7)
                .lineLimit(2)
                .accessibilityLabel("\(title)，\(spokenCurrency(amount))")
                .accessibilityIdentifier(identifier)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(.background, in: RoundedRectangle(cornerRadius: 14))
    }
}

private struct HomeBillRow: View {
    let bill: Bill

    private var remaining: Decimal {
        BillRules.remaining(amount: bill.amount, paid: bill.paidAmount)
    }

    private var status: BillStatus {
        BillRules.status(
            amount: bill.amount,
            paid: bill.paidAmount,
            dueDate: bill.dueDate,
            now: Date(),
            calendar: .current
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(cardName(for: bill))
                    .font(.headline)
                Spacer()
                Text(status.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(status.color)
                    .accessibilityLabel("账单状态，\(status.title)")
                    .accessibilityIdentifier(status.identifier)
            }
            HStack {
                Text("剩余 \(currency(remaining))")
                    .font(.subheadline)
                    .accessibilityLabel("剩余金额，\(spokenCurrency(remaining))")
                    .accessibilityIdentifier("home.bill.remaining")
                Spacer()
                Text("应还日 \(bill.dueDate.formatted(.dateTime.month().day().locale(Locale(identifier: "zh-Hans-CN"))))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("home.bill.dueDate")
            }
        }
    }

}

private func cardName(for bill: Bill) -> String {
    guard let card = bill.card else { return "未关联卡片" }
    return card.nickname.isEmpty ? card.bankName : card.nickname
}

private func currency(_ amount: Decimal) -> String {
    amount.formatted(
        .currency(code: "CNY")
            .precision(.fractionLength(0...2))
            .locale(Locale(identifier: "zh_CN"))
    )
}

private func spokenCurrency(_ amount: Decimal) -> String {
    "人民币 \(amount.formatted(.number.precision(.fractionLength(0...2)))) 元"
}

private extension BillStatus {
    var title: String {
        switch self {
        case .pendingAmount: "待补金额"
        case .unpaid: "未还"
        case .partial: "部分已还"
        case .paid: "已还清"
        case .overdue: "已逾期"
        }
    }

    var color: Color {
        switch self {
        case .pendingAmount: .orange
        case .paid: .green
        case .overdue: .red
        case .partial: .orange
        case .unpaid: .secondary
        }
    }

    var identifier: String {
        switch self {
        case .pendingAmount: "home.status.pendingAmount"
        case .unpaid: "home.status.unpaid"
        case .partial: "home.status.partial"
        case .paid: "home.status.paid"
        case .overdue: "home.status.overdue"
        }
    }
}
