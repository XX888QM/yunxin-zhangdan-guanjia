import Foundation
import SwiftData

enum BillKind: String, CaseIterable, Sendable { case creditCard, life }
enum AmountMode: String, CaseIterable, Sendable { case perOccurrence, fixed }
enum RecurrenceUnit: String, CaseIterable, Sendable { case none, day, week, month, year }

enum BillCategory: String, CaseIterable, Sendable {
    case creditCard, phone, broadband, rent, property, insurance, custom
}

@Model final class CreditCard {
    @Attribute(.unique) var id: UUID
    var bankName: String
    var nickname: String
    var lastFour: String?
    var creditLimit: Decimal?
    var statementDay: Int
    var dueDay: Int
    var colorName: String
    @Relationship(deleteRule: .cascade, inverse: \Bill.card) var bills: [Bill] = []

    init(
        id: UUID = UUID(),
        bankName: String,
        nickname: String,
        lastFour: String? = nil,
        creditLimit: Decimal? = nil,
        statementDay: Int,
        dueDay: Int,
        colorName: String = "blue"
    ) {
        self.id = id
        self.bankName = bankName
        self.nickname = nickname
        self.lastFour = lastFour
        self.creditLimit = creditLimit
        self.statementDay = statementDay
        self.dueDay = dueDay
        self.colorName = colorName
    }
}

@Model final class Bill {
    @Attribute(.unique) var id: UUID
    var billingMonth: Date
    var amount: Decimal
    var paidAmount: Decimal
    var dueDate: Date
    var note: String?
    var card: CreditCard?

    init(
        id: UUID = UUID(),
        billingMonth: Date,
        amount: Decimal,
        paidAmount: Decimal = 0,
        dueDate: Date,
        note: String? = nil,
        card: CreditCard?
    ) {
        self.id = id
        self.billingMonth = billingMonth
        self.amount = amount
        self.paidAmount = paidAmount
        self.dueDate = dueDate
        self.note = note
        self.card = card
    }
}
