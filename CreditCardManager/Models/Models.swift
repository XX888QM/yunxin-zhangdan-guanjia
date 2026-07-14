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

@Model final class BillPlan {
    @Attribute(.unique) var id: UUID
    var title: String
    var kindRaw: String
    var categoryRaw: String
    var amountModeRaw: String
    var fixedAmount: Decimal?
    var startDate: Date
    var recurrenceUnitRaw: String
    var recurrenceInterval: Int
    var reminderOffsetsRaw: String
    var reminderHour: Int
    var reminderMinute: Int
    var isActive: Bool
    var note: String?
    var bankCardNumber: String?
    var payeeName: String?
    var card: CreditCard?
    @Relationship(deleteRule: .nullify, inverse: \Bill.plan) var bills: [Bill] = []

    init(
        id: UUID = UUID(),
        title: String,
        kind: BillKind,
        category: BillCategory,
        amountMode: AmountMode,
        fixedAmount: Decimal?,
        startDate: Date,
        recurrenceUnit: RecurrenceUnit,
        recurrenceInterval: Int,
        reminderOffsets: [Int] = [7, 3, 1, 0],
        reminderHour: Int = 9,
        reminderMinute: Int = 0,
        isActive: Bool = true,
        note: String? = nil,
        bankCardNumber: String? = nil,
        payeeName: String? = nil,
        card: CreditCard? = nil
    ) {
        self.id = id
        self.title = title
        kindRaw = kind.rawValue
        categoryRaw = category.rawValue
        amountModeRaw = amountMode.rawValue
        self.fixedAmount = fixedAmount
        self.startDate = startDate
        recurrenceUnitRaw = recurrenceUnit.rawValue
        self.recurrenceInterval = recurrenceInterval
        reminderOffsetsRaw = reminderOffsets.sorted(by: >).map(String.init).joined(separator: ",")
        self.reminderHour = reminderHour
        self.reminderMinute = reminderMinute
        self.isActive = isActive
        self.note = note
        self.bankCardNumber = bankCardNumber
        self.payeeName = payeeName
        self.card = card
    }
}

extension BillPlan {
    var kind: BillKind {
        get { BillKind(rawValue: kindRaw) ?? .life }
        set { kindRaw = newValue.rawValue }
    }

    var category: BillCategory {
        get { BillCategory(rawValue: categoryRaw) ?? .custom }
        set { categoryRaw = newValue.rawValue }
    }

    var amountMode: AmountMode {
        get { AmountMode(rawValue: amountModeRaw) ?? .perOccurrence }
        set { amountModeRaw = newValue.rawValue }
    }

    var recurrenceUnit: RecurrenceUnit {
        get { RecurrenceUnit(rawValue: recurrenceUnitRaw) ?? .none }
        set { recurrenceUnitRaw = newValue.rawValue }
    }

    var reminderOffsets: [Int] {
        reminderOffsetsRaw
            .split(separator: ",")
            .compactMap { Int($0) }
            .filter { (0...10).contains($0) }
            .sorted(by: >)
    }

    var recurrenceRule: RecurrenceRule {
        RecurrenceRule(
            startDate: startDate,
            unit: recurrenceUnit,
            interval: max(1, recurrenceInterval)
        )
    }
}

@Model final class Bill {
    @Attribute(.unique) var id: UUID
    var billingMonth: Date
    var amount: Decimal
    var paidAmount: Decimal
    var dueDate: Date
    var note: String?
    var title: String?
    var categoryRaw: String = BillCategory.creditCard.rawValue
    var amountPending: Bool = false
    var isEdited: Bool = false
    var isSkipped: Bool = false
    var plan: BillPlan?
    var card: CreditCard?

    init(
        id: UUID = UUID(),
        billingMonth: Date,
        amount: Decimal,
        paidAmount: Decimal = 0,
        dueDate: Date,
        note: String? = nil,
        title: String? = nil,
        category: BillCategory = .creditCard,
        amountPending: Bool = false,
        isEdited: Bool = false,
        isSkipped: Bool = false,
        plan: BillPlan? = nil,
        card: CreditCard?
    ) {
        self.id = id
        self.billingMonth = billingMonth
        self.amount = amount
        self.paidAmount = paidAmount
        self.dueDate = dueDate
        self.note = note
        self.title = title
        categoryRaw = category.rawValue
        self.amountPending = amountPending
        self.isEdited = isEdited
        self.isSkipped = isSkipped
        self.plan = plan
        self.card = card
    }

    var displayName: String {
        [title, plan?.title, card?.nickname, card?.bankName]
            .compactMap { value in
                let value = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return value.isEmpty ? nil : value
            }
            .first ?? "账单"
    }

    var kind: BillKind {
        plan?.kind ?? (category == .creditCard ? .creditCard : .life)
    }

    var category: BillCategory {
        BillCategory(rawValue: categoryRaw) ?? (card == nil ? .custom : .creditCard)
    }
}

extension Bill {
    static func makeOccurrence(plan: BillPlan, dueDate: Date, calendar: Calendar) -> Bill {
        let month = calendar.date(
            from: calendar.dateComponents([.year, .month], from: dueDate)
        )!
        let pending = plan.amountMode == .perOccurrence
        return Bill(
            billingMonth: month,
            amount: pending ? 0 : (plan.fixedAmount ?? 0),
            paidAmount: 0,
            dueDate: dueDate,
            note: plan.note,
            title: plan.title,
            category: plan.category,
            amountPending: pending,
            isEdited: false,
            isSkipped: false,
            plan: plan,
            card: plan.card
        )
    }
}
