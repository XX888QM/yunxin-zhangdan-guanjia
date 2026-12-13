import XCTest
@testable import CreditCardManager

/// 样例均为虚构文本，不含真实个人信息。
final class BillTextParserTests: XCTestCase {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }()

    private func date(_ y: Int, _ m: Int, _ d: Int, hour: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: hour))!
    }

    private func parse(_ text: String, now: Date? = nil) -> ParsedBillText {
        BillTextParser.parse(text, now: now ?? date(2026, 11, 11, hour: 10), calendar: calendar)
    }

    private func amount(_ text: String) -> Decimal {
        Decimal(string: text, locale: Locale(identifier: "en_US_POSIX"))!
    }

    func testChinaMerchantsSMSIgnoresMinimumAndAvailableLimit() {
        let r = parse("【招商银行】您尾号1234的招行信用卡11月账单已出，本期应还¥3,200.50，最低还款¥320.05，到期还款日11月25日。可用额度¥46,799.50。")
        XCTAssertEqual(r.bankName, "招商银行")
        XCTAssertEqual(r.cardLastFour, "1234")
        XCTAssertEqual(r.statementAmount, amount("3200.50"))
        XCTAssertEqual(r.minimumPayment, amount("320.05"))
        XCTAssertEqual(r.dueDate, date(2026, 11, 25))
        XCTAssertNil(r.statementDate)
    }

    func testICBCFullWidthAndSpacesInsideNumber() {
        let r = parse("工商银行：您的牡丹信用卡（卡号后四位５６７８）本期应还款额 3 200．50 元，最低还款额 320．00 元，到期还款日2026年11月20日。")
        XCTAssertEqual(r.bankName, "工商银行")
        XCTAssertEqual(r.cardLastFour, "5678")
        XCTAssertEqual(r.statementAmount, amount("3200.50"))
        XCTAssertEqual(r.minimumPayment, amount("320"))
        XCTAssertEqual(r.dueDate, date(2026, 11, 20))
    }

    func testCCBRenminbiPrefixAndSlashDates() {
        let r = parse("【建设银行】尊敬的客户，您尾号8899的建行信用卡本期账单人民币3,200.50元，最低还款人民币320.00元，到期还款日2026/11/28，账单日2026/11/05。")
        XCTAssertEqual(r.bankName, "建设银行")
        XCTAssertEqual(r.cardLastFour, "8899")
        XCTAssertEqual(r.statementAmount, amount("3200.50"))
        XCTAssertEqual(r.minimumPayment, amount("320"))
        XCTAssertEqual(r.dueDate, date(2026, 11, 28))
        XCTAssertEqual(r.statementDate, date(2026, 11, 5))
    }

    func testABCRMBWithoutDecimalsAndDashShortDate() {
        let r = parse("农业银行信用卡末四位0012：本期应还金额RMB 1,000，最低应还RMB 100，最后还款日11-25。")
        XCTAssertEqual(r.bankName, "农业银行")
        XCTAssertEqual(r.cardLastFour, "0012")
        XCTAssertEqual(r.statementAmount, amount("1000"))
        XCTAssertEqual(r.minimumPayment, amount("100"))
        XCTAssertEqual(r.dueDate, date(2026, 11, 25))
    }

    func testBankOfChinaSkipsForeignCurrencyAmount() {
        let r = parse("中国银行】您的信用卡****6666 2026年10月账单：美元应还款额12.00美元，人民币应还款额1,234.56元，最低还款额123.46元，到期日2026-11-23。")
        XCTAssertEqual(r.bankName, "中国银行")
        XCTAssertEqual(r.cardLastFour, "6666")
        XCTAssertEqual(r.statementAmount, amount("1234.56"))
        XCTAssertEqual(r.minimumPayment, amount("123.46"))
        XCTAssertEqual(r.dueDate, date(2026, 11, 23))
    }

    func testBankOfCommunicationsPrefersStrongestLabel() {
        let r = parse("交通银行信用卡：本期账单金额¥5,000.00，本期应还款额¥4,500.00（已扣除溢缴款500.00），最低还款¥450.00，还款日：11月30日")
        XCTAssertEqual(r.bankName, "交通银行")
        XCTAssertEqual(r.statementAmount, amount("4500"))
        XCTAssertEqual(r.minimumPayment, amount("450"))
        XCTAssertEqual(r.dueDate, date(2026, 11, 30))
    }

    func testCiticCreditBalanceIsNotAmountDue() {
        let r = parse("【中信银行】您尾号3456的信用卡本期应还-150.00元（溢缴款），无需还款。到期还款日2026年11月18日")
        XCTAssertEqual(r.bankName, "中信银行")
        XCTAssertEqual(r.cardLastFour, "3456")
        XCTAssertNil(r.statementAmount)
        XCTAssertEqual(r.dueDate, date(2026, 11, 18))
    }

    func testEverbrightOCRLetterOInsideDigits() {
        let r = parse("光大银行信用卡 本期应还 2,3OO.OO 元 最低还款 23O.OO 元 到期还款日 2O26年11月2O日")
        XCTAssertEqual(r.bankName, "光大银行")
        XCTAssertEqual(r.statementAmount, amount("2300"))
        XCTAssertEqual(r.minimumPayment, amount("230"))
        XCTAssertEqual(r.dueDate, date(2026, 11, 20))
    }

    func testMinshengAppScreenshotColumns() {
        let r = parse("民生银行信用卡\n本期应还（元）\t最低还款（元）\t到期还款日\n8,888.88\t888.89\t2026/12/02")
        XCTAssertEqual(r.bankName, "民生银行")
        XCTAssertEqual(r.statementAmount, amount("8888.88"))
        XCTAssertEqual(r.minimumPayment, amount("888.89"))
        XCTAssertEqual(r.dueDate, date(2026, 12, 2))
    }

    func testSPDBLabelAndValueOnSeparateLines() {
        let r = parse("浦发银行信用卡\n本期应还款\n¥6,543.21\n最低还款额\n¥654.32\n到期还款日\n2026年11月26日")
        XCTAssertEqual(r.bankName, "浦发银行")
        XCTAssertEqual(r.statementAmount, amount("6543.21"))
        XCTAssertEqual(r.minimumPayment, amount("654.32"))
        XCTAssertEqual(r.dueDate, date(2026, 11, 26))
    }

    func testCGBIgnoresCreditLimitsAndReadsPleasePayBefore() {
        let r = parse("广发卡：您的信用额度50,000元，可用额度12,345.67元，本期账单金额37,654.33元，最低还款3,765.43元，请于11月27日前还款。")
        XCTAssertEqual(r.bankName, "广发银行")
        XCTAssertEqual(r.statementAmount, amount("37654.33"))
        XCTAssertEqual(r.minimumPayment, amount("3765.43"))
        XCTAssertEqual(r.dueDate, date(2026, 11, 27))
    }

    func testPingAnRecentlyPassedDueDateStaysThisYear() {
        let r = parse("平安银行信用卡：尾号2468本期应还3200.50元，最后还款日11月8日，逾期将影响征信。")
        XCTAssertEqual(r.bankName, "平安银行")
        XCTAssertEqual(r.cardLastFour, "2468")
        XCTAssertEqual(r.statementAmount, amount("3200.50"))
        XCTAssertEqual(r.dueDate, date(2026, 11, 8))
    }

    func testIndustrialDueDateRollsIntoNextYear() {
        let r = parse("兴业银行：您尾号1357信用卡本期应还3,000元，到期还款日1月5日。", now: date(2026, 12, 28, hour: 9))
        XCTAssertEqual(r.bankName, "兴业银行")
        XCTAssertEqual(r.statementAmount, amount("3000"))
        XCTAssertEqual(r.dueDate, date(2027, 1, 5))
    }

    func testHuaxiaDayWithoutMonthIsNotGuessed() {
        let r = parse("华夏银行信用卡尾号9753：本期应还1,500.00元，请于25日前还款。")
        XCTAssertEqual(r.bankName, "华夏银行")
        XCTAssertEqual(r.statementAmount, amount("1500"))
        XCTAssertNil(r.dueDate)
    }

    func testPostalSavingsStatementDateAndDueDate() {
        let r = parse("【邮储银行】您尾号4321的信用卡2026年11月账单：账单日2026年11月03日，本期应还款额人民币9,876.00元，最低还款额人民币987.60元，到期还款日2026年11月23日。")
        XCTAssertEqual(r.bankName, "邮储银行")
        XCTAssertEqual(r.cardLastFour, "4321")
        XCTAssertEqual(r.statementAmount, amount("9876"))
        XCTAssertEqual(r.minimumPayment, amount("987.60"))
        XCTAssertEqual(r.statementDate, date(2026, 11, 3))
        XCTAssertEqual(r.dueDate, date(2026, 11, 23))
    }

    func testHuabei() {
        let r = parse("【支付宝】您的花呗本月应还1,288.80元，还款日11月10日，请按时还款。")
        XCTAssertEqual(r.bankName, "花呗")
        XCTAssertNil(r.cardLastFour)
        XCTAssertEqual(r.statementAmount, amount("1288.80"))
        XCTAssertEqual(r.dueDate, date(2026, 11, 10))
    }

    func testJDBaitiao() {
        let r = parse("京东白条：本期待还金额 520.5 元，最后还款日 2026-11-20")
        XCTAssertEqual(r.bankName, "京东白条")
        XCTAssertEqual(r.statementAmount, amount("520.5"))
        XCTAssertEqual(r.dueDate, date(2026, 11, 20))
    }

    func testFullWidthDigitsYenAndSlashDate() {
        let r = parse("招行信用卡账单：本期应还￥１，２００．００，最低还款￥１２０．００，到期还款日：２０２６／１１／２５")
        XCTAssertEqual(r.bankName, "招商银行")
        XCTAssertEqual(r.statementAmount, amount("1200"))
        XCTAssertEqual(r.minimumPayment, amount("120"))
        XCTAssertEqual(r.dueDate, date(2026, 11, 25))
    }

    func testMaskedCardNumberAndOCRDecimalComma() {
        let r = parse("卡号 6225 **** **** 7788\n本期应还 3200,50元")
        XCTAssertNil(r.bankName)
        XCTAssertEqual(r.cardLastFour, "7788")
        XCTAssertEqual(r.statementAmount, amount("3200.50"))
    }

    func testLetterOInCardLastFour() {
        XCTAssertEqual(parse("您尾号12O4的信用卡").cardLastFour, "1204")
    }

    func testConflictingCardNumbersAreNotGuessed() {
        XCTAssertNil(parse("尾号1111的卡已还款，尾号2222的卡本期应还100.00元").cardLastFour)
    }

    func testMinimumOnlyNeverBecomesStatementAmount() {
        let r = parse("最低应还 300.00元，到期还款日 11月15日")
        XCTAssertNil(r.statementAmount)
        XCTAssertEqual(r.minimumPayment, amount("300"))
    }

    func testPreviousStatementAmountIsIgnored() {
        let r = parse("上期账单金额 1,000.00 元，本期应还 2,000.00 元")
        XCTAssertEqual(r.statementAmount, amount("2000"))
    }

    func testStatementDateWithoutYearLooksBackward() {
        let r = parse("账单日10月28日，到期还款日11月15日")
        XCTAssertEqual(r.statementDate, date(2026, 10, 28))
        XCTAssertEqual(r.dueDate, date(2026, 11, 15))
    }

    func testMonthlyStatementDayWithoutMonthIsNil() {
        XCTAssertNil(parse("账单日每月5日，还款日每月23日").statementDate)
        XCTAssertNil(parse("账单日每月5日，还款日每月23日").dueDate)
    }

    func testInvalidCalendarDateIsNil() {
        XCTAssertNil(parse("到期还款日2月30日").dueDate)
    }

    func testCreditSuffixAndForeignCurrencyRejected() {
        XCTAssertNil(parse("本期应还 200.00CR").statementAmount)
        XCTAssertNil(parse("本期应还 USD 20.00").statementAmount)
    }

    func testForeignCurrencyBeforeLabelDoesNotOutrankRenminbi() {
        for foreign in ["美元", "USD ", "港币账户：", "欧元（"] {
            let parsed = parse("\(foreign)本期应还123.45，人民币应还300元，最后还款日11月25日")
            XCTAssertEqual(parsed.statementAmount, 300)
        }
        XCTAssertNil(parse("美元应还款额123.45，美元最低还款额12.34").statementAmount)
        XCTAssertNil(parse("美元应还款额123.45，美元最低还款额12.34").minimumPayment)
        XCTAssertEqual(parse("本期应还123.45（美元），人民币应还300元").statementAmount, 300)
        XCTAssertEqual(parse("美元账户\n本期应还123.45\n人民币账户\n应还300元").statementAmount, 300)
        XCTAssertNil(parse("应还金额\t最低还款额\nUSD 123.45\tUSD 12.00").statementAmount)
    }

    func testStatementDateBesideRepaymentLabelDoesNotConflictWithDueDate() {
        for raw in [
            "本期应还300元，账单日11月5日 到期还款日11月25日",
            "本期应还300元，账单日2026年11月5日到期还款日2026年11月25日"
        ] {
            let parsed = parse(raw)
            XCTAssertFalse(parsed.hasDateConflict)
            XCTAssertEqual(parsed.dueDate, date(2026, 11, 25))
            XCTAssertEqual(parsed.statementAmount, 300)
        }
    }

    func testMarketingDatesNeedRepaymentContext() {
        let now = date(2026, 12, 12)
        for offer in ["请于12月25日前领取积分", "请在12月25日前参加活动", "活动到期日12月25日", "优惠券12/25到期"] {
            XCTAssertNil(parse(offer, now: now).dueDate)
            XCTAssertEqual(parse("\(offer)，本期应还100元，请于1月10日前还款", now: now).dueDate, date(2027, 1, 10))
        }
        XCTAssertNil(parse("本期应还300元，优惠券12/25到期", now: now).dueDate)
        XCTAssertEqual(parse("本期应还300元，优惠券12/25到期，最后还款日1月10日", now: now).dueDate, date(2027, 1, 10))
        XCTAssertEqual(parse("请在11/26之前完成还款").dueDate, date(2026, 11, 26))
    }

    func testTruncatedDecimalsAndAmbiguousLeapDaysAreRejected() {
        for invalid in ["12.34.56", "12.34,56", "12.345", "12.34 . 56", "12.34..56"] {
            XCTAssertNil(parse("本期应还\(invalid)元").statementAmount)
        }
        XCTAssertNil(parse("还款日2月29日").dueDate)
        XCTAssertNil(parse("2026年12月账单，还款日2月29日").dueDate)
        XCTAssertEqual(parse("还款日2月29日", now: date(2028, 2, 10)).dueDate, date(2028, 2, 29))
        XCTAssertEqual(parse("还款日2028年2月29日").dueDate, date(2028, 2, 29))
    }

    func testStatementMonthAnchorsYearlessDatesAndAllowsYearRollover() {
        let old = parse("2025年12月账单，账单日12月25日，还款日1月10日")
        XCTAssertEqual(old.statementDate, date(2025, 12, 25))
        XCTAssertEqual(old.dueDate, date(2026, 1, 10))
        XCTAssertEqual(parse("2026年12月账单，还款日1月10日").dueDate, date(2027, 1, 10))
        XCTAssertEqual(parse("2026年12月账单，还款日3月1日").dueDate, date(2027, 3, 1))
        XCTAssertNil(parse("2026年12月账单，还款日3月2日").dueDate)
        XCTAssertEqual(parse("账单月份：2026年1月，最后还款日1月20日").dueDate, date(2026, 1, 20))
        XCTAssertNil(parse("2026年1月账单，账单日2026年12月3日，1月3日前还款").dueDate)
        XCTAssertNil(parse("2026年1月账单，2026年11月账单，还款日11月20日").dueDate)
    }

    func testUnrelatedTextIsEmpty() {
        XCTAssertTrue(parse("今天天气不错，记得买菜。").isEmpty)
        XCTAssertTrue(parse("").isEmpty)
    }
}
