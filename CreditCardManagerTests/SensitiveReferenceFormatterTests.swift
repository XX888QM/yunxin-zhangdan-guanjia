import SwiftData
import XCTest
@testable import CreditCardManager

final class SensitiveReferenceFormatterTests: XCTestCase {
    func testCreditCardReferenceRequiresFourDigits() throws {
        XCTAssertEqual(
            try SensitiveReferenceFormatter.validateReference("1234", category: .creditCard),
            "1234"
        )
        XCTAssertEqual(
            SensitiveReferenceFormatter.displayText("1234", category: .creditCard),
            "卡号尾号 1234"
        )
        XCTAssertThrowsError(
            try SensitiveReferenceFormatter.validateReference("12", category: .creditCard)
        )
        XCTAssertThrowsError(
            try SensitiveReferenceFormatter.validateReference("12ab", category: .creditCard)
        )
        XCTAssertEqual(
            SensitiveReferenceFormatter.fieldLabel(for: .creditCard),
            "卡号后四位"
        )
    }

    func testRentAndPropertyReferenceRequireFourDigits() throws {
        for category: BillCategory in [.rent, .property] {
            XCTAssertEqual(
                SensitiveReferenceFormatter.fieldLabel(for: category),
                "收款账户后四位"
            )
            XCTAssertEqual(
                try SensitiveReferenceFormatter.validateReference("9876", category: category),
                "9876"
            )
            XCTAssertEqual(
                SensitiveReferenceFormatter.displayText("9876", category: category),
                "收款账户尾号 9876"
            )
            XCTAssertThrowsError(
                try SensitiveReferenceFormatter.validateReference("987", category: category)
            )
        }
    }

    func testPhoneNumberIsMasked() throws {
        let phone = try SensitiveReferenceFormatter.validateReference(
            "13812348000",
            category: .phone
        )
        XCTAssertEqual(phone, "13812348000")
        XCTAssertEqual(
            SensitiveReferenceFormatter.displayText(phone, category: .phone),
            "手机号 138****8000"
        )
        XCTAssertFalse(
            SensitiveReferenceFormatter.displayText(phone, category: .phone)
                .contains("13812348000")
        )
        let other = SensitiveReferenceFormatter.maskPhone("123456789012")
        XCTAssertFalse(other.contains("123456789012"))
        XCTAssertTrue(other.contains("*"))
    }

    func testBroadbandAccountIsMasked() throws {
        let value = try SensitiveReferenceFormatter.validateReference(
            "bj-user-778899",
            category: .broadband
        )
        let display = SensitiveReferenceFormatter.displayText(value, category: .broadband)
        XCTAssertEqual(display, "宽带账号 ****8899")
        XCTAssertFalse(display.contains("bj-user"))
    }

    func testPolicyNumberIsMasked() throws {
        let value = try SensitiveReferenceFormatter.validateReference(
            "POL-9988776655",
            category: .insurance
        )
        let display = SensitiveReferenceFormatter.displayText(value, category: .insurance)
        XCTAssertEqual(display, "保单号 ****6655")
        XCTAssertFalse(display.contains("POL-9988776655"))
    }

    func testLoanContractIsMaskedForMortgageAndCarLoan() throws {
        for category: BillCategory in [.mortgage, .carLoan] {
            XCTAssertEqual(SensitiveReferenceFormatter.fieldLabel(for: category), "贷款合同号")
            let value = try SensitiveReferenceFormatter.validateReference(
                "LOAN-2026-7788",
                category: category
            )
            XCTAssertEqual(
                SensitiveReferenceFormatter.displayText(value, category: category),
                "贷款合同号 ****7788"
            )
        }
    }

    func testCustomReferenceIsMasked() throws {
        XCTAssertEqual(
            SensitiveReferenceFormatter.fieldLabel(for: .custom),
            "参考信息"
        )
        let value = try SensitiveReferenceFormatter.validateReference(
            "自用标记-ABCDEF",
            category: .custom
        )
        let display = SensitiveReferenceFormatter.displayText(value, category: .custom)
        XCTAssertEqual(display, "参考信息 ****CDEF")
        XCTAssertFalse(display.contains("自用标记-ABCDEF"))
        XCTAssertFalse(display.contains("卡号"))
    }

    func testPhoneAndPolicyAreNotDisplayedAsCardNumber() {
        let phoneDisplay = SensitiveReferenceFormatter.displayText(
            "13812348000",
            category: .phone
        )
        let policyDisplay = SensitiveReferenceFormatter.displayText(
            "POLICY123456",
            category: .insurance
        )
        XCTAssertTrue(phoneDisplay.hasPrefix("手机号 "))
        XCTAssertTrue(policyDisplay.hasPrefix("保单号 "))
        XCTAssertFalse(phoneDisplay.contains("卡号"))
        XCTAssertFalse(policyDisplay.contains("卡号"))
        XCTAssertEqual(
            SensitiveReferenceFormatter.emptyHint(for: .phone),
            "手机号（选填）"
        )
    }

    func testSixteenDigitCardOnlyShowsLastFour() {
        let raw = "6222021234567890"
        let display = SensitiveReferenceFormatter.displayText(raw, category: .creditCard)
        XCTAssertEqual(display, "卡号尾号 7890")
        XCTAssertFalse(display.contains(raw))
        XCTAssertFalse(display.contains("622202"))
    }

    func testLongAccountOnlyShowsLastFour() {
        let raw = "622848040261234567"
        for category: BillCategory in [.rent, .property] {
            let display = SensitiveReferenceFormatter.displayText(raw, category: category)
            XCTAssertEqual(display, "收款账户尾号 4567")
            XCTAssertFalse(display.contains(raw))
        }
    }

