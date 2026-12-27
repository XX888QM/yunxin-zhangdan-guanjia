import Foundation
import SwiftData

enum BillKind: String, CaseIterable, Sendable { case creditCard, life }
enum AmountMode: String, CaseIterable, Sendable { case perOccurrence, fixed }
enum RecurrenceUnit: String, CaseIterable, Sendable { case none, day, week, month, year }

enum PaymentRecordSource: String, Codable, Sendable {
    case manual
    case migratedAggregate
}

enum BillCategory: String, CaseIterable, Sendable {
    case creditCard, phone, broadband, rent, property, insurance, mortgage, carLoan, custom
    /// 1.0.11 新增：水电燃气、先享后付（花呗/白条/月付等）、社保医保、学费、到期事项（无金额）。
    case utilities, buyNowPayLater, socialInsurance, tuition, reminder
}

enum AppSchemaV1: VersionedSchema {
    static let versionIdentifier = Schema.Version(1, 0, 0)
    static var models: [any PersistentModel.Type] {
        [CreditCard.self, BillPlan.self, Bill.self]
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
    }
}

/// 迁移过渡 Schema：先以可空唯一键承接 V1，再回填稳定键，最后收紧到 V2 非空字段。
enum AppSchemaV1_5: VersionedSchema {
    static let versionIdentifier = Schema.Version(1, 1, 0)
    static var models: [any PersistentModel.Type] {
        [CreditCard.self, BillPlan.self, Bill.self]
    }

    @Model final class CreditCard {
        @Attribute(.unique) var id: UUID = UUID()
        var bankName: String = ""
        var nickname: String = ""
        var lastFour: String?
        var creditLimit: Decimal?
        var statementDay: Int = 1
        var dueDay: Int = 1
        var colorName: String = "blue"
        @Relationship(deleteRule: .cascade, inverse: \Bill.card) var bills: [Bill] = []

        init() {}
    }

    @Model final class BillPlan {
        @Attribute(.unique) var id: UUID = UUID()
        var title: String = ""
        var kindRaw: String = BillKind.life.rawValue
        var categoryRaw: String = BillCategory.custom.rawValue
        var amountModeRaw: String = AmountMode.perOccurrence.rawValue
        var fixedAmount: Decimal?
        var startDate: Date = Date.distantPast
        var recurrenceUnitRaw: String = RecurrenceUnit.none.rawValue
        var recurrenceInterval: Int = 1
        var reminderOffsetsRaw: String = "7,3,1,0"
        var reminderHour: Int = 9
        var reminderMinute: Int = 0
        var isActive: Bool = true
        var note: String?
        var bankCardNumber: String?
        var payeeName: String?
        var scheduleEffectiveDate: Date = Date.distantPast
        var scheduleBaseIndex: Int = 0
        var card: CreditCard?
        @Relationship(deleteRule: .nullify, inverse: \Bill.plan) var bills: [Bill] = []

        init() {}
    }

    @Model final class Bill {
        @Attribute(.unique) var id: UUID = UUID()
        var billingMonth: Date = Date.distantPast
        var amount: Decimal = 0
        var paidAmount: Decimal = 0
        var dueDate: Date = Date.distantPast
        var note: String?
        var title: String?
        var categoryRaw: String = BillCategory.creditCard.rawValue
        var amountPending: Bool = false
        var isEdited: Bool = false
        var isSkipped: Bool = false
        var occurrenceIndex: Int = -1
        var scheduledDueDate: Date = Date.distantPast
        @Attribute(.unique) var occurrenceKey: String?
        var createdAt: Date = Date.distantPast
        var updatedAt: Date = Date.distantPast
        var plan: BillPlan?
        var card: CreditCard?

        init() {}
    }
}

