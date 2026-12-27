import Foundation

/// 从账单短信 / 账单截图 OCR 文本里识别出的字段。任何字段没有把握都保持 nil，由用户自己填。
struct ParsedBillText: Sendable, Equatable {
    var bankName: String?
    var cardLastFour: String?
    /// 本期应还 / 本期账单金额 / 应还款额等；溢缴款、负数、外币一律不当作应还。
    var statementAmount: Decimal?
    var minimumPayment: Decimal?
    var dueDate: Date?
    var statementDate: Date?
    var statementMonth: Date?
    /// 账期有冲突或日期无效时，保留识别出的金额供核对，禁止按无日期短信自动填入。
    var hasDateConflict = false

    var isEmpty: Bool {
        bankName == nil && cardLastFour == nil && statementAmount == nil
            && minimumPayment == nil && dueDate == nil && statementDate == nil
    }
}

/// 纯本地、纯规则的账单文本解析器：只用 Foundation，不联网、不猜测。
///
/// 思路：先把 OCR 噪声归一化（全角转半角、数字串里的 O→0、汉字间空格），再按「标签 → 紧跟的值」逐行匹配；
/// 标签行后面没有值时，按「表头行 + 下一行数值」的列对齐方式取值（App 账单截图常见）。
/// 金额按标签优先级选取，日期若存在冲突则不自动预填。
enum BillTextParser {
    static func parse(_ text: String, now: Date, calendar: Calendar) -> ParsedBillText {
        let normalized = normalize(text)
        var collector = Collector()
        let lines = normalized.components(separatedBy: "\n")
        for (index, line) in lines.enumerated() {
            let range = NSRange(line.startIndex..., in: line)
            if let header = accountHeader.firstMatch(in: line, range: range) {
                collector.foreignAccount = header.range(at: 1).location != NSNotFound
                continue
            }
            collectLabelled(at: index, in: lines, into: &collector)
        }
        collectDueDateSuffixes(in: normalized, into: &collector)

        func amount(_ field: Field) -> Decimal? {
            guard case let .amount(value)? = collector.best(field) else { return nil }
            return value
        }
        let monthHints = statementMonthPatterns.flatMap {
            $0.matches(in: normalized, range: NSRange(normalized.startIndex..., in: normalized))
        }
        func inferredStatementYear(month: Int) -> Int? {
            if case let .date(year?, _, _)? = collector.best(.statementDate) { return year }
            if case let .date(year?, dueMonth, _)? = collector.best(.dueDate) {
                return year - (month > dueMonth ? 1 : 0)
            }
            return nil
        }
        let parsedMonths = monthHints.compactMap { match -> Date? in
            guard let m = Range(match.range(at: 2), in: normalized), let month = Int(normalized[m]) else { return nil }
            let year = Range(match.range(at: 1), in: normalized).flatMap { Int(normalized[$0]) }
            return resolveDate(year: year ?? inferredStatementYear(month: month), month: month, day: 1,
                               field: .statementDate, now: now, calendar: calendar)
        }
        let months = Set(parsedMonths)
        // 有账单年月时，缺年的还款日要接在这期之后，不能把旧金额推到明年。
        func date(_ field: Field, anchor: Date?) -> Date? {
            guard months.count <= 1, case let .date(year, month, day)? = collector.best(field) else { return nil }
            var resolvedYear = year
            if let anchor, year == nil {
                let rollover = month < calendar.component(.month, from: anchor)
                resolvedYear = calendar.component(.year, from: anchor) + (rollover ? 1 : 0)
            } else if field == .statementDate, year == nil {
                resolvedYear = inferredStatementYear(month: month)
            }
            guard let result = resolveDate(year: resolvedYear, month: month, day: day, field: field,
                                           now: now, calendar: calendar) else { return nil }
            guard let anchor else { return result }
            if field == .statementDate {
                return calendar.isDate(result, equalTo: anchor, toGranularity: .month) ? result : nil
            }
            // 只写账单月份时可能到月底才出账，12 月 31 日后 60 天能到次年 3 月。
            var latestStatement = anchor
            if collector.best(.statementDate) == nil, let month = calendar.dateInterval(of: .month, for: anchor) {
                latestStatement = calendar.date(byAdding: .day, value: -1, to: month.end) ?? anchor
            }
            guard let latestDue = calendar.date(
                byAdding: .day, value: PlanRepaymentRules.dueDaysAfterStatementRange.upperBound, to: latestStatement
            ), (anchor...latestDue).contains(result) else { return nil }
            return result
        }
        let statementDate = date(.statementDate, anchor: months.first)
        let dueDate = date(.dueDate, anchor: statementDate ?? months.first)
        let hasDateConflict = months.count > 1 || monthHints.count != parsedMonths.count
            || containsUnrelatedDate(in: normalized)
            || (statementDate == nil && collector.dateFields.contains(.statementDate))
            || (dueDate == nil && collector.dateFields.contains(.dueDate))
        return ParsedBillText(
            bankName: bankName(in: normalized),
            cardLastFour: cardLastFour(in: normalized),
            statementAmount: amount(.statementAmount),
            minimumPayment: amount(.minimumPayment),
            dueDate: hasDateConflict ? nil : dueDate,
            statementDate: hasDateConflict ? nil : statementDate,
            statementMonth: hasDateConflict ? nil : months.first,
            hasDateConflict: hasDateConflict
        )
    }

