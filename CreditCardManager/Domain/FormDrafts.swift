import Foundation

/// 输入与备份共用边界，避免保存了本 App 无法恢复的数据。
enum BillInputRules {
    static let maximumAmount = Decimal(string: "999999999999.99")!
    static let maximumNoteLength = 1_000

    static func decimal(from raw: String, locale: Locale = .current) -> Decimal? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        // 预填的金额文本总是用「.」作小数点；手机地区用「,」作小数点（如德国）时也要能原样保存。
        for candidate in [locale, Locale(identifier: "en_US_POSIX")] {
            let scanner = Scanner(string: value)
            scanner.locale = candidate
            if scanner.scanDecimal() != nil, scanner.isAtEnd {
                return Decimal(string: value, locale: candidate)
            }
        }
        return nil
    }

    static func isAllowedAmount(_ amount: Decimal) -> Bool {
        amount.isFinite && amount >= 0 && amount <= maximumAmount
    }

    /// 新录入金额以人民币分为最小单位；历史数据仍可按原精度读取、导出和结清。
    static func isAllowedNewAmount(_ amount: Decimal) -> Bool {
        guard isAllowedAmount(amount) else { return false }
        var value = amount
        var rounded = Decimal()
        NSDecimalRound(&rounded, &value, 2, .plain)
        return rounded == amount
    }

    /// 旧版数据可能已有超过两位的小数，展示时不能把未结清零头四舍五入成 0。
    static func displayFractionDigits(for amount: Decimal) -> Int {
        let text = NSDecimalNumber(decimal: amount).stringValue
        guard let point = text.firstIndex(of: ".") else { return 2 }
        return max(2, text.distance(from: text.index(after: point), to: text.endIndex))
    }

    static func validatedNote(_ raw: String) throws -> String? {
        let note = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard note.count <= maximumNoteLength else {
            throw SensitiveReferenceError.tooLong("备注", max: maximumNoteLength)
        }
        return note.isEmpty ? nil : note
    }
}

/// 计划总期数（分期/贷款）。空 = 不限期；仅对重复计划有效。
enum PlanOccurrenceLimit {
    static let allowedRange = 1...600

    /// 表单显示的期数不含从未生成的跳过期（`offset`）：先校验显示值，再加偏移，存储值仍须在 `allowedRange` 内。
    /// 不合法返回 nil；此时显示值可填的上限为 `allowedRange.upperBound - offset`。
    static func storedLimit(shown: Int, offset: Int) -> Int? {
        // 先比上限再相加：超长输入直接相加会整数溢出。
        guard shown >= allowedRange.lowerBound, offset >= 0, shown <= allowedRange.upperBound - offset else { return nil }
        return shown + offset
    }
}

/// 1.0.11 还款规则字段的取值边界（表单与备份共用）。
enum PlanRepaymentRules {
    static let dueDaysAfterStatementRange = 1...60
    static let graceDaysRange = 0...10
    static let ownerNameMaxLength = 10
}

enum ValidationError: Error, Equatable {
    case invalidAmount
    case negativeAmount
    case paidAmountExceedsAmount
    case emptyBillName
    case invalidRecurrenceInterval
    case invalidReminderTime
    case invalidOccurrenceLimit
    case invalidDate
}

struct BillDraft {
    var amountText: String
    var paidAmountText: String
    var dueDate: Date?
    var billingMonth: Date
    var note: String
    var legacyAmount: Decimal? = nil

    func validated(card: CreditCard?) throws -> (
        billingMonth: Date,
        amount: Decimal,
        paidAmount: Decimal,
        dueDate: Date,
        note: String?
    ) {
        guard let amount = try amountText.optionalDecimal() else {
            throw ValidationError.invalidAmount
        }
        let paidAmount = try paidAmountText.optionalDecimal() ?? 0
        guard amount >= 0, paidAmount >= 0 else { throw ValidationError.negativeAmount }
        guard BillInputRules.isAllowedNewAmount(amount) || amount == legacyAmount else {
            throw ValidationError.invalidAmount
        }
        guard paidAmount <= amount else { throw ValidationError.paidAmountExceedsAmount }

        let calendar = Calendar.current
        guard let billingMonth = calendar.date(
            from: calendar.dateComponents([.year, .month], from: billingMonth)
        ) else {
            throw ValidationError.invalidDate
        }
        let resolvedDueDate: Date
        if let dueDate {
            resolvedDueDate = dueDate
        } else if let card {
            guard let dueDate = BillRules.defaultDueDate(
                billingMonth: billingMonth,
                statementDay: card.statementDay,
                dueDay: card.dueDay,
                calendar: calendar
            ) else {
                throw ValidationError.invalidDate
            }
            resolvedDueDate = dueDate
        } else {
            resolvedDueDate = billingMonth
        }

        return (
            billingMonth,
            amount,
            paidAmount,
            resolvedDueDate,
            try BillInputRules.validatedNote(note)
        )
    }
}

