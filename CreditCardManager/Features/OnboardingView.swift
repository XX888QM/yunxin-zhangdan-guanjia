import SwiftUI

struct OnboardingView: View {
    @ObservedObject var session: AppSession
    let notificationScheduler: NotificationScheduler
    let requestsSystemPermission: Bool

    @State private var isStarting = false
    @State private var showsQuickCard = false

    var body: some View {
        VStack(spacing: 24) {
            Spacer()

            Image("AppLogo")
                .resizable()
                .scaledToFit()
                .frame(width: 96, height: 96)
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .shadow(color: .black.opacity(0.14), radius: 10, y: 4)
                .accessibilityHidden(true)

            Text(AppIdentity.displayName)
                .font(.largeTitle.bold())

            Text("手动记录账单与还款日。数据只保存在这台设备，不会上传。")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)

            Label(
                "开启通知后，App 会在还款日前和逾期时提醒你，避免忘还。点「开始使用」后系统会询问是否允许通知。",
                systemImage: "bell.badge"
            )
            .font(.footnote)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 8)

            Button("开始使用") {
                start()
            }
            .buttonStyle(.borderedProminent)
            .frame(minHeight: 44)
            .disabled(isStarting)
            .accessibilityIdentifier("onboarding.start")

            Button("先加一张最常还的信用卡") { showsQuickCard = true }
                .disabled(isStarting)
                .accessibilityIdentifier("onboarding.quickCard")

            Text("如需应用锁，可随时在「我的」中开启系统设备身份验证（Face ID、Touch ID 或设备密码）。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            Spacer()
        }
        .padding(32)
        .sheet(isPresented: $showsQuickCard) {
            OnboardingQuickCardSheet(
                notificationScheduler: notificationScheduler,
                requestsSystemPermission: requestsSystemPermission
            ) {
                showsQuickCard = false
                session.completeOnboarding()
            }
        }
    }

    private func start() {
        guard !isStarting else { return }
        isStarting = true
        Task {
            // 用户读过用途说明、主动点「开始使用」后，才请求系统通知权限
            if requestsSystemPermission {
                _ = try? await notificationScheduler.requestPermission()
            }
            session.completeOnboarding()
        }
    }
}