    // MARK: - 标签表（改识别范围只需改这里）

    private enum Field {
        case statementAmount, minimumPayment, dueDate, statementDate
        /// 只用于占位：额度、溢缴款等标签参与表头列对齐，但值被丢弃。
        case ignored

        var isDate: Bool { self == .dueDate || self == .statementDate }
    }

    /// 标签按字段分组，数组内越靠前优先级越高。匹配时同一位置长标签优先（「最低应还」不会被当成「应还」）。
    private static let labelTable: [(Field, [String])] = [
        (.statementAmount, [
            "本期应还款额", "本期应还金额", "本期应还款", "本期应还总额", "本期应还", "本月应还", "本期待还金额",
            "本期待还", "本月待还", "应还款额", "应还款总额", "应还金额", "应还总额", "本期账单金额", "账单金额", "待还金额",
            "本期账单", "应还",
        ]),
        (.minimumPayment, ["最低还款额", "最低还款金额", "最低应还款额", "最低应还款", "最低应还", "最低还款"]),
        (.dueDate, [
            "到期还款日期", "到期还款日", "最后还款日期", "最后还款日", "最迟还款日", "还款截止日", "还款到期日",
            "还款日期", "还款日", "到期日", "本期应还款日", "当期应还款日", "本月应还款日", "应还款日",
        ]),
        (.statementDate, ["本期账单日", "账单日期", "账单日", "出账日期", "出账日"]),
        (.ignored, [
            "信用额度", "可用额度", "临时额度", "预借现金额度", "额度", "溢缴款", "积分", "上期账单金额", "上期应还",
            "上期还款金额", "本期已还", "已还金额", "已还款", "分期",
        ]),
    ]

    /// 标签前紧挨这些词时说明不是本期应还（如「上期账单金额」「最低应还」已由长标签兜住，这里再保险一次）。
    private static let negativePrefixes = ["最低", "上期", "已", "每期", "首期", "上月", "上个月", "下期", "下月", "下个月", "次月", "逾期", "未出"]
    private static let genericLabels: Set<String> = ["应还款额", "应还款总额", "应还金额", "应还总额", "待还金额", "应还"]
    private static let genericPrefix = regex(
        #"(?:^|[^\p{L}\p{N}]|账单|共|合计|(?:人民币|RMB|CNY)(?:账户|部分)?|卡|[本当][期月次](?:剩余)?|第\d+/\d+期|(?<!最低|仅)还款[¥\d,. 元]+,剩余|(?<!\d)(\d{1,2}月))$"#
    )

