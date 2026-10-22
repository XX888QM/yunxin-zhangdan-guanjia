import Foundation

/// 输入与备份共用边界，避免保存了本 App 无法恢复的数据。
enum BillInputRules {
    static let maximumAmount = Decimal(string: "999999999999.99")!
    static let maximumNoteLength = 1_000

    static func decimal(from raw: String, locale: Locale = .current) -> Decimal? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let scanner = Scanner(string: value)
        scanner.locale = locale
        guard !value.isEmpty, scanner.scanDecimal() != nil, scanner.isAtEnd else { return nil }
        return Decimal(string: value, locale: locale)
    }

    static func isAllowedAmount(_ amount: Decimal) -> Bool {
        amount.isFinite && amount >= 0 && amount <= maximumAmount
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
}

enum ValidationError: Error, Equatable {
    case invalidAmount
    case negativeAmount
    case paidAmountExceedsAmount
    case emptyBillName
    case invalidRecurrenceInterval
    case invalidReminderTime
    case invalidOccurrenceLimit
}

struct BillDraft {
    var amountText: String
    var paidAmountText: String
    var dueDate: Date?
    var billingMonth: Date
    var note: String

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
        guard BillInputRules.isAllowedAmount(amount) else { throw ValidationError.invalidAmount }
        guard paidAmount <= amount else { throw ValidationError.paidAmountExceedsAmount }

        let calendar = Calendar.current
        let billingMonth = calendar.date(
            from: calendar.dateComponents([.year, .month], from: billingMonth)
        )!

        return (
            billingMonth,
            amount,
            paidAmount,
            dueDate ?? card.map {
                BillRules.defaultDueDate(
                    billingMonth: billingMonth,
                    statementDay: $0.statementDay,
                    dueDay: $0.dueDay,
                    calendar: calendar
                )
            } ?? billingMonth,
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

    func validated() throws -> BillPlanValues {
        let cleanTitle = try SensitiveReferenceFormatter.validateTitle(title)
        guard let interval = Int(intervalText.trimmed), (1...999).contains(interval) else {
            throw ValidationError.invalidRecurrenceInterval
        }
        let parsedAmount = try amountText.optionalDecimal()
        if amountMode == .fixed, parsedAmount == nil { throw ValidationError.invalidAmount }
        if let parsedAmount, parsedAmount < 0 { throw ValidationError.negativeAmount }
        if let parsedAmount, !BillInputRules.isAllowedAmount(parsedAmount) {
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
