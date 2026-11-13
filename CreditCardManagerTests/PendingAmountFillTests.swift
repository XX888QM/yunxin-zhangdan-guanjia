import SwiftData
import XCTest
@testable import CreditCardManager

@MainActor
final class PendingAmountFillTests: XCTestCase {
    func testSameAsLastUsesNearestEarlierFilledPeriod() throws {
        let (container, bills) = try makePlan(category: .utilities, amounts: [120, 135, nil, nil])
        _ = container
        XCTAssertNil(PendingAmountFillSheet.sameAsLastAmount(for: bills[0]), "第一期没有上期")
        XCTAssertEqual(PendingAmountFillSheet.sameAsLastAmount(for: bills[1]), 120)
        XCTAssertEqual(PendingAmountFillSheet.sameAsLastAmount(for: bills[2]), 135)
        // 上一期还没填时，往前找最近一期已填的。
        XCTAssertEqual(PendingAmountFillSheet.sameAsLastAmount(for: bills[3]), 135)
    }

    func testSameAsLastNeverOffersCreditCardOrBuyNowPayLater() throws {
        for category in [BillCategory.creditCard, .buyNowPayLater, .mortgage, .custom] {
            let (container, bills) = try makePlan(category: category, amounts: [3_280, nil])
            _ = container
            XCTAssertNil(
                PendingAmountFillSheet.sameAsLastAmount(for: bills[1]),
                "\(category) 每期金额不一样，不能给「和上期一样」"
            )
        }
        for category in PendingAmountFillSheet.sameAsLastCategories {
            let (container, bills) = try makePlan(category: category, amounts: [99, nil])
            _ = container
            XCTAssertEqual(PendingAmountFillSheet.sameAsLastAmount(for: bills[1]), 99, "\(category)")
        }
    }

    func testSameAsLastIgnoresZeroAndLegacyBills() throws {
        let (container, bills) = try makePlan(category: .phone, amounts: [0, nil])
        _ = container
        XCTAssertNil(PendingAmountFillSheet.sameAsLastAmount(for: bills[1]), "金额为 0 的上期不算")
        let legacy = Bill(billingMonth: Date(), amount: 0, dueDate: Date(), category: .phone, amountPending: true, card: nil)
        XCTAssertNil(PendingAmountFillSheet.sameAsLastAmount(for: legacy), "没有计划的单独账单没有上期")
    }

    func testFillTextAcceptsYuanSignFullWidthAndThousandsSeparators() {
        XCTAssertEqual(PendingAmountFillSheet.parsedAmount("¥3,280"), 3_280)
        XCTAssertEqual(PendingAmountFillSheet.parsedAmount("￥3,280.50"), Decimal(string: "3280.5"))
        XCTAssertEqual(PendingAmountFillSheet.parsedAmount("３２８０"), 3_280)
        XCTAssertEqual(PendingAmountFillSheet.parsedAmount(" 1,234,567元 "), 1_234_567)
        XCTAssertEqual(PendingAmountFillSheet.parsedAmount("100.5"), Decimal(string: "100.5"))
        XCTAssertNil(PendingAmountFillSheet.parsedAmount("三千"))
        XCTAssertNil(PendingAmountFillSheet.parsedAmount(""))
    }

    /// `amounts[i] == nil` 表示该期金额待填。返回容器以免测试期间被释放。
    private func makePlan(category: BillCategory, amounts: [Decimal?]) throws -> (ModelContainer, [Bill]) {
        let container = try ModelContainer(
            for: CreditCard.self,
            Bill.self,
            BillPlan.self,
            PaymentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let plan = BillPlan(
            title: "测试计划",
            kind: .life,
            category: category,
            amountMode: .perOccurrence,
            fixedAmount: nil,
            startDate: Date(),
            recurrenceUnit: .month,
            recurrenceInterval: 1
        )
        context.insert(plan)
        let bills = amounts.enumerated().map { index, amount in
            let due = Calendar.current.date(byAdding: .month, value: index, to: Date())!
            let bill = Bill(
                billingMonth: due,
                amount: amount ?? 0,
                dueDate: due,
                category: category,
                amountPending: amount == nil,
                occurrenceIndex: index,
                occurrenceKey: Bill.occurrenceKey(planID: plan.id, index: index),
                plan: plan,
                card: nil
            )
            context.insert(bill)
            return bill
        }
        try context.save()
        return (container, bills)
    }
}