    /// 同时检查分栏标题、金额标签前的币种、金额本身的前后缀。
    private static let foreignCurrency = #"(?:美元|USD|US\$|港币|港元|HKD|欧元|EUR|日元|JPY|英镑|GBP|\$|€|£)"#
    private static let accountHeader = regex(#"^[ (【]*(?:("# + foreignCurrency + #")|人民币|CNY|RMB)(?:账户|账单|部分)?[ :)】]*$"#)
    private static let foreignPrefix = regex(foreignCurrency + #"(?:账户|账单|部分)?[ :()【】]*$"#)
    private static let rejectedSuffix = regex(#"^[ (【]*(?:"# + foreignCurrency + "|CR)")

    /// 银行/平台：规范名 + 别名。取正文中最早出现的那个（短信签名【xx银行】通常在最前）。
    /// 中信/广发/光大/民生/兴业/华夏/平安这类可能出现在普通词里的字不单独作别名，必须带「银行/信用卡」，避免「发扬光大」之类误识别。
    private static let bankTable: [(String, [String])] = [
        ("招商银行", ["招商银行", "招行"]),
        ("工商银行", ["工商银行", "工行"]),
        ("建设银行", ["建设银行", "建行"]),
        ("农业银行", ["农业银行", "农行"]),
        ("中国银行", ["中国银行", "中行"]),
        ("交通银行", ["交通银行", "交行"]),
        ("中信银行", ["中信银行", "中信信用卡", "中信卡"]),
        ("光大银行", ["光大银行", "光大信用卡"]),
        ("民生银行", ["民生银行", "民生信用卡"]),
        ("浦发银行", ["浦发银行", "浦东发展银行", "浦发"]),
        ("广发银行", ["广发银行", "广发信用卡", "广发卡"]),
        ("平安银行", ["平安银行", "平安信用卡"]),
        ("兴业银行", ["兴业银行", "兴业信用卡"]),
        ("华夏银行", ["华夏银行", "华夏信用卡"]),
        ("邮储银行", ["邮储银行", "邮政储蓄银行", "邮储"]),
        ("花呗", ["花呗"]),
        ("京东白条", ["京东白条", "白条"]),
    ]

    /// 标签与值之间允许出现的字符：空白、冒号、括号、「为/是」、币种与单位。
    private static let gapPattern = #"(?:[ \t:()\[\]【】=为是¥]|元|人民币|RMB|CNY|金额)*"#
    /// 金额主体：千分位（允许逗号两侧有空格）、空格分组（必须带小数）、纯数字；小数点两侧允许空格；「3200,50」视为 OCR 把小数点认成逗号。
    private static let numberPattern = #"(\d{1,3}(?: ?, ?\d{3})+|\d{1,3}(?: \d{3})+(?= ?\. ?\d)|\d+)(?: ?\. ?(\d{1,2})|,(\d{2}))?"#
    private static let amountPattern = #"([-−])? ?(?:¥|RMB|CNY|人民币)? ?([-−])? ?"# + numberPattern
    /// 日期：带年（年月日 / 2026-11-25 / 2026/11/25 / 2026.11.25）、月日（11月25日）、无年短格式（11-25、11/25）。
    private static let fullDatePattern = #"(\d{4}) ?[年/.\-] ?(\d{1,2}) ?[月/.\-] ?(\d{1,2}) ?[日号]?"#
    private static let monthDayPattern = #"(\d{1,2}) ?月 ?(\d{1,2}) ?[日号]?"#
    private static let shortDatePattern = #"(\d{1,2}) ?[/\-] ?(\d{1,2})(?![\d/\-.])"#

    private static let leadingAmount = regex("^" + gapPattern + amountPattern)
    private static let leadingDate = regex("^" + gapPattern + "(?:" + fullDatePattern + "|" + monthDayPattern + "|" + shortDatePattern + ")")
    private static let anyAmount = regex("(?<![\\d.,])" + amountPattern)
    private static let anyDate = regex("(?<!\\d)(?:" + fullDatePattern + "|" + monthDayPattern + "|" + shortDatePattern + ")")
    private static let yearMonth = #"(?<!\d)(?:(20\d{2}|2100) ?[年/.\-] ?|(?=\d{1,2} ?月))(\d{1,2})(?!\d) ?月?份?"#
    private static let statementMonthPatterns = [
        regex(yearMonth + " ?(?:信用卡)?账单"), regex("账单月份? *[:为]? *" + yearMonth)
    ]
    private static let dueSuffix = regex("(?<!\\d)(?:" + fullDatePattern + "|" + monthDayPattern + "|" + shortDatePattern
        + ") ?(?:之前|前)? ?(?:完成)?(?:到期(?!还款日)|还款|还清)(?!日)")
    private static let paymentInstruction = regex(#"(?:请(?:您)?(?:务必|最迟|及时)?|须|应当?|务必|最迟)[于在][ \t:]*$"#)
    private static let otherPeriod = #"下一?期|下(?:一个|个)?账期|下个?月|次月|首期|第(?:一|1)期|延期|延后|展期"#
        + #"|(?:申请|办理|选择)(?:账单)?分期|分期(?=后|首笔|还款日|(?:申请)?(?:已)?(?:成功|通过|获批))"#
    private static let dateContext = regex(
        #"(?<boundary>[。;!?])|(?<condition>(?:若|如果|如)(?=[^,。;!?]*(?:分期|延期|延后|展期)))|"#
        + #"(?<negative>(?:未|没有)(?:申请|办理|选择)(?:账单)?(?:分期|延期|延后|展期))|"#
        + #"(?<current>(?:本期|当期|本月)(?!应还款日)(?:应还(?:款额|金额|总额|款)?|待还(?:金额)?|账单金额))|"#
        + "(?<other>" + otherPeriod + #"|(?:无需|无须|不需|不须|不用|不必)(?!理会|回复|关注)|已取消)|"#
        + labelTable.filter { $0.0.isDate }.flatMap(\.1).joined(separator: "|") + "|" + dueSuffix.pattern
    )
    private static let otherPeriodAnnotation = regex(
        "(?:" + dueSuffix.pattern + "|" + anyDate.pattern + #")\s*[\[(【]\s*(?:"# + otherPeriod + ")"
    )
    private static let marketingPrefix = regex(#"(?:活动|优惠|积分|券|红包|权益|奖励)[^,。;!?\n]*$|(?:卡片?|额度|免息期)(?:将?于)? ?$"#)
    private static let cardLabelled = regex(#"(?:卡号后四位|卡号末四位|末四位|末4位|后四位|后4位|尾号|尾数)(?:为|是|:| )*(\d{4})(?!\d)"#)
    private static let cardMasked = regex(#"[*xX•·]{2,} ?(\d{4})(?!\d)"#)
    private static let hanSpace = regex(#"(?<=\p{Han}) +(?=\p{Han})"#)
    private static let splitDecimal = regex(#"(?<=\d)\s+(?=\.\d{2}(?!\d))"#)
    private static let shiftedRow = regex(#"\d[元日号]?\t[^\d\t]+(?:\t|$)"#)

    // MARK: - 归一化

    /// 全角转半角、统一符号、修正数字串里的 O/o、去掉汉字之间的 OCR 空格。保留换行。
    static func normalize(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0xFF01...0xFF5E: scalars.append(Unicode.Scalar(scalar.value - 0xFEE0)!)
            case 0x3000, 0x00A0: scalars.append(" ")
            case 0xFFE5: scalars.append("¥")
            case 0x2212: scalars.append("-")
            case 0x3001, 0xFF64: scalars.append(",") // 、
            case 0x000D: break
            default: scalars.append(scalar)
            }
        }
        return [hanSpace, splitDecimal].reduce(fixLetterOInDigits(String(scalars))) { text, pattern in
            pattern.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
        }
    }

    /// 只把「紧跟在数字（或数字后的 . ,）之后」的 O/o 改成 0，且其后不是英文字母，避免误改 RMB/OK 等单词。
    private static func fixLetterOInDigits(_ text: String) -> String {
        var chars = Array(text)
        var i = 0
        while i < chars.count {
            guard chars[i] == "O" || chars[i] == "o" else { i += 1; continue }
            var end = i
            while end < chars.count, chars[end] == "O" || chars[end] == "o" { end += 1 }
            let left: Character? = i > 0 ? chars[i - 1] : nil
            let leftOK: Bool = {
                guard let left else { return false }
                if left.isASCIIDigit { return true }
                return (left == "." || left == ",") && i > 1 && chars[i - 2].isASCIIDigit
            }()
            let rightOK = end == chars.count || !(chars[end].isASCII && chars[end].isLetter)
            if leftOK && rightOK {
                for k in i..<end { chars[k] = "0" }
            }
            i = end
        }
        return String(chars)
    }

    // MARK: - 标签匹配

    private struct LabelHit {
        let field: Field
        let priority: Int
        let range: Range<String.Index>
    }

    private enum Value: Equatable {
        case amount(Decimal)
        case date(year: Int?, month: Int, day: Int)
    }

    /// 解析某个位置的值：.value 成功；.rejected 识别到了但不可用（负数、外币）；nil 没有值。
    private enum TokenResult {
        case value(Value)
        case rejected
    }

    private struct Collector {
        var candidates: [(field: Field, priority: Int, value: Value)] = []
        var foreignAccount = false
        var dateFields = Set<Field>()

        mutating func add(_ field: Field, _ priority: Int, _ value: Value) {
            guard field != .ignored, field.isDate || !foreignAccount else { return }
            candidates.append((field, priority, value))
        }

        /// 日期必须相互印证；金额仍优先使用最明确的标签。
        func best(_ field: Field) -> Value? {
            let matches = candidates.filter { $0.field == field }
            if field.isDate {
                guard case let .date(firstYear, month, day)? = matches.first?.value else { return nil }
                var year = firstYear
                for match in matches.dropFirst() {
                    guard case let .date(otherYear, otherMonth, otherDay) = match.value,
                          month == otherMonth, day == otherDay,
                          year == nil || otherYear == nil || year == otherYear else { return nil }
                    year = year ?? otherYear
                }
                return .date(year: year, month: month, day: day)
            }
            guard let top = matches.map(\.priority).min() else { return nil }
            let values = matches.filter { $0.priority == top }.map(\.value)
            return values.allSatisfy { $0 == values[0] } ? values[0] : nil
        }
    }

    /// 找出一行里所有不重叠的标签：同起点长标签优先，被否定前缀修饰的金额标签丢弃。
    private static func labelHits(in line: String) -> [LabelHit] {
        var all: [LabelHit] = []
        for (field, labels) in labelTable {
            for (priority, label) in labels.enumerated() {
                var searchStart = line.startIndex
                while let range = line.range(of: label, range: searchStart..<line.endIndex) {
                    all.append(LabelHit(field: field, priority: priority, range: range))
                    searchStart = range.upperBound
                }
            }
        }
        all.sort { line.distance(from: $0.range.lowerBound, to: $0.range.upperBound) > line.distance(from: $1.range.lowerBound, to: $1.range.upperBound) }
        var kept: [LabelHit] = []
        for hit in all where !kept.contains(where: { $0.range.overlaps(hit.range) }) {
            kept.append(hit)
        }
        return kept
            .filter { hit in
                let prefix = line[..<hit.range.lowerBound]
                if hit.field == .dueDate, line[hit.range] == "到期日",
                   marketingPrefix.firstMatch(in: line, range: NSRange(prefix.startIndex..<prefix.endIndex, in: line)) != nil {
                    return false
                }
                return true
            }
            .map { hit in
                let prefix = line[..<hit.range.lowerBound]
                guard !hit.field.isDate else { return hit }
                guard let word = negativePrefixes.flatMap({ [$0, $0 + "账单"] }).first(where: { prefix.hasSuffix($0) }) else {
                    return isOtherPeriod(hit, in: line) ? LabelHit(field: .ignored, priority: hit.priority, range: hit.range) : hit
                }
                let start = line.index(hit.range.lowerBound, offsetBy: -word.count)
                return LabelHit(field: .ignored, priority: hit.priority, range: start..<hit.range.upperBound)
            }
            .sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    private static func isOtherPeriod(_ hit: LabelHit, in line: String) -> Bool {
        guard genericLabels.contains(String(line[hit.range])) else { return false }
        let prefix = NSRange(line.startIndex..<hit.range.lowerBound, in: line)
        guard let match = genericPrefix.firstMatch(in: line, range: prefix) else { return true }
        guard let month = Range(match.range(at: 1), in: line) else { return false }
        return line.range(of: #"(?<!\d)"# + line[month] + #" ?\d"#, options: .regularExpression) == nil
    }

    private static func isBlank(_ line: String) -> Bool { line.allSatisfy(\.isWhitespace) }

    private static func valueRow(for index: Int, hits: [LabelHit], in lines: [String]) -> String? {
        func isText(_ row: Int) -> Bool {
            lines.indices.contains(row) && !isBlank(lines[row]) && !lines[row].contains(where: \.isASCIIDigit)
        }
        func valueCount(_ row: Int) -> Int {
            valueTokens(in: lines[row]).filter { token in
                if case .value(.date) = token { return hits.contains { $0.field.isDate } }
                return hits.contains { !$0.field.isDate }
            }.count
        }
        func isPlain(_ text: String) -> Bool { text.allSatisfy { $0.isASCIIDigit || "¥元年月日号.,-/ \t".contains($0) } }
        func isValue(_ row: Int) -> Bool { lines.indices.contains(row) && valueCount(row) > 0 && isPlain(lines[row]) }
        func hasLabel(_ row: Int) -> Bool { lines.indices.contains(row) && !labelHits(in: lines[row]).isEmpty }
        func cells(_ row: Int) -> [String] { lines[row].components(separatedBy: "\t") }
        func isOwned(_ row: Int, by labels: Int) -> Bool {
            isText(labels) && (hasLabel(labels) || cells(labels).count == cells(row).count)
        }
        func alignsAbove() -> Bool {
            guard index > 0, cells(index).count > 1, cells(index).count == cells(index - 1).count,
                  cells(index - 1).allSatisfy({ $0.contains(where: \.isASCIIDigit) }),
                  !hasLabel(index - 1), !isOwned(index - 1, by: index - 2) else { return false }
            return zip(cells(index), cells(index - 1)).contains { cell, text in
                isPlain(text) && labelHits(in: cell).contains {
                    if case .value? = leadingToken(text, isDate: $0.field.isDate) { return true }
                    return false
                }
            }
        }

        var top = index, start = index, end = index
        while isText(top - 1) { top -= 1 }
        while isText(start) ? isValue(start - 1) : isText(start - 1) { start -= 1 }
        while isText(end) ? isValue(end + 1) : isText(end + 1) { end += 1 }
        let endsWithValue = lines.indices.contains { isValue($0) && ($0 + 1 == lines.count || isBlank(lines[$0 + 1])) }
        let row: Int
        if isValue(start) {
            guard isText(end), !hasLabel(start - 1), !(isText(index + 1) && isValue(index - 2)),
                  end + 1 == lines.count || hits.allSatisfy({ leadingToken(lines[end + 1], isDate: $0.field.isDate) == nil }),
                  !endsWithValue
            else { return nil }
            row = index - 1
        } else if isValue(top - 1) {
            guard top < index ? isText(top - 2) : isValue(end) || hasLabel(start) else { return nil }
            row = index + 1
        } else {
            let above = alignsAbove()
            if above, !endsWithValue, index + 1 == lines.count || !lines[index + 1].contains(where: \.isASCIIDigit) {
                row = index - 1
            } else {
                guard top == 0 || shiftedRow.firstMatch(
                    in: lines[top - 1], range: NSRange(lines[top - 1].startIndex..., in: lines[top - 1])
                ) == nil else { return nil }
                row = lines[(index + 1)...].firstIndex { !isBlank($0) } ?? lines.count
                if above || row > index + 1, lines.indices.contains(row), isOwned(row, by: row + 1) { return nil }
            }
        }
        let columns = max(hits.count, cells(index).count)
        guard lines.indices.contains(row), !isBlank(lines[row]), !hasLabel(row),
              top == index || !(isValue(row) && isValue(row + 1)),
              valueCount(row) <= columns || !isValue(row) && !lines[row].contains("\t") else { return nil }
        let headers = cells(index)
        if let currency = headers.firstIndex(where: {
            let name = $0.trimmingCharacters(in: .whitespaces).uppercased()
            return ["币种", "币别", "货币", "CURRENCY"].contains { name.hasPrefix($0) }
        }) {
            var renminbi: String?
            for i in row..<lines.count {
                let values = cells(i)
                guard values.count == headers.count, !hasLabel(i) else { break }
                let unit = values[currency].trimmingCharacters(in: .whitespaces).uppercased()
                guard ["人民币", "CNY", "RMB", "¥"].contains(unit) else { continue }
                guard renminbi == nil else { return nil }
                renminbi = lines[i]
            }
            return renminbi
        }
        if headers.count > 1, cells(row).contains(where: {
            foreignPrefix.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil
        }) { return nil }
        return lines[row]
    }

    private static func collectLabelled(at index: Int, in lines: [String], into collector: inout Collector) {
        let line = lines[index]
        let hits = labelHits(in: line)
        guard !hits.isEmpty else { return }
        var unresolved = 0
        for hit in hits {
            if hit.field.isDate { collector.dateFields.insert(hit.field) }
            if !hit.field.isDate, foreignPrefix.firstMatch(
                in: line, range: NSRange(line.startIndex..<hit.range.lowerBound, in: line)
            ) != nil { continue }
            switch leadingToken(String(line[hit.range.upperBound...]), isDate: hit.field.isDate) {
            case let .value(value)?: collector.add(hit.field, hit.priority, value)
            case .rejected?: break
            case nil: unresolved += 1
            }
        }
        // 表头行：整行只有标签（及冒号、括号、「(元)」等），值在下一行。
        guard unresolved == hits.count, let values = valueRow(for: index, hits: hits, in: lines) else { return }
        let cells = line.components(separatedBy: "\t"), valueCells = values.components(separatedBy: "\t")
        if cells.count > 1, cells.count == valueCells.count {
            for (cell, text) in zip(cells, valueCells) {
                let hits = labelHits(in: cell)
                guard hits.count == 1, isHeaderOnly(cell, hits: hits),
                      case let .value(value)? = leadingToken(text, isDate: hits[0].field.isDate) else { continue }
                collector.add(hits[0].field, hits[0].priority, value)
            }
            return
        }
        guard isHeaderOnly(line, hits: hits) else { return }
        if hits.count == 1 {
            if case let .value(value)? = leadingToken(values, isDate: hits[0].field.isDate) {
                collector.add(hits[0].field, hits[0].priority, value)
            }
            return
        }
        let tokens = valueTokens(in: values)
        guard tokens.count == hits.count else { return } // 列数对不上就不猜
        for (hit, token) in zip(hits, tokens) {
            guard case let .value(value) = token else { continue }
            if case .date = value, hit.field.isDate { collector.add(hit.field, hit.priority, value) }
            if case .amount = value, !hit.field.isDate { collector.add(hit.field, hit.priority, value) }
        }
    }

    private static func isHeaderOnly(_ line: String, hits: [LabelHit]) -> Bool {
        var rest = line
        for hit in hits.reversed() { rest.removeSubrange(hit.range) }
        rest = rest.replacingOccurrences(of: "(元)", with: "")
        return rest.allSatisfy { " \t:()[]【】".contains($0) }
    }

    private static func containsUnrelatedDate(in text: String) -> Bool {
        let range = NSRange(text.startIndex..., in: text)
        enum Scope { case current, other, conditional }
        var scope = Scope.current
        for match in dateContext.matches(in: text, range: range) {
            if match.range(withName: "boundary").location != NSNotFound {
                scope = .current
            } else if match.range(withName: "condition").location != NSNotFound {
                scope = .conditional
            } else if match.range(withName: "negative").location != NSNotFound {
                continue
            } else if let current = Range(match.range(withName: "current"), in: text) {
                if scope == .other, case .value(.amount)? = leadingToken(String(text[current.upperBound...]), isDate: false) {
                    scope = .current
                }
            } else if match.range(withName: "other").location != NSNotFound {
                if scope != .conditional { scope = .other }
            } else if scope != .current {
                return true
            }
        }
        return otherPeriodAnnotation.firstMatch(in: text, range: range) != nil
    }

    /// 「11月25日前还款」「2026年11月25日到期」这类日期在前、动词在后的到期日，优先级低于显式标签。
    private static func collectDueDateSuffixes(in text: String, into collector: inout Collector) {
        for match in dueSuffix.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text) else { continue }
            let prefix = text[..<range.lowerBound]
            if text[range].hasSuffix("到期") {
                guard marketingPrefix.firstMatch(in: text, range: NSRange(prefix.startIndex..<prefix.endIndex, in: text)) == nil else { continue }
            } else if !text[range].contains("前"),
                      paymentInstruction.firstMatch(in: text, range: NSRange(prefix.startIndex..<prefix.endIndex, in: text)) == nil {
                continue
            }
            collector.dateFields.insert(.dueDate)
            if let value = dateValue(from: match, in: text, groupOffset: 1) {
                collector.add(.dueDate, 100, value)
            }
        }
    }

    // MARK: - 值解析

    private static func leadingToken(_ tail: String, isDate: Bool) -> TokenResult? {
        let range = NSRange(tail.startIndex..., in: tail)
        if isDate {
            guard let match = leadingDate.firstMatch(in: tail, range: range) else { return nil }
            return dateValue(from: match, in: tail, groupOffset: 1).map { .value($0) }
        }
        // 先排除「标签后其实是日期」：如「应还款日 11-25」。
        if let dateMatch = leadingDate.firstMatch(in: tail, range: range),
           let amountMatch = leadingAmount.firstMatch(in: tail, range: range),
           dateMatch.range.upperBound > amountMatch.range.upperBound {
            return nil
        }
        guard let match = leadingAmount.firstMatch(in: tail, range: range) else { return nil }
        return amountToken(from: match, in: tail, groupOffset: 1)
    }

    /// 下一行的所有值（表头列对齐用），日期优先占位，剩下的再按金额识别。
    private static func valueTokens(in line: String) -> [TokenResult] {
        let range = NSRange(line.startIndex..., in: line)
        var found: [(NSRange, TokenResult)] = []
        for match in anyDate.matches(in: line, range: range) {
            if let value = dateValue(from: match, in: line, groupOffset: 1) {
                found.append((match.range, .value(value)))
            }
        }
        for match in anyAmount.matches(in: line, range: range)
        where !found.contains(where: { NSIntersectionRange($0.0, match.range).length > 0 }) {
            guard let token = amountToken(from: match, in: line, groupOffset: 1) else { return [] } // 有无法确认的数字就整体放弃
            found.append((match.range, token))
        }
        return found.sorted { $0.0.location < $1.0.location }.map(\.1)
    }

    /// amountPattern 的分组：负号、负号、整数、小数、逗号小数。
    private static func amountToken(from match: NSTextCheckingResult, in text: String, groupOffset g: Int) -> TokenResult? {
        func group(_ i: Int) -> String? {
            Range(match.range(at: g + i), in: text).map { String(text[$0]) }
        }
        guard let integer = group(2), let end = Range(match.range, in: text)?.upperBound else { return nil }
        let fraction = group(3) ?? group(4)
        let rest = text[end...]
        if fraction == nil {
            // 无小数时后面还紧跟数字（如「3 200」），无法确定数字边界，不猜。
            if rest.range(of: #"^ ?[.,]? ?\d"#, options: .regularExpression) != nil { return nil }
        } else if rest.range(of: #"^(?:\d| *[.,]+ *\d)"#, options: .regularExpression) != nil {
            return nil
        }
        let trimmed = rest.drop(while: { $0 == " " })
        if let first = trimmed.first,
           "年月日号/万千百亿".contains(first) || fraction == nil && "笔期天个次张家积%:".contains(first) { return nil }
        if trimmed.range(of: #"^-\d"#, options: .regularExpression) != nil { return nil }
        if group(0) != nil || group(1) != nil { return .rejected } // 负数 = 溢缴/贷方余额
        if rejectedSuffix.firstMatch(in: text, range: NSRange(end..., in: text)) != nil
            || foreignPrefix.firstMatch(in: text, range: NSRange(location: 0, length: match.range.location)) != nil {
            return .rejected
        }

        let digits = integer.filter(\.isASCIIDigit)
        let literal = fraction.map { "\(digits).\($0)" } ?? digits
        guard let value = Decimal(string: literal, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        return .value(.amount(value))
    }

    /// 日期三种格式共 7 个分组：(年,月,日) | (月,日) | (月,日)。
    private static func dateValue(from match: NSTextCheckingResult, in text: String, groupOffset g: Int) -> Value? {
        func int(_ i: Int) -> Int? {
            Range(match.range(at: g + i), in: text).flatMap { Int(text[$0]) }
        }
        let parts: (Int?, Int, Int)?
        if let year = int(0), let month = int(1), let day = int(2) {
            if let end = Range(match.range, in: text)?.upperBound, text[end...].first?.isASCIIDigit == true { return nil }
            parts = (year, month, day)
        } else if let month = int(3), let day = int(4) {
            parts = (nil, month, day)
        } else if let month = int(5), let day = int(6) {
            parts = (nil, month, day)
        } else {
            parts = nil
        }
        guard let (year, month, day) = parts else { return nil }
        return .date(year: year, month: month, day: day)
    }

    /// 无年份时：到期日取离今天最近的一次（早已过去的旧短信按已过期处理，不推到明年）；
    /// 账单日取「今天往后 7 天」当天或之前最近的一次（账单日通常已经过去）。日期不存在（如 2月30日）返回 nil。
    private static func resolveDate(year: Int?, month: Int, day: Int, field: Field, now: Date, calendar: Calendar) -> Date? {
        guard (1...12).contains(month), (1...31).contains(day) else { return nil }
        if let year, !(2000...2100).contains(year) { return nil }
        func make(_ y: Int) -> Date? {
            guard let date = calendar.date(from: DateComponents(year: y, month: month, day: day)) else { return nil }
            let c = calendar.dateComponents([.year, .month, .day], from: date)
            return c.year == y && c.month == month && c.day == day ? date : nil
        }
        if let year { return make(year) }
        let today = calendar.startOfDay(for: now)
        let currentYear = calendar.component(.year, from: today)
        let years = (currentYear - 1)...(currentYear + 1)
        if field == .dueDate {
            // 取离今天最近的那一年：旧短信里早已过去的还款日应识别成今年（已过期，不预填金额），
            // 不能推到明年当成下一期。跨年（12 月底看 1 月初的还款日）仍会取到明年。
            guard let closest = years.compactMap(make).min(by: {
                abs($0.timeIntervalSince(today)) < abs($1.timeIntervalSince(today))
            }), let distance = calendar.dateComponents([.day], from: today, to: closest).day,
               abs(distance) <= 183 else { return nil } // 缺年的 2 月 29 日不能跳到遥远的闰年。
            return closest
        }
        guard let anchor = calendar.date(byAdding: .day, value: 7, to: today) else { return nil }
        return years.reversed().lazy.compactMap(make).first { $0 <= anchor }
    }

    // MARK: - 银行与卡号

    private static func bankName(in text: String) -> String? {
        var best: (String.Index, String)?
        for (name, aliases) in bankTable {
            for alias in aliases {
                if let range = text.range(of: alias), best == nil || range.lowerBound < best!.0 {
                    best = (range.lowerBound, name)
                }
            }
        }
        return best?.1
    }

    /// 卡号后四位；出现两个不同的后四位时不猜。
    private static func cardLastFour(in text: String) -> String? {
        let range = NSRange(text.startIndex..., in: text)
        let found = (cardLabelled.matches(in: text, range: range) + cardMasked.matches(in: text, range: range))
            .compactMap { Range($0.range(at: 1), in: text).map { String(text[$0]) } }
        guard let first = found.first, found.allSatisfy({ $0 == first }) else { return nil }
        return first
    }

    private static func regex(_ pattern: String) -> NSRegularExpression {
        // ponytail: 模式都是本文件里的常量，写错应在单测里立刻崩出来。
        try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }
}

private extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}
