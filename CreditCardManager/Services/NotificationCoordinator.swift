import SwiftData
import SwiftUI
import OSLog

@MainActor
struct NotificationCoordinator {
    let modelContext: ModelContext
    let scheduler: NotificationScheduler
    var widgetRefresh: @MainActor ([Bill], NotificationPreferences) -> Void = { bills, preferences in
        WidgetSnapshotStore.refresh(bills: bills, preferences: preferences)
    }

    func reconcile() async -> NotificationReconcileReport {
        do {
            let allBills = try modelContext.fetch(FetchDescriptor<Bill>())
            var snapshots: [BillReminderSnapshot] = []
            var cleanupOnlyBillIDs = Set<UUID>()
            for bill in allBills {
                if Self.needsReminder(bill) {
                    snapshots.append(BillReminderSnapshot(bill: bill))
                } else {
                    // 已跳过或已还清：只清理，不参与 60 条分配
                    cleanupOnlyBillIDs.insert(bill.id)
                }
            }
            // Widget 是数据库的派生只读快照；通知系统失败不能让旧金额或旧隐私设置继续残留。
            widgetRefresh(allBills, scheduler.currentPreferences())
            return await scheduler.reconcile(
                snapshots,
                cleanupOnlyBillIDs: cleanupOnlyBillIDs
            )
        } catch {
            var report = NotificationReconcileReport()
            report.failures.append(NotificationReconcileFailure(
                billID: nil,
                identifier: nil,
                stage: .fetch,
                message: error.localizedDescription
            ))
            return report
        }
    }

    /// 未跳过且（金额待填或仍有待还）→ 需要安排提醒。
    static func needsReminder(_ bill: Bill) -> Bool {
        guard !bill.isSkipped else { return false }
        if bill.isReminderItem { return bill.completedAt == nil }
        if bill.amountPending { return true }
        return BillRules.remaining(amount: bill.amount, paid: bill.paidAmount) > 0
    }
}

/// 计划字段快照：在套用编辑前捕获，失败时把内存对象还原到编辑前（rollback 只清磁盘，不还原属性编辑）。
@MainActor
private struct PlanFieldSnapshot {
    private struct BillFields {
        let bill: Bill
        let billingMonth: Date
        let amount: Decimal
        let paidAmount: Decimal
        let dueDate: Date
        let note: String?
        let title: String?
        let categoryRaw: String
        let amountPending: Bool
        let isEdited: Bool
        let isSkipped: Bool
        let occurrenceIndex: Int
        let scheduledDueDate: Date
        let occurrenceKey: String
        let createdAt: Date
        let updatedAt: Date
        let plan: BillPlan?
        let card: CreditCard?

        init(_ bill: Bill) {
            self.bill = bill
            billingMonth = bill.billingMonth
            amount = bill.amount
            paidAmount = bill.paidAmount
            dueDate = bill.dueDate
            note = bill.note
            title = bill.title
            categoryRaw = bill.categoryRaw
            amountPending = bill.amountPending
            isEdited = bill.isEdited
            isSkipped = bill.isSkipped
            occurrenceIndex = bill.occurrenceIndex
            scheduledDueDate = bill.scheduledDueDate
            occurrenceKey = bill.occurrenceKey
            createdAt = bill.createdAt
            updatedAt = bill.updatedAt
            plan = bill.plan
            card = bill.card
        }

        func restore(in context: ModelContext) {
            bill.billingMonth = billingMonth
            bill.amount = amount
            bill.paidAmount = paidAmount
            bill.dueDate = dueDate
            bill.note = note
            bill.title = title
            bill.categoryRaw = categoryRaw
            bill.amountPending = amountPending
            bill.isEdited = isEdited
            bill.isSkipped = isSkipped
            bill.occurrenceIndex = occurrenceIndex
            bill.scheduledDueDate = scheduledDueDate
            bill.occurrenceKey = occurrenceKey
            bill.createdAt = createdAt
            bill.updatedAt = updatedAt
            bill.plan = plan
            bill.card = card
            context.insert(bill)
        }
    }

    private struct CardFields {
        let card: CreditCard
        let bills: [Bill]
        let bankName: String
        let nickname: String
        let statementDay: Int
        let dueDay: Int

        init(_ card: CreditCard) {
            // 关系改动前先物化反向集合，避免 rollback 恢复未加载的关系值时崩溃。
            bills = card.bills
            self.card = card
            bankName = card.bankName
            nickname = card.nickname
            statementDay = card.statementDay
            dueDay = card.dueDay
        }

        func restore() {
            card.bills = bills
            card.bankName = bankName
            card.nickname = nickname
            card.statementDay = statementDay
            card.dueDay = dueDay
        }
    }

    let title: String
    let kindRaw: String
    let categoryRaw: String
    let amountModeRaw: String
    let fixedAmount: Decimal?
    let startDate: Date
    let recurrenceUnitRaw: String
    let recurrenceInterval: Int
    let reminderOffsetsRaw: String
    let reminderHour: Int
    let reminderMinute: Int
    let isActive: Bool
    let note: String?
    let bankCardNumber: String?
    let payeeName: String?
    let scheduleEffectiveDate: Date
    let scheduleBaseIndex: Int
    let occurrenceLimit: Int?
    let dueDaysAfterStatement: Int?
    let graceDays: Int?
    let ownerName: String?
    let card: CreditCard?
    private let cardFields: CardFields?
    private let billCards: [(Bill, CreditCard?)]
    private let billFields: [BillFields]

