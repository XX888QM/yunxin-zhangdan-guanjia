import Foundation

enum ValidationError: Error, Equatable {
    case emptyBankName
    case invalidLastFour
    case invalidStatementDay
    case invalidDueDay
    case invalidAmount
    case negativeAmount
    case paidAmountExceedsAmount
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

    func validated(card: CreditCard) throws -> (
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
            dueDate ?? BillRules.defaultDueDate(
                billingMonth: billingMonth,
                statementDay: card.statementDay,
                dueDay: card.dueDay,
                calendar: calendar
            ),
            note.trimmed.nilIfEmpty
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