enum AppSchemaV2: VersionedSchema {
    static let versionIdentifier = Schema.Version(2, 0, 0)
    static var models: [any PersistentModel.Type] {
        [CreditCard.self, BillPlan.self, Bill.self]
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
        var scheduleEffectiveDate: Date = Date.distantPast
        var scheduleBaseIndex: Int = 0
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
            card: CreditCard? = nil,
            scheduleEffectiveDate: Date? = nil,
            scheduleBaseIndex: Int = 0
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
            self.scheduleEffectiveDate = scheduleEffectiveDate ?? startDate
            self.scheduleBaseIndex = scheduleBaseIndex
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
        var occurrenceIndex: Int = -1
        var scheduledDueDate: Date = Date.distantPast
        @Attribute(.unique) var occurrenceKey: String = UUID().uuidString
        var createdAt: Date = Date.distantPast
        var updatedAt: Date = Date.distantPast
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
            occurrenceIndex: Int = -1,
            scheduledDueDate: Date? = nil,
            occurrenceKey: String? = nil,
            createdAt: Date = Date(),
            updatedAt: Date? = nil,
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
            self.occurrenceIndex = occurrenceIndex
            self.scheduledDueDate = scheduledDueDate ?? dueDate
            self.occurrenceKey = occurrenceKey ?? Self.legacyOccurrenceKey(id: id)
            self.createdAt = createdAt
            self.updatedAt = updatedAt ?? createdAt
            self.plan = plan
            self.card = card
        }

        static func legacyOccurrenceKey(id: UUID) -> String {
            "legacy:\(id.uuidString)"
        }

        static func occurrenceKey(planID: UUID, index: Int) -> String {
            "\(planID.uuidString):\(index)"
        }
    }
}

/// 逐笔还款台账。`Bill.paidAmount` 仍作为状态、统计和通知的兼容缓存，
/// 所有新还款写入必须由 `PaymentRecordCoordinator` 在同一 save 边界内同步两者。
enum AppSchemaV3: VersionedSchema {
    static let versionIdentifier = Schema.Version(3, 0, 0)
    static var models: [any PersistentModel.Type] {
        [CreditCard.self, BillPlan.self, Bill.self, PaymentRecord.self]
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
        var scheduleEffectiveDate: Date = Date.distantPast
        var scheduleBaseIndex: Int = 0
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
            card: CreditCard? = nil,
            scheduleEffectiveDate: Date? = nil,
            scheduleBaseIndex: Int = 0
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
            self.scheduleEffectiveDate = scheduleEffectiveDate ?? startDate
            self.scheduleBaseIndex = scheduleBaseIndex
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
        var occurrenceIndex: Int = -1
        var scheduledDueDate: Date = Date.distantPast
        @Attribute(.unique) var occurrenceKey: String = UUID().uuidString
        var createdAt: Date = Date.distantPast
        var updatedAt: Date = Date.distantPast
        var plan: BillPlan?
        var card: CreditCard?
        @Relationship(deleteRule: .cascade, inverse: \PaymentRecord.bill)
        var payments: [PaymentRecord] = []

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
            occurrenceIndex: Int = -1,
            scheduledDueDate: Date? = nil,
            occurrenceKey: String? = nil,
            createdAt: Date = Date(),
            updatedAt: Date? = nil,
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
            self.occurrenceIndex = occurrenceIndex
            self.scheduledDueDate = scheduledDueDate ?? dueDate
            self.occurrenceKey = occurrenceKey ?? Self.legacyOccurrenceKey(id: id)
            self.createdAt = createdAt
            self.updatedAt = updatedAt ?? createdAt
            self.plan = plan
            self.card = card
        }

        static func legacyOccurrenceKey(id: UUID) -> String {
            "legacy:\(id.uuidString)"
        }

        static func occurrenceKey(planID: UUID, index: Int) -> String {
            "\(planID.uuidString):\(index)"
        }
    }

    @Model final class PaymentRecord {
        @Attribute(.unique) var id: UUID
        var amount: Decimal
        /// 旧版只存了累计已还，无法反推真实还款日；迁移记录因此为 nil。
        var paidAt: Date?
        var note: String?
        var sourceRaw: String
        /// 软撤销：保留历史，但不再计入 `Bill.paidAmount`。
        var voidedAt: Date?
        var createdAt: Date
        var updatedAt: Date
        var bill: Bill?

        init(
            id: UUID = UUID(),
            amount: Decimal,
            paidAt: Date?,
            note: String? = nil,
            source: PaymentRecordSource = .manual,
            voidedAt: Date? = nil,
            createdAt: Date = Date(),
            updatedAt: Date? = nil,
            bill: Bill?
        ) {
            self.id = id
            self.amount = amount
            self.paidAt = paidAt
            self.note = note
            sourceRaw = source.rawValue
            self.voidedAt = voidedAt
            self.createdAt = createdAt
            self.updatedAt = updatedAt ?? createdAt
            self.bill = bill
        }
    }
}

