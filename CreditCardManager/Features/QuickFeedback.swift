import StoreKit
import SwiftUI
import UIKit

/// 大字模式（原「长辈模式」，key 不变）：全 App 字号下限调到 xxLarge，首页卡片改竖排大按钮；只放大不删内容。
enum ElderMode {
    static let key = "elderModeEnabled"
}

/// 评分请求时机：累计一键/手动还清满 3 笔、首次使用满 7 天、距上次请求满 120 天才请求（系统每年最多弹 3 次）。
enum RatingPromptPolicy {
    static let paidCountKey = "ratingPrompt.paidCount"
    static let firstUseKey = "ratingPrompt.firstUseAt"
    static let lastRequestKey = "ratingPrompt.lastRequestAt"

    /// 记一次「还清」，返回此刻是否适合请求评分（返回 true 时已记录请求时间）。
    static func recordFullyPaid(defaults: UserDefaults = .standard, now: Date = Date()) -> Bool {
        if defaults.object(forKey: firstUseKey) == nil { defaults.set(now, forKey: firstUseKey) }
        let count = defaults.integer(forKey: paidCountKey) + 1
        defaults.set(count, forKey: paidCountKey)
        guard count >= 3,
              let firstUse = defaults.object(forKey: firstUseKey) as? Date,
              now.timeIntervalSince(firstUse) >= 7 * 86_400 else { return false }
        if let last = defaults.object(forKey: lastRequestKey) as? Date,
           now.timeIntervalSince(last) < 120 * 86_400 { return false }
        defaults.set(now, forKey: lastRequestKey)
        return true
    }
}

/// 还清、已办等一步操作完成后的底部提示，可在 8 秒内撤销；开着 VoiceOver 时不自动消失。
struct UndoToastItem: Identifiable, Equatable {
    let id = UUID()
    let message: String
    let undo: BillQuickActions.UndoToken?
    var billID: UUID? = nil
    var needsReview = false

    static func == (lhs: UndoToastItem, rhs: UndoToastItem) -> Bool { lhs.id == rhs.id }
}

extension View {
    /// 底部浮层：显示 `item.message`，有撤销凭据时带「撤销」按钮，8 秒后自动消失。
    /// VoiceOver 开着时只播报一次、不自动消失（读完再找「撤销」要时间），可用两指 Z 手势关掉。
    func undoToast(
        _ item: Binding<UndoToastItem?>,
        isBusy: Bool,
        onViewBill: ((UUID) -> Void)? = nil,
        onUndo: @escaping (BillQuickActions.UndoToken) -> Void
    ) -> some View {
        safeAreaInset(edge: .bottom, spacing: 0) {
            if let current = item.wrappedValue {
                VStack(alignment: .leading, spacing: 4) {
                    let message = HStack(alignment: .top, spacing: 10) {
                        AppIcon(current.needsReview ? "circle-alert" : "circle-check", size: 21)
                            .foregroundStyle(current.needsReview ? AppStatusColor.soon : AppStatusColor.paid)
                        Text(current.message)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AppStyle.ink)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // 最大辅助字号和长账单名下只滚动正文，保留两个操作。
                    ViewThatFits(in: .vertical) {
                        message
                        ScrollView { message }.frame(height: 200)
                    }
                    .frame(maxHeight: 200)
                    .fixedSize(horizontal: false, vertical: true)
                    if let undo = current.undo {
                        let actions = Group {
                            if let id = current.billID, let onViewBill {
                                Button {
                                    guard !isBusy, item.wrappedValue?.id == current.id else { return }
                                    item.wrappedValue = nil
                                    onViewBill(id)
                                } label: {
                                    Text("查看本期").frame(minHeight: 44).contentShape(Rectangle())
                                }
                                .accessibilityIdentifier("toast.viewBill")
                            }
                            Button {
                                guard !isBusy, item.wrappedValue?.id == current.id else { return }
                                item.wrappedValue = nil
                                onUndo(undo)
                            } label: {
                                Text("撤销").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                            }
                            .accessibilityIdentifier("toast.undo")
                        }
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 24) { actions }
                            VStack(alignment: .leading, spacing: 4) { actions }
                        }
                        .buttonStyle(.plain)
                        .disabled(isBusy)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(isBusy ? AppStyle.secondary : AppStyle.accent)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
                .appPanel(14)
                .shadow(color: AppStyle.navy.opacity(0.16), radius: 12, y: 4)
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .accessibilityElement(children: .contain)
                .accessibilityAction(.escape) { item.wrappedValue = nil }
                .accessibilityIdentifier("toast")
                .onDisappear {
                    // 离开页面后可能在详情里修改流水，返回时不再展示旧回执。
                    if item.wrappedValue?.id == current.id { item.wrappedValue = nil }
                }
                .task(id: current.id) {
                    if UIAccessibility.isVoiceOverRunning {
                        UIAccessibility.post(notification: .announcement, argument: current.message)
                        return
                    }
                    do { try await Task.sleep(for: .seconds(8)) } catch { return }
                    if item.wrappedValue?.id == current.id { item.wrappedValue = nil }
                }
            }
        }
        .animation(.spring(duration: 0.3), value: item.wrappedValue)
    }
}

@MainActor
enum Haptics {
    static func success() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    static func failure() { UINotificationFeedbackGenerator().notificationOccurred(.error) }
}
