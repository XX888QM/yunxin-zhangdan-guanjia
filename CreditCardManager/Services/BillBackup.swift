import Foundation
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 备份数据结构（纯本地 JSON，不上传）

struct PaymentBackupRecord: Codable {
    var id: UUID
    var amount: Decimal
    var paidAt: Date?
    var note: String?
    var sourceRaw: String
    var voidedAt: Date?
    var createdAt: Date
    var updatedAt: Date
    var legacyPaidAtSeconds: TimeInterval? = nil
}

struct BillBackupRecord: Codable {
    var id: UUID
    var billingMonth: Date
    var amount: Decimal
    var paidAmount: Decimal
    var dueDate: Date
    var note: String?
    var title: String?
    var categoryRaw: String
    var amountPending: Bool
    var isEdited: Bool
    var isSkipped: Bool
    var occurrenceIndex: Int?
    var scheduledDueDate: Date?
    var occurrenceKey: String?
    var createdAt: Date?
    var updatedAt: Date?
    /// v1/v2 备份无此字段，缺失时由导入逻辑用 paidAmount 生成一条历史累计记录。
    var payments: [PaymentBackupRecord]? = nil
    /// v5 起：最低还款额、到期事项完成时间。
    var minimumPayment: Decimal? = nil
    var completedAt: Date? = nil
}

struct PlanBackupRecord: Codable {
    var id: UUID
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
    var scheduleEffectiveDate: Date?
    var scheduleBaseIndex: Int?
    /// 可选；旧备份无此字段。仅信用卡出账催填使用。
    var statementDay: Int?
    /// v4 起：计划总期数；nil 表示不限期。v1–v3 备份必须为空。
    var occurrenceLimit: Int? = nil
    /// v5 起：账单日后第 N 天还款、宽限天数、记账对象。v1–v4 备份必须为空。
    var dueDaysAfterStatement: Int? = nil
    var graceDays: Int? = nil
    var ownerName: String? = nil
    var stoppedAt: Date? = nil
    var stoppedTransitions: [StoppedTransition]? = nil
    var bills: [BillBackupRecord]
}

struct BillBackupDocumentModel: Codable {
    var version: Int
    var exportedAt: Date
    var plans: [PlanBackupRecord]
    var looseBills: [BillBackupRecord]
    var uncertainDateBillIDs: Set<UUID> = []

    private enum CodingKeys: CodingKey {
        case version, exportedAt, plans, looseBills
    }
}

// MARK: - 导出/导入

enum BackupError: LocalizedError {
    case emptyAutomaticBackup
    case unsupportedVersion(Int)
    case backupTooLarge
    case tooManyRecords
    case tooManyGeneratedOccurrences
    case duplicateIdentifier
    case duplicateOccurrenceKey
    case legacyOccurrenceDateConflict
    case changedPaymentTargets
    case invalidContent
    case missingPaymentLedger(UUID)
    case invalidPaymentRecord(UUID)
    case paymentLedgerMismatch(UUID)
    case paymentTotalExceedsBill(UUID)
    /// 导出前发现某笔账单备注超长（1.0.4 及以前没有字数限制），指出是哪一笔，方便用户自行修改。
    case exportNoteTooLong(billName: String, dueDate: Date)

    var errorDescription: String? {
        switch self {
        case .emptyAutomaticBackup:
            "本机暂无账单，已保留文件夹中的原有备份。"
        case .unsupportedVersion(let version):
            "不支持此备份的版本（v\(version)），请更新本应用后重试。"
        case .backupTooLarge:
            "备份文件过大，本机数据未更改。"
        case .tooManyRecords:
            "备份中的记录数量异常，本机数据未更改。"
        case .tooManyGeneratedOccurrences:
            "备份中部分账单的期数过多，本机数据未更改。"
        case .duplicateIdentifier:
            "备份中存在重复记录，本机数据未更改。"
        case .duplicateOccurrenceKey:
            "备份中有账单的同一期重复，本机数据未更改。"
        case .legacyOccurrenceDateConflict:
            "旧版备份中有与本机同日到期、无法区分的记录，本机数据未更改。"
        case .changedPaymentTargets:
            "本机还款记录已变化，请重新选择备份并核对恢复内容。本机数据未更改。"
        case .invalidContent:
            "备份内容已损坏或无效，本机数据未更改。"
        case .missingPaymentLedger:
            "备份中的还款记录不完整，本机数据未更改。"
        case .invalidPaymentRecord:
            "备份中存在无效还款记录，本机数据未更改。"
        case .paymentLedgerMismatch:
            "备份中的还款记录与已还总额不一致，本机数据未更改。"
        case .paymentTotalExceedsBill:
            "备份中的已还总额超过账单金额，本机数据未更改。"
        case let .exportNoteTooLong(billName, dueDate):
            "「\(billName)」\(Self.dayText(dueDate))这一期的备注超过 \(BillInputRules.maximumNoteLength) 字，请打开该期详情，缩短备注后再导出。"
        }
    }

    private static func dayText(_ date: Date) -> String {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return "\(parts.year ?? 0)年\(parts.month ?? 0)月\(parts.day ?? 0)日"
    }
}

@MainActor
enum BillBackupService {
    static let currentVersion = 6
    static let maximumImportBytes = 10 * 1024 * 1024
    static let maximumPlanCount = 2_000
    static let maximumBillCount = 50_000
    static let maximumPaymentCount = 100_000