/// 计划增加可选总期数 `occurrenceLimit`（分期/贷款还完自动不再生成）；nil = 不限期。
/// 其余模型与 V3 相同，V3 → V4 为轻量迁移。
enum AppSchemaV4: VersionedSchema {
    static let versionIdentifier = Schema.Version(4, 0, 0)
    static var models: [any PersistentModel.Type] {
        [CreditCard.self, BillPlan.self, Bill.self, PaymentRecord.self]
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
        var scheduleEffectiveDate: Date = Date.distantPast
        var scheduleBaseIndex: Int = 0
        /// 计划总期数（按 occurrenceIndex 0..<limit 计）；nil 表示不限期。
        var occurrenceLimit: Int? = nil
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
            card: CreditCard? = nil,
            scheduleEffectiveDate: Date? = nil,
            scheduleBaseIndex: Int = 0,
            occurrenceLimit: Int? = nil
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
            self.scheduleEffectiveDate = scheduleEffectiveDate ?? startDate
            self.scheduleBaseIndex = scheduleBaseIndex
            self.occurrenceLimit = occurrenceLimit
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
        var occurrenceIndex: Int = -1
        var scheduledDueDate: Date = Date.distantPast
        @Attribute(.unique) var occurrenceKey: String = UUID().uuidString
        var createdAt: Date = Date.distantPast
        var updatedAt: Date = Date.distantPast
        var plan: BillPlan?
        var card: CreditCard?
        @Relationship(deleteRule: .cascade, inverse: \PaymentRecord.bill)
        var payments: [PaymentRecord] = []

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
            occurrenceIndex: Int = -1,
            scheduledDueDate: Date? = nil,
            occurrenceKey: String? = nil,
            createdAt: Date = Date(),
            updatedAt: Date? = nil,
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
            self.occurrenceIndex = occurrenceIndex
            self.scheduledDueDate = scheduledDueDate ?? dueDate
            self.occurrenceKey = occurrenceKey ?? Self.legacyOccurrenceKey(id: id)
            self.createdAt = createdAt
            self.updatedAt = updatedAt ?? createdAt
            self.plan = plan
            self.card = card
        }

        static func legacyOccurrenceKey(id: UUID) -> String {
            "legacy:\(id.uuidString)"
        }

        static func occurrenceKey(planID: UUID, index: Int) -> String {
            "\(planID.uuidString):\(index)"
        }
    }

    @Model final class PaymentRecord {
        @Attribute(.unique) var id: UUID
        var amount: Decimal
        /// 旧版只存了累计已还，无法反推真实还款日；迁移记录因此为 nil。
        var paidAt: Date?
        var note: String?
        var sourceRaw: String
        /// 软撤销：保留历史，但不再计入 `Bill.paidAmount`。
        var voidedAt: Date?
        var createdAt: Date
        var updatedAt: Date
        var bill: Bill?

        init(
            id: UUID = UUID(),
            amount: Decimal,
            paidAt: Date?,
            note: String? = nil,
            source: PaymentRecordSource = .manual,
            voidedAt: Date? = nil,
            createdAt: Date = Date(),
            updatedAt: Date? = nil,
            bill: Bill?
        ) {
            self.id = id
            self.amount = amount
            self.paidAt = paidAt
            self.note = note
            sourceRaw = source.rawValue
            self.voidedAt = voidedAt
            self.createdAt = createdAt
            self.updatedAt = updatedAt ?? createdAt
            self.bill = bill
        }
    }
}

