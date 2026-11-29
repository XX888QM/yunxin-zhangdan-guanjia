import SwiftUI

struct OnboardingView: View {
    @ObservedObject var session: AppSession
    let notificationScheduler: NotificationScheduler
    let requestsSystemPermission: Bool

    @AppStorage(ElderMode.key) private var elderMode = false
    @State private var isStarting = false
    @State private var showsQuickCard = false

    var body: some View {
        // 开大字后内容会超过一屏，必须能滚，否则小屏手机上按钮被挤出去、进不了 App。
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 24) {
                    Image("AppLogo")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 80, height: 80)
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .shadow(color: .black.opacity(0.14), radius: 10, y: 4)
                        .accessibilityHidden(true)

                    VStack(spacing: 8) {
                        Text(AppIdentity.displayName)
                            .font(.largeTitle.bold())
                        Text("账单到期提醒 · 数据仅保存在本机")
                            .foregroundStyle(.secondary)
                    }
                    .multilineTextAlignment(.center)

                    Toggle(isOn: $elderMode) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("大字模式")
                                .font(.headline)
                            Text("放大文字和按钮")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(16)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
                    .accessibilityIdentifier("onboarding.elderMode")

                    VStack(spacing: 12) {
                        Label("系统将请求通知权限，请选择「允许」以接收还款提醒", systemImage: "bell.badge")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        Button("添加第一张信用卡") { showsQuickCard = true }
                            .buttonStyle(PrimaryButtonStyle())
                            .disabled(isStarting)
                            .accessibilityIdentifier("onboarding.quickCard")

                        Button {
                            start()
                        } label: {
                            Text("暂不添加")
                                .font(.headline)
                                .lineLimit(1)
                                .minimumScaleFactor(0.5)
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.bordered)
                        .disabled(isStarting)
                        .accessibilityIdentifier("onboarding.start")
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 32)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(Color(.systemGroupedBackground))
        .sheet(isPresented: $showsQuickCard) {
            OnboardingQuickCardSheet(
                notificationScheduler: notificationScheduler,
                requestsSystemPermission: requestsSystemPermission,
                onSaved: { session.persistOnboardingCompletion() }
            ) {
                showsQuickCard = false
                // 加卡页点「跳过」时还没问过通知权限：和「暂不添加」一样先问再进。已问过的不会再弹。
                start()
            }
        }
    }

    private func start() {
        guard !isStarting else { return }
        isStarting = true
        Task {
            // 用户读过用途说明、主动点「暂不添加」后，才请求系统通知权限
            if requestsSystemPermission {
                _ = try? await notificationScheduler.requestPermission()
            }
            session.completeOnboarding()
        }
    }
}