struct BillPlanValues {
    let title: String
    let kind: BillKind
    let category: BillCategory
    let amountMode: AmountMode
    let fixedAmount: Decimal?
    let initialAmount: Decimal?
    let startDate: Date
    let recurrenceUnit: RecurrenceUnit
    let recurrenceInterval: Int
    let reminderOffsets: [Int]
    let reminderHour: Int
    let reminderMinute: Int
    let cardID: UUID?
    let note: String?
    let occurrenceLimit: Int?
}

struct BillPlanDraft {
    var title: String
    var kind: BillKind
    var category: BillCategory
    var amountMode: AmountMode
    var amountText: String
    var startDate: Date
    var recurrenceUnit: RecurrenceUnit
    var intervalText: String
    var reminderOffsets: Set<Int>
    var reminderHour: Int
    var reminderMinute: Int
    var cardID: UUID?
    var note: String
    var occurrenceLimitText: String = ""
    var legacyFixedAmount: Decimal? = nil

    func validated() throws -> BillPlanValues {
        let cleanTitle = try SensitiveReferenceFormatter.validateTitle(title)
        guard let interval = Int(intervalText.trimmed), (1...999).contains(interval) else {
            throw ValidationError.invalidRecurrenceInterval
        }
        let parsedAmount = try amountText.optionalDecimal()
        if amountMode == .fixed, parsedAmount == nil { throw ValidationError.invalidAmount }
        if let parsedAmount, parsedAmount < 0 { throw ValidationError.negativeAmount }
        if parsedAmount == 0, category != .reminder, !(amountMode == .fixed && legacyFixedAmount == 0) {
            throw ValidationError.invalidAmount
        }
        if let parsedAmount,
           !BillInputRules.isAllowedNewAmount(parsedAmount),
           parsedAmount != legacyFixedAmount {
            throw ValidationError.invalidAmount
        }
        guard (0...23).contains(reminderHour), (0...59).contains(reminderMinute) else {
            throw ValidationError.invalidReminderTime
        }
        let offsets = reminderOffsets.filter { (0...10).contains($0) }.sorted(by: >)
        let cleanNote = try SensitiveReferenceFormatter.validateNote(note)
        var occurrenceLimit: Int?
        if recurrenceUnit != .none, !occurrenceLimitText.trimmed.isEmpty {
            guard let limit = Int(occurrenceLimitText.trimmed),
                  PlanOccurrenceLimit.allowedRange.contains(limit) else {
                throw ValidationError.invalidOccurrenceLimit
            }
            occurrenceLimit = limit
        }
        return BillPlanValues(
            title: cleanTitle,
            kind: kind,
            category: kind == .creditCard ? .creditCard : category,
            amountMode: amountMode,
            fixedAmount: amountMode == .fixed ? parsedAmount : nil,
            initialAmount: amountMode == .perOccurrence && category != .reminder ? parsedAmount : nil,
            startDate: Calendar.current.startOfDay(for: startDate),
            recurrenceUnit: recurrenceUnit,
            recurrenceInterval: recurrenceUnit == .none ? 1 : interval,
            reminderOffsets: offsets,
            reminderHour: reminderHour,
            reminderMinute: reminderMinute,
            cardID: cardID,
            note: cleanNote,
            occurrenceLimit: occurrenceLimit
        )
    }
}

private extension String {
    var trimmed: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }

    func optionalDecimal() throws -> Decimal? {
        let value = trimmed
        guard !value.isEmpty else { return nil }
        guard let decimal = BillInputRules.decimal(from: value) else {
            throw ValidationError.invalidAmount
        }
        return decimal
    }
}
