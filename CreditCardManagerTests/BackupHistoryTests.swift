import Foundation
import LocalAuthentication
import XCTest
@testable import CreditCardManager

@MainActor
final class BackupHistoryTests: XCTestCase {
    func testBackupHistoryStartsEmptyAndPersistsOnlyRecordedSuccess() {
        let defaultsName = "BackupHistoryTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: defaultsName)!
        defer { defaults.removePersistentDomain(forName: defaultsName) }

        let firstSession = AppSession(
            defaults: defaults,
            appLock: AppLockService(authentication: UITestAuthenticationClient(alwaysSucceed: true))
        )
        XCTAssertNil(firstSession.lastSuccessfulBackupAt)

        let completedAt = Date(timeIntervalSince1970: 1_797_000_000)
        firstSession.recordSuccessfulBackup(at: completedAt)

        let restoredSession = AppSession(
            defaults: defaults,
            appLock: AppLockService(authentication: UITestAuthenticationClient(alwaysSucceed: true))
        )
        XCTAssertEqual(restoredSession.lastSuccessfulBackupAt, completedAt)
    }

    func testBackupHistoryCanAdvanceAfterAnotherSuccessfulExport() {
        let defaultsName = "BackupHistoryTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: defaultsName)!
        defer { defaults.removePersistentDomain(forName: defaultsName) }
        let session = AppSession(
            defaults: defaults,
            appLock: AppLockService(authentication: UITestAuthenticationClient(alwaysSucceed: true))
        )
        let firstSuccess = Date(timeIntervalSince1970: 1_797_000_000)
        let secondSuccess = firstSuccess.addingTimeInterval(60)

        session.recordSuccessfulBackup(at: firstSuccess)
        session.recordSuccessfulBackup(at: secondSuccess)

        XCTAssertEqual(session.lastSuccessfulBackupAt, secondSuccess)
    }
}
