import SwiftUI

struct BillCategoryIcon: View {
    let category: BillCategory
    var size: CGFloat = 48

    var body: some View {
        Group {
            if let assetName = category.assetName {
                Image(assetName)
                    .resizable()
                    .scaledToFit()
            } else {
                // 1.0.11 新分类暂用系统符号 + 主题色底，风格与原图标一致的圆角方块。
                Image(systemName: category.symbolName)
                    .font(.system(size: size * 0.45, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: size, height: size)
                    .background(category.symbolTint.gradient)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.27, style: .continuous))
        .accessibilityHidden(true)
    }
}

extension BillCategory {
    var symbolName: String {
        switch self {
        case .utilities: "bolt.fill"
        case .buyNowPayLater: "bag.fill"
        case .socialInsurance: "cross.case.fill"
        case .tuition: "graduationcap.fill"
        case .reminder: "bell.badge.fill"
        default: "doc.text.fill"
        }
    }

    var symbolTint: Color {
        switch self {
        case .utilities: .orange
        case .buyNowPayLater: .pink
        case .socialInsurance: .teal
        case .tuition: .indigo
        case .reminder: .purple
        default: .blue
        }
    }

    var assetName: String? {
        switch self {
        case .creditCard: "BillIconCreditCard"
        case .phone: "BillIconPhone"
        case .broadband: "BillIconBroadband"
        case .rent: "BillIconRent"
        case .property: "BillIconProperty"
        case .insurance: "BillIconInsurance"
        case .mortgage: "BillIconMortgage"
        case .carLoan: "BillIconCarLoan"
        case .custom: "BillIconCustom"
        case .utilities, .buyNowPayLater, .socialInsurance, .tuition, .reminder: nil
        }
    }

}
