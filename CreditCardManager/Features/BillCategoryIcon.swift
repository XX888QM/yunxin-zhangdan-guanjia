import SwiftUI

struct BillCategoryIcon: View {
    let category: BillCategory
    var size: CGFloat = 48

    var body: some View {
        AppIconTile(category.iconName, color: category.iconColor, size: size)
    }
}

private extension BillCategory {
    var iconName: String {
        switch self {
        case .creditCard: "credit-card"
        case .phone: "smartphone"
        case .broadband: "wifi"
        case .rent: "house"
        case .property: "building-2"
        case .insurance: "shield-check"
        case .mortgage: "landmark"
        case .carLoan: "car-front"
        case .custom: "receipt-text"
        case .utilities: "zap"
        case .buyNowPayLater: "shopping-bag"
        case .socialInsurance: "heart-pulse"
        case .tuition: "graduation-cap"
        case .reminder: "bell"
        }
    }

    var iconColor: Color {
        switch self {
        case .creditCard, .mortgage, .carLoan, .buyNowPayLater: AppStyle.accent
        case .rent, .property, .utilities: AppStyle.adaptive(light: 0x08716E, dark: 0x65D9CE)
        case .phone, .broadband, .custom: AppStyle.adaptive(light: 0x475D7D, dark: 0xB3C6E1)
        case .insurance, .socialInsurance, .tuition: AppStyle.adaptive(light: 0x6053A5, dark: 0xC2B6FF)
        case .reminder: AppStatusColor.soon
        }
    }
}