    init(_ plan: BillPlan, bills: [Bill]? = nil) {
        title = plan.title
        kindRaw = plan.kindRaw
        categoryRaw = plan.categoryRaw
        amountModeRaw = plan.amountModeRaw
        fixedAmount = plan.fixedAmount
        startDate = plan.startDate
        recurrenceUnitRaw = plan.recurrenceUnitRaw
        recurrenceInterval = plan.recurrenceInterval
        reminderOffsetsRaw = plan.reminderOffsetsRaw
        reminderHour = plan.reminderHour
        reminderMinute = plan.reminderMinute
        isActive = plan.isActive
        note = plan.note
        bankCardNumber = plan.bankCardNumber
        payeeName = plan.payeeName
        scheduleEffectiveDate = plan.scheduleEffectiveDate
        scheduleBaseIndex = plan.scheduleBaseIndex
        occurrenceLimit = plan.occurrenceLimit
        dueDaysAfterStatement = plan.dueDaysAfterStatement
        graceDays = plan.graceDays
        ownerName = plan.ownerName
        card = plan.card
        cardFields = plan.card.map(CardFields.init)
        billCards = plan.bills.map { ($0, $0.card) }
        billFields = bills?.map(BillFields.init) ?? []
    }

    func restore(to plan: BillPlan, context: ModelContext? = nil) {
        // 旧系统 rollback 会在反向集合残留已撤销的新对象，下一次保存前还原原成员。
        plan.bills = billCards.map(\.0)
        plan.title = title
        plan.kindRaw = kindRaw
        plan.categoryRaw = categoryRaw
        plan.amountModeRaw = amountModeRaw
        plan.fixedAmount = fixedAmount
        plan.startDate = startDate
        plan.recurrenceUnitRaw = recurrenceUnitRaw
        plan.recurrenceInterval = recurrenceInterval
        plan.reminderOffsetsRaw = reminderOffsetsRaw
        plan.reminderHour = reminderHour
        plan.reminderMinute = reminderMinute
        plan.isActive = isActive
        plan.note = note
        plan.bankCardNumber = bankCardNumber
        plan.payeeName = payeeName
        plan.scheduleEffectiveDate = scheduleEffectiveDate
        plan.scheduleBaseIndex = scheduleBaseIndex
        plan.occurrenceLimit = occurrenceLimit
        plan.dueDaysAfterStatement = dueDaysAfterStatement
        plan.graceDays = graceDays
        plan.ownerName = ownerName
        cardFields?.restore()
        for (bill, card) in billCards {
            bill.card = card
        }
        if let context {
            billFields.forEach { $0.restore(in: context) }
        }
        plan.card = card
    }
}

@MainActor
struct BillPlanCoordinator {
    static let maximumNewOccurrencesPerPlan = 2_000
    static let maximumNewOccurrencesPerOperation = 5_000
    /// 离线时仍有可供通知系统选择的后续账期；通知实际数量仍受系统待发上限约束。
    static let futureOccurrenceCount = 12

    struct GenerationProjection {
        let firstSourceIndex: Int
        let sourceIndexes: ClosedRange<Int>
        let missingCount: Int
    }

    let modelContext: ModelContext
    var calendar: Calendar = .current
    var now: () -> Date = Date.init

    /// 补齐从规则生效日到今天的全部账期，并保留最多 12 个未来账期。
    /// occurrenceKey 是幂等边界；任何已存在账期（含逾期、已还、部分还款、编辑、跳过）都不会删除，
    /// 也不会改写其身份——reconcile 只插入缺失账期。save 失败整体 rollback，不给 autosave 留脏 insert。
    /// `save` 便于测试注入失败。
    func reconcile(save: (() throws -> Void)? = nil) throws {
        let plans = try modelContext.fetch(FetchDescriptor<BillPlan>()).filter(\.isActive)
        let existing = try modelContext.fetch(FetchDescriptor<Bill>())
        // 一次按 planID 分组，避免每个计划各自 filter 全部账单（O(P×B)）——账期历史增长后前台会卡。
        var billsByPlan: [UUID: [Bill]] = [:]
        for bill in existing {
            guard let planID = bill.plan?.id else { continue }
            billsByPlan[planID, default: []].append(bill)
        }
        let today = calendar.startOfDay(for: now())
        var baselineTotal = 0
        var baselineByPlan: [UUID: GenerationProjection] = [:]
        for plan in plans {
            let planBills = billsByPlan[plan.id] ?? []
            guard hasLegalOccurrenceIdentity(planBills, plan: plan),
                  let projection = try Self.generationProjection(
                    planID: plan.id,
                    rule: plan.recurrenceRule,
                    scheduleEffectiveDate: plan.scheduleEffectiveDate,
                    scheduleBaseIndex: plan.scheduleBaseIndex,
                    occurrenceLimit: plan.occurrenceLimit,
                    existingOccurrenceIndexes: Set(planBills.map(\.occurrenceIndex)),
                    today: today,
                    calendar: calendar,
                    futureOccurrenceCount: 1
                  ) else { continue }
            let (nextTotal, overflow) = baselineTotal.addingReportingOverflow(
                projection.missingCount
            )
            guard !overflow,
                  projection.missingCount <= Self.maximumNewOccurrencesPerPlan,
                  nextTotal <= Self.maximumNewOccurrencesPerOperation else {
                throw ScheduleIntegrityError.generationLimitExceeded(planID: plan.id)
            }
            baselineTotal = nextTotal
            baselineByPlan[plan.id] = projection
        }

        var remainingFutureBudget = Self.maximumNewOccurrencesPerOperation - baselineTotal
        var projectionsByPlan = baselineByPlan
        for plan in plans.sorted(by: { $0.id.uuidString < $1.id.uuidString }) {
            guard let baseline = baselineByPlan[plan.id] else { continue }
            let planBills = billsByPlan[plan.id] ?? []
            let maximumMissing = min(
                Self.maximumNewOccurrencesPerPlan,
                baseline.missingCount + remainingFutureBudget
            )
            guard let projection = try Self.bestEffortFutureProjection(
                planID: plan.id,
                rule: plan.recurrenceRule,
                scheduleEffectiveDate: plan.scheduleEffectiveDate,
                scheduleBaseIndex: plan.scheduleBaseIndex,
                occurrenceLimit: plan.occurrenceLimit,
                existingOccurrenceIndexes: Set(planBills.map(\.occurrenceIndex)),
                today: today,
                calendar: calendar,
                maximumMissingCount: maximumMissing
            ) else { continue }
            remainingFutureBudget -= projection.missingCount - baseline.missingCount
            projectionsByPlan[plan.id] = projection
        }

        do {
            var changed = false
            for plan in plans {
                changed = try ensureOccurrences(
                    for: plan,
                    existing: billsByPlan[plan.id] ?? [],
                    today: today,
                    projection: projectionsByPlan[plan.id]
                ) || changed
            }
            guard changed else { return }
            if let save { try save() } else { try modelContext.save() }
        } catch {
            modelContext.rollback()
            throw error
        }
    }

