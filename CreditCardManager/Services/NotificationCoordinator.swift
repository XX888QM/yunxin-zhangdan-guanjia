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

    func reconcile(
        afterSaving bill: Bill?,
        using run: @MainActor (NotificationCoordinator) async -> NotificationReconcileReport = { await $0.reconcile() }
    ) async -> NotificationReconcileReport {
        let report = await run(self)
        if report.failures.contains(where: { $0.stage == .fetch }),
           let bill, bill.modelContext === modelContext, !bill.isDeleted, !Self.needsReminder(bill) {
            await scheduler.cancel(billIDs: [bill.id], includingReceipts: false).value
        }
        return report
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
        let minimumPayment: Decimal?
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
            minimumPayment = bill.minimumPayment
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
            bill.minimumPayment = minimumPayment
            bill.isEdited = isEdited
            bill.isSkipped = isSkipped
            bill.occurrenceIndex = occurrenceIndex
            bill.scheduledDueDate = scheduledDueDate
            bill.occurrenceKey = occurrenceKey
            bill.createdAt = createdAt
            bill.updatedAt = updatedAt
            bill.plan = plan
            bill.card = card
            if bill.modelContext == nil { context.insert(bill) }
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
    let stoppedAt: Date?
    let stoppedTransitions: [StoppedTransition]?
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
        stoppedAt = plan.stoppedAt
        stoppedTransitions = plan.stoppedTransitions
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
        plan.stoppedAt = stoppedAt
        plan.stoppedTransitions = stoppedTransitions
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
    var systemTimeZone: TimeZone = NSTimeZone.system

    /// 补齐从规则生效日到今天的全部账期，并保留最多 12 个未来账期。
    /// occurrenceKey 是幂等边界；任何已存在账期（含逾期、已还、部分还款、编辑、跳过）都不会删除，
    /// 也不会改写其身份——reconcile 只插入缺失账期。save 失败整体 rollback，不给 autosave 留脏 insert。
    /// `save` 便于测试注入失败。
    func reconcile(save: (() throws -> Void)? = nil) throws {
        let allPlans = try modelContext.fetch(FetchDescriptor<BillPlan>())
        let plans = allPlans.filter(\.isActive)
        let existing = try modelContext.fetch(FetchDescriptor<Bill>())
        var undo = alignDays(plans: allPlans, bills: existing)
        do {
            let generated = try generateMissingOccurrences(plans: plans, existing: existing, undo: &undo)
            guard generated || !undo.isEmpty else { return }
            if let save { try save() } else { try modelContext.save() }
        } catch {
            modelContext.rollback()
            for restore in undo.reversed() { restore() }
            throw error
        }
    }

    private func generateMissingOccurrences(plans: [BillPlan], existing: [Bill], undo: inout [@MainActor () -> Void]) throws -> Bool {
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

        var changed = false
        for plan in plans {
            if let projection = projectionsByPlan[plan.id], projection.missingCount > 0 {
                let snapshot = PlanFieldSnapshot(plan)
                undo.append { snapshot.restore(to: plan) }
            }
            changed = try ensureOccurrences(
                for: plan,
                existing: billsByPlan[plan.id] ?? [],
                today: today,
                projection: projectionsByPlan[plan.id]
            ) || changed
        }
        return changed
    }

    private func alignDays(plans: [BillPlan], bills: [Bill]) -> [@MainActor () -> Void] {
        guard calendar.timeZone == BeijingTime.zone else { return [] }
        var restoreDays: [@MainActor () -> Void] = []
        @MainActor
        func align(_ date: Date, from source: TimeZone, manual: Bool = false, midnightOnly: Bool = false,
                   _ store: @escaping @MainActor (Date) -> Void) {
            let day = BeijingTime.day(date, from: source, manualIn: manual ? systemTimeZone : nil, midnightOnly: midnightOnly)
            guard day != date else { return }
            restoreDays.append { store(date) }
            store(day)
        }
        for plan in plans {
            let first = plan.bills.min { $0.billingMonth < $1.billingMonth }
            let source = BeijingTime.sourceZone(for: first?.billingMonth, fallback: systemTimeZone)
            align(plan.startDate, from: source) { plan.startDate = $0 }
            align(plan.scheduleEffectiveDate, from: source) { plan.scheduleEffectiveDate = $0 }
        }
        for bill in bills {
            let source = BeijingTime.sourceZone(for: bill.billingMonth, fallback: systemTimeZone)
            let manualDate = bill.plan == nil || bill.dueDate != bill.scheduledDueDate
            align(bill.billingMonth, from: source) { bill.billingMonth = $0 }
            align(bill.dueDate, from: source, manual: manualDate,
                  midnightOnly: manualDate && bill.plan != nil && bill.isEdited) { bill.dueDate = $0 }
            align(bill.scheduledDueDate, from: source, manual: bill.plan == nil) { bill.scheduledDueDate = $0 }
            for payment in bill.payments {
                if let paidAt = payment.paidAt {
                    align(paidAt, from: source, manual: true, midnightOnly: payment.source == .manual) { payment.paidAt = $0 }
                }
            }
        }
        return restoreDays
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
            try syncProcessedBills(bills, with: plan, previous: snapshot, from: effectiveDate)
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
        if plan.isActive {
            let transitions = cleanFuture.filter {
                $0.occurrenceIndex < plan.scheduleBaseIndex && $0.occurrenceIndex < (plan.occurrenceLimit ?? .max)
            }.map {
                StoppedTransition(index: $0.occurrenceIndex, scheduledDate: calendar.startOfDay(for: $0.scheduledDueDate))
            }.sorted { $0.index < $1.index }
            if !transitions.isEmpty {
                try validateTransitions(transitions, for: plan, against: planBills.filter { !removedIDs.contains($0.id) })
            }
            plan.stoppedAt = date
            plan.stoppedTransitions = transitions.isEmpty ? nil : transitions
        }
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

    @discardableResult
    func resumePlan(
        _ plan: BillPlan,
        asOf date: Date,
        save: (() throws -> Void)? = nil
    ) throws -> Set<UUID> {
        let bills = try modelContext.fetch(FetchDescriptor<Bill>()).filter { $0.plan?.id == plan.id }
        guard hasLegalOccurrenceIdentity(bills, plan: plan) else {
            throw ScheduleIntegrityError.illegalOccurrenceIdentity(planID: plan.id)
        }
        let today = calendar.startOfDay(for: date)
        guard let schedule = Self.resumeSchedule(
            for: plan, rule: plan.recurrenceRule, limit: plan.occurrenceLimit, today: today, calendar: calendar
        ) else { return [] }
        let transitions = (plan.stoppedTransitions ?? []).filter { schedule.kept.contains($0.index) }
        try validateTransitions(transitions, for: plan, against: bills, before: schedule.effectiveDate)
        let snapshot = PlanFieldSnapshot(plan, bills: bills)
        plan.isActive = true
        plan.stoppedAt = nil
        plan.stoppedTransitions = nil
        do {
            let removed = try applySchedule(schedule, to: plan, bills: bills, today: today, restoring: transitions)
            if let save { try save() } else { try modelContext.save() }
            return removed
        } catch {
            modelContext.rollback()
            snapshot.restore(to: plan, context: modelContext)
            throw error
        }
    }

    private func validateTransitions(
        _ transitions: [StoppedTransition], for plan: BillPlan, against bills: [Bill], before firstRegularDay: Date? = nil
    ) throws {
        guard !transitions.isEmpty else { return }
        guard transitions.count <= Self.maximumNewOccurrencesPerPlan else {
            throw ScheduleIntegrityError.generationLimitExceeded(planID: plan.id)
        }
        let firstDay = calendar.startOfDay(for: firstRegularDay ?? plan.scheduleEffectiveDate)
        var indexes = Set(bills.map(\.occurrenceIndex))
        var occupiedDays = Set(bills.flatMap {
            [calendar.startOfDay(for: $0.scheduledDueDate), calendar.startOfDay(for: $0.dueDate)]
        })
        for transition in transitions {
            let day = calendar.startOfDay(for: transition.scheduledDate)
            guard day < firstDay,
                  indexes.insert(transition.index).inserted, occupiedDays.insert(day).inserted else {
                throw ScheduleIntegrityError.conflictingSchedule
            }
        }
    }

    private static func periodStart(of date: Date, rule: RecurrenceRule, calendar: Calendar) -> Date? {
        rule.unit == .year
            ? calendar.date(byAdding: .month, value: -6 * rule.interval, to: calendar.startOfDay(for: date))
            : calendar.dateInterval(of: .month, for: date)?.start
    }

    private static func occurrence(
        of rule: RecurrenceRule, onOrAfter day: Date, calendar: Calendar
    ) -> (index: Int, date: Date)? {
        guard let index = RecurrenceCalculator.firstOccurrenceIndex(
            rule: rule, onOrAfter: max(rule.startDate, day), calendar: calendar
        ), let value = RecurrenceCalculator.occurrence(rule: rule, index: index, calendar: calendar) else { return nil }
        return (index, calendar.startOfDay(for: value.scheduledDate))
    }

    @MainActor
    private struct StatementMatcher {
        let rule: RecurrenceRule
        let previous: RecurrenceRule
        let calendar: Calendar

        init?(rule: RecurrenceRule, previous: RecurrenceRule, calendar: Calendar) {
            guard rule.unit == .month, previous.unit == .month,
                  rule.statementOffset != nil || previous.statementOffset != nil else { return nil }
            self.rule = rule
            self.previous = previous
            self.calendar = calendar
        }

        private func statementDate(of due: Date, in rule: RecurrenceRule, otherDay: Int?) -> Date {
            let due = calendar.startOfDay(for: due)
            if let offset = rule.statementOffset,
               let date = calendar.date(byAdding: .day, value: -offset.days, to: due),
               let days = calendar.range(of: .day, in: .month, for: date),
               calendar.component(.day, from: date) == min(offset.statementDay, days.count) { return date }
            guard let day = rule.statementOffset?.statementDay ?? otherDay else { return due }
            return BillRules.statementDate(
                forDueDate: due, statementDay: day,
                scheduledDay: rule.statementOffset == nil ? calendar.component(.day, from: rule.startDate) : nil,
                calendar: calendar
            ) ?? due
        }

        func compare(_ due: Date, to old: Date) -> ComparisonResult {
            let days = calendar.dateComponents(
                [.day],
                from: statementDate(of: old, in: previous, otherDay: rule.statementOffset?.statementDay),
                to: statementDate(of: due, in: rule, otherDay: previous.statementOffset?.statementDay)
            ).day ?? 0
            return days < -15 ? .orderedAscending : days >= 15 ? .orderedDescending : .orderedSame
        }

        func first(onOrAfter day: Date, laterThan old: Date?) -> (index: Int, date: Date)? {
            var found = BillPlanCoordinator.occurrence(of: rule, onOrAfter: day, calendar: calendar)
            while let old, let current = found, compare(current.date, to: old) != .orderedDescending {
                found = BillPlanCoordinator.occurrence(of: rule, after: current.index, calendar: calendar)
            }
            return found
        }

        func count(from first: (index: Int, date: Date), before old: Date) -> Int {
            var count = 0
            var found: (index: Int, date: Date)? = first
            while let current = found, compare(current.date, to: old) == .orderedAscending {
                count += 1
                found = BillPlanCoordinator.occurrence(of: rule, after: current.index, calendar: calendar)
            }
            return count
        }
    }

    private static func occurrence(
        of rule: RecurrenceRule, after index: Int, calendar: Calendar
    ) -> (index: Int, date: Date)? {
        RecurrenceCalculator.occurrence(rule: rule, index: index + 1, calendar: calendar)
            .map { (index + 1, calendar.startOfDay(for: $0.scheduledDate)) }
    }

    private static func lastPastBill(of plan: BillPlan, today: Date, calendar: Calendar) -> Bill? {
        plan.bills.filter { $0.occurrenceIndex >= 0 && calendar.startOfDay(for: $0.scheduledDueDate) <= today }
            .max { $0.occurrenceIndex < $1.occurrenceIndex }
    }

    private static func nextStoppedPeriod(
        for plan: BillPlan, rule: RecurrenceRule, segment: (base: Int, start: Date), today: Date, calendar: Calendar
    ) -> (number: Int, index: Int, date: Date)? {
        let isByDate = rule.unit == .month || rule.unit == .year
        let start = calendar.startOfDay(for: segment.start)
        guard let first = occurrence(of: rule, onOrAfter: start, calendar: calendar),
              let next = occurrence(of: rule, onOrAfter: max(start, today), calendar: calendar) else { return nil }
        let number = segment.base + next.index - first.index
        guard isByDate, let last = lastPastBill(of: plan, today: today, calendar: calendar),
              first.date != start || number < last.occurrenceIndex else { return (number, next.index, next.date) }
        let day = calendar.startOfDay(for: last.scheduledDueDate)
        let followsRule = occurrence(of: rule, onOrAfter: day, calendar: calendar)?.date == day
        if !followsRule, let matcher = StatementMatcher(rule: rule, previous: rule, calendar: calendar) {
            guard let first = matcher.first(onOrAfter: day, laterThan: day),
                  let next = matcher.first(onOrAfter: max(day, today), laterThan: day) else { return nil }
            return (last.occurrenceIndex + 1 + next.index - first.index, next.index, next.date)
        }
        guard let after = followsRule
            ? calendar.date(byAdding: .day, value: 1, to: day) : calendar.dateInterval(of: .month, for: day)?.end,
              let first = occurrence(of: rule, onOrAfter: after, calendar: calendar),
              let next = occurrence(of: rule, onOrAfter: max(after, today), calendar: calendar) else { return nil }
        return (last.occurrenceIndex + 1 + next.index - first.index, next.index, next.date)
    }

    private static func stoppedSegment(
        for plan: BillPlan, rule: RecurrenceRule, previousRule: RecurrenceRule, today: Date, calendar: Calendar
    ) -> (base: Int, start: Date) {
        let segment = (base: plan.scheduleBaseIndex, start: plan.scheduleEffectiveDate)
        let isChanged = rule != previousRule
        if plan.bills.isEmpty, segment.base == 0 || (isChanged && rule.startDate >= today && plan.stoppedTransitions == nil) {
            return (segment.base, rule.startDate)
        }
        let isByDate = rule.unit == .month || rule.unit == .year
        let last = lastPastBill(of: plan, today: today, calendar: calendar)
        let after = last.flatMap { bill in
            isByDate
                ? calendar.dateInterval(of: .month, for: bill.scheduledDueDate)?.end
                : calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: bill.scheduledDueDate))
        }
        let matcher = StatementMatcher(rule: rule, previous: previousRule, calendar: calendar)
        guard isChanged, rule.unit != .none, let previous = nextStoppedPeriod(
            for: plan, rule: previousRule, segment: segment, today: today, calendar: calendar
        ), let next = matcher.map({ $0.first(onOrAfter: today, laterThan: last?.scheduledDueDate) })
            ?? occurrence(of: rule, onOrAfter: max(after ?? today, today), calendar: calendar) else { return segment }
        var number = previous.number
        if let matcher {
            number -= matcher.count(from: next, before: previous.date)
            var old: (index: Int, date: Date)? = (previous.index, previous.date)
            while let current = old, matcher.compare(next.date, to: current.date) == .orderedDescending {
                number += 1
                old = occurrence(of: previousRule, after: current.index, calendar: calendar)
            }
        } else if isByDate, rule.unit == previousRule.unit,
           let start = periodStart(of: next.date, rule: rule, calendar: calendar),
           let ownStart = periodStart(of: previous.date, rule: rule, calendar: calendar) {
            if next.date < ownStart {
                number -= (occurrence(of: rule, onOrAfter: ownStart, calendar: calendar)?.index ?? next.index) - next.index
            } else {
                number += (occurrence(of: previousRule, onOrAfter: start, calendar: calendar)?.index ?? previous.index) - previous.index
            }
        }
        return (max(number, (last?.occurrenceIndex ?? -1) + 1), next.date)
    }

    static func resumeSchedule(
        for plan: BillPlan, rule: RecurrenceRule, limit: Int?, today: Date, calendar: Calendar
    ) -> (base: Int, effectiveDate: Date, kept: Set<Int>)? {
        guard !plan.isActive else { return nil }
        guard rule.unit != .none else {
            guard calendar.startOfDay(for: rule.startDate) >= today,
                  !plan.bills.contains(where: { calendar.isDate($0.scheduledDueDate, inSameDayAs: rule.startDate) })
            else { return nil }
            return ((plan.bills.map(\.occurrenceIndex).max() ?? -1) + 1, rule.startDate, [])
        }
        let segment = stoppedSegment(
            for: plan, rule: rule, previousRule: plan.recurrenceRule, today: today, calendar: calendar
        )
        guard let next = nextStoppedPeriod(for: plan, rule: rule, segment: segment, today: today, calendar: calendar)
        else { return nil }
        let existing = Set(plan.bills.map(\.occurrenceIndex))
        let kept = Set((plan.stoppedTransitions ?? []).filter {
            $0.index >= 0 && $0.index < segment.base && $0.index < (limit ?? .max)
                && !existing.contains($0.index) && calendar.startOfDay(for: $0.scheduledDate) >= today
        }.map(\.index))
        if kept.isEmpty, let limit, next.number >= limit || (next.number..<limit).allSatisfy(existing.contains) { return nil }
        return (next.number, next.date, kept)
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
    ) throws -> (base: Int, effectiveDate: Date, kept: Set<Int>) {
        let bills = plan.bills
        let history = bills.filter { calendar.startOfDay(for: $0.scheduledDueDate) <= today }
        let firstFuture = bills.lazy.filter {
            $0.occurrenceIndex >= 0 && calendar.startOfDay(for: $0.scheduledDueDate) > today
        }.map(\.occurrenceIndex).min()
        // 旧版本编辑可能把起点抬到未处理账期之后。仅回退到实际存在的期数，保留建计划时跳过的前导期。
        var base = max((history.map(\.occurrenceIndex).max() ?? -1) + 1,
                       min(firstFuture ?? plan.scheduleBaseIndex, plan.scheduleBaseIndex))
        guard rule.unit != .none else { return (base, rule.startDate, []) }
        let previousRule = previousRule ?? plan.recurrenceRule
        if previousRule == rule, let firstFuture, firstFuture < plan.scheduleBaseIndex {
            let kept = bills.filter {
                $0.occurrenceIndex < plan.scheduleBaseIndex && $0.occurrenceIndex < (plan.occurrenceLimit ?? .max)
                    && isCleanFutureOccurrence($0, today: today, calendar: calendar)
            }
            return (plan.scheduleBaseIndex, plan.scheduleEffectiveDate, Set(kept.map(\.occurrenceIndex)))
        }
        // 规则不变时沿用上段的序号映射。即使缩期删除了后续实体，再延长也必须接上原来的周期。
        let continues = previousRule == rule && base >= plan.scheduleBaseIndex
        if !continues, rule.unit == previousRule.unit, rule.unit == .month || rule.unit == .year {
            let matcher = StatementMatcher(rule: rule, previous: previousRule, calendar: calendar)
            let schedule = try matcher.map {
                try movedStatementSchedule(for: plan, matcher: $0, base: base, today: today, calendar: calendar)
            } ?? movedDaySchedule(for: plan, rule: rule, base: base, today: today, calendar: calendar)
            if bills.contains(where: {
                schedule.kept.contains($0.occurrenceIndex)
                    && calendar.startOfDay(for: max($0.scheduledDueDate, $0.dueDate)) >= schedule.effectiveDate
            }) { throw ScheduleIntegrityError.conflictingSchedule }
            if matcher == nil, rule.unit == .month, rule.interval == previousRule.interval, bills.contains(where: { bill in
                guard bill.occurrenceIndex >= schedule.base, !isCleanFutureOccurrence(bill, today: today, calendar: calendar),
                      let month = calendar.date(
                        byAdding: .month, value: (bill.occurrenceIndex - schedule.base) * rule.interval,
                        to: calendar.dateInterval(of: .month, for: schedule.effectiveDate)?.start ?? schedule.effectiveDate
                      ) else { return false }
                return !calendar.isDate(bill.scheduledDueDate, equalTo: month, toGranularity: .month)
            }) { throw ScheduleIntegrityError.conflictingSchedule }
            return schedule
        }
        let startsToday = calendar.isDate(rule.startDate, inSameDayAs: today)
            && !history.contains { calendar.isDate($0.scheduledDueDate, inSameDayAs: today) }
        var effective = startsToday ? today : calendar.date(byAdding: .day, value: 1, to: today) ?? today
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
        if rule.unit != previousRule.unit {
            guard let next = occurrence(of: rule, onOrAfter: effective, calendar: calendar) else {
                throw ScheduleIntegrityError.generationLimitExceeded(planID: plan.id)
            }
            return (base, next.date, [])
        }
        // 已操作前缀也占新规则中的对应序号，例如 20 号已处理、改为 25 号后，下期从下个月起。
        guard let next = RecurrenceCalculator.occurrence(
            rule: rule, index: source + (base - sourceBase), calendar: calendar
        ) else { throw ScheduleIntegrityError.generationLimitExceeded(planID: plan.id) }
        return (base, max(effective, calendar.startOfDay(for: next.scheduledDate)), [])
    }

    private static func movedStatementSchedule(
        for plan: BillPlan, matcher: StatementMatcher, base: Int, today: Date, calendar: Calendar
    ) throws -> (base: Int, effectiveDate: Date, kept: Set<Int>) {
        let bills = plan.bills.sorted { $0.scheduledDueDate < $1.scheduledDueDate }
        var used = bills.last { calendar.startOfDay(for: $0.scheduledDueDate) <= today }?.scheduledDueDate
        var base = base
        var kept = Set<Int>()
        while true {
            let current = bills.first { $0.occurrenceIndex == base }
            if let current, !isCleanFutureOccurrence(current, today: today, calendar: calendar) {
                used = max(used ?? current.scheduledDueDate, current.scheduledDueDate)
                base += 1
                continue
            }
            guard let next = matcher.first(onOrAfter: today, laterThan: used) else {
                throw ScheduleIntegrityError.generationLimitExceeded(planID: plan.id)
            }
            guard let current, base < (plan.occurrenceLimit ?? .max),
                  matcher.compare(next.date, to: current.scheduledDueDate) == .orderedDescending else {
                let taken = bills.map(\.occurrenceIndex).filter { $0 < base }.max() ?? -1
                let earlier = current.map { matcher.count(from: next, before: $0.scheduledDueDate) } ?? 0
                return (max(0, taken + 1, base - earlier), next.date, kept)
            }
            kept.insert(base)
            used = current.scheduledDueDate
            base += 1
        }
    }

    private static func movedDaySchedule(
        for plan: BillPlan, rule: RecurrenceRule, base: Int, today: Date, calendar: Calendar
    ) throws -> (base: Int, effectiveDate: Date, kept: Set<Int>) {
        let bills = plan.bills.sorted { $0.scheduledDueDate < $1.scheduledDueDate }
        var used = bills.last { calendar.startOfDay(for: $0.scheduledDueDate) <= today }?.scheduledDueDate
        var base = base
        var kept = Set<Int>()
        while true {
            let current = bills.first { $0.occurrenceIndex == base }
            if let current, !isCleanFutureOccurrence(current, today: today, calendar: calendar) {
                used = max(used ?? current.scheduledDueDate, current.scheduledDueDate)
                base += 1
                continue
            }
            var earliest = today
            if let used, let month = calendar.dateInterval(of: .month, for: used),
               let after = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: used)) {
                let sharesMonth = current.map {
                    calendar.isDate($0.scheduledDueDate, equalTo: used, toGranularity: .month)
                } ?? false
                earliest = max(today, sharesMonth ? after : month.end)
            }
            guard var next = occurrence(of: rule, onOrAfter: earliest, calendar: calendar),
                  let period = calendar.dateInterval(of: rule.unit == .month ? .month : .year, for: today) else {
                throw ScheduleIntegrityError.generationLimitExceeded(planID: plan.id)
            }
            while bills.contains(where: { $0.occurrenceIndex < base && calendar.isDate($0.dueDate, inSameDayAs: next.date) }),
                  let following = occurrence(of: rule, after: next.index, calendar: calendar) {
                next = following
            }
            let open = bills.filter {
                $0.occurrenceIndex >= base && $0.scheduledDueDate < period.end
                    && isCleanFutureOccurrence($0, today: today, calendar: calendar)
            }.count
            guard let current, open > 0, base < (plan.occurrenceLimit ?? .max),
                  used != nil || rule.startDate < period.end,
                  let last = RecurrenceCalculator.occurrence(rule: rule, index: next.index + open - 1, calendar: calendar),
                  let halfYear = calendar.date(byAdding: .month, value: 6, to: current.scheduledDueDate),
                  last.scheduledDate >= (rule.unit == .month ? period.end : max(period.end, halfYear)) else {
                let ownStart = current.flatMap { periodStart(of: $0.scheduledDueDate, rule: rule, calendar: calendar) }
                if let ownStart, next.date < ownStart, used != nil || rule.startDate < today,
                   let same = occurrence(of: rule, onOrAfter: ownStart, calendar: calendar) {
                    let taken = bills.map(\.occurrenceIndex).filter { $0 < base }.max() ?? -1
                    base = max(0, taken + 1, base - (same.index - next.index))
                }
                return (base, next.date, kept)
            }
            kept.insert(base)
            used = current.scheduledDueDate
            base += 1
        }
    }

    private func occupiesDate(_ bill: Bill, _ day: Date) -> Bool {
        calendar.isDate(bill.scheduledDueDate, inSameDayAs: day)
            || calendar.isDate(bill.dueDate, inSameDayAs: day)
    }

    private func syncProcessedBills(
        _ bills: [Bill], with plan: BillPlan, previous: PlanFieldSnapshot, from effectiveDate: Date
    ) throws {
        if plan.recurrenceUnit == .none {
            let matches = bills.filter { occupiesDate($0, plan.startDate) }
            if matches.count > 1 || matches.contains(where: {
                !$0.isOpen && !calendar.isDate($0.scheduledDueDate, inSameDayAs: plan.startDate)
            }) {
                throw ScheduleIntegrityError.conflictingSchedule
            }
        }
        let today = calendar.startOfDay(for: effectiveDate)
        let processed = bills.filter { !Self.isCleanFutureOccurrence($0, today: today, calendar: calendar) }
        let open = plan.recurrenceUnit == .none ? bills.filter(\.isOpen) : []
        let oneTime = plan.recurrenceUnit != .none ? nil
            : previous.recurrenceUnitRaw == RecurrenceUnit.none.rawValue && open.count == 1 ? open.first
            : processed.map(\.occurrenceIndex) == [0] ? processed.first : nil
        let pending = plan.amountMode == .perOccurrence && plan.category != .reminder
        let wasPending = previous.amountModeRaw == AmountMode.perOccurrence.rawValue
            && previous.categoryRaw != BillCategory.reminder.rawValue
        for bill in processed.filter({ $0.isOpen && $0 !== oneTime }) + [oneTime].compactMap({ $0 }) {
            let shown = (bill.title, bill.categoryRaw, bill.amount, bill.amountPending, bill.dueDate)
            if bill === oneTime, bill.isOpen {
                bill.categoryRaw = plan.categoryRaw
                if !bill.isEdited || plan.note != previous.note { bill.note = plan.note }
                if !bill.isEdited || !calendar.isDate(plan.startDate, inSameDayAs: previous.startDate) {
                    guard !processed.contains(where: { $0 !== bill && occupiesDate($0, plan.startDate) }) else {
                        throw ScheduleIntegrityError.conflictingSchedule
                    }
                    bill.scheduledDueDate = plan.startDate
                    bill.dueDate = plan.startDate
                    bill.billingMonth = calendar.date(
                        from: calendar.dateComponents([.year, .month], from: plan.startDate)
                    ) ?? plan.startDate
                }
                if !bill.isEdited || pending != wasPending || plan.fixedAmount != previous.fixedAmount {
                    let amount = pending ? 0 : (plan.fixedAmount ?? 0)
                    guard amount >= bill.paidAmount else { throw ValidationError.paidAmountExceedsAmount }
                    bill.amount = amount
                    bill.amountPending = pending
                    bill.minimumPayment = pending ? nil : bill.minimumPayment.map { min($0, amount) }
                }
            }
            bill.title = plan.title
            if shown != (bill.title, bill.categoryRaw, bill.amount, bill.amountPending, bill.dueDate) {
                bill.updatedAt = max(now(), bill.updatedAt.addingTimeInterval(0.001))
            }
        }
    }

    private func applyFutureReplacement(
        for plan: BillPlan, bills: [Bill], previousRule: RecurrenceRule, from effectiveDate: Date
    ) throws -> Set<UUID> {
        let today = calendar.startOfDay(for: effectiveDate)
        let rule = plan.recurrenceRule
        guard plan.isActive else {
            (plan.scheduleBaseIndex, plan.scheduleEffectiveDate) = Self.stoppedSegment(
                for: plan, rule: rule, previousRule: previousRule, today: today, calendar: calendar
            )
            if let transitions = plan.stoppedTransitions {
                let remaining = transitions.filter {
                    rule.unit == previousRule.unit && $0.index < plan.scheduleBaseIndex
                        && $0.index < (plan.occurrenceLimit ?? .max)
                }
                try validateTransitions(remaining, for: plan, against: bills)
                plan.stoppedTransitions = remaining.isEmpty ? nil : remaining
            }
            return []
        }
        let schedule = try Self.replacementSchedule(
            for: plan, rule: rule, today: today, calendar: calendar, previousRule: previousRule
        )
        return try applySchedule(schedule, to: plan, bills: bills, today: today)
    }

    private func applySchedule(
        _ schedule: (base: Int, effectiveDate: Date, kept: Set<Int>), to plan: BillPlan, bills: [Bill], today: Date,
        restoring transitions: [StoppedTransition] = []
    ) throws -> Set<UUID> {
        let rule = plan.recurrenceRule
        let clean = bills.filter { Self.isCleanFutureOccurrence($0, today: today, calendar: calendar) }
        let cleanIDs = Set(clean.map(\.id))
        var retained = bills.filter { !cleanIDs.contains($0.id) }
        let occupied = Set(retained.map(\.occurrenceIndex))
        let projection = try Self.bestEffortFutureProjection(
            planID: plan.id, rule: rule, scheduleEffectiveDate: schedule.effectiveDate,
            scheduleBaseIndex: schedule.base, occurrenceLimit: plan.occurrenceLimit,
            existingOccurrenceIndexes: occupied, today: today, calendar: calendar,
            maximumMissingCount: Self.maximumNewOccurrencesPerPlan - transitions.count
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
            for bill in retained where bill.occurrenceIndex < 0 || bill.dueDate != bill.scheduledDueDate {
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
            let isOneTimeDay = projection == nil && rule.unit == .none
                && calendar.isDate(bill.scheduledDueDate, inSameDayAs: rule.startDate)
                && !retained.contains(where: { occupiesDate($0, rule.startDate) })
            if !schedule.kept.contains(bill.occurrenceIndex), !isOneTimeDay {
                guard let projection, offset >= 0, offset < projection.sourceIndexes.count,
                      try dueDate(at: bill.occurrenceIndex) == calendar.startOfDay(for: bill.scheduledDueDate) else {
                    removed.insert(bill.id)
                    modelContext.delete(bill)
                    continue
                }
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
        for transition in transitions {
            modelContext.insert(Bill.makeOccurrence(plan: plan, occurrence: transition, calendar: calendar, now: now()))
        }
        if let projection {
            _ = try ensureOccurrences(for: plan, existing: retained, today: today, projection: projection)
        } else if rule.unit == .none, calendar.startOfDay(for: rule.startDate) >= today,
                  !retained.contains(where: { occupiesDate($0, rule.startDate) }) {
            plan.scheduleBaseIndex = (retained.map(\.occurrenceIndex).max() ?? -1) + 1
            modelContext.insert(Bill.makeOccurrence(
                plan: plan,
                occurrence: RecurrenceOccurrence(index: plan.scheduleBaseIndex, scheduledDate: rule.startDate),
                calendar: calendar,
                now: now()
            ))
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
            "新日期与已有记录、已修改或已跳过的某一期冲突，请调整首次日期或重复周期后再保存。"
        case .illegalOccurrenceIdentity:
            "账单记录异常，无法更新以后各期，请稍后重试或从备份恢复。"
        case .generationLimitExceeded:
            "账单期数过多，无法安排各期，请检查首次日期和重复周期。"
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
        var userMessage: String?
        do {
            try BillPlanCoordinator(modelContext: modelContext).reconcile()
        } catch {
            Logger.persistence.error(
                "周期账期对账失败: \(String(describing: error), privacy: .public)"
            )
            userMessage = (error as? ScheduleIntegrityError)?.errorDescription
                ?? "部分账单未能更新，相关提醒可能不完整，请重新打开应用后重试。"
        }
        await scheduler.refreshBadgeAuthorizationIfNeeded()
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
        bill: Bill,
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
        let report = await NotificationCoordinator(modelContext: modelContext, scheduler: scheduler).reconcile(afterSaving: bill)
        if planFailed { return "已保存，但以后各期未能更新，请重新打开应用后重试。" }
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
    enum SkipError: LocalizedError, Equatable {
        case alreadyHandled

        var errorDescription: String? { "本期账单已变更，请核对最新记录后再操作。" }
    }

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
        guard bill.modelContext != nil, !bill.isDeleted, bill.isSkipped != isSkipped else {
            throw SkipError.alreadyHandled
        }
        if isSkipped && (!bill.isOpen || bill.paidAmount > 0 || bill.completedAt != nil || bill.payments.contains(where: { !$0.isVoided })) {
            throw SkipError.alreadyHandled
        }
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