/// 1.0.11：计划增加「账单日后第 N 天还款」、宽限天数、记账对象；账期增加最低还款额与到期事项完成时间。
/// 全部为可选字段，V4 → V5 为轻量迁移，旧数据取 nil。
enum AppSchemaV5: VersionedSchema {
    static let versionIdentifier = Schema.Version(5, 0, 0)
    static var models: [any PersistentModel.Type] {
        [CreditCard.self, BillPlan.self, Bill.self, PaymentRecord.self]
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
        var scheduleEffectiveDate: Date = Date.distantPast
        var scheduleBaseIndex: Int = 0
        /// 计划总期数（按 occurrenceIndex 0..<limit 计）；nil 表示不限期。
        var occurrenceLimit: Int? = nil
        /// 还款日 = 当期账单日 + N 天（部分银行的规则）；nil 时按首次还款日每月固定日期。
        var dueDaysAfterStatement: Int? = nil
        /// 宽限天数（各行 0–5 天不等，用户自填）；只影响提示文案，不推迟逾期提醒。
        var graceDays: Int? = nil
        /// 给谁记（我/爸妈/配偶…），仅本机分类用。
        var ownerName: String? = nil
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
            card: CreditCard? = nil,
            scheduleEffectiveDate: Date? = nil,
            scheduleBaseIndex: Int = 0,
            occurrenceLimit: Int? = nil,
            dueDaysAfterStatement: Int? = nil,
            graceDays: Int? = nil,
            ownerName: String? = nil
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
            self.scheduleEffectiveDate = scheduleEffectiveDate ?? startDate
            self.scheduleBaseIndex = scheduleBaseIndex
            self.occurrenceLimit = occurrenceLimit
            self.dueDaysAfterStatement = dueDaysAfterStatement
            self.graceDays = graceDays
            self.ownerName = ownerName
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
        var occurrenceIndex: Int = -1
        var scheduledDueDate: Date = Date.distantPast
        @Attribute(.unique) var occurrenceKey: String = UUID().uuidString
        var createdAt: Date = Date.distantPast
        var updatedAt: Date = Date.distantPast
        /// 银行账单上的最低还款额（用户抄录，可空）。
        var minimumPayment: Decimal? = nil
        /// 到期事项（无金额，如年费/年检）标记「已办」的时间。
        var completedAt: Date? = nil
        var plan: BillPlan?
        var card: CreditCard?
        @Relationship(deleteRule: .cascade, inverse: \PaymentRecord.bill)
        var payments: [PaymentRecord] = []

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
            occurrenceIndex: Int = -1,
            scheduledDueDate: Date? = nil,
            occurrenceKey: String? = nil,
            createdAt: Date = Date(),
            updatedAt: Date? = nil,
            plan: BillPlan? = nil,
            card: CreditCard?,
            minimumPayment: Decimal? = nil,
            completedAt: Date? = nil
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
            self.occurrenceIndex = occurrenceIndex
            self.scheduledDueDate = scheduledDueDate ?? dueDate
            self.occurrenceKey = occurrenceKey ?? Self.legacyOccurrenceKey(id: id)
            self.createdAt = createdAt
            self.updatedAt = updatedAt ?? createdAt
            self.plan = plan
            self.card = card
            self.minimumPayment = minimumPayment
            self.completedAt = completedAt
        }

        static func legacyOccurrenceKey(id: UUID) -> String {
            "legacy:\(id.uuidString)"
        }

        static func occurrenceKey(planID: UUID, index: Int) -> String {
            "\(planID.uuidString):\(index)"
        }
    }

    @Model final class PaymentRecord {
        @Attribute(.unique) var id: UUID
        var amount: Decimal
        /// 旧版只存了累计已还，无法反推真实还款日；迁移记录因此为 nil。
        var paidAt: Date?
        var note: String?
        var sourceRaw: String
        /// 软撤销：保留历史，但不再计入 `Bill.paidAmount`。
        var voidedAt: Date?
        var createdAt: Date
        var updatedAt: Date
        var bill: Bill?

        init(
            id: UUID = UUID(),
            amount: Decimal,
            paidAt: Date?,
            note: String? = nil,
            source: PaymentRecordSource = .manual,
            voidedAt: Date? = nil,
            createdAt: Date = Date(),
            updatedAt: Date? = nil,
            bill: Bill?
        ) {
            self.id = id
            self.amount = amount
            self.paidAt = paidAt
            self.note = note
            sourceRaw = source.rawValue
            self.voidedAt = voidedAt
            self.createdAt = createdAt
            self.updatedAt = updatedAt ?? createdAt
            self.bill = bill
        }
    }
}

