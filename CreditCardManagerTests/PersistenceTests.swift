import SwiftData
import XCTest
@testable import CreditCardManager

final class PersistenceTests: XCTestCase {
    private let sampleCard = CreditCard(
        bankName: "云鑫银行",
        nickname: "日常卡",
        statementDay: 20,
        dueDay: 8
    )

    func testCardDraftRejectsBlankBankName() {
        let draft = CardDraft(
            bankName: "   ",
            nickname: "日常卡",
            lastFour: "1234",
            creditLimitText: "10000",
            statementDay: 20,
            dueDay: 8,
            colorName: "blue"
        )

        XCTAssertThrowsError(try draft.validated()) { error in
            XCTAssertEqual(error as? ValidationError, .emptyBankName)
        }
    }

    func testCardDraftRejectsLastFourUnlessItIsFourDigits() {
        for lastFour in ["123", "12345", "12A4", "²³⁴⁵", "〇一二三", "1️⃣2️⃣3️⃣4️⃣", "1̸234"] {
            let draft = CardDraft(
                bankName: "云鑫银行",
                nickname: "日常卡",
                lastFour: lastFour,
                creditLimitText: "",
                statementDay: 20,
                dueDay: 8,
                colorName: "blue"
            )

            XCTAssertThrowsError(try draft.validated()) { error in
                XCTAssertEqual(error as? ValidationError, .invalidLastFour)
            }
        }
    }

    func testCardDraftRejectsStatementDayOutsideMonthRange() {
        for statementDay in [0, 32] {
            let draft = CardDraft(
                bankName: "云鑫银行",
                nickname: "日常卡",
                lastFour: "",
                creditLimitText: "",
                statementDay: statementDay,
                dueDay: 8,
                colorName: "blue"
            )

            XCTAssertThrowsError(try draft.validated()) { error in
                XCTAssertEqual(error as? ValidationError, .invalidStatementDay)
            }
        }
    }

    func testCardDraftRejectsDueDayOutsideMonthRange() {
        for dueDay in [0, 32] {
            let draft = CardDraft(
                bankName: "云鑫银行",
                nickname: "日常卡",
                lastFour: "",
                creditLimitText: "",
                statementDay: 20,
                dueDay: dueDay,
                colorName: "blue"
            )

            XCTAssertThrowsError(try draft.validated()) { error in
                XCTAssertEqual(error as? ValidationError, .invalidDueDay)
            }
        }
    }

    func testBillDraftRejectsNegativeAmount() {
        let draft = BillDraft(
            amountText: "-0.01",
            paidAmountText: "0",
            dueDate: Date(),
            billingMonth: Date(),
            note: ""
        )

        XCTAssertThrowsError(try draft.validated(card: sampleCard)) { error in
            XCTAssertEqual(error as? ValidationError, .negativeAmount)
        }
    }

    func testBillDraftRejectsNonNumericAmount() {
        for amountText in ["abc", "100abc", "1.2.3"] {
            let draft = BillDraft(
                amountText: amountText,
                paidAmountText: "0",
                dueDate: Date(),
                billingMonth: Date(),
                note: ""
            )

            XCTAssertThrowsError(try draft.validated(card: sampleCard)) { error in
                XCTAssertEqual(error as? ValidationError, .invalidAmount)
            }
        }
    }

    func testBillDraftRejectsPaidAmountAboveTotal() {
        let draft = BillDraft(
            amountText: "100",
            paidAmountText: "101",
            dueDate: Date(),
            billingMonth: Date(),
            note: ""
        )

        XCTAssertThrowsError(try draft.validated(card: sampleCard)) { error in
            XCTAssertEqual(error as? ValidationError, .paidAmountExceedsAmount)
        }
    }

    func testBillDraftRejectsNegativePaidAmount() {
        let draft = BillDraft(
            amountText: "100",
            paidAmountText: "-0.01",
            dueDate: Date(),
            billingMonth: Date(),
            note: ""
        )

        XCTAssertThrowsError(try draft.validated(card: sampleCard)) { error in
            XCTAssertEqual(error as? ValidationError, .negativeAmount)
        }
    }

    func testCardDraftRejectsIncompleteCreditLimit() {
        let draft = CardDraft(
            bankName: "云鑫银行",
            nickname: "日常卡",
            lastFour: "1234",
            creditLimitText: "100abc",
            statementDay: 20,
            dueDay: 8,
            colorName: "blue"
        )

        XCTAssertThrowsError(try draft.validated()) { error in
            XCTAssertEqual(error as? ValidationError, .invalidAmount)
        }
    }

