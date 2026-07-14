import Foundation
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 备份数据结构（纯本地 JSON，不上传）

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
    var bills: [BillBackupRecord]
}

struct BillBackupDocumentModel: Codable {
    var version: Int
    var exportedAt: Date
    var plans: [PlanBackupRecord]
    var looseBills: [BillBackupRecord]
}

// MARK: - 导出/导入

enum BackupError: LocalizedError {
    case unsupportedVersion(Int)

    var errorDescription: String? {
        switch self {
        case .unsupportedVersion(let version):
            "备份版本不支持（v\(version)），请用同版本 App 打开。"
        }
    }
}

@MainActor
enum BillBackupService {
    static let currentVersion = 1
    static func exportData(modelContext: ModelContext, now: Date) throws -> Data {
        let plans = try modelContext.fetch(FetchDescriptor<BillPlan>())
        let bills = try modelContext.fetch(FetchDescriptor<Bill>())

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
                bills: bills.filter { $0.plan?.id == plan.id }.map(record(for:))
            )
        }
        let loose = bills.filter { $0.plan == nil }.map(record(for:))

        let document = BillBackupDocumentModel(
            version: 1,
            exportedAt: now,
            plans: planRecords,
            looseBills: loose
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(document)
    }

    /// 解析并校验备份文件（含版本校验），供导入前预览确认。
    static func decode(_ data: Data) throws -> BillBackupDocumentModel {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let document = try decoder.decode(BillBackupDocumentModel.self, from: data)
        guard document.version == currentVersion else {
            throw BackupError.unsupportedVersion(document.version)
        }
        return document
    }

    /// 合并导入：按 id 补齐缺失的计划与账单（不覆盖已有），返回新增条数。
    /// 保存失败时整体回滚，避免半截数据残留在 ModelContext。
    @discardableResult
    static func restore(_ document: BillBackupDocumentModel, modelContext: ModelContext) throws -> Int {
        let existingPlans = try modelContext.fetch(FetchDescriptor<BillPlan>())
        var planByID = Dictionary(existingPlans.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var existingBillIDs = Set(try modelContext.fetch(FetchDescriptor<Bill>()).map(\.id))
        var added = 0

        for record in document.plans {
            let plan: BillPlan
            if let existing = planByID[record.id] {
                plan = existing
            } else {
                plan = makePlan(from: record)
                modelContext.insert(plan)
                planByID[record.id] = plan
                added += 1
            }
            for billRecord in record.bills where !existingBillIDs.contains(billRecord.id) {
                modelContext.insert(makeBill(from: billRecord, plan: plan))
                existingBillIDs.insert(billRecord.id)
                added += 1
            }
        }

        for billRecord in document.looseBills where !existingBillIDs.contains(billRecord.id) {
            modelContext.insert(makeBill(from: billRecord, plan: nil))
            existingBillIDs.insert(billRecord.id)
            added += 1
        }

        if added > 0 {
            do {
                try modelContext.save()
            } catch {
                modelContext.rollback()
                throw error
            }
        }
        return added
    }

    private static func record(for bill: Bill) -> BillBackupRecord {
        // 旧版「仅卡片」账单（无 title、无 plan）名称完全来自 card；备份不含 CreditCard，
        // 故把 displayName 落进 title，避免换机恢复后卡片关联丢失、名称退化成「账单」。
        let resolvedTitle = bill.title ?? (bill.plan == nil ? bill.displayName : nil)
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
            isSkipped: bill.isSkipped
        )
    }

    private static func makePlan(from record: PlanBackupRecord) -> BillPlan {
        let offsets = record.reminderOffsetsRaw
            .split(separator: ",")
            .compactMap { Int($0) }
        return BillPlan(
            id: record.id,
            title: record.title,
            kind: BillKind(rawValue: record.kindRaw) ?? .life,
            category: BillCategory(rawValue: record.categoryRaw) ?? .custom,
            amountMode: AmountMode(rawValue: record.amountModeRaw) ?? .perOccurrence,
            fixedAmount: record.fixedAmount,
            startDate: record.startDate,
            recurrenceUnit: RecurrenceUnit(rawValue: record.recurrenceUnitRaw) ?? .month,
            recurrenceInterval: record.recurrenceInterval,
            reminderOffsets: offsets.isEmpty ? [3] : offsets,
            reminderHour: record.reminderHour,
            reminderMinute: record.reminderMinute,
            isActive: record.isActive,
            note: record.note,
            bankCardNumber: record.bankCardNumber,
            payeeName: record.payeeName
        )
    }

    private static func makeBill(from record: BillBackupRecord, plan: BillPlan?) -> Bill {
        Bill(
            id: record.id,
            billingMonth: record.billingMonth,
            amount: record.amount,
            paidAmount: record.paidAmount,
            dueDate: record.dueDate,
            note: record.note,
            title: record.title,
            category: BillCategory(rawValue: record.categoryRaw) ?? .custom,
            amountPending: record.amountPending,
            isEdited: record.isEdited,
            isSkipped: record.isSkipped,
            plan: plan,
            card: nil
        )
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
