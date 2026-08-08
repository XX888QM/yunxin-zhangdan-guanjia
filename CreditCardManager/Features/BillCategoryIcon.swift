import SwiftUI

struct BillCategoryIcon: View {
    let category: BillCategory
    var size: CGFloat = 48

    var body: some View {
        Image(category.assetName)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.27, style: .continuous))
            .accessibilityHidden(true)
    }
}

extension BillCategory {
    var assetName: String {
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
        }
    }

}
