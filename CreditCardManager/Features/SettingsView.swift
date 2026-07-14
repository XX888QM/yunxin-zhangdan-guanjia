import SwiftData
import SwiftUI
import UIKit
import UserNotifications

struct SettingsView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Query private var bills: [Bill]
    @Query private var cards: [CreditCard]
    @Query private var plans: [BillPlan]

    @ObservedObject var session: AppSession
    let notificationScheduler: NotificationScheduler

    @State private var notificationStatus: UNAuthorizationStatus = .notDetermined
    @State private var message: String?
    @State private var showsDeleteConfirmation = false
    @State private var isSchedulingTest = false
    @State private var isUpdatingFaceID = false
    @State private var isDeleting = false

    var body: some View {
        NavigationStack {
            Form {
                billManagementSection
                notificationSection
                securitySection
                privacySection
                dataSection

                Section {
                } footer: {
                    Text("V\(Bundle.main.marketingVersion)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .multilineTextAlignment(.center)
                        .accessibilityIdentifier("settings.version")
                }

                if let message {
                    Section {
                        Text(message)
                            .foregroundStyle(message.hasSuffix("重试。") ? .red : .secondary)
                            .accessibilityIdentifier("settings.message")
                    }
                }
            }
            .navigationTitle("我的")
            .onAppear { refreshNotificationStatus() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { refreshNotificationStatus() }
            }
            .alert("确定清空全部本地数据？", isPresented: $showsDeleteConfirmation) {
                Button("清空全部数据", role: .destructive) { clearAllData() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("将永久删除所有信用卡、账单计划和历史账单，此操作无法撤销。")
            }
        }
    }

    private var billManagementSection: some View {
        Section("账单管理") {
            NavigationLink {
                BillPlanListView(notificationScheduler: notificationScheduler)
            } label: {
                Label("账单计划", systemImage: "list.bullet.rectangle")
            }
            .accessibilityIdentifier("settings.plans")
        }
    }

    private var notificationSection: some View {
        Section("还款提醒") {
            LabeledContent("通知权限") {
                Text(notificationStatus.title)
                    .foregroundStyle(notificationStatus.isAuthorized ? .green : .secondary)
                    .accessibilityIdentifier(notificationStatus == .denied
                        ? "settings.notification.denied"
                        : "settings.notification.status")
            }

            if notificationStatus == .denied {
                Button("前往系统设置") {
                    guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                    openURL(url)
                }
                .accessibilityIdentifier("settings.notification.openSystemSettings")
            }

            Button("发送 5 秒测试通知") { scheduleTestNotification() }
                .disabled(!notificationStatus.isAuthorized || isSchedulingTest)
                .accessibilityIdentifier("settings.notification.test")
        }
    }

    private var securitySection: some View {
        Section("安全") {
            Toggle("Face ID 应用锁", isOn: Binding(
                get: { session.faceIDEnabled },
                set: { updateFaceID(enabled: $0) }
            ))
            .disabled(isUpdatingFaceID)
            .accessibilityIdentifier("settings.faceID")
        }
    }

    private var privacySection: some View {
        Section("关于") {
            NavigationLink {
                PrivacyPolicyView()
            } label: {
                Label("隐私政策", systemImage: "hand.raised")
            }
            .accessibilityIdentifier("settings.privacy")
        }
    }

    private var dataSection: some View {
        Section("本地数据") {
            Button("清空全部数据", role: .destructive) {
                showsDeleteConfirmation = true
            }
            .disabled(isDeleting)
            .accessibilityIdentifier("settings.clearData")
        }
    }

    private func refreshNotificationStatus() {
        Task { notificationStatus = await notificationScheduler.authorizationStatus() }
    }

    private func scheduleTestNotification() {
        guard notificationStatus.isAuthorized else {
            message = "通知未开启，请先前往系统设置。"
            return
        }
        isSchedulingTest = true
        message = nil
        Task {
            defer { isSchedulingTest = false }
            do {
                try await notificationScheduler.scheduleTestNotification()
                message = "测试通知已安排，将在 5 秒后显示。"
            } catch {
                message = "测试通知安排失败，请稍后重试。"
            }
        }
    }

    private func updateFaceID(enabled: Bool) {
        message = nil
        guard enabled else {
            session.disableFaceID()
            return
        }

        isUpdatingFaceID = true
        Task {
            defer { isUpdatingFaceID = false }
            if !(await session.enableFaceID()) {
                message = "未能开启 Face ID，设置未保存。"
            }
        }
    }

    private func clearAllData() {
        isDeleting = true
        message = nil
        Task {
            defer { isDeleting = false }
            do {
                try await LocalDataDeletion.deleteAll(
                    bills: bills,
                    plans: plans,
                    cards: cards,
                    modelContext: modelContext,
                    notificationScheduler: notificationScheduler
                )
                message = "全部本地数据已清空。"
            } catch {
                message = "清空失败，数据仍保留，请稍后重试。"
            }
        }
    }
}

struct PrivacyPolicyView: View {
    var body: some View {
        List {
            Section("数据处理") {
                Text("不需要注册账号")
                Text("不连接服务器，也不会上传、分享或销售数据")
                Text("仅保存您主动输入的卡号后四位，不保存完整卡号、CVV 或密码")
                Text("所有信用卡和生活账单仅保存在本机，您可以随时在设置中清空全部数据")
            }

            Section("本地通知") {
                Text("还款提醒由 iOS 在本机安排。专注模式、通知摘要或系统通知设置可能影响显示时间。")
            }
        }
        .navigationTitle("隐私政策")
        .navigationBarTitleDisplayMode(.inline)
    }
}

@MainActor
enum LocalDataDeletion {
    static func deleteAll(
        bills: [Bill],
        plans: [BillPlan],
        cards: [CreditCard],
        modelContext: ModelContext,
        notificationScheduler: NotificationScheduler
    ) async throws {
        try await perform(
            billIDs: bills.map(\.id),
            delete: {
                bills.forEach(modelContext.delete)
                plans.forEach(modelContext.delete)
                cards.forEach(modelContext.delete)
            },
            save: { try modelContext.save() },
            rollback: { modelContext.rollback() },
            cancelNotifications: { billIDs in
                await notificationScheduler.cancel(billIDs: billIDs).value
            }
        )
    }

    static func perform(
        billIDs: [UUID],
        delete: () -> Void,
        save: () throws -> Void,
        rollback: () -> Void,
        cancelNotifications: ([UUID]) async -> Void
    ) async throws {
        delete()
        do {
            try save()
        } catch {
            rollback()
            throw error
        }
        await cancelNotifications(billIDs)
    }
}

private extension UNAuthorizationStatus {
    var isAuthorized: Bool {
        switch self {
        case .authorized, .provisional, .ephemeral: true
        case .notDetermined, .denied: false
        @unknown default: false
        }
    }

    var title: String {
        switch self {
        case .notDetermined: "尚未设置"
        case .denied: "未开启"
        case .authorized: "已开启"
        case .provisional: "临时开启"
        case .ephemeral: "本次开启"
        @unknown default: "未知"
        }
    }
}

private extension Bundle {
    var marketingVersion: String {
        object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"
    }
}