    /// 编辑计划后在**单次 save 边界**内替换未来账期：套用字段改动、删纯净未来账期、更新 schedule
    /// segment、生成新未来账期，最后只 save 一次。任一步失败整体回滚。
    /// 字段改动通过 `applyFields` 传入而非调用方预先改好——这样能在改动**之前**快照，失败时既
    /// `rollback()`（清干净磁盘），又显式还原计划字段（SwiftData 的 rollback 不会还原已材质化对象
    /// 的属性编辑，只靠 rollback 会把改坏的字段留在内存里，日后被 autosave 写盘）。
    /// `save` 便于测试注入失败以验证回滚；生产传 nil 走 `modelContext.save()`。
    @discardableResult
    func replaceFutureInstances(
        for plan: BillPlan,
        from effectiveDate: Date,
        applyFields: ((BillPlan) -> Void)? = nil,
        save: (() throws -> Void)? = nil
    ) throws -> Set<UUID> {
        let bills = try modelContext.fetch(FetchDescriptor<Bill>()).filter { $0.plan?.id == plan.id }
        guard hasLegalOccurrenceIdentity(bills, plan: plan) else {
            throw ScheduleIntegrityError.illegalOccurrenceIdentity(planID: plan.id)
        }
        let snapshot = PlanFieldSnapshot(plan, bills: bills)
        let previousRule = plan.recurrenceRule
        applyFields?(plan)
        do {
            let removed = try applyFutureReplacement(for: plan, bills: bills, previousRule: previousRule, from: effectiveDate)
            if let save { try save() } else { try modelContext.save() }
            return removed
        } catch {
            modelContext.rollback()
            snapshot.restore(to: plan, context: modelContext)
            throw error
        }
    }

    /// 新建计划后在单次 save 边界内补齐账期；失败整体回滚（含新计划本身）。
    /// 首次到期日早于今天时，规则上已经过去（不含今天）的期数；受总期数限制。
    static func pastOccurrenceCount(
        rule: RecurrenceRule,
        occurrenceLimit: Int?,
        asOf date: Date,
        calendar: Calendar
    ) -> Int {
        guard rule.unit != .none else { return 0 }
        let today = calendar.startOfDay(for: date)
        let past = RecurrenceCalculator.firstOccurrenceIndex(
            rule: rule, onOrAfter: today, calendar: calendar
        ) ?? 0
        return min(past, occurrenceLimit ?? past)
    }

    /// - Parameter skipPastPeriods: 首次到期日在过去时，不补出已过去的账期，只从今天起的下一期开始；
    ///   已跳过的期数计入序号，总期数仍按真实期数结束。
    func installNewPlan(
        _ plan: BillPlan,
        asOf date: Date,
        initialAmount: Decimal? = nil,
        skipPastPeriods: Bool = false,
        save: (() throws -> Void)? = nil
    ) throws {
        let today = calendar.startOfDay(for: date)
        do {
            if plan.category != .reminder,
               (plan.amountMode == .fixed ? plan.fixedAmount : initialAmount) == 0 {
                throw ValidationError.invalidAmount
            }
            if skipPastPeriods, plan.recurrenceUnit != .none {
                plan.scheduleBaseIndex = Self.pastOccurrenceCount(
                    rule: plan.recurrenceRule,
                    occurrenceLimit: plan.occurrenceLimit,
                    asOf: today,
                    calendar: calendar
                )
                plan.scheduleEffectiveDate = max(plan.startDate, today)
            }
            let validInitialAmount: Decimal?
            if plan.amountMode == .perOccurrence, let requestedAmount = initialAmount {
                guard requestedAmount >= 0 else { throw ValidationError.negativeAmount }
                guard BillInputRules.isAllowedAmount(requestedAmount) else {
                    throw ValidationError.invalidAmount
                }
                validInitialAmount = requestedAmount
            } else {
                validInitialAmount = nil
            }
            _ = try ensureOccurrences(for: plan, existing: [], today: today)
            if let validInitialAmount,
               let firstOccurrence = try modelContext.fetch(FetchDescriptor<Bill>())
                .filter({ $0.plan?.id == plan.id })
                .min(by: { $0.occurrenceIndex < $1.occurrenceIndex }) {
                firstOccurrence.amount = validInitialAmount
                firstOccurrence.amountPending = false
                firstOccurrence.isEdited = true
            }
            if let save { try save() } else { try modelContext.save() }
        } catch {
            modelContext.rollback()
            throw error
        }
    }