    func testValidatedDraftsNormalizeBillingMonthAndEmptyOptionalFields() throws {
        let calendar = Calendar.current
        let billingMonth = calendar.date(
            from: DateComponents(year: 2026, month: 7, day: 29, hour: 15)
        )!
        let cardValues = try CardDraft(
            bankName: "  云鑫银行  ",
            nickname: "  日常卡  ",
            lastFour: " ",
            creditLimitText: " ",
            statementDay: 20,
            dueDay: 8,
            colorName: "blue"
        ).validated()
        let billValues = try BillDraft(
            amountText: "100.50",
            paidAmountText: "",
            dueDate: nil,
            billingMonth: billingMonth,
            note: " "
        ).validated(card: sampleCard)

        XCTAssertEqual(cardValues.bankName, "云鑫银行")
        XCTAssertEqual(cardValues.nickname, "日常卡")
        XCTAssertNil(cardValues.lastFour)
        XCTAssertNil(cardValues.creditLimit)
        XCTAssertEqual(
            billValues.billingMonth,
            calendar.date(from: DateComponents(year: 2026, month: 7, day: 1))
        )
        XCTAssertEqual(billValues.amount, Decimal(string: "100.50")!)
        XCTAssertEqual(billValues.paidAmount, 0)
        XCTAssertEqual(
            billValues.dueDate,
            BillRules.defaultDueDate(
                billingMonth: billingMonth,
                statementDay: sampleCard.statementDay,
                dueDay: sampleCard.dueDay,
                calendar: calendar
            )
        )
        XCTAssertNil(billValues.note)
    }

    @MainActor
    func testInMemoryCRUDRelationshipAndCascadeDelete() throws {
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(
            for: CreditCard.self,
            Bill.self,
            configurations: configuration
        )
        let context = container.mainContext
        let card = CreditCard(
            bankName: "云鑫银行",
            nickname: "日常卡",
            statementDay: 20,
            dueDay: 8
        )
        let bill = Bill(
            billingMonth: Date(),
            amount: 100,
            dueDate: Date(),
            card: card
        )

        context.insert(card)
        context.insert(bill)
        try context.save()

        let storedCard = try XCTUnwrap(context.fetch(FetchDescriptor<CreditCard>()).first)
        let storedBill = try XCTUnwrap(context.fetch(FetchDescriptor<Bill>()).first)
        XCTAssertEqual(storedCard.bills.map(\.id), [storedBill.id])
        XCTAssertEqual(storedBill.card?.id, storedCard.id)

        storedCard.nickname = "工作卡"
        try context.save()
        XCTAssertEqual(
            try context.fetch(FetchDescriptor<CreditCard>()).first?.nickname,
            "工作卡"
        )

        context.delete(storedCard)
        try context.save()
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<CreditCard>()), 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Bill>()), 0)
    }

    @MainActor
    func testDiskContainerPersistsAfterReopening() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("CreditCardManager.store")

        do {
            let configuration = ModelConfiguration(url: storeURL)
            let container = try ModelContainer(
                for: CreditCard.self,
                Bill.self,
                configurations: configuration
            )
            let card = CreditCard(
                bankName: "云鑫银行",
                nickname: "持久卡",
                statementDay: 20,
                dueDay: 8
            )
            container.mainContext.insert(card)
            container.mainContext.insert(
                Bill(
                    billingMonth: Date(),
                    amount: 88,
                    dueDate: Date(),
                    card: card
                )
            )
            try container.mainContext.save()
        }

        let configuration = ModelConfiguration(url: storeURL)
        let reopened = try ModelContainer(
            for: CreditCard.self,
            Bill.self,
            configurations: configuration
        )
        let storedCard = try XCTUnwrap(
            reopened.mainContext.fetch(FetchDescriptor<CreditCard>()).first
        )
        let storedBill = try XCTUnwrap(
            reopened.mainContext.fetch(FetchDescriptor<Bill>()).first
        )
        XCTAssertEqual(storedCard.nickname, "持久卡")
        XCTAssertEqual(storedBill.amount, 88)
        XCTAssertEqual(storedBill.card?.id, storedCard.id)
    }
}