enum AppSchemaV6: VersionedSchema {
    static let versionIdentifier = Schema.Version(6, 0, 0)
    static var models: [any PersistentModel.Type] {
        [CreditCard.self, BillPlan.self, Bill.self, PaymentRecord.self]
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
        var scheduleEffectiveDate: Date = Date.distantPast
        var scheduleBaseIndex: Int = 0
        var occurrenceLimit: Int? = nil
        var dueDaysAfterStatement: Int? = nil
        var graceDays: Int? = nil
        var ownerName: String? = nil
        var stoppedAt: Date? = nil
        var stoppedTransitions: [StoppedTransition]? = nil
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
            card: CreditCard? = nil,
            scheduleEffectiveDate: Date? = nil,
            scheduleBaseIndex: Int = 0,
            occurrenceLimit: Int? = nil,
            dueDaysAfterStatement: Int? = nil,
            graceDays: Int? = nil,
            ownerName: String? = nil,
            stoppedAt: Date? = nil,
            stoppedTransitions: [StoppedTransition]? = nil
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
            self.scheduleEffectiveDate = scheduleEffectiveDate ?? startDate
            self.scheduleBaseIndex = scheduleBaseIndex
            self.occurrenceLimit = occurrenceLimit
            self.dueDaysAfterStatement = dueDaysAfterStatement
            self.graceDays = graceDays
            self.ownerName = ownerName
            self.stoppedAt = stoppedAt
            self.stoppedTransitions = stoppedTransitions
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
        var occurrenceIndex: Int = -1
        var scheduledDueDate: Date = Date.distantPast
        @Attribute(.unique) var occurrenceKey: String = UUID().uuidString
        var createdAt: Date = Date.distantPast
        var updatedAt: Date = Date.distantPast
        var minimumPayment: Decimal? = nil
        var completedAt: Date? = nil
        var plan: BillPlan?
        var card: CreditCard?
        @Relationship(deleteRule: .cascade, inverse: \PaymentRecord.bill)
        var payments: [PaymentRecord] = []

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
            occurrenceIndex: Int = -1,
            scheduledDueDate: Date? = nil,
            occurrenceKey: String? = nil,
            createdAt: Date = Date(),
            updatedAt: Date? = nil,
            plan: BillPlan? = nil,
            card: CreditCard?,
            minimumPayment: Decimal? = nil,
            completedAt: Date? = nil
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
            self.occurrenceIndex = occurrenceIndex
            self.scheduledDueDate = scheduledDueDate ?? dueDate
            self.occurrenceKey = occurrenceKey ?? Self.legacyOccurrenceKey(id: id)
            self.createdAt = createdAt
            self.updatedAt = updatedAt ?? createdAt
            self.plan = plan
            self.card = card
            self.minimumPayment = minimumPayment
            self.completedAt = completedAt
        }

        static func legacyOccurrenceKey(id: UUID) -> String {
            "legacy:\(id.uuidString)"
        }

        static func occurrenceKey(planID: UUID, index: Int) -> String {
            "\(planID.uuidString):\(index)"
        }
    }

    @Model final class PaymentRecord {
        @Attribute(.unique) var id: UUID
        var amount: Decimal
        var paidAt: Date?
        var note: String?
        var sourceRaw: String
        var voidedAt: Date?
        var createdAt: Date
        var updatedAt: Date
        var bill: Bill?

        init(
            id: UUID = UUID(),
            amount: Decimal,
            paidAt: Date?,
            note: String? = nil,
            source: PaymentRecordSource = .manual,
            voidedAt: Date? = nil,
            createdAt: Date = Date(),
            updatedAt: Date? = nil,
            bill: Bill?
        ) {
            self.id = id
            self.amount = amount
            self.paidAt = paidAt
            self.note = note
            sourceRaw = source.rawValue
            self.voidedAt = voidedAt
            self.createdAt = createdAt
            self.updatedAt = updatedAt ?? createdAt
            self.bill = bill
        }
    }
}

typealias CreditCard = AppSchemaV6.CreditCard
typealias BillPlan = AppSchemaV6.BillPlan
typealias Bill = AppSchemaV6.Bill
typealias PaymentRecord = AppSchemaV6.PaymentRecord

