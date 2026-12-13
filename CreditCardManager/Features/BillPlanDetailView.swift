import StoreKit
import SwiftData
import SwiftUI

// MARK: - 账单详情（一个计划的全部期数和设置）

extension BillPlan {
    /// 新建时「从下一期开始记」或 29–31 号锚点期的计划，前几期从未生成，进度和总期数从第一期真实账单算起。
    /// 修改设置会抬高生效序号，但已有账期仍保留序号。用首笔真实账期限制偏移，不能用改过的日期倒推。
    var installmentCountingBase: Int {
        guard scheduleBaseIndex > 0, recurrenceUnit != .none else { return 0 }
        guard let first = bills.lazy.map(\.occurrenceIndex).filter({ $0 >= 0 }).min() else {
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
    guard plan.isActive else { return "原计划 \(total) 期 · 已停止" }
    let inRange = plan.bills.filter { (base..<limit).contains($0.occurrenceIndex) }
    let open = plan.bills
        .filter(\.isOpen)
        .min { $0.dueDate < $1.dueDate }

    if let open {
        guard (base..<limit).contains(open.occurrenceIndex) else {
            return "保留账期待处理"
        }
        let number = min(total, max(1, open.occurrenceIndex - base + 1))
        return number == total
            ? "第 \(number)/\(total) 期 · 最后一期待处理"
            : "第 \(number)/\(total) 期 · 进行中"
    }
    let expectedIndexes = Set(base..<limit)
    let generatedIndexes = Set(inRange.map(\.occurrenceIndex))
    guard plan.hasGeneratedLastOccurrence, generatedIndexes == expectedIndexes else {
        return "进行中 · 共 \(total) 期"
    }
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
    @State private var fillAmountBill: Bill?
    @State private var recordedBill: Bill?
    @State private var editPlan = false
    @State private var copyPlan = false
    @State private var showsLater = false
    @State private var showDeleteConfirm = false
    @State private var showStopConfirm = false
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

    var body: some View {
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
                        isUpdating: isActing || isStopping || fillAmountBill != nil || editPlan
                    )
                    .id(first.id)
                }
            }
            header
            if groups.due.count > 1 {
                Section("其他待处理账期") {
                    ForEach(groups.due.dropFirst()) { periodRow($0) }
                }
            }
            if !groups.done.isEmpty {
                Section("历史账期 · \(groups.done.count)") {
                    ForEach(groups.done) { periodRow($0) }
                }
            }
            if !groups.later.isEmpty {
                Section {
                    Button {
                        withAnimation { showsLater.toggle() }
                    } label: {
                        HStack {
                            Text("未来账期（\(groups.later.count) 期）").font(.headline)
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
                Button("复制计划") { copyPlan = true }
                    .accessibilityIdentifier("plan.detail.copy")
                    .disabled(isStopping || isActing)
            }
        }
        .navigationDestination(isPresented: $editPlan) {
            BillPlanFormView(plan: plan, notificationScheduler: notificationScheduler)
        }
        .navigationDestination(isPresented: $copyPlan) {
            BillPlanFormView(plan: plan, copying: true, notificationScheduler: notificationScheduler)
        }
        .navigationDestination(item: $recordedBill) { bill in
            BillOccurrenceDetailView(bill: bill, notificationScheduler: notificationScheduler, showsPlanLink: false)
        }
        .alert("删除「\(planTitle)」？", isPresented: $showDeleteConfirm) {
            Button("删除", role: .destructive) { deletePlan() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("账单计划、全部 \(plan.bills.count) 期及相关还款记录将永久删除，相关提醒将取消。此操作无法撤销。")
        }
        .alert("停止后续账期？", isPresented: $showStopConfirm) {
            Button("确认停止", role: .destructive) { stopPlan() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("停止后不再生成新账期，并移除尚未到期且未处理的账期及其提醒。已到期、已还款、已修改或已跳过的账期及相关记录将保留。未结清账期仍按原规则安排提醒。")
        }
        // 撤销条挂在列表上，底部操作栏在它外面，撤销条不会盖住操作栏。
        .undoToast($toast, isBusy: isActing || isStopping, onViewBill: { id in
            recordedBill = plan.bills.first { $0.id == id }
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
        Section("账单计划") {
            VStack(alignment: .leading, spacing: 8) {
                Text(summaryText)
                    .font(.body.weight(.medium))
                    .foregroundStyle(AppStyle.ink)
                    .accessibilityIdentifier("plan.detail.summary")
                if !plan.isActive {
                    Text("已停止生成新账期，历史记录已保留")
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
        Button { editPlan = true } label: {
            Text("修改计划").frame(minHeight: 44).contentShape(Rectangle())
        }
        .accessibilityIdentifier("plan.detail.edit")
        if plan.isActive {
            Button { showStopConfirm = true } label: {
                Text("停止计划").frame(minHeight: 44).contentShape(Rectangle())
            }
            .accessibilityHint("保留历史记录，停止生成后续账期")
            .accessibilityIdentifier("plan.detail.stop")
        }
        Button(role: .destructive) { showDeleteConfirm = true } label: {
            Text("删除整笔账单").frame(minHeight: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("删除整笔账单，共 \(plan.bills.count) 期")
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
            parts.append(earliest == 0 ? "设置为当天提醒" : "提前 \(earliest) 天提醒")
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
                        BillAmountStatus(bill: bill)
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
                if preview { recordedBill = bill } else { primaryAction(bill) }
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
        return hasMoreDue ? "记录全额还款 · 最早一期 \(amount) · \(date)" : "记录全额还款 \(amount) · \(date)"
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
        guard !isStopping, plan.isActive else { return }
        do {
            let removedIDs = try BillPlanCoordinator(modelContext: modelContext)
                .stopPlan(plan, asOf: Date())
            isStopping = true
            Task {
                await notificationScheduler.cancel(billIDs: Array(removedIDs)).value
                let report = await NotificationCoordinator(
                    modelContext: modelContext,
                    scheduler: notificationScheduler
                ).reconcile()
                isStopping = false
                if notificationScheduler.shouldPresentCapacityWarning(for: report) {
                    message = "已停止后续账期，但\(report.capacityDescription)"
                } else if !report.isSuccessful, !report.failedOnlyForAuthorization {
                    message = "已停止后续账期，部分提醒更新失败。请稍后重新打开应用。"
                }
            }
        } catch {
            message = "停止失败。账单未变更，请稍后重试。"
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
