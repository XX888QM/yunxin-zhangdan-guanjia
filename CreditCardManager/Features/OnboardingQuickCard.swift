import SwiftData
import SwiftUI

/// 引导页「先加一张最常还的卡」：只问银行、尾号、每月几号还款、每月几号出账，加完告诉用户第一次提醒在什么时候。
struct OnboardingQuickCardSheet: View {
    @Environment(\.modelContext) private var modelContext
    let notificationScheduler: NotificationScheduler
    let requestsSystemPermission: Bool
    let onFinish: () -> Void

    private static let banks = ["招商银行", "工商银行", "建设银行", "农业银行", "中国银行", "交通银行", "浦发银行", "中信银行"]

    @State private var bankName = ""
    @State private var lastFour = ""
    @State private var dueDay = 0
    @State private var statementDay = 0
    @State private var errorMessage: String?
    @State private var isSaving = false
    @State private var firstReminder: Date?

    var body: some View {
        NavigationStack {
            Form {
                if let firstReminder {
                    Section {
                        Label("已添加 \(cardTitle)", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text("第一次提醒：\(firstReminder.formatted(.dateTime.month().day().weekday().hour().minute().locale(Locale(identifier: "zh-Hans-CN"))))")
                            .accessibilityIdentifier("onboarding.quick.firstReminder")
                        Text("还款日当天还会再提醒一次。其他账单可以在「账单」里继续添加。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Section("哪家银行的卡？") {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack {
                                ForEach(Self.banks, id: \.self) { bank in
                                    Button(bank) { bankName = bank }
                                        .buttonStyle(.bordered)
                                        .tint(bankName == bank ? .accentColor : .secondary)
                                }
                            }
                        }
                        TextField("或输入名称，如 招行白金卡", text: $bankName)
                            .accessibilityIdentifier("onboarding.quick.bank")
                        TextField("卡号后四位（选填）", text: $lastFour)
                            .keyboardType(.numberPad)
                            .accessibilityIdentifier("onboarding.quick.lastFour")
                    }
                    Section {
                        Picker("每月几号还款", selection: $dueDay) {
                            Text("请选择").tag(0)
                            ForEach(1...31, id: \.self) { Text("\($0) 日").tag($0) }
                        }
                        .accessibilityIdentifier("onboarding.quick.dueDay")
                        Picker("每月几号出账（账单日）", selection: $statementDay) {
                            Text("不知道，先跳过").tag(0)
                            ForEach(1...31, id: \.self) { Text("\($0) 日").tag($0) }
                        }
                        .accessibilityIdentifier("onboarding.quick.statementDay")
                    } footer: {
                        Text("填了账单日，出账当天会提醒你填本期金额。都能以后再改。")
                    }
                    if let errorMessage {
                        Text(errorMessage).foregroundStyle(.red).font(.footnote)
                    }
                }
            }
            .navigationTitle(firstReminder == nil ? "先加一张卡" : "设置好了")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if firstReminder == nil {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("跳过") { onFinish() }.disabled(isSaving)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("好了") { save() }
                            .disabled(isSaving)
                            .accessibilityIdentifier("onboarding.quick.save")
                    }
                } else {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("开始使用") { onFinish() }
                            .accessibilityIdentifier("onboarding.quick.done")
                    }
                }
            }
        }
        .interactiveDismissDisabled(isSaving)
    }

    private var cardTitle: String {
        let name = bankName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.hasSuffix("卡") ? name : name + "信用卡"
    }

    private func save() {
        errorMessage = nil
        guard !bankName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            errorMessage = "请选择或输入银行"
            return
        }
        guard dueDay > 0 else {
            errorMessage = "请选择每月几号还款"
            return
        }
        let reference: String?
        do {
            reference = try SensitiveReferenceFormatter.validateReference(lastFour, category: .creditCard)
            _ = try SensitiveReferenceFormatter.validateTitle(cardTitle)
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "请检查输入"
            return
        }
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let startDate = Self.nextDate(day: dueDay, onOrAfter: today, calendar: calendar)
        let plan = BillPlan(
            title: cardTitle,
            kind: .creditCard,
            category: .creditCard,
            amountMode: .perOccurrence,
            fixedAmount: nil,
            startDate: startDate,
            recurrenceUnit: .month,
            recurrenceInterval: 1,
            reminderOffsets: [ReminderDefaults.offset],
            reminderHour: ReminderDefaults.hour,
            reminderMinute: ReminderDefaults.minute,
            bankCardNumber: reference,
            card: nil
        )
        modelContext.insert(plan)
        PlanStatementCard.apply(to: plan, statementDay: statementDay > 0 ? statementDay : nil, context: modelContext)
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                try BillPlanCoordinator(modelContext: modelContext).installNewPlan(plan, asOf: Date())
            } catch {
                errorMessage = "保存失败，请稍后重试。"
                return
            }
            if requestsSystemPermission {
                _ = try? await notificationScheduler.requestPermission()
            }
            _ = await NotificationCoordinator(modelContext: modelContext, scheduler: notificationScheduler).reconcile()
            let first = plan.bills.filter(\.isOpen).min { $0.dueDate < $1.dueDate }
            firstReminder = first.flatMap { bill in
                notificationScheduler.plans(for: BillReminderSnapshot(bill: bill)).map(\.fireDate).min()
            } ?? first?.dueDate
        }
    }

    /// 今天或以后第一个真正有「day 号」的日期：首期日期决定以后每月按几号生成，
    /// 不能把 31 号压成 2 月 28 日，否则以后每月都提前。
    static func nextDate(day: Int, onOrAfter today: Date, calendar: Calendar) -> Date {
        for monthOffset in 0...12 {
            guard let month = calendar.date(byAdding: .month, value: monthOffset, to: today),
                  let start = calendar.date(from: calendar.dateComponents([.year, .month], from: month)),
                  let length = calendar.range(of: .day, in: .month, for: start)?.count,
                  day <= length,
                  let date = calendar.date(byAdding: .day, value: day - 1, to: start),
                  date >= today else { continue }
            return date
        }
        return today
    }
}
