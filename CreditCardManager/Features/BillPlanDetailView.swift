import StoreKit
import SwiftData
import SwiftUI

// MARK: - 账单详情（一个计划的全部期数和设置）

extension BillPlan {
    /// 新建时「从下一期开始记」或 29–31 号锚点期的计划，前几期从未生成，进度和总期数从第一期真实账单算起。
    /// 修改设置会抬高生效序号，但已有账期仍保留序号。用首笔真实账期限制偏移，不能用改过的日期倒推。
    var installmentCountingBase: Int {
        guard scheduleBaseIndex > 0, recurrenceUnit != .none else { return 0 }
        let firstBill = bills.lazy.map(\.occurrenceIndex).filter { $0 >= 0 }.min()
        let firstTransition = stoppedTransitions?.map(\.index).min()
        guard let first = [firstBill, firstTransition].compactMap({ $0 }).min() else {
            return bills.isEmpty ? scheduleBaseIndex : 0
        }
        return min(first, scheduleBaseIndex)
    }

    /// 给用户看的总期数（不含从未生成的跳过期）。
    var displayedOccurrenceLimit: Int? {
        occurrenceLimit.map { max(0, $0 - min(installmentCountingBase, $0)) }
    }

    var maskedCardSuffix: String? {
        guard category == .creditCard else { return nil }
        if let suffix = bills.first?.homeCardSuffix { return suffix }
        for value in [bankCardNumber, card?.lastFour].compactMap({ $0 }) {
            let digits = SensitiveReferenceFormatter.lastFourDigits(from: value)
            if !digits.contains("*") { return "尾号" + digits }
        }
        return nil
    }
}

func installmentProgressText(
    _ plan: BillPlan,
    now: Date = Date(),
    calendar: Calendar = .current
) -> String? {
    guard plan.recurrenceUnit != .none, let limit = plan.occurrenceLimit, limit > 0 else { return nil }
    // 改小总期数后，跳过期可能多于总期数；不夹住会构造出 `base..<limit` 的倒序区间直接崩溃。
    let base = min(plan.installmentCountingBase, limit)
    let total = limit - base
    guard total > 0 else { return nil }
    guard plan.isActive else { return "原定 \(total) 期 · 已停止" }
    let inRange = plan.bills.filter { (base..<limit).contains($0.occurrenceIndex) }
    let open = plan.bills
        .filter(\.isOpen)
        .min { $0.dueDate < $1.dueDate }

    if let open {
        guard (base..<limit).contains(open.occurrenceIndex) else {
            return "总期数外仍有待处理"
        }
        let number = min(total, max(1, open.occurrenceIndex - base + 1))
        return number == total
            ? "第 \(number)/\(total) 期 · 最后一期待处理"
            : "第 \(number)/\(total) 期 · 进行中"
    }
    let generatedIndexes = Set(inRange.map(\.occurrenceIndex))
    guard plan.hasGeneratedLastOccurrence,
          (min(max(base, plan.scheduleBaseIndex), limit)..<limit).allSatisfy(generatedIndexes.contains) else {
        return "进行中 · 共 \(total) 期"
    }
    guard generatedIndexes.count == total else { return "共 \(total) 期 · 已结束" }
    return inRange.contains(where: \.isSkipped)
        ? "共 \(total) 期 · 已结束（含跳过）"
        : "共 \(total) 期 · " + (plan.category == .reminder ? "已全部办理" : "已全部还清")
}

