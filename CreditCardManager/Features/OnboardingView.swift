import SwiftUI

struct OnboardingView: View {
    @ObservedObject var session: AppSession
    let notificationScheduler: NotificationScheduler
    let requestsSystemPermission: Bool

    @State private var hasRequestedNotificationPermission = false

    var body: some View {
        VStack(spacing: 24) {
            Spacer()

            Image(systemName: "creditcard.and.123")
                .font(.system(size: 64))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)

            Text(AppIdentity.displayName)
                .font(.largeTitle.bold())

            Text("手动记录账单与还款日。数据只保存在这台设备，不会上传。")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)

            Button("开始使用") {
                session.completeOnboarding()
            }
            .buttonStyle(.borderedProminent)
            .frame(minHeight: 44)
            .accessibilityIdentifier("onboarding.start")

            Text("如需 Face ID 应用锁，可随时在“我的”页面开启。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            Spacer()
        }
        .padding(32)
        .task {
            guard !hasRequestedNotificationPermission else { return }
            hasRequestedNotificationPermission = true
            if requestsSystemPermission {
                _ = try? await notificationScheduler.requestPermission()
            }
        }
    }
}
