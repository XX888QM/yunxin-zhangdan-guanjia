import StoreKit
import SwiftUI
import UIKit

/// 长辈模式：大字、首页只留最要紧的信息和一个大按钮。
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

/// 还清、已办等一步操作完成后的底部提示，可在 5 秒内撤销。
struct UndoToastItem: Identifiable, Equatable {
    let id = UUID()
    let message: String
    let undo: BillQuickActions.UndoToken?

    static func == (lhs: UndoToastItem, rhs: UndoToastItem) -> Bool { lhs.id == rhs.id }
}

extension View {
    /// 底部浮层：显示 `item.message`，有撤销凭据时带「撤销」按钮，5 秒后自动消失。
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
                .padding(.bottom, 96)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("toast")
                .task(id: current.id) {
                    try? await Task.sleep(nanoseconds: 5_000_000_000)
                    if item.wrappedValue?.id == current.id { item.wrappedValue = nil }
                }
            }
        }
        .animation(.spring(duration: 0.3), value: item.wrappedValue)
    }
}

enum Haptics {
    static func success() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    static func failure() { UINotificationFeedbackGenerator().notificationOccurred(.error) }
}