    private static let maximumOccurrenceIndexMagnitude = 10_000_000
    static let earliestAllowedDate = Date(timeIntervalSince1970: -2_208_988_800) // 1900-01-01
    private static let latestAllowedDate = Date(timeIntervalSince1970: 10_413_792_000) // 2300-01-01
    private static let firstPaymentDay: Date = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = BeijingTime.zone
        return calendar.startOfDay(for: earliestAllowedDate)
    }()

    static func readImportData(from url: URL) throws -> Data {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var data = Data()
        while data.count <= maximumImportBytes {
            let remaining = maximumImportBytes + 1 - data.count
            guard let chunk = try file.read(upToCount: min(64 * 1024, remaining)),
                  !chunk.isEmpty else {
                return data
            }
            data.append(chunk)
        }
        throw BackupError.backupTooLarge
    }

    static func exportData(
        modelContext: ModelContext, now: Date, allowEmpty: Bool = true,
        onLegacyPaymentDates: (() -> Void)? = nil
    ) throws -> Data {
        let plans = try modelContext.fetch(FetchDescriptor<BillPlan>())
        let bills = try modelContext.fetch(FetchDescriptor<Bill>())
        guard allowEmpty || !plans.isEmpty || !bills.isEmpty else { throw BackupError.emptyAutomaticBackup }
        if let tooLong = bills.first(where: { ($0.note?.count ?? 0) > BillInputRules.maximumNoteLength }) {
            throw BackupError.exportNoteTooLong(billName: tooLong.displayName, dueDate: tooLong.dueDate)
        }

        let billsByPlan = Dictionary(grouping: bills, by: { $0.plan?.id })
        let planRecords = plans.map { plan in
            PlanBackupRecord(
                id: plan.id,
                title: plan.title,
                kindRaw: plan.kindRaw,
                categoryRaw: plan.categoryRaw,
                amountModeRaw: plan.amountModeRaw,
                fixedAmount: plan.fixedAmount,
                startDate: plan.startDate,
                recurrenceUnitRaw: plan.recurrenceUnitRaw,
                recurrenceInterval: plan.recurrenceInterval,
                reminderOffsetsRaw: plan.reminderOffsetsRaw,
                reminderHour: plan.reminderHour,
                reminderMinute: plan.reminderMinute,
                isActive: plan.isActive,
                note: plan.note,
                bankCardNumber: plan.bankCardNumber,
                payeeName: plan.payeeName,
                scheduleEffectiveDate: plan.scheduleEffectiveDate,
                scheduleBaseIndex: plan.scheduleBaseIndex,
                statementDay: {
                    guard let day = plan.card?.statementDay,
                          PlanStatementCard.validDays.contains(day) else { return nil }
                    return day
                }(),
                occurrenceLimit: plan.occurrenceLimit,
                dueDaysAfterStatement: plan.dueDaysAfterStatement,
                graceDays: plan.graceDays,
                ownerName: plan.ownerName,
                stoppedAt: plan.stoppedAt,
                stoppedTransitions: plan.stoppedTransitions,
                bills: billsByPlan[plan.id, default: []].map(record(for:))
            )
        }
        let loose = billsByPlan[nil, default: []].map(record(for:))

        let document = BillBackupDocumentModel(
            version: currentVersion,
            exportedAt: now,
            plans: planRecords,
            looseBills: loose
        )
        // 导出也做完整校验；不向用户提供本 App 会拒绝恢复的文件。
        try validateImportDocument(document)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        // 不缩进排版：同样 10 MiB 上限下能多容纳约一倍的账单。
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(document)
        guard data.count <= maximumImportBytes else { throw BackupError.backupTooLarge }
        if let onLegacyPaymentDates {
            func containsLegacyDate(_ bill: BillBackupRecord) -> Bool {
                bill.payments?.contains(where: { $0.legacyPaidAtSeconds != nil }) == true
            }
            if loose.contains(where: containsLegacyDate) || planRecords.contains(where: { $0.bills.contains(where: containsLegacyDate) }) {
                onLegacyPaymentDates()
            }
        }
        return data
    }

    /// 解析并校验备份文件（含版本校验），供导入前预览确认。
    static func decode(
        _ data: Data, systemTimeZone: TimeZone = NSTimeZone.system
    ) throws -> BillBackupDocumentModel {
        guard data.count <= maximumImportBytes else { throw BackupError.backupTooLarge }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var document = try decoder.decode(BillBackupDocumentModel.self, from: data)
        alignDays(in: &document, from: systemTimeZone)
        try validateImportDocument(document)
        return document
    }

    private static func alignDays(in document: inout BillBackupDocumentModel, from system: TimeZone) {
        var uncertain: Set<UUID> = []
        func aligned(_ bills: [BillBackupRecord], loose: Bool = false) -> [BillBackupRecord] {
            bills.map { bill in
                var bill = bill
                let source = BeijingTime.sourceZone(for: bill.billingMonth, fallback: system)
                let manual = loose || (bill.scheduledDueDate.map { bill.dueDate != $0 } ?? bill.isEdited)
                let id = bill.id
                bill.billingMonth = BeijingTime.day(bill.billingMonth, from: source)
                bill.dueDate = BeijingTime.day(
                    bill.dueDate, from: source, manualIn: manual ? system : nil,
                    midnightOnly: manual && !loose && bill.scheduledDueDate != nil && bill.isEdited
                ) { uncertain.insert(id) }
                bill.scheduledDueDate = bill.scheduledDueDate.map {
                    BeijingTime.day($0, from: source, manualIn: loose ? system : nil)
                }
                bill.payments = bill.payments?.map { payment in
                    var payment = payment
                    payment.paidAt = payment.paidAt.map {
                        BeijingTime.day($0, from: source, manualIn: system,
                                        midnightOnly: payment.sourceRaw == PaymentRecordSource.manual.rawValue) {
                            uncertain.insert(id)
                        }
                    }
                    return payment
                }
                return bill
            }
        }
        for index in document.plans.indices {
            let first = document.plans[index].bills.min { $0.billingMonth < $1.billingMonth }
            let source = BeijingTime.sourceZone(for: first?.billingMonth, fallback: system)
            document.plans[index].startDate = BeijingTime.day(document.plans[index].startDate, from: source)
            document.plans[index].scheduleEffectiveDate = document.plans[index].scheduleEffectiveDate.map {
                BeijingTime.day($0, from: source)
            }
            document.plans[index].bills = aligned(document.plans[index].bills)
        }
        document.looseBills = aligned(document.looseBills, loose: true)
        document.uncertainDateBillIDs = uncertain
    }

    /// 合并导入：按 id 补齐缺失的计划与账单（不覆盖已有），返回新增条数。
    /// 保存失败时整体回滚，避免半截数据残留在 ModelContext。
    ///
    /// v1 备份记录没有账期身份（occurrenceIndex/occurrenceKey/scheduledDueDate 及计划的
    /// scheduleBaseIndex/scheduleEffectiveDate），导入时按与 SwiftData 迁移**相同**的 legacy
    /// segment 规则补上，避免落到 reconcile 里用当前规则猜测导致历史账单占用当前 index、后续漏生成。
    @discardableResult
    static func restore(_ document: BillBackupDocumentModel, modelContext: ModelContext) throws -> Int {
        try restoreWithSummary(document, modelContext: modelContext).added
    }

    struct RestoreSummary: Equatable {
        var added = 0
        var existing = 0
        var conflictingOccurrences = 0
        var conflictingPlans = 0
        var outdatedFuture = 0
        var different = 0
        var differentSettings = 0
        var hasUncertainDates = false
        var hasLegacyPaymentDates = false
        var restoredPaymentTargets: [UUID: UUID] = [:]
        var settledPaymentTargets: [Bill] = []
        var restoredPayments: Int { restoredPaymentTargets.count }
    }

    private struct PaymentMerge {
        let local: Bill
        let incoming: BillBackupRecord
        let previousUpdate: Date
    }

    private struct RestorePreparation {
        let planByID: [UUID: BillPlan]
        let existingIndexFloorByPlan: [UUID: Int]
        let skippedPlanIDs: Set<UUID>
        let billIDsToRestore: Set<UUID>
        let paymentMerges: [PaymentMerge]
        let summary: RestoreSummary
    }

    static func preflight(_ document: BillBackupDocumentModel, modelContext: ModelContext) throws -> RestoreSummary {
        try prepareRestore(document, modelContext: modelContext).summary
    }

    /// 检查和实际恢复都按当时的本机数据重新判定，不复用文件选择时的结果。
    private static func prepareRestore(
        _ document: BillBackupDocumentModel, modelContext: ModelContext
    ) throws -> RestorePreparation {
        // 必须整包校验完再触碰 ModelContext，后面的任一非法记录都不能留下前半包数据。
        try validateImportDocument(document)
        let calendar = Calendar.current
        let now = Date()
        let existingPlans = try modelContext.fetch(FetchDescriptor<BillPlan>())
        let planByID = Dictionary(existingPlans.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let existingBills = try modelContext.fetch(FetchDescriptor<Bill>())
        let existingBillByID = Dictionary(existingBills.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let existingBillIDs = Set(existingBillByID.keys)
        let existingOccurrenceKeys = Set(existingBills.map(\.occurrenceKey))
        let existingPaymentIDs = Set(try modelContext.fetch(FetchDescriptor<PaymentRecord>()).map(\.id))
        // 各计划已有 V2 账单的最小 occurrenceIndex：导入到已存在计划时，负 index 段从它之下继续。
        var existingIndexFloorByPlan: [UUID: Int] = [:]
        var existingByDay: [UUID: [Date: [Bill]]] = [:]
        for bill in existingBills {
            guard let planID = bill.plan?.id else { continue }
            existingIndexFloorByPlan[planID] = min(existingIndexFloorByPlan[planID] ?? 0, bill.occurrenceIndex)
            let due = calendar.startOfDay(for: bill.dueDate)
            let scheduled = calendar.startOfDay(for: bill.scheduledDueDate)
            existingByDay[planID, default: [:]][due, default: []].append(bill)
            if scheduled != due { existingByDay[planID, default: [:]][scheduled, default: []].append(bill) }
        }
        try validateLegacyOccurrenceDateConflicts(
            in: document,
            existingPlans: planByID,
            existingByDay: existingByDay,
            existingBillIDs: existingBillIDs,
            calendar: calendar
        )
        try validateGenerationBudget(
            in: document,
            excludingPlanIDs: Set(existingPlans.map(\.id)),
            existingBillIDs: existingBillIDs,
            existingOccurrenceKeys: existingOccurrenceKeys,
            now: now,
            calendar: calendar
        )
        let today = calendar.startOfDay(for: now)
        let backupDay = calendar.startOfDay(for: document.exportedAt)
        var transitionIndexes: [UUID: [Date: Int]] = [:]
        var transitionDates: [UUID: [Int: Date]] = [:]
        for plan in existingPlans {
            for transition in plan.stoppedTransitions ?? [] {
                let date = calendar.startOfDay(for: transition.scheduledDate)
                transitionIndexes[plan.id, default: [:]][date] = transition.index
                transitionDates[plan.id, default: [:]][transition.index] = date
            }
        }
        var summary = RestoreSummary()
        var billIDsToRestore = Set<UUID>()
        var skippedPlanIDs = Set<UUID>()
        var paymentMerges: [PaymentMerge] = []
        func ambiguous(_ date: Date) -> Bool {
            date.timeIntervalSinceReferenceDate > 0 && calendar.component(.hour, from: date) >= 18
                && date.timeIntervalSince1970.truncatingRemainder(dividingBy: 900) == 0
        }
        func conflictsWithLocalDate(_ bill: BillBackupRecord, plan: BillPlan) -> Bool {
            func conflicts(on day: Date) -> Bool {
                if existingByDay[plan.id]?[day] != nil { return true }
                if let reserved = transitionIndexes[plan.id]?[day] { return reserved != bill.occurrenceIndex }
                guard let index = bill.occurrenceIndex,
                      let localIndex = currentPlanOccurrenceIndex(on: day, plan: plan, calendar: calendar, includingStopped: true),
                      localIndex != index else { return false }
                return !existingOccurrenceKeys.contains(Bill.occurrenceKey(planID: plan.id, index: localIndex))
            }
            let day = calendar.startOfDay(for: bill.dueDate)
            let scheduled = calendar.startOfDay(for: bill.scheduledDueDate ?? bill.dueDate)
            if let index = bill.occurrenceIndex, let reserved = transitionDates[plan.id]?[index], reserved != scheduled {
                return true
            }
            let baseIndex = plan.scheduleBaseIndex
            if let index = bill.occurrenceIndex, index >= baseIndex,
               index < (plan.occurrenceLimit ?? Int.max),
               plan.recurrenceUnit != .none || index == baseIndex {
                let rule = plan.recurrenceRule
                guard let first = RecurrenceCalculator.firstOccurrenceIndex(
                    rule: rule, onOrAfter: max(rule.startDate, plan.scheduleEffectiveDate), calendar: calendar
                ), let expected = RecurrenceCalculator.occurrence(
                    rule: rule, index: first + (index - baseIndex), calendar: calendar
                ), calendar.isDate(expected.scheduledDate, inSameDayAs: scheduled) else { return true }
            }
            return conflicts(on: day) || (day != scheduled && conflicts(on: scheduled))
        }
        func historyThrough(_ plan: BillPlan) -> Date {
            guard !plan.isActive else { return today }
            return plan.stoppedAt.map(calendar.startOfDay(for:)) ?? min(today, backupDay)
        }
        func consider(
            _ bill: BillBackupRecord, plan: BillPlan?, loose: Bool = false, uniqueIncomingDay: Bool = false
        ) throws {
            if let local = existingBillByID[bill.id] {
                if isDifferent(bill, from: local, calendar: calendar) { summary.different += 1 } else { summary.existing += 1 }
            } else if bill.occurrenceKey.map(existingOccurrenceKeys.contains) == true {
                summary.conflictingOccurrences += 1
            } else if let plan, isOutdatedFuture(bill, plan: plan, today: historyThrough(plan), calendar: calendar) {
                summary.outdatedFuture += 1
            } else if let plan, conflictsWithLocalDate(bill, plan: plan) {
                let day = calendar.startOfDay(for: bill.dueDate)
                guard uniqueIncomingDay, let matches = existingByDay[plan.id]?[day], matches.count == 1,
                      let local = matches.first, let index = bill.occurrenceIndex,
                      index >= 0, local.occurrenceIndex >= 0, index != local.occurrenceIndex,
                      transitionDates[plan.id]?[index] == nil,
                      let scheduled = bill.scheduledDueDate,
                      calendar.isDate(scheduled, inSameDayAs: day),
                      calendar.isDate(local.scheduledDueDate, inSameDayAs: day),
                      calendar.isDate(local.dueDate, inSameDayAs: day),
                      let payments = bill.payments, !payments.isEmpty else {
                    summary.conflictingOccurrences += 1
                    return
                }
                if !isDifferent(bill, from: local, calendar: calendar),
                   Set(payments.map(\.id)) == Set(local.payments.map(\.id)) {
                    summary.existing += 1
                } else if !document.uncertainDateBillIDs.contains(bill.id), canRestorePayments(
                    from: bill, to: local, existingPaymentIDs: existingPaymentIDs, today: today, calendar: calendar
                ) {
                    paymentMerges.append(PaymentMerge(local: local, incoming: bill, previousUpdate: local.updatedAt))
                    for payment in payments { summary.restoredPaymentTargets[payment.id] = local.id }
                    if bill.amount == bill.paidAmount { summary.settledPaymentTargets.append(local) }
                    summary.added += payments.count
                } else {
                    summary.conflictingOccurrences += 1
                }
            } else {
                guard (bill.payments ?? []).allSatisfy({ !existingPaymentIDs.contains($0.id) }) else {
                    throw BackupError.duplicateIdentifier
                }
                billIDsToRestore.insert(bill.id)
                summary.added += 1
                if bill.payments?.contains(where: { $0.legacyPaidAtSeconds != nil }) == true {
                    summary.hasLegacyPaymentDates = true
                }
                if !summary.hasUncertainDates {
                    summary.hasUncertainDates = document.uncertainDateBillIDs.contains(bill.id)
                        || ((loose || bill.dueDate != bill.scheduledDueDate) && ambiguous(bill.dueDate))
                        || bill.payments?.contains { $0.paidAt.map(ambiguous) == true } == true
                }
            }
        }
        for record in document.plans {
            let existing = planByID[record.id]
            if let existing {
                if isDifferent(record, from: existing, calendar: calendar) {
                    summary.differentSettings += 1
                } else {
                    summary.existing += 1
                }
            } else if record.bills.contains(where: {
                !shouldRestore($0, existingBillIDs: existingBillIDs, existingOccurrenceKeys: existingOccurrenceKeys)
            }) {
                skippedPlanIDs.insert(record.id)
                summary.conflictingPlans += 1
                continue
            } else {
                summary.added += 1
            }
            var dayCounts: [Date: Int] = [:]
            if existing != nil, record.bills.contains(where: { $0.paidAmount > 0 }) {
                for bill in record.bills {
                    let due = calendar.startOfDay(for: bill.dueDate)
                    let scheduled = calendar.startOfDay(for: bill.scheduledDueDate ?? bill.dueDate)
                    dayCounts[due, default: 0] += 1
                    if scheduled != due { dayCounts[scheduled, default: 0] += 1 }
                }
            }
            for bill in record.bills {
                try consider(bill, plan: existing, uniqueIncomingDay: dayCounts[calendar.startOfDay(for: bill.dueDate)] == 1)
            }
        }
        for bill in document.looseBills { try consider(bill, plan: nil, loose: true) }
        return RestorePreparation(
            planByID: planByID, existingIndexFloorByPlan: existingIndexFloorByPlan,
            skippedPlanIDs: skippedPlanIDs, billIDsToRestore: billIDsToRestore, paymentMerges: paymentMerges, summary: summary
        )
    }

    private static func canRestorePayments(
        from record: BillBackupRecord, to local: Bill, existingPaymentIDs: Set<UUID>, today: Date, calendar: Calendar
    ) -> Bool {
        guard !local.isEdited, !local.isSkipped, !local.amountPending, !local.isReminderItem, local.isOpen,
              local.paidAmount == 0, local.payments.isEmpty, local.completedAt == nil, local.minimumPayment == nil,
              !record.isSkipped, !record.amountPending, record.completedAt == nil, record.minimumPayment == nil,
              record.amount == local.amount, record.paidAmount > 0, record.categoryRaw == local.categoryRaw,
              record.title == local.title, record.note == local.note,
              calendar.isDate(record.billingMonth, equalTo: local.billingMonth, toGranularity: .month),
              let payments = record.payments else { return false }
        return payments.allSatisfy { payment in
            guard !existingPaymentIDs.contains(payment.id), payment.sourceRaw == PaymentRecordSource.manual.rawValue,
                  let date = payment.paidAt else { return false }
            return calendar.startOfDay(for: date) <= today
        }
    }

    private static func isDifferent(_ record: PlanBackupRecord, from plan: BillPlan, calendar: Calendar) -> Bool {
        let offsets = record.reminderOffsetsRaw.split(separator: ",").compactMap { Int($0) }
        return record.reminderHour != plan.reminderHour
            || record.reminderMinute != plan.reminderMinute
            || Set(offsets + [0]) != Set(plan.reminderOffsets + [0])
            || record.isActive != plan.isActive
            || record.stoppedAt.map(calendar.startOfDay(for:)) != plan.stoppedAt.map(calendar.startOfDay(for:))
            || record.stoppedTransitions != plan.stoppedTransitions
            || record.recurrenceUnitRaw != plan.recurrenceUnitRaw
            || record.recurrenceInterval != plan.recurrenceInterval
            || record.occurrenceLimit != plan.occurrenceLimit
            || record.statementDay != plan.card?.statementDay
            || record.dueDaysAfterStatement != plan.dueDaysAfterStatement
            || !calendar.isDate(record.startDate, inSameDayAs: plan.startDate)
            || record.amountModeRaw != plan.amountModeRaw
            || record.fixedAmount != plan.fixedAmount
            || record.categoryRaw != plan.categoryRaw
            || record.title != plan.title
            || record.note != plan.note
            || record.payeeName != plan.payeeName
            || record.bankCardNumber != plan.bankCardNumber
    }

    private static func isDifferent(_ record: BillBackupRecord, from bill: Bill, calendar: Calendar) -> Bool {
        if record.amount != bill.amount
            || record.paidAmount != bill.paidAmount
            || record.amountPending != bill.amountPending
            || record.minimumPayment != bill.minimumPayment
            || !calendar.isDate(record.dueDate, inSameDayAs: bill.dueDate)
            || !calendar.isDate(record.billingMonth, equalTo: bill.billingMonth, toGranularity: .month)
            || record.title != (bill.title ?? (bill.plan == nil ? bill.displayName : nil))
            || record.categoryRaw != bill.categoryRaw
            || record.note != bill.note
            || record.isSkipped != bill.isSkipped
            || record.completedAt.map(calendar.startOfDay(for:)) != bill.completedAt.map(calendar.startOfDay(for:)) {
            return true
        }
        let incoming = (record.payments ?? []).filter { $0.paidAt != nil || $0.note != nil || $0.voidedAt != nil }
        let local = bill.payments.filter { $0.paidAt != nil || $0.note != nil || $0.isVoided }
        guard incoming.count == local.count else { return true }
        guard !incoming.isEmpty else { return false }
        let byID = Dictionary(local.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return incoming.contains { payment in
            guard let saved = byID[payment.id] else { return true }
            return payment.amount != saved.amount || payment.note != saved.note
                || payment.paidAt.map(calendar.startOfDay(for:)) != saved.paidAt.map(calendar.startOfDay(for:))
                || (payment.voidedAt != nil) != saved.isVoided
        }
    }

    static func restoreWithSummary(
        _ document: BillBackupDocumentModel, modelContext: ModelContext,
        confirmedPaymentTargets: [UUID: UUID]? = nil, save: (() throws -> Void)? = nil
    ) throws -> RestoreSummary {
        let prepared = try prepareRestore(document, modelContext: modelContext)
        if let confirmedPaymentTargets, confirmedPaymentTargets != prepared.summary.restoredPaymentTargets {
            throw BackupError.changedPaymentTargets
        }
        guard prepared.summary.added > 0 else { return prepared.summary }
        // 只有 v1 缺账期身份；v2 已有合法 occurrenceKey，升到 v3 后绝不能被误当 v1 重编。
        let needsLegacyScheduleNormalization = document.version == 1
        let needsPaymentBackfill = document.version < 3
        var priorTransitions: [UUID: [StoppedTransition]] = [:]

        for record in document.plans where !prepared.skippedPlanIDs.contains(record.id) {
            let plan: BillPlan
            let planIsNew: Bool
            if let existing = prepared.planByID[record.id] {
                plan = existing
                planIsNew = false
            } else {
                plan = makePlan(from: record)
                modelContext.insert(plan)
                PlanStatementCard.apply(
                    to: plan,
                    statementDay: record.statementDay,
                    context: modelContext
                )
                planIsNew = true
            }
            var imported: [Bill] = []
            for billRecord in record.bills where prepared.billIDsToRestore.contains(billRecord.id) {
                let bill = makeBill(
                    from: billRecord,
                    plan: plan,
                    usePaymentLedgerTotal: !needsPaymentBackfill
                )
                modelContext.insert(bill)
                insertPaymentRecords(
                    from: billRecord,
                    for: bill,
                    needsBackfill: needsPaymentBackfill,
                    importedAt: document.exportedAt,
                    modelContext: modelContext
                )
                imported.append(bill)
            }
            if needsLegacyScheduleNormalization, !imported.isEmpty {
                normalizeLegacyImport(
                    imported,
                    plan: plan,
                    planIsNew: planIsNew,
                    existingIndexFloor: prepared.existingIndexFloorByPlan[record.id] ?? 0,
                    calendar: .current
                )
            }
            if !planIsNew, !imported.isEmpty, let transitions = plan.stoppedTransitions {
                let importedDates = Dictionary(uniqueKeysWithValues: imported.map {
                    ($0.occurrenceIndex, Calendar.current.startOfDay(for: $0.scheduledDueDate))
                })
                let remaining = transitions.filter { importedDates[$0.index] != Calendar.current.startOfDay(for: $0.scheduledDate) }
                if remaining.count != transitions.count {
                    priorTransitions[plan.id] = transitions
                    plan.stoppedTransitions = remaining.isEmpty ? nil : remaining
                }
            }
        }

        for billRecord in document.looseBills where prepared.billIDsToRestore.contains(billRecord.id) {
            let bill = makeBill(
                from: billRecord,
                plan: nil,
                usePaymentLedgerTotal: !needsPaymentBackfill
            )
            modelContext.insert(bill)
            insertPaymentRecords(
                from: billRecord,
                for: bill,
                needsBackfill: needsPaymentBackfill,
                importedAt: document.exportedAt,
                modelContext: modelContext
            )
        }

        do {
            for merge in prepared.paymentMerges {
                insertPaymentRecords(
                    from: merge.incoming, for: merge.local, needsBackfill: false,
                    importedAt: document.exportedAt, modelContext: modelContext
                )
                let paid = PaymentRecordCoordinator.activeTotal(for: merge.local)
                guard paid == merge.incoming.paidAmount else { throw BackupError.paymentLedgerMismatch(merge.local.id) }
                merge.local.paidAmount = paid
                merge.local.isEdited = true
                merge.local.updatedAt = max(Date(), merge.previousUpdate.addingTimeInterval(0.001))
            }
            if let save { try save() } else { try modelContext.save() }
        } catch {
            modelContext.rollback()
            for merge in prepared.paymentMerges {
                let local = merge.local
                if local.paidAmount != 0 { local.paidAmount = 0 }
                if local.isEdited { local.isEdited = false }
                if local.updatedAt != merge.previousUpdate { local.updatedAt = merge.previousUpdate }
                if !local.payments.isEmpty {
                    local.payments.removeAll { prepared.summary.restoredPaymentTargets[$0.id] == local.id }
                }
            }
            for (id, transitions) in priorTransitions {
                if let plan = prepared.planByID[id], plan.stoppedTransitions != transitions {
                    plan.stoppedTransitions = transitions
                }
            }
            throw error
        }
        return prepared.summary
    }

    /// 给本次导入的 v1 账单套用 legacy segment 身份。全新计划建立正式 segment；导入到已存在
    /// V2 计划的记录用不阻塞的负 index 身份，且不改动该计划已有的 schedule segment。
    private static func normalizeLegacyImport(
        _ bills: [Bill],
        plan: BillPlan,
        planIsNew: Bool,
        existingIndexFloor: Int,
        calendar: Calendar
    ) {
        let assignments: [LegacyScheduleSegment.Assignment]
        if planIsNew {
            let segment = LegacyScheduleSegment.freshSegment(
                planID: plan.id,
                planStartDate: plan.startDate,
                bills: bills.map { ($0.id, $0.dueDate) },
                calendar: calendar
            )
            assignments = segment.assignments
            plan.scheduleBaseIndex = segment.baseIndex
            plan.scheduleEffectiveDate = segment.effectiveDate
        } else {
            assignments = LegacyScheduleSegment.nonBlockingIdentities(
                planID: plan.id,
                bills: bills.map { ($0.id, $0.dueDate) },
                existingIndexFloor: existingIndexFloor,
                calendar: calendar
            )
        }
        let identityByID = Dictionary(uniqueKeysWithValues: assignments.map { ($0.id, $0.identity) })
        for bill in bills {
            guard let identity = identityByID[bill.id] else { continue }
            bill.occurrenceIndex = identity.occurrenceIndex
            bill.scheduledDueDate = identity.scheduledDueDate
            bill.occurrenceKey = identity.occurrenceKey
        }
    }

    private static func record(for bill: Bill) -> BillBackupRecord {
        // 旧版「仅卡片」账单（无 title、无 plan）名称完全来自 card；备份不含 CreditCard，
        // 故把 displayName 落进 title，避免换机恢复后卡片关联丢失、名称退化成「账单」。
        let isLoose = bill.plan == nil
        let resolvedTitle = bill.title ?? (isLoose ? bill.displayName : nil)
        var payments = bill.payments
            .sorted { lhs, rhs in
                if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
                return lhs.id.uuidString < rhs.id.uuidString
            }
            .map(paymentRecord(for:))
        let unrecorded = payments.reduce(bill.paidAmount) { $1.voidedAt == nil ? $0 - $1.amount : $0 }
        if unrecorded > 0 {
            payments.append(PaymentBackupRecord(
                id: UUID(), amount: unrecorded, sourceRaw: PaymentRecordSource.migratedAggregate.rawValue,
                createdAt: bill.updatedAt, updatedAt: bill.updatedAt
            ))
        }
        return BillBackupRecord(
            id: bill.id,
            billingMonth: bill.billingMonth,
            amount: bill.amount,
            paidAmount: bill.paidAmount,
            dueDate: bill.dueDate,
            note: bill.note,
            title: resolvedTitle,
            categoryRaw: bill.categoryRaw,
            amountPending: bill.amountPending,
            isEdited: bill.isEdited,
            isSkipped: bill.isSkipped,
            occurrenceIndex: isLoose ? -1 : bill.occurrenceIndex,
            scheduledDueDate: bill.scheduledDueDate,
            occurrenceKey: isLoose ? Bill.legacyOccurrenceKey(id: bill.id) : bill.occurrenceKey,
            createdAt: bill.createdAt,
            updatedAt: bill.updatedAt,
            payments: payments,
            minimumPayment: bill.minimumPayment,
            completedAt: bill.completedAt
        )
    }

    private static func hasLegacyPaymentDate(_ payment: PaymentRecord) -> Bool {
        guard payment.sourceRaw == PaymentRecordSource.manual.rawValue, let date = payment.paidAt else { return false }
        return date >= Date.distantPast && date < firstPaymentDay
    }

    private static func paymentRecord(for payment: PaymentRecord) -> PaymentBackupRecord {
        var record = PaymentBackupRecord(
            id: payment.id,
            amount: payment.amount,
            paidAt: payment.paidAt,
            note: payment.note,
            sourceRaw: payment.sourceRaw,
            voidedAt: payment.voidedAt,
            createdAt: payment.createdAt,
            updatedAt: payment.updatedAt
        )
        if hasLegacyPaymentDate(payment) {
            record.legacyPaidAtSeconds = payment.paidAt?.timeIntervalSince1970
            record.paidAt = nil
            record.sourceRaw = PaymentRecordSource.migratedAggregate.rawValue
        } else if let date = payment.paidAt, date >= firstPaymentDay, date < earliestAllowedDate {
            record.paidAt = earliestAllowedDate
        }
        return record
    }

    private static func makePlan(from record: PlanBackupRecord) -> BillPlan {
        let offsets = record.reminderOffsetsRaw
            .split(separator: ",")
            .compactMap { Int($0) }
        return BillPlan(
            id: record.id,
            title: record.title,
            kind: BillKind(rawValue: record.kindRaw)!,
            category: BillCategory(rawValue: record.categoryRaw)!,
            amountMode: AmountMode(rawValue: record.amountModeRaw)!,
            fixedAmount: record.fixedAmount,
            startDate: record.startDate,
            recurrenceUnit: RecurrenceUnit(rawValue: record.recurrenceUnitRaw)!,
            recurrenceInterval: record.recurrenceInterval,
            reminderOffsets: offsets,
            reminderHour: record.reminderHour,
            reminderMinute: record.reminderMinute,
            isActive: record.isActive,
            note: record.note,
            bankCardNumber: record.bankCardNumber,
            payeeName: record.payeeName,
            scheduleEffectiveDate: record.scheduleEffectiveDate,
            scheduleBaseIndex: record.scheduleBaseIndex ?? 0,
            occurrenceLimit: record.occurrenceLimit,
            dueDaysAfterStatement: record.dueDaysAfterStatement,
            graceDays: record.graceDays,
            ownerName: record.ownerName,
            stoppedAt: record.stoppedAt,
            stoppedTransitions: record.stoppedTransitions
        )
    }

    private static func makeBill(
        from record: BillBackupRecord,
        plan: BillPlan?,
        usePaymentLedgerTotal: Bool
    ) -> Bill {
        Bill(
            id: record.id,
            billingMonth: record.billingMonth,
            amount: record.amount,
            paidAmount: usePaymentLedgerTotal ? activePaymentTotal(in: record) : record.paidAmount,
            dueDate: record.dueDate,
            note: record.note,
            title: record.title,
            category: BillCategory(rawValue: record.categoryRaw)!,
            amountPending: record.amountPending,
            isEdited: record.isEdited,
            isSkipped: record.isSkipped,
            occurrenceIndex: record.occurrenceIndex ?? -1,
            scheduledDueDate: record.scheduledDueDate,
            occurrenceKey: record.occurrenceKey,
            createdAt: record.createdAt ?? Date(),
            updatedAt: record.updatedAt,
            plan: plan,
            card: plan?.card,
            minimumPayment: record.minimumPayment,
            completedAt: record.completedAt
        )
    }

    private static func insertPaymentRecords(
        from record: BillBackupRecord,
        for bill: Bill,
        needsBackfill: Bool,
        importedAt: Date,
        modelContext: ModelContext
    ) {
        if needsBackfill {
            guard record.paidAmount > 0 else { return }
            modelContext.insert(PaymentRecord(
                amount: record.paidAmount,
                paidAt: nil,
                source: .migratedAggregate,
                createdAt: importedAt,
                updatedAt: importedAt,
                bill: bill
            ))
            return
        }

        for payment in record.payments ?? [] {
            modelContext.insert(PaymentRecord(
                id: payment.id,
                amount: payment.amount,
                paidAt: payment.paidAt,
                note: payment.note,
                source: PaymentRecordSource(rawValue: payment.sourceRaw)!,
                voidedAt: payment.voidedAt,
                createdAt: payment.createdAt,
                updatedAt: payment.updatedAt,
                bill: bill
            ))
        }
    }

    private static func validateImportDocument(_ document: BillBackupDocumentModel) throws {
        guard (1...currentVersion).contains(document.version) else {
            throw BackupError.unsupportedVersion(document.version)
        }
        guard isAllowedDate(document.exportedAt) else { throw BackupError.invalidContent }
        try validateRecordCounts(in: document)

        var planIDs: Set<UUID> = []
        var billIDs: Set<UUID> = []
        var paymentIDs: Set<UUID> = []
        var occurrenceKeys: Set<String> = []

        for plan in document.plans {
            guard planIDs.insert(plan.id).inserted else { throw BackupError.duplicateIdentifier }
            try validate(plan, version: document.version)
            for bill in plan.bills {
                try registerAndValidate(
                    bill,
                    planID: plan.id,
                    version: document.version,
                    billIDs: &billIDs,
                    paymentIDs: &paymentIDs,
                    occurrenceKeys: &occurrenceKeys
                )
            }
            try validateStoppedSchedule(plan, version: document.version)
        }
        for bill in document.looseBills {
            try registerAndValidate(
                bill,
                planID: nil,
                version: document.version,
                billIDs: &billIDs,
                paymentIDs: &paymentIDs,
                occurrenceKeys: &occurrenceKeys
            )
        }
        try validatePaymentLedgers(in: document)
    }

    private static func validateRecordCounts(in document: BillBackupDocumentModel) throws {
        guard document.plans.count <= maximumPlanCount,
              document.looseBills.count <= maximumBillCount else {
            throw BackupError.tooManyRecords
        }
        var billCount = document.looseBills.count
        var paymentCount = 0
        for plan in document.plans {
            let transitionCount = plan.stoppedTransitions?.count ?? 0
            guard transitionCount <= BillPlanCoordinator.maximumNewOccurrencesPerPlan,
                  plan.bills.count <= maximumBillCount - billCount - transitionCount else {
                throw BackupError.tooManyRecords
            }
            billCount += plan.bills.count + transitionCount
            for bill in plan.bills {
                let count = bill.payments?.count ?? 0
                guard count <= maximumPaymentCount - paymentCount else {
                    throw BackupError.tooManyRecords
                }
                paymentCount += count
            }
        }
        for bill in document.looseBills {
            let count = bill.payments?.count ?? 0
            guard count <= maximumPaymentCount - paymentCount else {
                throw BackupError.tooManyRecords
            }
            paymentCount += count
        }
    }

    /// v1 没有账期身份。合并到已有计划时，不能把同日的不同 UUID 当成两笔账期：
    /// 金额和流水可能不同，静默跳过或合并都会丢账，故整包拒绝。
    private static func validateLegacyOccurrenceDateConflicts(
        in document: BillBackupDocumentModel,
        existingPlans: [UUID: BillPlan],
        existingByDay: [UUID: [Date: [Bill]]],
        existingBillIDs: Set<UUID>,
        calendar: Calendar
    ) throws {
        guard document.version == 1 else { return }

        for record in document.plans {
            guard let plan = existingPlans[record.id] else { continue }
            var occupiedDates = Set(existingByDay[record.id, default: [:]].keys)
            for bill in record.bills where !existingBillIDs.contains(bill.id) {
                let day = calendar.startOfDay(for: bill.dueDate)
                // 一次性计划尚无账期时，导入其唯一旧账期不会再生成第二笔。
                if occupiedDates.contains(day)
                    || (plan.recurrenceUnit != .none && currentPlanOccurrenceIndex(on: day, plan: plan, calendar: calendar) != nil) {
                    throw BackupError.legacyOccurrenceDateConflict
                }
                occupiedDates.insert(day)
            }
        }
    }

    /// 本机计划优先。已操作账期（含撤销流水）和历史欠款不能按当前规则筛掉。
    private static func isOutdatedFuture(
        _ bill: BillBackupRecord, plan: BillPlan, today: Date, calendar: Calendar
    ) -> Bool {
        let day = calendar.startOfDay(for: bill.scheduledDueDate ?? bill.dueDate)
        guard day > today, !bill.isEdited, !bill.isSkipped, bill.paidAmount == 0,
              bill.payments?.isEmpty != false, bill.completedAt == nil, bill.minimumPayment == nil else {
            return false
        }
        // 尚无序号的 v1 先核对本机规则，防止把停用或缩期移除的账单重新分配为独立账期。
        guard let index = bill.occurrenceIndex else {
            guard !plan.isActive || plan.occurrenceLimit != nil,
                  let next = RecurrenceCalculator.nextOccurrence(rule: plan.recurrenceRule, onOrAfter: day, calendar: calendar),
                  calendar.isDate(next, inSameDayAs: day) else { return false }
            return currentPlanOccurrenceIndex(on: day, plan: plan, calendar: calendar) == nil
        }
        guard index >= 0 else { return false }
        let pending = plan.amountMode == .perOccurrence && plan.category != .reminder
        return bill.categoryRaw != plan.categoryRaw || bill.amountPending != pending
            || bill.amount != (plan.fixedAmount ?? 0)
            || currentPlanOccurrenceIndex(on: day, plan: plan, calendar: calendar) != index
    }

    static func currentPlanOccurrenceIndex(
        on date: Date, plan: BillPlan, calendar: Calendar, includingStopped: Bool = false
    ) -> Int? {
        guard plan.isActive || includingStopped else { return nil }
        let day = calendar.startOfDay(for: date)
        let effectiveDate = max(plan.startDate, plan.scheduleEffectiveDate)
        let effectiveDay = calendar.startOfDay(for: effectiveDate)
        guard day >= effectiveDay,
              let firstSourceIndex = RecurrenceCalculator.firstOccurrenceIndex(
                rule: plan.recurrenceRule,
                onOrAfter: effectiveDate,
                calendar: calendar
              ),
              let sourceIndex = RecurrenceCalculator.firstOccurrenceIndex(
                rule: plan.recurrenceRule,
                onOrAfter: day,
                calendar: calendar
              ),
              let occurrence = RecurrenceCalculator.occurrence(
                rule: plan.recurrenceRule,
                index: sourceIndex,
                calendar: calendar
              ),
              calendar.isDate(occurrence.scheduledDate, inSameDayAs: day) else {
            return nil
        }
        let occurrenceIndex = plan.scheduleBaseIndex + sourceIndex - firstSourceIndex
        guard occurrenceIndex >= 0, occurrenceIndex < (plan.occurrenceLimit ?? Int.max) else { return nil }
        return occurrenceIndex
    }

    private static func validateGenerationBudget(
        in document: BillBackupDocumentModel,
        excludingPlanIDs: Set<UUID>,
        existingBillIDs: Set<UUID>,
        existingOccurrenceKeys: Set<String>,
        now: Date,
        calendar: Calendar
    ) throws {
        let today = calendar.startOfDay(for: now)
        struct GenerationCandidate {
            let planID: UUID
            let rule: RecurrenceRule
            let scheduleEffectiveDate: Date
            let scheduleBaseIndex: Int
            let occurrenceLimit: Int?
            let existingIndexes: Set<Int>
        }
        var candidates: [GenerationCandidate] = []
        for record in document.plans where record.isActive && !excludingPlanIDs.contains(record.id) {
            let restoredBills = record.bills.filter {
                shouldRestore(
                    $0,
                    existingBillIDs: existingBillIDs,
                    existingOccurrenceKeys: existingOccurrenceKeys
                )
            }
            let unit = RecurrenceUnit(rawValue: record.recurrenceUnitRaw) ?? .none
            let rule = RecurrenceRule(
                startDate: record.startDate,
                unit: unit,
                interval: max(1, record.recurrenceInterval),
                statementOffset: {
                    guard unit == .month, let day = record.statementDay,
                          let days = record.dueDaysAfterStatement else { return nil }
                    return RecurrenceRule.StatementOffset(statementDay: day, days: days)
                }()
            )
            let scheduleEffectiveDate: Date
            let scheduleBaseIndex: Int
            let existingIndexes: Set<Int>
            if document.version == 1 {
                let segment = LegacyScheduleSegment.freshSegment(
                    planID: record.id,
                    planStartDate: record.startDate,
                    bills: restoredBills.map { ($0.id, $0.dueDate) },
                    calendar: calendar
                )
                scheduleEffectiveDate = segment.effectiveDate
                scheduleBaseIndex = segment.baseIndex
                existingIndexes = Set(segment.assignments.map(\.identity.occurrenceIndex))
            } else {
                scheduleEffectiveDate = record.scheduleEffectiveDate ?? record.startDate
                scheduleBaseIndex = record.scheduleBaseIndex ?? 0
                existingIndexes = Set(restoredBills.compactMap(\.occurrenceIndex))
            }

            candidates.append(GenerationCandidate(
                planID: record.id,
                rule: rule,
                scheduleEffectiveDate: scheduleEffectiveDate,
                scheduleBaseIndex: scheduleBaseIndex,
                occurrenceLimit: record.occurrenceLimit,
                existingIndexes: existingIndexes
            ))
        }

        // 先保留旧版本的“历史 + 最近未来一期”预算，再用余量扩展前瞻；
        // 这样已有可恢复备份不会因新体验功能被拒绝。
        var baselineTotal = 0
        var baselineByPlan: [UUID: BillPlanCoordinator.GenerationProjection] = [:]
        for candidate in candidates {
            do {
                guard let projection = try BillPlanCoordinator.generationProjection(
                    planID: candidate.planID,
                    rule: candidate.rule,
                    scheduleEffectiveDate: candidate.scheduleEffectiveDate,
                    scheduleBaseIndex: candidate.scheduleBaseIndex,
                    occurrenceLimit: candidate.occurrenceLimit,
                    existingOccurrenceIndexes: candidate.existingIndexes,
                    today: today,
                    calendar: calendar,
                    futureOccurrenceCount: 1
                ) else { continue }
                let (nextTotal, overflow) = baselineTotal.addingReportingOverflow(projection.missingCount)
                guard !overflow,
                      projection.missingCount <= BillPlanCoordinator.maximumNewOccurrencesPerPlan,
                      nextTotal <= BillPlanCoordinator.maximumNewOccurrencesPerOperation else {
                    throw BackupError.tooManyGeneratedOccurrences
                }
                baselineTotal = nextTotal
                baselineByPlan[candidate.planID] = projection
            } catch is ScheduleIntegrityError {
                throw BackupError.tooManyGeneratedOccurrences
            }
        }

        var remainingFutureBudget = BillPlanCoordinator.maximumNewOccurrencesPerOperation - baselineTotal
        for candidate in candidates.sorted(by: { $0.planID.uuidString < $1.planID.uuidString }) {
            guard let baseline = baselineByPlan[candidate.planID] else { continue }
            do {
                let maximumMissing = min(
                    BillPlanCoordinator.maximumNewOccurrencesPerPlan,
                    baseline.missingCount + remainingFutureBudget
                )
                guard let projection = try BillPlanCoordinator.bestEffortFutureProjection(
                    planID: candidate.planID,
                    rule: candidate.rule,
                    scheduleEffectiveDate: candidate.scheduleEffectiveDate,
                    scheduleBaseIndex: candidate.scheduleBaseIndex,
                    occurrenceLimit: candidate.occurrenceLimit,
                    existingOccurrenceIndexes: candidate.existingIndexes,
                    today: today,
                    calendar: calendar,
                    maximumMissingCount: maximumMissing
                ) else { continue }
                remainingFutureBudget -= projection.missingCount - baseline.missingCount
            } catch is ScheduleIntegrityError {
                throw BackupError.tooManyGeneratedOccurrences
            }
        }
    }

    private static func shouldRestore(
        _ record: BillBackupRecord,
        existingBillIDs: Set<UUID>,
        existingOccurrenceKeys: Set<String>
    ) -> Bool {
        !existingBillIDs.contains(record.id)
            && record.occurrenceKey.map { !existingOccurrenceKeys.contains($0) } != false
    }

    private static func validate(_ record: PlanBackupRecord, version: Int) throws {
        let hasValidStatementDay = record.statementDay.map {
            PlanStatementCard.validDays.contains($0)
        } ?? true
        guard BillKind(rawValue: record.kindRaw) != nil,
              let category = BillCategory(rawValue: record.categoryRaw),
              let amountMode = AmountMode(rawValue: record.amountModeRaw),
              let recurrenceUnit = RecurrenceUnit(rawValue: record.recurrenceUnitRaw),
              hasValidStatementDay,
              isAllowedDate(record.startDate),
              (1...999).contains(record.recurrenceInterval),
              recurrenceUnit != .none || record.recurrenceInterval == 1,
              (0...23).contains(record.reminderHour),
              (0...59).contains(record.reminderMinute),
              validReminderOffsets(record.reminderOffsetsRaw) else {
            throw BackupError.invalidContent
        }
        if let limit = record.occurrenceLimit {
            guard version >= 4, recurrenceUnit != .none,
                  PlanOccurrenceLimit.allowedRange.contains(limit) else {
                throw BackupError.invalidContent
            }
        }
        if record.dueDaysAfterStatement != nil || record.graceDays != nil || record.ownerName != nil {
            guard version >= 5 else { throw BackupError.invalidContent }
        }
        if let days = record.dueDaysAfterStatement {
            guard PlanRepaymentRules.dueDaysAfterStatementRange.contains(days),
                  recurrenceUnit == .month else { throw BackupError.invalidContent }
        }
        if let grace = record.graceDays {
            guard PlanRepaymentRules.graceDaysRange.contains(grace) else { throw BackupError.invalidContent }
        }
        if let owner = record.ownerName {
            guard !owner.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  owner.count <= PlanRepaymentRules.ownerNameMaxLength else { throw BackupError.invalidContent }
        }

        if amountMode == .fixed {
            guard let amount = record.fixedAmount, isAllowedAmount(amount) else {
                throw BackupError.invalidContent
            }
        } else if record.fixedAmount != nil {
            throw BackupError.invalidContent
        }

        do {
            try validateOptionalText(record.title, maxLength: BillInputRules.maximumNoteLength)
            try validateOptionalText(record.note, maxLength: SensitiveReferenceFormatter.noteMaxLength)
            if let note = record.note { _ = try SensitiveReferenceFormatter.validateNote(note) }
            try validateSensitiveFields(record, category: category)
        } catch {
            throw BackupError.invalidContent
        }

        if version == 1 {
            guard record.scheduleEffectiveDate == nil, record.scheduleBaseIndex == nil else {
                throw BackupError.invalidContent
            }
        } else {
            guard let effectiveDate = record.scheduleEffectiveDate,
                  let baseIndex = record.scheduleBaseIndex,
                  isAllowedDate(effectiveDate),
                  (0...maximumOccurrenceIndexMagnitude).contains(baseIndex) else {
                throw BackupError.invalidContent
            }
        }
    }

    private static func validateStoppedSchedule(_ record: PlanBackupRecord, version: Int) throws {
        guard record.stoppedAt != nil || record.stoppedTransitions != nil else { return }
        guard version >= 6, !record.isActive, let stoppedAt = record.stoppedAt, isAllowedDate(stoppedAt),
              let base = record.scheduleBaseIndex else { throw BackupError.invalidContent }
        guard let transitions = record.stoppedTransitions, !transitions.isEmpty else { return }
        guard record.recurrenceUnitRaw != RecurrenceUnit.none.rawValue,
              let effectiveDate = record.scheduleEffectiveDate else { throw BackupError.invalidContent }
        let calendar = Calendar.current
        let stoppedDay = calendar.startOfDay(for: stoppedAt)
        let firstDay = calendar.startOfDay(for: effectiveDate)
        var indexes = Set(record.bills.compactMap(\.occurrenceIndex))
        var dates = Set<Date>()
        for bill in record.bills {
            dates.insert(calendar.startOfDay(for: bill.dueDate))
            dates.insert(calendar.startOfDay(for: bill.scheduledDueDate ?? bill.dueDate))
        }
        for transition in transitions {
            guard transition.index >= 0, transition.index < base,
                  transition.index < (record.occurrenceLimit ?? Int.max), isAllowedDate(transition.scheduledDate),
                  indexes.insert(transition.index).inserted else { throw BackupError.invalidContent }
            let day = calendar.startOfDay(for: transition.scheduledDate)
            guard day > stoppedDay, day < firstDay, dates.insert(day).inserted else { throw BackupError.invalidContent }
        }
    }

    private static func validateSensitiveFields(
        _ record: PlanBackupRecord,
        category: BillCategory
    ) throws {
        let keepsLastFourOnly = SensitiveReferenceFormatter.maxInputLength(for: category) == 4
        try validateOptionalText(record.bankCardNumber, maxLength: keepsLastFourOnly ? 4 : BillInputRules.maximumNoteLength)
        try validateOptionalText(record.payeeName, maxLength: BillInputRules.maximumNoteLength)
        guard record.payeeName == nil || SensitiveReferenceFormatter.payeeLabel(for: category) != nil else {
            throw BackupError.invalidContent
        }
    }

    private static func registerAndValidate(
        _ record: BillBackupRecord,
        planID: UUID?,
        version: Int,
        billIDs: inout Set<UUID>,
        paymentIDs: inout Set<UUID>,
        occurrenceKeys: inout Set<String>
    ) throws {
        guard billIDs.insert(record.id).inserted else { throw BackupError.duplicateIdentifier }
        try validate(record, planID: planID, version: version)
        if let key = record.occurrenceKey,
           !occurrenceKeys.insert(key).inserted {
            throw BackupError.duplicateOccurrenceKey
        }
        for payment in record.payments ?? [] {
            guard paymentIDs.insert(payment.id).inserted else {
                throw BackupError.duplicateIdentifier
            }
            if let seconds = payment.legacyPaidAtSeconds {
                guard version >= 6, payment.sourceRaw == PaymentRecordSource.migratedAggregate.rawValue,
                      seconds >= Date.distantPast.timeIntervalSince1970, seconds < firstPaymentDay.timeIntervalSince1970 else {
                    throw BackupError.invalidPaymentRecord(payment.id)
                }
            }
        }
    }

    private static func validate(
        _ record: BillBackupRecord,
        planID: UUID?,
        version: Int
    ) throws {
        guard BillCategory(rawValue: record.categoryRaw) != nil,
              isAllowedDate(record.billingMonth),
              isAllowedDate(record.dueDate),
              isAllowedAmount(record.amount),
              isAllowedAmount(record.paidAmount),
              record.paidAmount <= record.amount,
              !record.amountPending || (record.amount == 0 && record.paidAmount == 0) else {
            throw BackupError.invalidContent
        }
        if record.minimumPayment != nil || record.completedAt != nil {
            guard version >= 5 else { throw BackupError.invalidContent }
        }
        if let minimum = record.minimumPayment {
            guard isAllowedAmount(minimum), minimum <= record.amount else { throw BackupError.invalidContent }
        }
        if let completedAt = record.completedAt {
            guard isAllowedDate(completedAt) else { throw BackupError.invalidContent }
        }

        do {
            try validateOptionalText(record.title, maxLength: BillInputRules.maximumNoteLength)
            try validateOptionalText(record.note, maxLength: BillInputRules.maximumNoteLength)
        } catch {
            throw BackupError.invalidContent
        }

        if version == 1 {
            guard record.occurrenceIndex == nil,
                  record.scheduledDueDate == nil,
                  record.occurrenceKey == nil,
                  record.createdAt == nil,
                  record.updatedAt == nil,
                  record.payments == nil else {
                throw BackupError.invalidContent
            }
            return
        }

        guard let occurrenceIndex = record.occurrenceIndex,
              (-maximumOccurrenceIndexMagnitude...maximumOccurrenceIndexMagnitude).contains(occurrenceIndex),
              let scheduledDueDate = record.scheduledDueDate,
              isAllowedDate(scheduledDueDate),
              let occurrenceKey = record.occurrenceKey,
              let createdAt = record.createdAt,
              let updatedAt = record.updatedAt,
              isAllowedDate(createdAt),
              isAllowedDate(updatedAt) else {
            throw BackupError.invalidContent
        }

        if let planID {
            guard occurrenceKey == Bill.occurrenceKey(planID: planID, index: occurrenceIndex) else {
                throw BackupError.invalidContent
            }
        } else {
            guard occurrenceIndex == -1,
                  occurrenceKey == Bill.legacyOccurrenceKey(id: record.id) else {
                throw BackupError.invalidContent
            }
        }
        guard version >= 3 || record.payments == nil else { throw BackupError.invalidContent }
    }

    private static func validatePaymentLedgers(in document: BillBackupDocumentModel) throws {
        guard document.version >= 3 else { return }
        for plan in document.plans {
            for bill in plan.bills { try validatePaymentLedger(in: bill) }
        }
        for bill in document.looseBills { try validatePaymentLedger(in: bill) }
    }

    private static func validatePaymentLedger(in bill: BillBackupRecord) throws {
        guard let payments = bill.payments else {
            throw BackupError.missingPaymentLedger(bill.id)
        }
        var activeTotal = Decimal.zero
        for payment in payments {
            guard isAllowedPositiveAmount(payment.amount),
                  let source = PaymentRecordSource(rawValue: payment.sourceRaw),
                  isAllowedDate(payment.createdAt),
                  isAllowedDate(payment.updatedAt),
                  payment.paidAt.map(isAllowedDate) ?? true,
                  payment.voidedAt.map(isAllowedDate) ?? true,
                  (source == .manual ? payment.paidAt != nil : payment.paidAt == nil) else {
                throw BackupError.invalidPaymentRecord(payment.id)
            }
            do {
                try validateOptionalText(
                    payment.note,
                    maxLength: SensitiveReferenceFormatter.noteMaxLength
                )
                if let note = payment.note { _ = try SensitiveReferenceFormatter.validateNote(note) }
            } catch {
                throw BackupError.invalidPaymentRecord(payment.id)
            }
            if payment.voidedAt == nil { activeTotal += payment.amount }
        }
        guard activeTotal.isFinite, activeTotal == bill.paidAmount else {
            throw BackupError.paymentLedgerMismatch(bill.id)
        }
        guard activeTotal <= bill.amount, !bill.amountPending || activeTotal == 0 else {
            throw BackupError.paymentTotalExceedsBill(bill.id)
        }
    }

    private static func validateOptionalText(_ value: String?, maxLength: Int) throws {
        guard let value else { return }
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              value.count <= maxLength else {
            throw BackupError.invalidContent
        }
    }

    private static func validReminderOffsets(_ raw: String) -> Bool {
        guard raw.count <= 64 else { return false }
        if raw.isEmpty { return true }
        let parts = raw.split(separator: ",", omittingEmptySubsequences: false)
        guard parts.count <= 11 else { return false }
        var offsets: Set<Int> = []
        for part in parts {
            guard let offset = Int(part),
                  (0...10).contains(offset),
                  offsets.insert(offset).inserted else { return false }
        }
        return true
    }

    private static func isAllowedAmount(_ amount: Decimal) -> Bool {
        BillInputRules.isAllowedAmount(amount)
    }

    private static func isAllowedPositiveAmount(_ amount: Decimal) -> Bool {
        isAllowedAmount(amount) && amount > 0
    }

    static func isAllowedDate(_ date: Date) -> Bool {
        date.timeIntervalSinceReferenceDate.isFinite
            && date >= earliestAllowedDate
            && date <= latestAllowedDate
    }

    private static func activePaymentTotal(in record: BillBackupRecord) -> Decimal {
        (record.payments ?? []).reduce(into: Decimal.zero) { total, payment in
            if payment.voidedAt == nil { total += payment.amount }
        }
    }
}

// MARK: - fileExporter 用的文档

struct BillBackupFile: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }

    var data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
