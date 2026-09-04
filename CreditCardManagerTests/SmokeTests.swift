import XCTest
import SwiftData
@testable import CreditCardManager

final class SmokeTests: XCTestCase {
    func testAppIdentity() {
        XCTAssertEqual(AppIdentity.displayName, "云鑫账单管家")
    }

    func testFileOperationFeedbackSuppressesOnlyUserCancellation() {
        XCTAssertNil(fileOperationFailureMessage(
            CocoaError(.userCancelled),
            fallback: "操作失败"
        ))
        XCTAssertEqual(
            fileOperationFailureMessage(
                CocoaError(.fileReadNoSuchFile),
                fallback: "操作失败"
            ),
            "操作失败"
        )
    }

    @MainActor
    func testDataStoreCanRetryAfterContainerLoadFailure() throws {
        enum LoadError: Error { case unavailable }

        let expectedContainer = try ModelContainer(
            for: CreditCard.self,
            Bill.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        var attempts = 0
        let store = AppDataStore {
            attempts += 1
            if attempts == 1 {
                throw LoadError.unavailable
            }
            return expectedContainer
        }

        XCTAssertNil(store.container)

        store.retry()

        XCTAssertTrue(store.container === expectedContainer)
        XCTAssertEqual(attempts, 2)
    }
}