    func stopPlan(
        _ plan: BillPlan,
        asOf date: Date,
        save: (() throws -> Void)? = nil
    ) throws -> Set<UUID> {
        let planBills = try modelContext.fetch(FetchDescriptor<Bill>()).filter {
            $0.plan?.id == plan.id
        }
        guard hasLegalOccurrenceIdentity(planBills, plan: plan) else {
            throw ScheduleIntegrityError.illegalOccurrenceIdentity(planID: plan.id)
        }
        let today = calendar.startOfDay(for: date)
        let cleanFuture = planBills.filter {
            Self.isCleanFutureOccurrence($0, today: today, calendar: calendar)
        }
        guard plan.isActive || !cleanFuture.isEmpty else { return [] }

        let snapshot = PlanFieldSnapshot(plan, bills: planBills)
        let removedIDs = Set(cleanFuture.map(\.id))
        plan.isActive = false
        cleanFuture.forEach(modelContext.delete)
        do {
            if let save { try save() } else { try modelContext.save() }
            return removedIDs
        } catch {
            modelContext.rollback()
            snapshot.restore(to: plan, context: modelContext)
            throw error
        }
    }

    static func isCleanFutureOccurrence(_ bill: Bill, today: Date, calendar: Calendar) -> Bool {
        bill.occurrenceIndex >= 0 && calendar.startOfDay(for: bill.scheduledDueDate) > today
            && !bill.isEdited && !bill.isSkipped && bill.paidAmount == 0
            && bill.completedAt == nil && bill.minimumPayment == nil && bill.payments.isEmpty
    }

