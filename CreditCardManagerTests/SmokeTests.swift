import XCTest
@testable import CreditCardManager

final class SmokeTests: XCTestCase {
    func testAppIdentity() {
        XCTAssertEqual(AppIdentity.displayName, "信用卡管家")
    }
}
