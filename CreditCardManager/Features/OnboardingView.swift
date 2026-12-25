import SwiftData
import SwiftUI

struct OnboardingView: View {
    @Environment(\.modelContext) private var modelContext
    @ObservedObject var session: AppSession
    let notificationScheduler: NotificationScheduler
    let requestsSystemPermission: Bool

    @AppStorage(ElderMode.key) private var elderMode = false
    @State private var isStarting = false
    @State private var showsQuickCard = false
    @State private var showsBackupPicker = false
    @State private var message: String?

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Spacer(minLength: 0)
                    VStack(alignment: .leading, spacing: 15) {
                        Image("AppLogo")
                            .resizable().scaledToFit()
                            .frame(width: 70, height: 70)
                            .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
                            .accessibilityHidden(true)
                        Text(AppIdentity.displayName)
                            .font(.largeTitle.bold())
                            .foregroundStyle(AppStyle.ink)
                            .accessibilityAddTraits(.isHeader)
                        Text("集中管理信用卡与生活账单，按期接收还款提醒。")
                            .font(.body)
                            .foregroundStyle(AppStyle.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    VStack(spacing: 18) {
                        feature("calendar-clock", title: "还款提醒", detail: "按还款日设置提前提醒和到期提醒。")
                        feature("receipt-text", title: "还款记录", detail: "支持记录全额或部分还款，不发起扣款。")
                        feature("shield-check", title: "本机保存", detail: "无需注册，账单数据保存在本机。")
                    }
                    .appPanel(18)

                    Toggle(isOn: $elderMode) {
                        Label {
                            Text("大字模式")
                                .font(.body.weight(.medium))
                                .foregroundStyle(AppStyle.ink)
                        } icon: {
                            AppIcon("type").foregroundStyle(AppStyle.accent)
                        }
                    }
                    .accessibilityHint("放大应用内的文字和按钮")
                    .accessibilityIdentifier("onboarding.elderMode")
                    .padding(.horizontal, 4)

                    Spacer(minLength: 0)
                    VStack(spacing: 10) {
                        Text("请在系统提示时允许发送通知。未授权时，仍可记录账单。")
                            .font(.footnote)
                            .foregroundStyle(AppStyle.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.bottom, 4)
                        Button("添加信用卡") { showsQuickCard = true }
                            .buttonStyle(PrimaryButtonStyle())
                            .disabled(isStarting)
                            .accessibilityIdentifier("onboarding.quickCard")
                        Button("进入应用") { start() }
                            .buttonStyle(SecondaryButtonStyle())
                            .disabled(isStarting)
                            .accessibilityIdentifier("onboarding.start")
                        Button { showsBackupPicker = true } label: {
                            Text("换了手机？从备份恢复")
                                .font(.subheadline)
                                .multilineTextAlignment(.center)
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .disabled(isStarting)
                        .accessibilityIdentifier("onboarding.restore")
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 20)
                .frame(maxWidth: 540)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(AppStyle.canvas)
        .sheet(isPresented: $showsQuickCard) {
            OnboardingQuickCardSheet(
                notificationScheduler: notificationScheduler,
                requestsSystemPermission: requestsSystemPermission,
                onSaved: { session.persistOnboardingCompletion() }
            ) {
                showsQuickCard = false
                // 加卡页点「跳过」时还没问过通知权限：和「进入应用」一样先问再进。已问过的不会再弹。
                start()
            }
        }
        .alert(
            "从备份恢复",
            isPresented: Binding(
                get: { message != nil },
                set: { if !$0 { message = nil } }
            )
        ) {
            Button("确定", role: .cancel) {
                if isStarting { session.completeOnboarding() }
            }
        } message: {
            Text(message ?? "")
        }
        .backupFilePicker(
            isPresented: $showsBackupPicker,
            session: session,
            onRestored: { _ in
                session.persistOnboardingCompletion()
                start(afterRestore: true)
            }
        ) { message = $0 }
    }

    private func feature(_ icon: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            AppIconTile(icon, size: 40)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline).foregroundStyle(AppStyle.ink)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(AppStyle.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private func start(afterRestore: Bool = false) {
        guard !isStarting else { return }
        isStarting = true
        Task {
            // 用户读过用途说明、主动点「进入应用」后，才请求系统通知权限
            if requestsSystemPermission {
                _ = try? await notificationScheduler.requestPermission()
            }
            if afterRestore {
                message = await NotificationLifecycle.reconcileIfActive(
                    .active, modelContext: modelContext, scheduler: notificationScheduler
                )
            }
            if message == nil { session.completeOnboarding() }
        }
    }
}