    /// 只越过历史和连续的已操作前缀。后面的已操作期仍占原序号，不能把它前面的空位一起跳过。
    static func replacementSchedule(
        for plan: BillPlan, rule: RecurrenceRule, today: Date, calendar: Calendar,
        previousRule: RecurrenceRule? = nil
    ) throws -> (base: Int, effectiveDate: Date) {
        let bills = plan.bills
        let history = bills.filter { calendar.startOfDay(for: $0.scheduledDueDate) <= today }
        let firstFuture = bills.lazy.filter {
            $0.occurrenceIndex >= 0 && calendar.startOfDay(for: $0.scheduledDueDate) > today
        }.map(\.occurrenceIndex).min()
        // 旧版本编辑可能把起点抬到未处理账期之后。仅回退到实际存在的期数，保留建计划时跳过的前导期。
        var base = max((history.map(\.occurrenceIndex).max() ?? -1) + 1,
                       min(firstFuture ?? plan.scheduleBaseIndex, plan.scheduleBaseIndex))
        guard rule.unit != .none else { return (base, rule.startDate) }
        let startsToday = calendar.isDate(rule.startDate, inSameDayAs: today)
            && !history.contains { calendar.isDate($0.scheduledDueDate, inSameDayAs: today) }
        var effective = startsToday ? today : calendar.date(byAdding: .day, value: 1, to: today) ?? today
        // 规则不变时沿用上段的序号映射。即使缩期删除了后续实体，再延长也必须接上原来的周期。
        let continues = (previousRule ?? plan.recurrenceRule) == rule && base >= plan.scheduleBaseIndex
        let sourceBase = continues ? plan.scheduleBaseIndex : base
        // 改规则后先按新首日计算序号，最后再跳过已过日期；先跳到今天之后会把已处理的首期扣两次。
        let sourceStart = continues ? plan.scheduleEffectiveDate : rule.startDate
        guard let source = RecurrenceCalculator.firstOccurrenceIndex(
            rule: rule, onOrAfter: max(rule.startDate, sourceStart), calendar: calendar
        ) else { throw ScheduleIntegrityError.generationLimitExceeded(planID: plan.id) }
        for bill in bills.sorted(by: { $0.occurrenceIndex < $1.occurrenceIndex }) where bill.occurrenceIndex >= base {
            guard bill.occurrenceIndex == base,
                  !isCleanFutureOccurrence(bill, today: today, calendar: calendar) else { break }
            guard let after = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: bill.scheduledDueDate)) else {
                throw ScheduleIntegrityError.generationLimitExceeded(planID: plan.id)
            }
            // 老计划的起始日可能远早于本期。固定几号的月计划不能在已处理月份再生成一期。
            if !continues, rule.unit == .month, rule.statementOffset == nil,
               let month = calendar.dateInterval(of: .month, for: bill.scheduledDueDate) {
                effective = max(effective, month.end)
            } else {
                effective = max(effective, after)
            }
            base += 1
        }
        // 已操作前缀也占新规则中的对应序号，例如 20 号已处理、改为 25 号后，下期从下个月起。
        guard let next = RecurrenceCalculator.occurrence(
            rule: rule, index: source + (base - sourceBase), calendar: calendar
        ) else { throw ScheduleIntegrityError.generationLimitExceeded(planID: plan.id) }
        return (base, max(effective, calendar.startOfDay(for: next.scheduledDate)))
    }

    private func applyFutureReplacement(
        for plan: BillPlan, bills: [Bill], previousRule: RecurrenceRule, from effectiveDate: Date
    ) throws -> Set<UUID> {
        guard plan.isActive else { return [] }
        let today = calendar.startOfDay(for: effectiveDate)
        let rule = plan.recurrenceRule
        let schedule = try Self.replacementSchedule(
            for: plan, rule: rule, today: today, calendar: calendar, previousRule: previousRule
        )
        let clean = bills.filter { Self.isCleanFutureOccurrence($0, today: today, calendar: calendar) }
        let cleanIDs = Set(clean.map(\.id))
        var retained = bills.filter { !cleanIDs.contains($0.id) }
        let occupied = Set(retained.map(\.occurrenceIndex))
        let projection = try Self.bestEffortFutureProjection(
            planID: plan.id, rule: rule, scheduleEffectiveDate: schedule.effectiveDate,
            scheduleBaseIndex: schedule.base, occurrenceLimit: plan.occurrenceLimit,
            existingOccurrenceIndexes: occupied, today: today, calendar: calendar,
            maximumMissingCount: Self.maximumNewOccurrencesPerPlan
        )
        if projection == nil, rule.unit != .none, schedule.base < (plan.occurrenceLimit ?? Int.max) {
            throw ScheduleIntegrityError.generationLimitExceeded(planID: plan.id)
        }
        func dueDate(at index: Int) throws -> Date {
            guard let projection,
                  let occurrence = RecurrenceCalculator.occurrence(
                    rule: rule, index: projection.firstSourceIndex + (index - schedule.base), calendar: calendar
                  ) else { throw ScheduleIntegrityError.generationLimitExceeded(planID: plan.id) }
            return calendar.startOfDay(for: occurrence.scheduledDate)
        }

        // 改周期或推迟首期时，已操作期两侧可能已放不下新日期。不能覆盖、重复生成或静默少算一期。
        if let projection, rule.unit != .none {
            let limit = plan.occurrenceLimit ?? Int.max
            // 旧备份合入已有计划的负序号账期独立保留。新规则即使在前瞻范围之外也不能再生成同日账期。
            for bill in retained where bill.occurrenceIndex < 0 {
                for day in Set([bill.scheduledDueDate, bill.dueDate].map { calendar.startOfDay(for: $0) }) {
                    guard let source = RecurrenceCalculator.firstOccurrenceIndex(
                        rule: rule, onOrAfter: day, calendar: calendar
                    ), source >= projection.firstSourceIndex else { continue }
                    let index = schedule.base + (source - projection.firstSourceIndex)
                    if index < limit, !occupied.contains(index), try dueDate(at: index) == day {
                        throw ScheduleIntegrityError.conflictingSchedule
                    }
                }
            }
            for bill in retained where bill.occurrenceIndex >= schedule.base {
                let day = calendar.startOfDay(for: bill.scheduledDueDate)
                let before = min(bill.occurrenceIndex, limit) - 1
                let after = bill.occurrenceIndex + 1
                if before >= schedule.base, !occupied.contains(before), try dueDate(at: before) >= day {
                    throw ScheduleIntegrityError.conflictingSchedule
                }
                if after < limit, !occupied.contains(after), try dueDate(at: after) <= day {
                    throw ScheduleIntegrityError.conflictingSchedule
                }
            }
        }

        plan.scheduleBaseIndex = schedule.base
        plan.scheduleEffectiveDate = schedule.effectiveDate
        var removed = Set<UUID>()
        let pending = plan.amountMode == .perOccurrence && plan.category != .reminder
        let amount = pending ? 0 : (plan.fixedAmount ?? 0)
        for bill in clean {
            let offset = bill.occurrenceIndex - schedule.base
            guard let projection, offset >= 0, offset < projection.sourceIndexes.count,
                  try dueDate(at: bill.occurrenceIndex) == calendar.startOfDay(for: bill.scheduledDueDate) else {
                removed.insert(bill.id)
                modelContext.delete(bill)
                continue
            }
            // 日期、序号都没变，保留原 ID 和延后提醒，只同步来自计划的字段。
            if bill.amount != amount || bill.amountPending != pending
                || bill.categoryRaw != plan.categoryRaw || bill.title != plan.title {
                bill.updatedAt = max(now(), bill.updatedAt.addingTimeInterval(0.001))
            }
            bill.amount = amount
            bill.amountPending = pending
            bill.title = plan.title
            bill.categoryRaw = plan.categoryRaw
            bill.note = plan.note
            bill.card = plan.card
            retained.append(bill)
        }
        if let projection {
            _ = try ensureOccurrences(for: plan, existing: retained, today: today, projection: projection)
        }
        return removed
    }

    private func ensureOccurrences(
        for plan: BillPlan,
        existing: [Bill],
        today: Date,
        projection suppliedProjection: GenerationProjection? = nil
    ) throws -> Bool {
        guard plan.isActive else { return false }
        // reconcile 只校验身份 + 插入缺失账期，不再按当前规则猜测修复历史账单（那会让改过规则的
        // 历史账单占用当前 index、后续漏生成）。发现非法身份就记录明确错误并跳过该计划，绝不静默改写。
        guard hasLegalOccurrenceIdentity(existing, plan: plan) else {
            Logger.persistence.error(
                "计划 \(plan.id.uuidString, privacy: .public) 存在非法账期身份，跳过账期生成——迁移/备份导入应已赋予身份，请核查数据。"
            )
            return false
        }
        var existingIndexes = Set(existing.map(\.occurrenceIndex))
        let projection: GenerationProjection
        if let suppliedProjection {
            projection = suppliedProjection
        } else {
            guard let generatedProjection = try Self.bestEffortFutureProjection(
                planID: plan.id,
                rule: plan.recurrenceRule,
                scheduleEffectiveDate: plan.scheduleEffectiveDate,
                scheduleBaseIndex: plan.scheduleBaseIndex,
                occurrenceLimit: plan.occurrenceLimit,
                existingOccurrenceIndexes: existingIndexes,
                today: today,
                calendar: calendar,
                maximumMissingCount: Self.maximumNewOccurrencesPerPlan
            ) else { return false }
            projection = generatedProjection
        }
        let timestamp = now()
        var changed = false
        for sourceIndex in projection.sourceIndexes {
            let occurrenceIndex = plan.scheduleBaseIndex
                + sourceIndex - projection.firstSourceIndex
            guard !existingIndexes.contains(occurrenceIndex),
                  let sourceOccurrence = RecurrenceCalculator.occurrence(
                    rule: plan.recurrenceRule,
                    index: sourceIndex,
                    calendar: calendar
                  ) else { continue }
            let occurrence = RecurrenceOccurrence(
                index: occurrenceIndex,
                scheduledDate: sourceOccurrence.scheduledDate
            )
            modelContext.insert(Bill.makeOccurrence(
                plan: plan,
                occurrence: occurrence,
                calendar: calendar,
                now: timestamp
            ))
            existingIndexes.insert(occurrenceIndex)
            changed = true
        }
        return changed
    }

    static func generationProjection(
        planID: UUID,
        rule: RecurrenceRule,
        scheduleEffectiveDate: Date,
        scheduleBaseIndex: Int,
        occurrenceLimit: Int? = nil,
        existingOccurrenceIndexes: Set<Int>,
        today: Date,
        calendar: Calendar,
        futureOccurrenceCount: Int = Self.futureOccurrenceCount
    ) throws -> GenerationProjection? {
        if rule.unit == .none, !existingOccurrenceIndexes.isEmpty { return nil }
        let lowerBound = max(rule.startDate, scheduleEffectiveDate)
        guard let firstSourceIndex = RecurrenceCalculator.firstOccurrenceIndex(
            rule: rule,
            onOrAfter: lowerBound,
            calendar: calendar
        ) else { return nil }

        let lastSourceIndex: Int
        if rule.unit == .none {
            lastSourceIndex = firstSourceIndex
        } else {
            let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) ?? today
            guard let nextFutureIndex = RecurrenceCalculator.firstOccurrenceIndex(
                rule: rule,
                onOrAfter: tomorrow,
                calendar: calendar
            ) else { return nil }
            let firstFutureSourceIndex = max(firstSourceIndex, nextFutureIndex)
            let (lastFutureIndex, overflow) = firstFutureSourceIndex.addingReportingOverflow(
                max(1, futureOccurrenceCount) - 1
            )
            guard !overflow else {
                throw ScheduleIntegrityError.generationLimitExceeded(planID: planID)
            }
            lastSourceIndex = lastFutureIndex
        }
        // 总期数按计划内 occurrenceIndex 计：本段从 scheduleBaseIndex 起，最多还能生成 limit - base 期。
        var cappedLastSourceIndex = lastSourceIndex
        if let occurrenceLimit {
            let remaining = occurrenceLimit - scheduleBaseIndex
            guard remaining > 0 else { return nil }
            cappedLastSourceIndex = min(lastSourceIndex, firstSourceIndex + remaining - 1)
        }

        let sourceIndexes = firstSourceIndex...cappedLastSourceIndex
        let span = cappedLastSourceIndex - firstSourceIndex
        let (lastOccurrenceIndex, overflow) = scheduleBaseIndex.addingReportingOverflow(span)
        guard !overflow else {
            throw ScheduleIntegrityError.generationLimitExceeded(planID: planID)
        }
        let targetIndexes = scheduleBaseIndex...lastOccurrenceIndex
        let existingCount = existingOccurrenceIndexes.lazy.filter(targetIndexes.contains).count
        let missingCount = max(0, sourceIndexes.count - existingCount)
        guard missingCount <= maximumNewOccurrencesPerPlan else {
            throw ScheduleIntegrityError.generationLimitExceeded(planID: planID)
        }
        return GenerationProjection(
            firstSourceIndex: firstSourceIndex,
            sourceIndexes: sourceIndexes,
            missingCount: missingCount
        )
    }

    /// 历史和最近未来一期必须优先生成；剩余额度才用于前瞻，避免旧数据因新增前瞻被拒绝恢复。
    static func bestEffortFutureProjection(
        planID: UUID,
        rule: RecurrenceRule,
        scheduleEffectiveDate: Date,
        scheduleBaseIndex: Int,
        occurrenceLimit: Int? = nil,
        existingOccurrenceIndexes: Set<Int>,
        today: Date,
        calendar: Calendar,
        maximumMissingCount: Int
    ) throws -> GenerationProjection? {
        guard let baseline = try generationProjection(
            planID: planID,
            rule: rule,
            scheduleEffectiveDate: scheduleEffectiveDate,
            scheduleBaseIndex: scheduleBaseIndex,
            occurrenceLimit: occurrenceLimit,
            existingOccurrenceIndexes: existingOccurrenceIndexes,
            today: today,
            calendar: calendar,
            futureOccurrenceCount: 1
        ) else { return nil }
        guard baseline.missingCount <= maximumMissingCount else {
            throw ScheduleIntegrityError.generationLimitExceeded(planID: planID)
        }
        for count in stride(from: Self.futureOccurrenceCount, through: 1, by: -1) {
            do {
                guard let candidate = try generationProjection(
                    planID: planID,
                    rule: rule,
                    scheduleEffectiveDate: scheduleEffectiveDate,
                    scheduleBaseIndex: scheduleBaseIndex,
                    occurrenceLimit: occurrenceLimit,
                    existingOccurrenceIndexes: existingOccurrenceIndexes,
                    today: today,
                    calendar: calendar,
                    futureOccurrenceCount: count
                ), candidate.missingCount <= maximumMissingCount else { continue }
                return candidate
            } catch is ScheduleIntegrityError {
                // 前瞻超出预算时继续缩短；已在上方单独保证基线不被牺牲。
                continue
            }
        }
        return baseline
    }

    /// 合法的计划账期身份：occurrenceKey 必须等于 `<planID>:<occurrenceIndex>`。
    /// 迁移与 v1 备份导入已统一赋予该身份（含导入到已存在计划的负 index 段），因此运行期只需校验。
    private func hasLegalOccurrenceIdentity(_ bills: [Bill], plan: BillPlan) -> Bool {
        bills.allSatisfy { $0.occurrenceKey == Bill.occurrenceKey(planID: plan.id, index: $0.occurrenceIndex) }
    }
}

