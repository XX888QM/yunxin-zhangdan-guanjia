import UIKit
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

    func testAmountsOfOtherPeriodsNeverBecomeThisStatement() {
        let samples: [(String, String?)] = [
            ("本期账单金额8,000.00元，最低还款额400.00元，办理分期每期应还款额680.00元", "8000"),
            ("可分期：分6期每期应还金额546.75元。本期账单金额3,280.50元，最低还款164.03元", "3280.50"),
            ("12月账单3,280.50元，分3期每期应还1,100.20元", nil),
            ("上月应还金额2,000.00元已还清。本期账单金额3,280.50元", "3280.50"),
            ("上月账单应还2,000.00元，应还3,280.50元", "3280.50"),
            ("分期已受理，首期应还金额512.30元，应还3,280.50元", "3280.50"),
            ("本期账单3,280.50元，下期应还金额546.00元", "3280.50"),
            ("下月应还金额546.00元，本期账单3,280.50元", "3280.50"),
            ("您尾号1234卡逾期应还金额800.00元，本期账单金额3,280.50元", "3280.50"),
            ("您的账单逾期应还800.00元", nil),
            ("本期账单已还清\n未出账单金额 1,234.56", nil),
            ("未出账单应还 1,234.56", nil),
            ("已出账单应还 3,280.50", "3280.50"),
            ("您信用卡已逾期，应还金额3,280.50元", "3280.50"),
            ("上月应还\t本期应还\n2,000.00\t3,280.50", "3280.50"),
            ("本期应还（元）\n每期应还 680.00", nil)
        ]
        for (text, expected) in samples {
            XCTAssertEqual(parse(text).statementAmount, expected.map(amount), text)
        }
    }

    func testCountsAndTimesAreNotAmounts() {
        for text in [
            "本期应还2笔共3,280.50元", "本期应还 2 笔 共3,280.50元", "本期应还12期", "本期应还（元）\n3天后到期",
            "本期应还（元）\n9:41\n3,280.50", "应还金额3个月", "应还2张卡", "应还金额1万元", "应还金额1.28万元", "应还金额10%"
        ] {
            XCTAssertNil(parse(text).statementAmount, text)
        }
        XCTAssertEqual(parse("本期应还3,280.50 笔数2").statementAmount, amount("3280.50"))
        XCTAssertEqual(parse("本期应还3,280元 共2笔").statementAmount, amount("3280"))
        XCTAssertEqual(parse("本期应还（元）\n3,280\n.50").statementAmount, amount("3280.50"))
        XCTAssertEqual(parse("本期应还（元）\n3,280\t.50").statementAmount, amount("3280.50"))
    }

    func testColumnsPairWithTheValueInTheSameColumnOrStayBlank() {
        let cases: [(text: String, amount: String?, minimum: String?)] = [
            ("可用额度（元）\t本期应还（元）\n42,000.00\t3,280.50", "3280.50", nil),
            ("总欠款\t本期应还\t最低还款\n90,403.52\t3,280.50\t164.03", "3280.50", "164.03"),
            ("招商银行信用卡\n本期应还\t最低还款\n3,280.50\t164.03", "3280.50", "164.03"),
            ("3,280.50\t164.03\n本期应还\t最低还款\n\n42,000.00\t11月25日\n可用额度\t到期还款日", "3280.50", "164.03"),
            ("3,280.50\n本期应还\n164.03\n最低还款", "3280.50", "164.03"),
            ("招商银行信用卡\n本期应还\n3,280.50\n11月25日", "3280.50", nil),
            ("可用额度\n42,000.00\n招商银行信用卡\n本期应还\n3,280.50", "3280.50", nil),
            ("可用额度\n本期应还\n42,000.00\n3,280.50", nil, nil),
            ("取现额度\n本期应还\n\n42,000.00\t3,280.50", nil, nil),
            ("58,741.75\t3,280.50\n最低还款\n本期应还\n\n88,348.44\t33,314.75\n总欠款\n取现额度", nil, nil),
            ("账单详情\n3,280.50\n本期应还\n\n42,000.00\n可用额度", nil, nil),
            ("信用额度\n\n42,000.00\n本期应还\n\n3,280.50", nil, nil),
            ("3,280.50\t15,802.39\n52,066.22\t未出账单金额\n本期应还\t总欠款\n\n12,345.67\t88,000.00", nil, nil),
            ("42,000.00\n本期应还\n¥3,280.50 去还款", nil, nil),
            ("本期应还\n42,000.00\t3,280.50\t详情", nil, nil)
        ]
        for item in cases {
            let parsed = parse(item.text)
            XCTAssertEqual(parsed.statementAmount, item.amount.map(amount), item.text)
            XCTAssertEqual(parsed.minimumPayment, item.minimum.map(amount), item.text)
        }
    }

    func testValuesAboveLabelsStayInTheirGroupWhenACellIsNotAnAmount() {
        let cases: [(text: String, amount: String?, minimum: String?, due: Date?)] = [
            ("3,280.50\t164.03\t10/08-11/07\n本期应还\t最低还款\t账单周期\n\n42,000.00\t11月25日\t8,848\n可用额度\t还款日\t积分",
             "3280.50", "164.03", date(2026, 11, 25)),
            ("3,280.50\t14天后\n本期应还\t还款日\n\n42,000.00\t50,000.00\n可用额度\t信用额度", "3280.50", nil, nil),
            ("3,280.50\t12笔\n本期应还（元）\t本期交易\n\n42,000.00\t50,000.00\n可用额度（元）\t总额度（元）", "3280.50", nil, nil),
            ("3,280.50\t18.25%\n应还金额\t年化利率\n\n11,280.50\t11月25日\n全部待还\t还款日", "3280.50", nil, date(2026, 11, 25)),
            ("1.28万\t14天后\n本期应还\t还款日\n\n42,000.00\t11月28日\n可用额度\t额度到期", nil, nil, nil),
            ("已还清\n本期应还\n\n42,000.00\n可用额度", nil, nil, nil),
            ("可用额度\t剩余天数\n42,000.00\t14天后\n本期应还\t还款日\n3,280.50\t11月25日", "3280.50", nil, date(2026, 11, 25)),
            ("优惠券\t立减金\n\n3张\t100.00\n应还本金\t本期应还\n\n2,000.00\t3,280.50", "3280.50", nil, nil)
        ]
        for item in cases {
            let parsed = parse(item.text)
            XCTAssertEqual(parsed.statementAmount, item.amount.map(amount), item.text)
            XCTAssertEqual(parsed.minimumPayment, item.minimum.map(amount), item.text)
            XCTAssertEqual(parsed.dueDate, item.due, item.text)
        }
    }

    func testGenericAmountNamesCountOnlyWithoutAnotherWordInFront() {
        for name in [
            "每月应还", "剩余待还金额", "全部待还金额", "月应还", "首月应还", "次月应还", "上个月应还", "累计应还",
            "未出账应还", "分期应还", "剩余分期应还", "每月仅应还", "若仅还最低，剩余应还"
        ] {
            XCTAssertNil(parse("您11月账单3,280.50元，还款日11月25日，\(name)292.21元").statementAmount, name)
            XCTAssertEqual(parse("\(name)292.21元，本期账单金额3,280.50元").statementAmount, amount("3280.50"), name)
        }
        for text in [
            "应还3,280.50元", "11月账单应还总额3,280.50元", "人民币应还款额3,280.50元", "合计应还3,280.50元",
            "您尾号1234信用卡应还3,280.50元", "本期剩余应还3,280.50元", "第5/36期 应还金额3,280.50元",
            "于11月8日还款2,000.00元，剩余应还3,280.50元", "11月应还3,280.50元，还款日11月25日，12月应还500.00元",
            "待还金额11,280.50元，本期账单金额3,280.50元", "本期应还5,000积分可抵50元，应还金额3,280.50元"
        ] {
            XCTAssertEqual(parse(text).statementAmount, amount("3280.50"), text)
        }
    }

    func testPaymentInstructionsCheckDatesBeforeFillingAnExistingBill() {
        for text in ["下期请您于12月25日还款", "下一期请于12月25日前还款", "无须于11月25日还款",
                     "下期，请您于12月25日还款", "下期\n请您于12月25日还款"] {
            let parsed = parse("本期应还3280.50元。" + text)
            XCTAssertNil(parsed.dueDate)
            XCTAssertTrue(parsed.hasDateConflict)
        }
        for phrase in ["请您于", "请最迟于", "须于", "请务必于", "请您在"] {
            let text = "本期应还3280.50元，\(phrase)11月20日还款"
            let parsed = parse(text)
            XCTAssertEqual(parsed.dueDate, date(2026, 11, 20), phrase)
            var value = "3200", minimum = ""
            XCTAssertNotNil(parsed.fillAmountFields(for: date(2026, 11, 25), category: .creditCard,
                                                     amount: &value, minimum: &minimum, calendar: calendar))
            XCTAssertEqual(value, "3200")
            let conflict = parse(text + "，下一期还款日11月25日")
            XCTAssertTrue(conflict.hasDateConflict)
            XCTAssertNil(conflict.dueDate)
            let fields = CardPrefill.forNewPlan(from: conflict, currentTitle: "", currentAmount: "",
                                                usesStatementOffset: false, firstDueDate: nil,
                                                today: date(2026, 11, 11), calendar: calendar).fields
            XCTAssertNil(fields.amountText)
            XCTAssertNil(fields.dueDay)
        }
    }

    func testOtherPeriodAndConditionalDatesCannotReplaceCurrentBill() {
        let today = date(2026, 11, 15)
        for instruction in [
            "下期账单，请您于12月25日还款。",
            "\n【下期账单】\n请您于12月25日还款。",
            "下一期还款安排，须于12月25日还款",
            "下一期还款日12月25日",
            "下期账单\n还款日\t最低还款\n12月25日\t100.00",
            "若申请延期成功，请您于12月25日还款。",
            "若延期获批，还款日为12月25日",
            "若延期成功，本期应还金额不变，请您于12月25日还款。",
            "若延期成功，本期应还3280.50元，本期应还款日为12月25日。",
            "如果分期获批，本期应还3280.50元，本期应还款日12月25日。",
            "若分期办理成功，请您于12月25日还款",
            "若分期审核通过，请您于12月25日还款",
            "如果分期获批，本期应还3280.50元，请您于12月25日还款",
            "下期账单，本期应还金额不变，请您于12月25日还款",
            "如分期获批，请您于12月25日还款。",
            "请您于12月25日还款（下期账单）",
            "最后还款日12月25日【下一期】",
            "分期首笔应还款日12月25日",
            "分期首期，请最迟于12月25日还款",
            "分期成功后，首期还款日12月25日",
            "分期申请成功后，请于12月25日还款",
            "若办理账单分期，还款日12月25日",
            "如办理分期，请于12月25日前还款"
        ] {
            let parsed = parse("本期应还3280.50元。" + instruction, now: today)
            XCTAssertTrue(parsed.hasDateConflict, instruction)
            XCTAssertNil(parsed.dueDate, instruction)
            let prefill = CardPrefill.forNewPlan(
                from: parsed, currentTitle: "", currentAmount: "", usesStatementOffset: false,
                firstDueDate: nil, today: today, calendar: calendar
            )
            XCTAssertNotNil(prefill.note, instruction)
            XCTAssertNil(prefill.fields.dueDay, instruction)
            XCTAssertNil(prefill.fields.exactStartDate, instruction)
            XCTAssertNil(prefill.fields.amountText, instruction)
            var value = "3200", minimum = "95"
            XCTAssertNotNil(parsed.fillAmountFields(
                for: date(2026, 12, 25), category: .creditCard, amount: &value, minimum: &minimum, calendar: calendar
            ), instruction)
            XCTAssertEqual(value, "3200", instruction)
            XCTAssertEqual(minimum, "95", instruction)
        }
        for text in [
            "本期应还3280.50元，本期应还款日为11月25日。",
            "分期申请已受理。本期应还3280.50元，请您于11月25日还款。",
            "如您已还清则无需理会，本期应还3280.50元，最后还款日11月25日",
            "您已办理账单分期，本期应还3280.50元，本期最后还款日11月25日",
            "本期应还3280.50元。您未申请延期，本期最后还款日11月25日",
            "本期应还3280.50元，您尚未办理账单分期，本期最后还款日11月25日",
            "若已还清无需理会，应还3280.50元，最后还款日11月25日"
        ] {
            let current = parse(text, now: today)
            XCTAssertFalse(current.hasDateConflict, text)
            XCTAssertEqual(current.dueDate, date(2026, 11, 25), text)
            XCTAssertEqual(current.statementAmount, amount("3280.50"), text)
            let fields = CardPrefill.forNewPlan(
                from: current, currentTitle: "", currentAmount: "", usesStatementOffset: false,
                firstDueDate: nil, today: today, calendar: calendar
            ).fields
            XCTAssertEqual(fields.exactStartDate, date(2026, 11, 25), text)
            XCTAssertEqual(fields.amountText, "3280.5", text)
        }
    }

    func testCurrencyColumnRequiresOneUnambiguousRenminbiRow() {
        let header = "币种\t本期应还\t最低还款\n"
        let foreign = "美元\t100.00\t10.00"
        let local = "人民币\t3280.50\t328.05"
        XCTAssertEqual(parse("币种（Currency）\t本期应还\t最低还款\n" + foreign + "\n" + local).statementAmount, amount("3280.50"))
        for rows in [[foreign, local], [local, foreign]] {
            let parsed = parse(header + rows.joined(separator: "\n") + "\n最后还款日\t11月25日")
            XCTAssertEqual(parsed.statementAmount, amount("3280.50"))
            XCTAssertEqual(parsed.minimumPayment, amount("328.05"))
            XCTAssertEqual(parsed.dueDate, date(2026, 11, 25))
        }
        for rows in [[foreign], [local, local], ["未知\t200\t20"]] {
            let parsed = parse(header + rows.joined(separator: "\n"))
            XCTAssertNil(parsed.statementAmount)
            XCTAssertNil(parsed.minimumPayment)
        }
    }

    func testCompletedRepaymentAndCardExpiryAreNotTheDueDate() {
        for text in [
            "您尾号1234的信用卡于11月8日还款2,000.00元，剩余应还1,280.50元", "11月08日还款人民币2,000.00元已入账",
            "您于11月8日还款成功2,000.00元", "您的账单已于11月8日还清", "您的信用卡到期日为2028年6月30日，本期应还1,280.50元"
        ] {
            XCTAssertNil(parse(text).dueDate, text)
            XCTAssertFalse(parse(text).hasDateConflict, text)
        }
        for text in [
            "请于11月25日还款3,280.50元", "应于11月25日前还清", "11月25日之前还款", "请在11/25前完成还款",
            "账单将于11月25日到期", "于11月8日还款2,000.00元，还款日11月25日"
        ] {
            XCTAssertEqual(parse(text).dueDate, date(2026, 11, 25), text)
        }
    }

    func testRecognizedBlocksJoinIntoRowsByPosition() {
        func text(_ blocks: [(String, CGFloat, CGFloat, CGFloat)]) -> String {
            BillImageTextRecognizer.joinRows(blocks.map {
                BillImageTextRecognizer.Block(text: $0.0, minX: $0.1, midY: -($0.2 + $0.3) / 2, height: $0.3 - $0.2)
            })
        }
        let valuesAbove = text([
            ("164.03", 657, 119, 183), ("3,280.50", 80, 120, 194), ("本期应还", 80, 208, 246), ("最低还款", 659, 208, 246),
            ("11月25日", 648, 349, 427), ("42,000.00", 78, 360, 436), ("可用额度", 80, 444, 486), ("到期还款日", 659, 446, 486)
        ])
        XCTAssertEqual(valuesAbove, "3,280.50\t164.03\n本期应还\t最低还款\n\n42,000.00\t11月25日\n可用额度\t到期还款日")
        XCTAssertEqual(parse(valuesAbove).statementAmount, amount("3280.50"))
        XCTAssertEqual(parse(valuesAbove).minimumPayment, amount("164.03"))
        XCTAssertEqual(parse(valuesAbove).dueDate, date(2026, 11, 25))

        let labelsAbove = text([
            ("账单详情", 486, 197, 260), ("可用额度（元）", 81, 624, 673), ("本期应还（元）", 656, 623, 674),
            ("3,280.50", 652, 695, 779), ("42,000.00", 74, 698, 781), ("到期还款日11月25日", 78, 858, 910)
        ])
        XCTAssertEqual(labelsAbove, "账单详情\n\n可用额度（元）\t本期应还（元）\n42,000.00\t3,280.50\n\n到期还款日11月25日")
        XCTAssertEqual(parse(labelsAbove).statementAmount, amount("3280.50"))
        XCTAssertNil(parse(labelsAbove).minimumPayment)
        XCTAssertEqual(text([]), "")
    }

    func testRecognizingRenderedScreenshotsKeepsColumnsAndPhotoOrientation() async throws {
        let labels: [(String, CGFloat, CGFloat, CGFloat)] = [
            ("可用额度（元）", 80, 200, 36), ("本期应还（元）", 640, 200, 36), ("42,000.00", 80, 256, 60), ("3,280.50", 640, 256, 60),
            ("最低还款额", 80, 460, 36), ("到期还款日", 640, 460, 36), ("164.03", 80, 516, 60), ("11月25日", 640, 516, 60)
        ]
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        func render(_ size: CGSize, _ draw: (CGContext) -> Void) throws -> CGImage {
            try XCTUnwrap(UIGraphicsImageRenderer(size: size, format: format).image {
                UIColor.white.setFill()
                $0.fill(CGRect(origin: .zero, size: size))
                draw($0.cgContext)
            }.cgImage)
        }
        let upright = try render(CGSize(width: 1_100, height: 800)) { _ in
            for (text, x, y, size) in labels {
                text.draw(at: CGPoint(x: x, y: y), withAttributes: [.font: UIFont.systemFont(ofSize: size), .foregroundColor: UIColor.black])
            }
        }
        let sideways = try render(CGSize(width: 800, height: 1_100)) { context in
            context.translateBy(x: 0, y: 1_100)
            context.rotate(by: -.pi / 2)
            UIImage(cgImage: upright).draw(at: .zero)
        }
        for photo in [UIImage(cgImage: upright), UIImage(cgImage: sideways, scale: 1, orientation: .right)] {
            let data = try XCTUnwrap(photo.jpegData(compressionQuality: 0.9))
            let text = try await BillImageTextRecognizer.recognizeText(in: data)
            let parsed = parse(text)
            XCTAssertEqual(parsed.statementAmount, amount("3280.50"), text)
            XCTAssertEqual(parsed.minimumPayment, amount("164.03"), text)
            XCTAssertEqual(parsed.dueDate, date(2026, 11, 25), text)
        }
        for size in [CGSize(width: 1, height: 1), CGSize(width: 2, height: 2), CGSize(width: 1, height: 4_000)] {
            let data = try XCTUnwrap(UIImage(cgImage: try render(size) { _ in }).pngData())
            let text = try? await BillImageTextRecognizer.recognizeText(in: data)
            XCTAssertTrue(text?.isEmpty ?? true)
        }
        let unreadable = try? await BillImageTextRecognizer.recognizeText(in: Data([1, 2, 3]))
        XCTAssertNil(unreadable)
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

    func testStatementMonthWithoutDayDoesNotInventAStatementDate() {
        for text in ["2026年11月账单", "账单月份：2026-11", "11月份账单", "账单月份：11月"] {
            let parsed = parse(text + "，最低还款30元")
            XCTAssertEqual(parsed.statementMonth, date(2026, 11, 1), text)
            XCTAssertNil(parsed.statementDate, text)
            XCTAssertNil(parsed.dueDate, text)
        }
        XCTAssertEqual(parse("12月账单，还款日2027年1月5日").statementMonth, date(2026, 12, 1))
    }

    func testOldStatementDateOrMonthWithoutDueDatePreservesBothAmounts() {
        let today = date(2026, 12, 22)
        let selected = date(2026, 12, 25)
        for text in [
            "账单日2026年1月5日，本期应还300元，最低还款30元",
            "2026年1月账单，本期应还300元，最低还款30元",
            "1月账单，本期应还300元，最低还款30元",
            "账单月份：2027年1月，最低还款30元",
            "账单日2026年12月26日，本期应还300元"
        ] {
            let parsed = parse(text, now: today)
            var amount = "100", minimum = "10"
            XCTAssertNotNil(parsed.fillAmountFields(
                for: selected, category: .creditCard, amount: &amount, minimum: &minimum, calendar: calendar
            ), text)
            XCTAssertEqual([amount, minimum], ["100", "10"], text)
        }
    }

    func testUnrelatedTextIsEmpty() {
        XCTAssertTrue(parse("今天天气不错，记得买菜。").isEmpty)
        XCTAssertTrue(parse("").isEmpty)
    }
}