struct BillPlanDetailView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(\.requestReview) private var requestReview
    @Query private var storedPlans: [BillPlan]
    let plan: BillPlan
    let notificationScheduler: NotificationScheduler
    private let planID: UUID

    private let calendar = Calendar.current
    private enum Destination: Hashable {
        case edit, copy, bill(Bill)
    }

    @State private var fillAmountBill: Bill?
    @State private var destination: Destination?
    @State private var showsLater = false
    @State private var showDeleteConfirm = false
    @State private var showStopConfirm = false
    @State private var showResumeConfirm = false
    @State private var isStopping = false
    @State private var isActing = false
    @State private var lastCompletedBillID: UUID?
    @State private var message: String?
    @State private var toast: UndoToastItem?

    init(plan: BillPlan, notificationScheduler: NotificationScheduler) {
        self.plan = plan
        self.notificationScheduler = notificationScheduler
        planID = plan.id
    }

    // ponytail: 存活检查线性扫描计划；数量显著增大后再提供稳定 ID 索引。
    // 不在嵌套详情初始化动态 Query：iOS 27 实测会反复刷新视图。
    private var isPlanAvailable: Bool { storedPlans.contains { $0.id == planID } }

    /// 期数分三组。「待还」只放已到还款日、或最早一期没还完的；提前排好的未来期放「以后」，
    /// 不然每个计划预排的十几期都会挤进「待还」。
    struct PeriodGroups: Equatable {
        var due: [Bill]
        var later: [Bill]
        var done: [Bill]
    }

    static func periodGroups(_ bills: [Bill], now: Date, calendar: Calendar) -> PeriodGroups {
        let today = calendar.startOfDay(for: now)
        let open = bills.filter(\.isOpen).sorted {
            $0.dueDate != $1.dueDate ? $0.dueDate < $1.dueDate : $0.occurrenceIndex < $1.occurrenceIndex
        }
        let earliestID = open.first?.id
        let due = open.filter { $0.id == earliestID || calendar.startOfDay(for: $0.dueDate) <= today }
        let dueIDs = Set(due.map(\.id))
        return PeriodGroups(
            due: due,
            later: open.filter { !dueIDs.contains($0.id) },
            done: bills.filter { !$0.isOpen }.sorted {
                $0.dueDate != $1.dueDate ? $0.dueDate > $1.dueDate : $0.occurrenceIndex > $1.occurrenceIndex
            }
        )
    }

    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let _ = scenePhase
        Group {
            if isPlanAvailable {
                planContent
            } else {
                Color.clear
            }
        }
        .onChange(of: isPlanAvailable) { _, available in
            if !available { dismiss() }
        }
    }

    private var planContent: some View {
        let groups = Self.periodGroups(plan.bills, now: Date(), calendar: calendar)
        return List {
            if let first = groups.due.first {
                Section {
                    periodRow(first, isCurrent: true)
                    OccurrenceReminderRow(
                        bill: first,
                        notificationScheduler: notificationScheduler,
                        isUpdating: isActing || isStopping || fillAmountBill != nil || destination == .edit
                    )
                    .id(first.id)
                }
            }
            header
            if groups.due.count > 1 {
                Section("其他待处理") {
                    ForEach(groups.due.dropFirst()) { periodRow($0) }
                }
            }
            if !groups.done.isEmpty {
                Section("已处理 · \(groups.done.count)") {
                    ForEach(groups.done) { periodRow($0) }
                }
            }
            if !groups.later.isEmpty {
                Section {
                    Button {
                        withAnimation { showsLater.toggle() }
                    } label: {
                        HStack {
                            Text("以后各期（\(groups.later.count) 期）").font(.headline)
                            Spacer()
                            AppIcon(showsLater ? "chevron-up" : "chevron-down", size: 18)
                                .foregroundStyle(AppStyle.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(showsLater ? "已展开" : "已收起")
                    .accessibilityIdentifier("plan.detail.later")
                    if showsLater {
                        ForEach(groups.later) { periodRow($0) }
                    }
                }
            }
        }
        .appListStyle()
        .navigationTitle(plan.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("复制账单") { destination = .copy }
                    .accessibilityIdentifier("plan.detail.copy")
                    .disabled(isStopping || isActing)
            }
        }
        .navigationDestination(item: $destination) { destination in
            switch destination {
            case .edit:
                BillPlanFormView(plan: plan, notificationScheduler: notificationScheduler)
            case .copy:
                BillPlanFormView(plan: plan, copying: true, notificationScheduler: notificationScheduler)
            case let .bill(bill):
                BillOccurrenceDetailView(bill: bill, notificationScheduler: notificationScheduler, showsPlanLink: false)
            }
        }
        .alert("删除「\(planTitle)」？", isPresented: $showDeleteConfirm) {
            Button("删除", role: .destructive) { deletePlan() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("整笔账单（共 \(plan.bills.count) 期）及全部记录将永久删除，相关提醒将取消。此操作无法撤销。")
        }
        .alert("停止账单？", isPresented: $showStopConfirm) {
            Button("确认停止", role: .destructive) { stopPlan() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("停止后不再新增以后各期，尚未到期且未处理的各期及其提醒将移除。已到期、已有记录、已修改或已跳过的各期会保留，未结清的仍按原设置提醒。之后可恢复账单。")
        }
        .alert("恢复账单？", isPresented: $showResumeConfirm) {
            Button("恢复") { resumePlan() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("从今天起继续安排以后各期和提醒，停止期间错过的各期不再补上。")
        }
        // 撤销条挂在列表上，底部操作栏在它外面，撤销条不会盖住操作栏。
        .undoToast($toast, isBusy: isActing || isStopping, onViewBill: { id in
            destination = plan.bills.first { $0.id == id }.map(Destination.bill)
        }) { token in
            run { try await $0.undo(token) }
        }
        .safeAreaInset(edge: .bottom) { bottomBar(groups.due) }
        .sheet(item: $fillAmountBill) { bill in
            PendingAmountFillSheet(bill: bill, notificationScheduler: notificationScheduler) { amount, minimum in
                run(paidBill: bill) { try await $0.fillAmountAndMarkPaid(bill, amount: amount, minimumPayment: minimum) }
            }
        }
        .alert(
            "提示",
            isPresented: Binding(
                get: { message != nil },
                set: { if !$0 { message = nil } }
            )
        ) {
            Button("确定", role: .cancel) {}
        } message: {
            Text(message ?? "")
        }
    }

    private var planTitle: String {
        [plan.title, plan.maskedCardSuffix].compactMap { $0 }.joined(separator: " · ")
    }

    private var referenceText: String? {
        if plan.category == .creditCard { return plan.maskedCardSuffix }
        guard let reference = plan.bankCardNumber, !reference.trimmingCharacters(in: .whitespaces).isEmpty else {
            return nil
        }
        return SensitiveReferenceFormatter.displayText(reference, category: plan.category)
    }

    private var header: some View {
        Section("账单设置") {
            VStack(alignment: .leading, spacing: 8) {
                Text(summaryText)
                    .font(.body.weight(.medium))
                    .foregroundStyle(AppStyle.ink)
                    .accessibilityIdentifier("plan.detail.summary")
                if !plan.isActive {
                    Text("账单已停止，已有记录仍保留")
                        .font(.subheadline)
                        .foregroundStyle(AppStyle.secondary)
                        .accessibilityIdentifier("plan.detail.stopped")
                }
                if let masked = referenceText {
                    Text(masked)
                        .font(.subheadline)
                        .foregroundStyle(AppStyle.secondary)
                        .accessibilityIdentifier("plan.detail.reference")
                }
            }
            .padding(.vertical, 4)
            if plan.recurrenceUnit != .none, let limit = plan.displayedOccurrenceLimit {
                VStack(alignment: .leading, spacing: 8) {
                    Text("分期进度")
                        .font(.subheadline.weight(.medium))
                        .accessibilityIdentifier("plan.detail.occurrenceLimit")
                        .accessibilityLabel("共 \(limit) 期")
                    if let progress = installmentProgressText(plan, now: Date(), calendar: calendar) {
                        Text(progress)
                            .foregroundStyle(AppStyle.secondary)
                            .accessibilityIdentifier("plan.detail.installmentProgress")
                    } else {
                        Text("共 \(limit) 期").foregroundStyle(AppStyle.secondary)
                    }
                }
                .font(.subheadline.monospacedDigit())
            }
            if let note = plan.note?.nilIfEmpty {
                Text(note)
                    .font(.subheadline)
                    .foregroundStyle(AppStyle.secondary)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 18) { planActions }
                VStack(alignment: .leading, spacing: 4) { planActions }
            }
            .buttonStyle(.borderless)
            .font(.subheadline.weight(.semibold))
            .disabled(isStopping || isActing)
        }
    }

    @ViewBuilder
    private var planActions: some View {
        Button { destination = .edit } label: {
            Text("修改账单").frame(minHeight: 44).contentShape(Rectangle())
        }
        .accessibilityIdentifier("plan.detail.edit")
        if plan.isActive {
            Button { showStopConfirm = true } label: {
                Text("停止账单").frame(minHeight: 44).contentShape(Rectangle())
            }
            .accessibilityHint("已有记录会保留，不再新增以后各期")
            .accessibilityIdentifier("plan.detail.stop")
        } else if BillPlanCoordinator.resumeSchedule(
            for: plan, rule: plan.recurrenceRule, limit: plan.occurrenceLimit,
            today: calendar.startOfDay(for: Date()), calendar: calendar
        ) != nil {
            Button { showResumeConfirm = true } label: {
                Text("恢复账单").frame(minHeight: 44).contentShape(Rectangle())
            }
            .accessibilityHint("从今天起继续安排以后各期")
            .accessibilityIdentifier("plan.detail.resume")
        }
        Button(role: .destructive) { showDeleteConfirm = true } label: {
            Text("删除账单").frame(minHeight: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("删除账单，共 \(plan.bills.count) 期")
        .accessibilityIdentifier("plan.detail.delete")
    }

    private var summaryText: String {
        let verb = plan.category == .reminder ? "到期" : "还款"
        let start = calendar.dateComponents([.month, .day, .weekday], from: plan.startDate)
        let day = start.day ?? 1
        let interval = max(1, plan.recurrenceInterval)
        let rule: String = switch plan.recurrenceUnit {
        case .none:
            "单次\(verb)"
        case .day:
            interval == 1 ? "每天\(verb)" : "每 \(interval) 天\(verb)一次"
        case .week:
            interval == 1
                ? "每周\(["日", "一", "二", "三", "四", "五", "六"][((start.weekday ?? 1) - 1) % 7])\(verb)"
                : "每 \(interval) 周\(verb)一次"
        case .month:
            if let offset = plan.statementOffset {
                "账单日（每月\(offset.statementDay)日）后第 \(offset.days) 天\(verb)"
            } else {
                interval == 1 ? "每月\(day)日\(verb)" : "每 \(interval) 个月的\(day)日\(verb)"
            }
        case .year:
            "每年\(start.month ?? 1)月\(day)日\(verb)"
        }
        var parts = [rule]
        if let earliest = plan.reminderOffsets.first {
            parts.append(earliest == 0 ? "当天提醒" : "提前 \(earliest) 天提醒")
        }
        let paid = plan.bills.filter { !$0.isOpen && !$0.isSkipped }.count
        if paid > 0 { parts.append((plan.category == .reminder ? "已办理" : "已还清") + " \(paid) 期") }
        return parts.joined(separator: " · ")
    }

    private func periodRow(_ bill: Bill, isCurrent: Bool = false) -> some View {
        NavigationLink {
            BillOccurrenceDetailView(bill: bill, notificationScheduler: notificationScheduler, showsPlanLink: false)
        } label: {
            let date = VStack(alignment: .leading, spacing: 5) {
                if isCurrent {
                    Text(bill.isReminderItem ? "当前到期日" : "当前还款日")
                        .font(.subheadline)
                        .foregroundStyle(AppStyle.secondary)
                }
                Text(AppFormat.dueDate(bill.dueDate))
                    .font(isCurrent ? .headline : .body.weight(.medium))
                    .foregroundStyle(AppStyle.ink)
            }
            HStack(alignment: .top, spacing: 12) {
                if isCurrent { BillCategoryIcon(category: bill.category, size: 42) }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        date
                        Spacer(minLength: 4)
                        BillAmountStatus(bill: bill)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        date
                        BillAmountStatus(bill: bill, alignment: .leading)
                    }
                }
            }
            .padding(.vertical, isCurrent ? 10 : 4)
        }
        .accessibilityIdentifier("plan.detail.instance")
    }

    /// 只有一个主按钮，处理最早一期；全部还清时整条隐藏。
    @ViewBuilder
    private func bottomBar(_ due: [Bill]) -> some View {
        if let bill = due.first {
            // 撤销条消失后，原位置也不能自动变回写账按钮。
            let preview = lastCompletedBillID != nil && lastCompletedBillID != bill.id
            Button(primaryTitle(bill, hasMoreDue: due.count > 1, preview: preview)) {
                if preview { destination = .bill(bill) } else { primaryAction(bill) }
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(isActing || isStopping)
            .accessibilityIdentifier("plan.detail.repay")
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(.bar)
        }
    }

    private func primaryTitle(_ bill: Bill, hasMoreDue: Bool, preview: Bool) -> String {
        let date = AppFormat.dueDate(bill.dueDate)
        if bill.isReminderItem { return (preview ? "查看下一期" : "标记为已办理") + " · " + date }
        if bill.amountPending { return (preview ? "查看下一期" : "填写本期金额") + " · " + date }
        let amount = AppFormat.currency(BillRules.remaining(amount: bill.amount, paid: bill.paidAmount))
        if preview { return "查看下一期 · \(date) · \(amount)" }
        return hasMoreDue ? "记录全额还款 · 最早一期 \(amount)" : "记录全额还款 \(amount) · \(date)"
    }

    private func primaryAction(_ bill: Bill) {
        if bill.isReminderItem {
            run { try await $0.markDone(bill) }
        } else if bill.amountPending {
            fillAmountBill = bill
        } else {
            run(paidBill: bill) { try await $0.markFullyPaid(bill) }
        }
    }

    /// 与单期详情相同：成功给撤销条；保存后有问题就弹提示，并且不请求评分。
    private func run(
        paidBill: Bill? = nil,
        _ operation: @escaping (BillQuickActions) async throws -> BillQuickActions.Outcome
    ) {
        guard !isActing else { return }
        isActing = true
        Task {
            defer { isActing = false }
            do {
                let outcome = try await operation(
                    BillQuickActions(modelContext: modelContext, notificationScheduler: notificationScheduler)
                )
                if !outcome.recordChanged {
                    switch outcome.undo {
                    case let .payment(id, _, _), let .completion(id, _): lastCompletedBillID = id
                    case nil: lastCompletedBillID = nil
                    }
                    Haptics.success()
                }
                toast = UndoToastItem(
                    message: outcome.message,
                    undo: outcome.undo,
                    billID: outcome.isCurrentFullPayment ? paidBill?.id : nil,
                    needsReview: outcome.recordChanged
                )
                let warning = quickActionWarning(outcome.report, scheduler: notificationScheduler)
                if let warning { message = warning }
                if outcome.isCurrentFullPayment, warning == nil, RatingPromptPolicy.recordFullyPaid() {
                    requestReview()
                }
            } catch {
                Haptics.failure()
                message = (error as? LocalizedError)?.errorDescription ?? "保存失败，请稍后重试。"
            }
        }
    }

    /// 停止重复计划但保留用户历史；先保存，再精确清理被移除账期的提醒。
    private func stopPlan() {
        guard plan.isActive else { return }
        updatePlan(done: "账单已停止", failed: "停止失败。账单未变更，请稍后重试。") {
            try $0.stopPlan(plan, asOf: Date())
        }
    }

    private func resumePlan() {
        updatePlan(done: "账单已恢复", failed: "恢复失败。账单未变更，请稍后重试或先修改还款日。") {
            try $0.resumePlan(plan, asOf: Date())
        }
    }

    private func updatePlan(done: String, failed: String, _ change: (BillPlanCoordinator) throws -> Set<UUID>) {
        guard !isStopping else { return }
        do {
            let removedIDs = try change(BillPlanCoordinator(modelContext: modelContext))
            isStopping = true
            Task {
                await notificationScheduler.cancel(billIDs: Array(removedIDs)).value
                let report = await NotificationCoordinator(
                    modelContext: modelContext,
                    scheduler: notificationScheduler
                ).reconcile()
                isStopping = false
                if notificationScheduler.shouldPresentCapacityWarning(for: report) {
                    message = "\(done)，但\(report.capacityDescription)"
                } else if !report.isSuccessful, !report.failedOnlyForAuthorization {
                    message = "\(done)，部分提醒更新失败。请稍后重新打开应用。"
                }
            }
        } catch ScheduleIntegrityError.conflictingSchedule {
            message = "各期日期重叠或顺序异常，账单未变更。请核对本期和下一期的日期，修改还款日后再操作。"
        } catch let error as ScheduleIntegrityError {
            message = error.localizedDescription
        } catch {
            message = failed
        }
    }

    /// 删除整个账单计划及其全部账单实例。硬约束：先存库成功，再取消通知（见 BillPlanDeletion）。
    private func deletePlan() {
        do {
            try BillPlanDeletion.delete(
                plan,
                modelContext: modelContext,
                notificationScheduler: notificationScheduler
            )
        } catch {
            message = "删除失败，请稍后重试。"
        }
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