enum ScheduleIntegrityError: LocalizedError {
    case conflictingSchedule
    case illegalOccurrenceIdentity(planID: UUID)
    case generationLimitExceeded(planID: UUID)

    var errorDescription: String? {
        switch self {
        case .conflictingSchedule:
            "新日期与已处理的账期冲突，请调整首次日期或重复周期后再保存。"
        case .illegalOccurrenceIdentity:
            "账期身份异常，无法安全重排，请稍后重试或从备份恢复。"
        case .generationLimitExceeded:
            "账期数量异常，已停止生成，请检查计划日期和周期。"
        }
    }
}

@MainActor
enum NotificationLifecycle {
    static func reconcileIfActive(
        _ scenePhase: ScenePhase,
        modelContext: ModelContext,
        scheduler: NotificationScheduler,
        shouldShowCapacityWarning: ((NotificationReconcileReport) -> Bool)? = nil
    ) async -> String? {
        guard scenePhase == .active else { return nil }
        await scheduler.refreshBadgeAuthorizationIfNeeded()
        var userMessage: String?
        do {
            try BillPlanCoordinator(modelContext: modelContext).reconcile()
        } catch {
            Logger.persistence.error(
                "周期账期对账失败: \(String(describing: error), privacy: .public)"
            )
            userMessage = (error as? ScheduleIntegrityError)?.errorDescription
                ?? "部分账期未能更新，相关提醒可能不完整，请重新打开应用后重试。"
        }
        let report = await NotificationCoordinator(
            modelContext: modelContext,
            scheduler: scheduler
        ).reconcile()
        // 只是通知没开：首页已有「通知已关闭/未开启」提示条，通知页这时也没有「重新安排提醒」，不再每次回前台都弹。
        if !report.isSuccessful, !report.failedOnlyForAuthorization, userMessage == nil {
            userMessage = "部分提醒未能安排，请前往「我的」→「通知」，点击「重新安排提醒」。"
        } else if userMessage == nil,
                  shouldShowCapacityWarning?(report) ?? scheduler.shouldPresentCapacityWarning(for: report) {
            userMessage = report.capacityDescription
        }
        return userMessage
    }

