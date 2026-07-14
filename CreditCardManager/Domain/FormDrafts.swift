import Foundation

enum ValidationError: Error, Equatable {
    case emptyBankName
    case invalidLastFour
    case invalidStatementDay
    case invalidDueDay
    case invalidAmount
    case negativeAmount
    case paidAmountExceedsAmount
    case emptyBillName
    case invalidRecurrenceInterval
    case invalidReminderTime
}

struct CardDraft {
    var bankName: String
    var nickname: String
    var lastFour: String
    var creditLimitText: String
    var statementDay: Int
    var dueDay: Int
    var colorName: String

    func validated() throws -> (
        bankName: String,
        nickname: String,
        lastFour: String?,
        creditLimit: Decimal?,
        statementDay: Int,
        dueDay: Int,
        colorName: String
    ) {
        let bankName = bankName.trimmed
        guard !bankName.isEmpty else { throw ValidationError.emptyBankName }

        let lastFour = lastFour.trimmed
        let lastFourBytes = lastFour.utf8
        guard lastFour.isEmpty || (lastFourBytes.count == 4 && lastFourBytes.allSatisfy { (48...57).contains($0) }) else {
            throw ValidationError.invalidLastFour
        }
        guard (1...31).contains(statementDay) else { throw ValidationError.invalidStatementDay }
        guard (1...31).contains(dueDay) else { throw ValidationError.invalidDueDay }

        let creditLimit = try creditLimitText.optionalDecimal()
        guard creditLimit.map({ $0 >= 0 }) ?? true else { throw ValidationError.negativeAmount }

        return (
            bankName,
            nickname.trimmed,
            lastFour.nilIfEmpty,
            creditLimit,
            statementDay,
            dueDay,
            colorName.trimmed
        )
    }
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
            note.trimmed.nilIfEmpty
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

    func validated() throws -> BillPlanValues {
        let cleanTitle = title.trimmed
        guard !cleanTitle.isEmpty else { throw ValidationError.emptyBillName }
        guard let interval = Int(intervalText.trimmed), (1...999).contains(interval) else {
            throw ValidationError.invalidRecurrenceInterval
        }
        let parsedAmount = try amountText.optionalDecimal()
        if amountMode == .fixed, parsedAmount == nil { throw ValidationError.invalidAmount }
        if let parsedAmount, parsedAmount < 0 { throw ValidationError.negativeAmount }
        guard (0...23).contains(reminderHour), (0...59).contains(reminderMinute) else {
            throw ValidationError.invalidReminderTime
        }
        let offsets = reminderOffsets.filter { [7, 3, 1, 0].contains($0) }.sorted(by: >)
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
            note: note.trimmed.nilIfEmpty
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
        let scanner = Scanner(string: value)
        scanner.locale = Locale.current
        guard scanner.scanDecimal() != nil,
              scanner.isAtEnd,
              let decimal = Decimal(string: value, locale: .current) else {
            throw ValidationError.invalidAmount
        }
        return decimal
    }
}
