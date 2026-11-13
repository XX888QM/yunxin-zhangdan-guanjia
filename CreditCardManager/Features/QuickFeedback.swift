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

    static func == (lhs: UndoToastItem, rhs: UndoToastItem) -> Bool { lhs.id == rhs.id }
}

extension View {
    /// 底部浮层：显示 `item.message`，有撤销凭据时带「撤销」按钮，8 秒后自动消失。
    /// VoiceOver 开着时只播报一次、不自动消失（读完再找「撤销」要时间），可用两指 Z 手势关掉。
    func undoToast(_ item: Binding<UndoToastItem?>, onUndo: @escaping (BillQuickActions.UndoToken) -> Void) -> some View {
        overlay(alignment: .bottom) {
            if let current = item.wrappedValue {
                HStack(spacing: 12) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    Text(current.message)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                    Spacer(minLength: 8)
                    if let undo = current.undo {
                        Button("撤销") {
                            item.wrappedValue = nil
                            onUndo(undo)
                        }
                        .font(.subheadline.weight(.bold))
                        .accessibilityIdentifier("toast.undo")
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                .shadow(color: .black.opacity(0.15), radius: 8, y: 2)
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .accessibilityElement(children: .contain)
                .accessibilityAction(.escape) { item.wrappedValue = nil }
                .accessibilityIdentifier("toast")
                .task(id: current.id) {
                    if UIAccessibility.isVoiceOverRunning {
                        UIAccessibility.post(notification: .announcement, argument: current.message)
                        return
                    }
                    try? await Task.sleep(for: .seconds(8))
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