    /// 单期改完金额后：账期补齐失败也照样对账通知（否则「请填金额」的催填还留在待发队列里），
    /// 返回给弹层显示的提示；nil = 都好了，或者只是通知没开（首页已有提示），可以直接关掉弹层。
    static func reconcileAfterBillSave(
        modelContext: ModelContext,
        scheduler: NotificationScheduler
    ) async -> String? {
        var planFailed = false
        do {
            try BillPlanCoordinator(modelContext: modelContext).reconcile()
        } catch {
            Logger.persistence.error(
                "保存后周期账期对账失败: \(String(describing: error), privacy: .public)"
            )
            planFailed = true
        }
        let report = await NotificationCoordinator(modelContext: modelContext, scheduler: scheduler).reconcile()
        if planFailed { return "已保存，但账单更新失败，请重新打开应用后重试。" }
        if scheduler.shouldPresentCapacityWarning(for: report) { return "已保存，但\(report.capacityDescription)" }
        if report.isSuccessful || report.failedOnlyForAuthorization { return nil }
        return "已保存，但提醒未生效，请稍后重试。"
    }
}

private extension Logger {
    static let persistence = Logger(
        subsystem: "com.yunxin.creditcardmanager",
        category: "Persistence"
    )
}

/// 「通知」页把新的默认提醒套到已有账单：只改在用计划的提前天数和提醒时间，一次保存；
/// 失败还原内存值并回滚，成功后由调用方只做通知对账。
@MainActor
enum PlanReminderBulkUpdate {
    static func plansNeedingUpdate(_ plans: [BillPlan], offset: Int, hour: Int, minute: Int) -> [BillPlan] {
        plans.filter { plan in
            plan.isActive
                && (plan.reminderOffsets != mergedOffsets(plan.reminderOffsets, offset: offset)
                    || plan.reminderHour != hour || plan.reminderMinute != minute)
        }
    }

