import SwiftUI
import SwiftData

enum AppIdentity {
    static let displayName = "信用卡管家"
}

@main
struct CreditCardManagerApp: App {
    init() {
        NotificationScheduler.installForegroundPresentation()
    }

    var body: some Scene {
        WindowGroup { AppRootView() }
            .modelContainer(for: [CreditCard.self, Bill.self])
    }
}