enum AppSchemaMigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] {
        [AppSchemaV1.self, AppSchemaV1_5.self, AppSchemaV2.self, AppSchemaV3.self, AppSchemaV4.self, AppSchemaV5.self, AppSchemaV6.self]
    }

    static let prepareV2OccurrenceIdentity = MigrationStage.custom(
        fromVersion: AppSchemaV1.self,
        toVersion: AppSchemaV1_5.self,
        willMigrate: nil,
        didMigrate: { context in
            try AppSchemaMigration.populateOccurrenceIdentity(in: context)
        }
    )

    static let finalizeV2 = MigrationStage.lightweight(
        fromVersion: AppSchemaV1_5.self,
        toVersion: AppSchemaV2.self
    )

    static let addPaymentLedger = MigrationStage.custom(
        fromVersion: AppSchemaV2.self,
        toVersion: AppSchemaV3.self,
        willMigrate: nil,
        didMigrate: { context in
            try AppSchemaMigration.populatePaymentLedger(in: context)
        }
    )

    static let addOccurrenceLimit = MigrationStage.lightweight(
        fromVersion: AppSchemaV3.self,
        toVersion: AppSchemaV4.self
    )

    static let addRepaymentRules = MigrationStage.lightweight(
        fromVersion: AppSchemaV4.self,
        toVersion: AppSchemaV5.self
    )

    static let addStoppedSchedule = MigrationStage.lightweight(
        fromVersion: AppSchemaV5.self,
        toVersion: AppSchemaV6.self
    )

    static var stages: [MigrationStage] {
        [prepareV2OccurrenceIdentity, finalizeV2, addPaymentLedger, addOccurrenceLimit, addRepaymentRules, addStoppedSchedule]
    }
}

enum AppSchemaMigration {
    /// V1 历史账单可能由早于当前计划规则的旧规则生成（用户改过日期/周期），
    /// 因此把它们当作**不可变的 legacy schedule segment**：按真实日期顺序分配稳定唯一的
    /// occurrenceIndex/occurrenceKey，保留真实到期日，不套用当前规则、不改写日期、绝不让两条
    /// 历史账单落到同一 index。当前规则的新账期从 legacy 段之后（独立 scheduleBaseIndex、
    /// 从最后一条历史账单次日生效）继续生成，legacy index 不会阻塞新账期。真正的补齐由迁移完成
    /// 后的 reconcile 完成。
    static func populateOccurrenceIdentity(in context: ModelContext) throws {
        let migratedAt = Date()
        let plans = try context.fetch(FetchDescriptor<AppSchemaV1_5.BillPlan>())
        let bills = try context.fetch(FetchDescriptor<AppSchemaV1_5.Bill>())
        let calendar = Calendar.current

        for plan in plans {
            let planBills = bills.filter { $0.plan?.id == plan.id }
            // 与 v1 备份导入共用同一 legacy segment 规范化规则。
            let segment = LegacyScheduleSegment.freshSegment(
                planID: plan.id,
                planStartDate: plan.startDate,
                bills: planBills.map { ($0.id, $0.dueDate) },
                calendar: calendar
            )
            let identityByID = Dictionary(
                uniqueKeysWithValues: segment.assignments.map { ($0.id, $0.identity) }
            )
            for bill in planBills {
                guard let identity = identityByID[bill.id] else { continue }
                bill.occurrenceIndex = identity.occurrenceIndex
                bill.scheduledDueDate = identity.scheduledDueDate
                bill.occurrenceKey = identity.occurrenceKey
                bill.createdAt = migratedAt
                bill.updatedAt = migratedAt
            }
            plan.scheduleBaseIndex = segment.baseIndex
            plan.scheduleEffectiveDate = segment.effectiveDate
        }

        for bill in bills where bill.plan == nil {
            bill.occurrenceIndex = -1
            bill.scheduledDueDate = bill.dueDate
            bill.occurrenceKey = "legacy:\(bill.id.uuidString)"
            bill.createdAt = migratedAt
            bill.updatedAt = migratedAt
        }
        try context.save()
    }