    /// 和账单表单同一条规则：最早一次改成新的提前天数，原来更晚的几次（如提前 3 天、1 天）保留，不把多次提醒压成一次。
    static func mergedOffsets(_ old: [Int], offset: Int) -> [Int] {
        Set([offset]).union(old.sorted(by: >).dropFirst().filter { $0 < offset }).sorted(by: >)
    }

    /// 返回实际改动的计划数。
    @discardableResult
    static func apply(
        offset: Int,
        hour: Int,
        minute: Int,
        to plans: [BillPlan],
        modelContext: ModelContext,
        save: (() throws -> Void)? = nil
    ) throws -> Int {
        let targets = plansNeedingUpdate(plans, offset: offset, hour: hour, minute: minute)
        guard !targets.isEmpty else { return 0 }
        let previous = targets.map { ($0, $0.reminderOffsetsRaw, $0.reminderHour, $0.reminderMinute) }
        for plan in targets {
            plan.reminderOffsetsRaw = mergedOffsets(plan.reminderOffsets, offset: offset)
                .map(String.init).joined(separator: ",")
            plan.reminderHour = hour
            plan.reminderMinute = minute
        }
        do {
            if let save { try save() } else { try modelContext.save() }
        } catch {
            // iOS 26 在 rollback 后改回已载入的属性会重新产生未保存的编辑。
            for (plan, raw, oldHour, oldMinute) in previous {
                if plan.reminderOffsetsRaw != raw { plan.reminderOffsetsRaw = raw }
                if plan.reminderHour != oldHour { plan.reminderHour = oldHour }
                if plan.reminderMinute != oldMinute { plan.reminderMinute = oldMinute }
            }
            modelContext.rollback()
            throw error
        }
        return targets.count
    }
}

@MainActor
enum BillDeletion {
    static func delete(
        _ bill: Bill,
        modelContext: ModelContext,
        notificationScheduler: NotificationScheduler,
        save: (() throws -> Void)? = nil
    ) async throws {
        let billID = bill.id
        modelContext.delete(bill)
        do {
            if let save {
                try save()
            } else {
                try modelContext.save()
            }
        } catch {
            modelContext.rollback()
            throw error
        }

        await notificationScheduler.cancel(billIDs: [billID]).value
        _ = await NotificationCoordinator(
            modelContext: modelContext,
            scheduler: notificationScheduler
        ).reconcile()
    }
}

@MainActor
enum BillOccurrenceSkipping {
    @discardableResult
    static func skip(
        _ bill: Bill,
        modelContext: ModelContext,
        notificationScheduler: NotificationScheduler,
        save: (() throws -> Void)? = nil
    ) async throws -> NotificationReconcileReport {
        try await setSkipped(
            true,
            for: bill,
            modelContext: modelContext,
            notificationScheduler: notificationScheduler,
            save: save
        )
    }

    @discardableResult
    static func restore(
        _ bill: Bill,
        modelContext: ModelContext,
        notificationScheduler: NotificationScheduler,
        save: (() throws -> Void)? = nil
    ) async throws -> NotificationReconcileReport {
        try await setSkipped(
            false,
            for: bill,
            modelContext: modelContext,
            notificationScheduler: notificationScheduler,
            save: save
        )
    }

    private static func setSkipped(
        _ isSkipped: Bool,
        for bill: Bill,
        modelContext: ModelContext,
        notificationScheduler: NotificationScheduler,
        save: (() throws -> Void)?
    ) async throws -> NotificationReconcileReport {
        let billID = bill.id
        let snapshot = BillOccurrenceSkipSnapshot(bill)
        bill.isSkipped = isSkipped
        bill.updatedAt = max(Date(), bill.updatedAt.addingTimeInterval(0.001))
        do {
            if let save {
                try save()
            } else {
                try modelContext.save()
            }
        } catch {
            modelContext.rollback()
            // SwiftData rollback 不保证已材质化对象的属性立即恢复，显式还原避免后续 autosave 落脏。
            snapshot.restore(to: bill)
            throw error
        }

        if isSkipped {
            await notificationScheduler.cancel(billIDs: [billID]).value
        }
        return await NotificationCoordinator(
            modelContext: modelContext,
            scheduler: notificationScheduler
        ).reconcile()
    }
}

@MainActor
private struct BillOccurrenceSkipSnapshot {
    let isSkipped: Bool
    let updatedAt: Date

    init(_ bill: Bill) {
        isSkipped = bill.isSkipped
        updatedAt = bill.updatedAt
    }

    func restore(to bill: Bill) {
        bill.isSkipped = isSkipped
        bill.updatedAt = updatedAt
    }
}