    func testSanitizeLiveInputPreservesMiddleSpacesForTextFields() {
        XCTAssertEqual(
            SensitiveReferenceFormatter.sanitizeLiveInput("家庭 宽带", category: .broadband),
            "家庭 宽带"
        )
        XCTAssertEqual(
            SensitiveReferenceFormatter.sanitizeLiveInput("POL ABC 123", category: .insurance),
            "POL ABC 123"
        )
        XCTAssertEqual(
            SensitiveReferenceFormatter.sanitizeLiveInput("我的 参考信息", category: .custom),
            "我的 参考信息"
        )
        // 保存时 trim 首尾
        XCTAssertEqual(
            try SensitiveReferenceFormatter.validateReference("  家庭 宽带  ", category: .broadband),
            "家庭 宽带"
        )
    }

    func testSanitizeLiveInputStripsNonASCIIDigitsFromNumericFields() {
        XCTAssertEqual(
            SensitiveReferenceFormatter.sanitizeLiveInput("12-34 ab", category: .creditCard),
            "1234"
        )
        XCTAssertEqual(
            SensitiveReferenceFormatter.sanitizeLiveInput("138-1234-8000", category: .phone),
            "13812348000"
        )
        // 全角数字不得当作银行卡数字
        XCTAssertEqual(
            SensitiveReferenceFormatter.sanitizeLiveInput("１２３４", category: .creditCard),
            ""
        )
        XCTAssertThrowsError(
            try SensitiveReferenceFormatter.validateReference("１２３４", category: .creditCard)
        )
    }

    func testSanitizeStripsIllegalCharactersForNumericFields() {
        XCTAssertEqual(
            SensitiveReferenceFormatter.sanitizeInput("12-34 ab", category: .creditCard),
            "1234"
        )
        XCTAssertEqual(
            SensitiveReferenceFormatter.sanitizeInput("138-1234-8000", category: .phone),
            "13812348000"
        )
    }

    func testTitleAndPayeeLengthRejectWithoutSilentTruncate() {
        let longTitle = String(repeating: "账", count: 41)
        XCTAssertThrowsError(try SensitiveReferenceFormatter.validateTitle(longTitle))
        let longPayee = String(repeating: "名", count: 41)
        XCTAssertThrowsError(
            try SensitiveReferenceFormatter.validatePayee(longPayee, category: .rent)
        )
    }

    func testVoiceOverDoesNotSpeakFullPhoneNumber() {
        let full = "13812348000"
        let label = SensitiveReferenceFormatter.accessibilityDescription(
            full,
            category: .phone
        )
        XCTAssertFalse(label.contains(full))
        XCTAssertTrue(label.contains("隐藏") || label.contains("手机号"))
        let cardLabel = SensitiveReferenceFormatter.accessibilityDescription(
            "6222021234567890",
            category: .creditCard
        )
        XCTAssertFalse(cardLabel.contains("6222021234567890"))
        XCTAssertEqual(cardLabel, "卡号尾号 7890")
    }

    @MainActor
    func testNotificationContentDoesNotContainSensitiveReference() throws {
        let container = try ModelContainer(
            for: Schema(versionedSchema: AppSchemaV6.self),
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
        )
        let context = container.mainContext
        let cal = Calendar.current
        let due = cal.date(byAdding: .day, value: 5, to: Date())!

        let phonePlan = BillPlan(
            title: "手机话费",
            kind: .life,
            category: .phone,
            amountMode: .fixed,
            fixedAmount: 99,
            startDate: due,
            recurrenceUnit: .month,
            recurrenceInterval: 1,
            isActive: false,
            bankCardNumber: "13812348000"
        )
        let phoneBill = Bill(
            billingMonth: due,
            amount: 99,
            dueDate: due,
            title: "手机话费",
            category: .phone,
            occurrenceIndex: 0,
            scheduledDueDate: due,
            occurrenceKey: Bill.occurrenceKey(planID: phonePlan.id, index: 0),
            plan: phonePlan,
            card: nil
        )
        context.insert(phonePlan)
        context.insert(phoneBill)

        let policyPlan = BillPlan(
            title: "保险费",
            kind: .life,
            category: .insurance,
            amountMode: .fixed,
            fixedAmount: 1_200,
            startDate: due,
            recurrenceUnit: .year,
            recurrenceInterval: 1,
            isActive: false,
            bankCardNumber: "POL-9988776655"
        )
        let policyBill = Bill(
            billingMonth: due,
            amount: 1_200,
            dueDate: due,
            title: "保险费",
            category: .insurance,
            occurrenceIndex: 0,
            scheduledDueDate: due,
            occurrenceKey: Bill.occurrenceKey(planID: policyPlan.id, index: 0),
            plan: policyPlan,
            card: nil
        )
        context.insert(policyPlan)
        context.insert(policyBill)
        try context.save()

        let scheduler = NotificationScheduler(
            center: UITestNotificationCenterClient(status: .authorized)
        )
        let phonePlans = scheduler.plans(for: BillReminderSnapshot(bill: phoneBill))
        XCTAssertFalse(phonePlans.isEmpty)
        for plan in phonePlans {
            XCTAssertFalse(plan.body.contains("13812348000"))
            XCTAssertFalse(plan.title.contains("13812348000"))
        }

        let policyPlans = scheduler.plans(for: BillReminderSnapshot(bill: policyBill))
        XCTAssertFalse(policyPlans.isEmpty)
        for plan in policyPlans {
            XCTAssertFalse(plan.body.contains("POL-9988776655"))
            XCTAssertFalse(plan.title.contains("POL-9988776655"))
        }
    }
}