    /// V2 只有累计已还金额，无法还原历史分笔和日期。
    /// 每笔已还账单只生成一条「升级前累计」，原金额不变、日期明确为未知。
    static func populatePaymentLedger(in context: ModelContext) throws {
        let migratedAt = Date()
        let bills = try context.fetch(FetchDescriptor<AppSchemaV3.Bill>())
        for bill in bills where bill.paidAmount > 0 && bill.payments.isEmpty {
            context.insert(AppSchemaV3.PaymentRecord(
                amount: bill.paidAmount,
                paidAt: nil,
                source: .migratedAggregate,
                createdAt: migratedAt,
                updatedAt: migratedAt,
                bill: bill
            ))
        }
        try context.save()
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
        // 去重：重复的提前天数会生成同一个通知标识，差量对账建字典时会崩溃。
        Set(reminderOffsetsRaw
            .split(separator: ",")
            .compactMap { Int($0) }
            .filter { (0...10).contains($0) })
            .sorted(by: >)
    }

    /// 有总期数且最后一期已生成：之后不会再出新账期。
    var hasGeneratedLastOccurrence: Bool {
        guard recurrenceUnit != .none, let occurrenceLimit else { return false }
        return bills.contains { $0.occurrenceIndex == occurrenceLimit - 1 }
    }

    var recurrenceRule: RecurrenceRule {
        RecurrenceRule(
            startDate: startDate,
            unit: recurrenceUnit,
            interval: max(1, recurrenceInterval),
            statementOffset: statementOffset
        )
    }

    /// 信用卡计划选了「账单日后第 N 天还款」且有账单日时才生效。
    var statementOffset: RecurrenceRule.StatementOffset? {
        guard recurrenceUnit == .month,
              let days = dueDaysAfterStatement,
              let statementDay = card?.statementDay,
              (1...31).contains(statementDay) else { return nil }
        return RecurrenceRule.StatementOffset(statementDay: statementDay, days: days)
    }
}

extension Bill {
    /// 到期事项（无金额，年费/年检/证件等）。
    var isReminderItem: Bool { category == .reminder }

    /// 用户还需要处理：没跳过，且（到期事项未办 / 金额待填 / 还有欠款）。
    var isOpen: Bool {
        guard !isSkipped else { return false }
        if isReminderItem { return completedAt == nil }
        return amountPending || BillRules.remaining(amount: amount, paid: paidAmount) > 0
    }

    /// 「已逾期」统一口径（首页状态卡、本月明细、账单页筛选共用；小组件快照同口径）：
    /// 未结清、应还日早于今天、金额已填。金额待填的算「待补金额」，不算逾期；到期事项未办算逾期。
    func isOverdue(now: Date = Date(), calendar: Calendar = .current) -> Bool {
        isOpen && (isReminderItem || !amountPending)
            && calendar.startOfDay(for: dueDate) < calendar.startOfDay(for: now)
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

    static func makeOccurrence(
        plan: BillPlan,
        occurrence: RecurrenceOccurrence,
        calendar: Calendar,
        now: Date
    ) -> Bill {
        let month = calendar.date(
            from: calendar.dateComponents([.year, .month], from: occurrence.scheduledDate)
        ) ?? occurrence.scheduledDate
        // 到期事项没有金额，不进入「待补金额」流程。
        let pending = plan.amountMode == .perOccurrence && plan.category != .reminder
        return Bill(
            billingMonth: month,
            amount: pending ? 0 : (plan.fixedAmount ?? 0),
            paidAmount: 0,
            dueDate: occurrence.scheduledDate,
            note: plan.note,
            title: plan.title,
            category: plan.category,
            amountPending: pending,
            isEdited: false,
            isSkipped: false,
            occurrenceIndex: occurrence.index,
            scheduledDueDate: occurrence.scheduledDate,
            occurrenceKey: occurrenceKey(planID: plan.id, index: occurrence.index),
            createdAt: now,
            updatedAt: now,
            plan: plan,
            card: plan.card
        )
    }
}

extension PaymentRecord {
    var source: PaymentRecordSource {
        get { PaymentRecordSource(rawValue: sourceRaw) ?? .manual }
        set { sourceRaw = newValue.rawValue }
    }

    var isVoided: Bool { voidedAt != nil }
}
