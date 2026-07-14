import SwiftUI

struct OnboardingView: View {
    @ObservedObject var session: AppSession
    let notificationScheduler: NotificationScheduler
    let requestsSystemPermission: Bool

    @State private var hasRequestedNotificationPermission = false
    @State private var showsFaceIDChoice = false
    @State private var isEnablingFaceID = false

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

            if showsFaceIDChoice {
                VStack(spacing: 12) {
                    Text("是否开启 Face ID 应用锁？")
                        .font(.headline)

                    Button("开启 Face ID") {
                        isEnablingFaceID = true
                        Task {
                            _ = await session.enableFaceID()
                            session.completeOnboarding()
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .frame(minHeight: 44)
                    .disabled(isEnablingFaceID)
                    .accessibilityIdentifier("onboarding.faceID.enable")

                    Button("暂不开启") {
                        session.completeOnboarding()
                    }
                    .frame(minHeight: 44)
                    .disabled(isEnablingFaceID)
                    .accessibilityIdentifier("onboarding.faceID.skip")
                }
            } else {
                ProgressView("正在请求通知权限…")
            }

            Spacer()
        }
        .padding(32)
        .task {
            guard !hasRequestedNotificationPermission else { return }
            hasRequestedNotificationPermission = true
            if requestsSystemPermission {
                _ = try? await notificationScheduler.requestPermission()
            }
            showsFaceIDChoice = true
        }
    }
}
