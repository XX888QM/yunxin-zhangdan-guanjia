import SwiftData
import SwiftUI
import UIKit
import UserNotifications

/// 引导页记录首张信用卡，保存后核对首期实际待发提醒。
struct OnboardingQuickCardSheet: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.openURL) private var openURL
    let notificationScheduler: NotificationScheduler
    let requestsSystemPermission: Bool
    /// 卡已存入数据库（还没点「查看待办」）时调用。
    var onSaved: () -> Void = {}
    let onFinish: () -> Void

    @State private var bankName = ""
    @State private var lastFour = ""
    @State private var dueDay = 0
    @State private var statementDay = 0
    @State private var errorMessage: String?
    @State private var isSaving = false
    /// 存库和对账成功后，再核对系统里本期的待发提醒。
    @State private var saved: (outcome: ReminderOutcome, reminderText: String?)?

    enum ReminderOutcome: Equatable {
        case notificationsOff
        case failed
        case reconciled
        case noReminder
    }

    /// 完成页只在提醒真的排上时写「首次提醒」；通知没开或已授权但对账失败都要如实说明。
    static func reminderOutcome(_ report: NotificationReconcileReport, isAuthorized: Bool) -> ReminderOutcome {
        if report.failedOnlyForAuthorization || !isAuthorized { return .notificationsOff }
        return report.isSuccessful ? .reconciled : .failed
    }
    @FocusState private var isTyping: Bool

    var body: some View {
        NavigationStack {
            Form {
                if let saved {
                    Section {
                        HStack(spacing: 14) {
                            AppIconTile("circle-check", color: AppStatusColor.paid, size: 46)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(cardTitle).font(.headline).foregroundStyle(AppStyle.ink)
                                Text("信用卡已添加").font(.subheadline).foregroundStyle(AppStatusColor.paid)
                            }
                        }
                        .padding(.vertical, 8)
                        if saved.outcome == .notificationsOff {
                            // 点了「不允许」：一条都不会发，不能再写「第一次提醒」。
                            Text("通知权限未开启，无法发送还款提醒。")
                                .foregroundStyle(AppStatusColor.overdue)
                                .accessibilityIdentifier("onboarding.quick.notificationsOff")
                            Button("前往设置") {
                                guard let url = URL(string: UIApplication.openNotificationSettingsURLString) else { return }
                                openURL(url)
                            }
                            .accessibilityIdentifier("onboarding.quick.openSystemSettings")
                        } else if saved.outcome == .failed {
                            Text("提醒未能全部安排。请前往「我的」→「通知」重新安排提醒。")
                                .foregroundStyle(AppStatusColor.overdue)
                                .accessibilityIdentifier("onboarding.quick.reminderFailed")
                        } else {
                            if let reminderText = saved.reminderText {
                                Text(reminderText)
                                    .accessibilityIdentifier(saved.outcome == .noReminder
                                        ? "onboarding.quick.noReminder" : "onboarding.quick.firstReminder")
                            }
                            Text("可在「我的」→「通知」中修改提醒设置。")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                } else {
                    Section("发卡银行") {
                        QuickChoiceGrid(options: QuickChoiceGrid.banks, selected: bankName) { bankName = $0 }
                        TextField("其他银行", text: $bankName)
                            .focused($isTyping)
                            .accessibilityIdentifier("onboarding.quick.bank")
                        TextField("卡号后四位（选填）", text: $lastFour)
                            .keyboardType(.numberPad)
                            .focused($isTyping)
                            .accessibilityIdentifier("onboarding.quick.lastFour")
                    }
                    Section {
                        DayOfMonthPicker(title: "还款日", noneLabel: "请选择", day: $dueDay)
                            .accessibilityIdentifier("onboarding.quick.dueDay")
                        DayOfMonthPicker(title: "账单日", noneLabel: "未设置", day: $statementDay)
                            .accessibilityIdentifier("onboarding.quick.statementDay")
                    } header: {
                        Text("每月还款安排")
                    } footer: {
                        // 没填出账日就不会有「填金额」提醒，页脚不能许诺。
                        Text(statementDay > 0
                             ? "出账后将按设置提醒填写本期金额。"
                             : "账单日为选填项，可在出账后补充本期金额。")
                    }
                }
            }
            .appListStyle()
            .navigationTitle(saved == nil ? "添加信用卡" : "添加完成")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if saved == nil {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("暂不添加") { onFinish() }
                            .disabled(isSaving)
                            .accessibilityIdentifier("onboarding.quick.skip")
                    }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") { isTyping = false }
                    // 打字时底部按钮会被键盘挡住，这里同一个标识的保存按钮顶上。
                    if saved == nil {
                        Button(isSaving ? "正在保存…" : "保存信用卡") { save() }
                            .fontWeight(.semibold)
                            .disabled(isSaving)
                            .accessibilityIdentifier("onboarding.quick.save")
                    }
                }
            }
            // 真机键盘上方浮着「完成」，会压住底部按钮：打字时改用键盘上方的保存按钮。
            .safeAreaInset(edge: .bottom) {
                if !isTyping { bottomBar }
            }
            .onChange(of: [bankName, lastFour, String(dueDay)]) { errorMessage = nil }
        }
        // 加完卡后只能点「查看待办」完成引导；下滑关掉会回到引导页，再点加卡就会重复建一张。
        .interactiveDismissDisabled(isSaving || saved != nil)
    }

    private var bottomBar: some View {
        VStack(spacing: 8) {
            if saved == nil {
                if let errorMessage {
                    Text(errorMessage)
                        .font(.subheadline)
                        .foregroundStyle(AppStatusColor.overdue)
                        .multilineTextAlignment(.center)
                        .accessibilityIdentifier("onboarding.quick.error")
                } else {
                    Text("保存后可授权发送通知，以接收还款提醒。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                Button(isSaving ? "正在保存…" : "保存信用卡") { save() }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(isSaving)
                    .accessibilityIdentifier("onboarding.quick.save")
            } else {
                Button("查看待办") { onFinish() }
                    .buttonStyle(PrimaryButtonStyle())
                    .accessibilityIdentifier("onboarding.quick.done")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private var cardTitle: String {
        let name = bankName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.hasSuffix("卡") ? name : name + "信用卡"
    }

    private func showError(_ message: String) {
        isTyping = false
        errorMessage = message
        UIAccessibility.post(notification: .announcement, argument: message)
    }

    private func save() {
        errorMessage = nil
        guard !bankName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            showError("请选择或填写发卡银行")
            return
        }
        guard dueDay > 0 else {
            showError("请选择还款日")
            return
        }
        let reference: String?
        do {
            reference = try SensitiveReferenceFormatter.validateReference(lastFour, category: .creditCard)
            _ = try SensitiveReferenceFormatter.validateTitle(cardTitle)
        } catch {
            showError((error as? LocalizedError)?.errorDescription ?? "请检查输入")
            return
        }
        isTyping = false
        let firstDue = DayOfMonth.nextDate(day: dueDay, onOrAfter: Date(), calendar: .current)
        // 本月没有这一天（11 月选 31 号）：首期是月底，规则锚点放到上一个有 31 号的月份并跳过它。
        let anchor = DayOfMonth.ruleAnchor(day: dueDay, firstDue: firstDue, intervalMonths: 1, calendar: .current)
        let startDate = anchor?.date ?? firstDue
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
                try BillPlanCoordinator(modelContext: modelContext)
                    .installNewPlan(plan, asOf: Date(), skipPastPeriods: anchor != nil)
            } catch {
                showError("保存失败，请稍后重试。")
                return
            }
            onSaved()
            if requestsSystemPermission {
                _ = try? await notificationScheduler.requestPermission()
            }
            let report = await NotificationCoordinator(modelContext: modelContext, scheduler: notificationScheduler).reconcile()
            let isAuthorized = await notificationScheduler.authorizationStatus().isAuthorized
            let outcome = Self.reminderOutcome(report, isAuthorized: isAuthorized)
            guard outcome == .reconciled else {
                saved = (outcome, nil)
                return
            }
            let receipt = await notificationScheduler.firstReminderReceipt(for: plan, report: report)
            saved = (receipt.scheduled ? .reconciled : .noReminder, receipt.text)
        }
    }
}
