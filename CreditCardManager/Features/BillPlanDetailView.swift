import StoreKit
import SwiftData
import SwiftUI

// MARK: - 账单详情（一个计划的全部期数和设置）

extension BillPlan {
    /// 新建时「从下一期开始记」或 29–31 号锚点期的计划，前几期从未生成，进度和总期数从第一期真实账单算起。
    /// 不能直接用 `scheduleBaseIndex`（修改设置会把它抬到保留账期之后），也不能直接用最早一期的序号
    /// （修改设置会删掉排在已操作账期之前的纯净未来账期）。真正跳过的期，原定日期都早于计划建立当天，
    /// 而计划建立当天就是最早一笔账单的创建日；所以只数「原定日期早于最早创建日」的前导序号。
    var installmentCountingBase: Int {
        guard scheduleBaseIndex > 0, recurrenceUnit != .none else { return 0 }
        let indexes = bills.map(\.occurrenceIndex).filter { $0 >= 0 }
        guard let firstIndex = indexes.min(),
              let createdAt = bills.map(\.createdAt).filter({ $0 > .distantPast }).min() else {
            return bills.isEmpty ? scheduleBaseIndex : 0
        }
        let calendar = Calendar.current
        let createdDay = calendar.startOfDay(for: createdAt)
        var skipped = 0
        while skipped < min(firstIndex, scheduleBaseIndex),
              let date = RecurrenceCalculator.occurrence(rule: recurrenceRule, index: skipped, calendar: calendar)?.scheduledDate,
              calendar.startOfDay(for: date) < createdDay {
            skipped += 1
        }
        return skipped
    }

    /// 给用户看的总期数（不含从未生成的跳过期）。
    var displayedOccurrenceLimit: Int? {
        occurrenceLimit.map { max(0, $0 - min(installmentCountingBase, $0)) }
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
    let inRange = plan.bills.filter { (base..<limit).contains($0.occurrenceIndex) }
    let open = plan.bills
        .filter(\.isOpen)
        .min { $0.dueDate < $1.dueDate }

    if let open {
        guard (base..<limit).contains(open.occurrenceIndex) else {
            return "有保留的一期待处理"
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
        : "共 \(total) 期 · 已全部还清"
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
    @State private var editPlan = false
    @State private var copyPlan = false
    @State private var showDeleteConfirm = false
    @State private var showStopConfirm = false
    @State private var isStopping = false
    @State private var isActing = false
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
            header
            if !groups.due.isEmpty {
                Section("待还") {
                    ForEach(groups.due, content: periodRow)
                }
            }
            if !groups.later.isEmpty {
                Section("以后的 \(groups.later.count) 期") {
                    ForEach(groups.later, content: periodRow)
                }
            }
            if !groups.done.isEmpty {
                Section("已还和跳过") {
                    ForEach(groups.done, content: periodRow)
                }
            }
            manageSection
        }
        .navigationTitle(plan.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("复制", systemImage: "doc.on.doc") { copyPlan = true }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .accessibilityLabel("更多")
                .accessibilityIdentifier("plan.detail.menu")
                .disabled(isStopping)
            }
        }
        .navigationDestination(isPresented: $editPlan) {
            BillPlanFormView(plan: plan, notificationScheduler: notificationScheduler)
        }
        .navigationDestination(isPresented: $copyPlan) {
            BillPlanFormView(plan: plan, copying: true, notificationScheduler: notificationScheduler)
        }
        .alert("删除「\(plan.title)」？", isPresented: $showDeleteConfirm) {
            Button("删除", role: .destructive) { deletePlan() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("全部 \(plan.bills.count) 期和还款记录都会删掉，不能恢复。")
        }
        .alert("不再继续这笔账单？", isPresented: $showStopConfirm) {
            Button("不再继续", role: .destructive) { stopPlan() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("以后不再生成新账单，并移除尚未到期且未处理的以后各期及其提醒。已到期、已还款、已修改或已跳过的账单保留，未还清的继续提醒。")
        }
        // 撤销条挂在列表上，底部操作栏在它外面，撤销条不会盖住操作栏。
        .undoToast($toast) { token in
            run(recordsFullPayment: false) { try await $0.undo(token) }
        }
        .safeAreaInset(edge: .bottom) { bottomBar(groups.due) }
        .sheet(item: $fillAmountBill) { bill in
            PendingAmountFillSheet(bill: bill, notificationScheduler: notificationScheduler) { amount, minimum in
                run(recordsFullPayment: true) { try await $0.fillAmountAndMarkPaid(bill, amount: amount, minimumPayment: minimum) }
            }
        }
        .alert(
            "提示",
            isPresented: Binding(
                get: { message != nil },
                set: { if !$0 { message = nil } }
            )
        ) {
            Button("好", role: .cancel) {}
        } message: {
            Text(message ?? "")
        }
    }

    private var header: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text(summaryText)
                    .font(.headline)
                    .accessibilityIdentifier("plan.detail.summary")
                if !plan.isActive {
                    Text("已不再继续 · 已到期和有操作的账单保留")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("plan.detail.stopped")
                }
            }
            if let reference = plan.bankCardNumber, !reference.trimmingCharacters(in: .whitespaces).isEmpty {
                // 只显示脱敏后的文字；读屏与 UI 测试读到的也是同一串。
                let masked = SensitiveReferenceFormatter.displayText(reference, category: plan.category)
                Text(masked)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(masked)
                    .accessibilityIdentifier("plan.detail.reference")
            }
            if plan.recurrenceUnit != .none, let limit = plan.displayedOccurrenceLimit {
                HStack {
                    Text("共 \(limit) 期")
                        .accessibilityIdentifier("plan.detail.occurrenceLimit")
                    Spacer()
                    if let progress = installmentProgressText(plan, now: Date(), calendar: calendar) {
                        Text(progress)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.trailing)
                            .accessibilityIdentifier("plan.detail.installmentProgress")
                    }
                }
                .font(.subheadline)
            }
            if let note = plan.note?.nilIfEmpty {
                Text(note)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// 「每月12日还款 · 提前3天提醒 · 已还3期」。
    private var summaryText: String {
        let verb = plan.category == .reminder ? "到期" : "还款"
        let start = calendar.dateComponents([.month, .day, .weekday], from: plan.startDate)
        let day = start.day ?? 1
        let interval = max(1, plan.recurrenceInterval)
        let rule: String = switch plan.recurrenceUnit {
        case .none:
            "一次性 · " + (plan.bills.map(\.dueDate).min().map { AppFormat.dueDate($0) } ?? "") + verb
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
            parts.append(earliest == 0 ? "当天提醒" : "提前\(earliest)天提醒")
        }
        let paid = plan.bills.filter { !$0.isOpen && !$0.isSkipped }.count
        if paid > 0 { parts.append("已还\(paid)期") }
        return parts.joined(separator: " · ")
    }

    private func periodRow(_ bill: Bill) -> some View {
        let status = bill.statusStyle()
        return NavigationLink {
            BillOccurrenceDetailView(bill: bill, notificationScheduler: notificationScheduler, showsPlanLink: false)
        } label: {
            HStack(spacing: 8) {
                Text(AppFormat.dueDate(bill.dueDate))
                    .font(.headline)
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 2) {
                    if !bill.isReminderItem, !bill.amountPending {
                        Text(AppFormat.currency(bill.amount))
                            .font(.headline.monospacedDigit())
                    }
                    Label(status.title, systemImage: status.symbol)
                        .font(.subheadline)
                        .foregroundStyle(status.tint)
                }
            }
        }
        .accessibilityIdentifier("plan.detail.instance")
    }

    private var manageSection: some View {
        Section {
            Button {
                editPlan = true
            } label: {
                Label("修改设置", systemImage: "slider.horizontal.3")
            }
            .accessibilityIdentifier("plan.detail.edit")
            if plan.isActive {
                Button {
                    showStopConfirm = true
                } label: {
                    Label("不再继续（保留记录）", systemImage: "pause.circle")
                }
                .accessibilityIdentifier("plan.detail.stop")
            }
            Button(role: .destructive) {
                showDeleteConfirm = true
            } label: {
                // 一行放得下；还款记录也会删掉在确认框里写明。
                Label("删除整笔账单（共 \(plan.bills.count) 期）", systemImage: "trash")
            }
            .accessibilityIdentifier("plan.detail.delete")
        }
        // 按钮文字一行，大字号下缩小字号而不折行。
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .disabled(isStopping || isActing)
    }

    /// 只有一个主按钮，处理最早一期；全部还清时整条隐藏。
    @ViewBuilder
    private func bottomBar(_ due: [Bill]) -> some View {
        if let bill = due.first {
            Button(primaryTitle(bill, hasMoreDue: due.count > 1)) { primaryAction(bill) }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(isActing || isStopping)
                .accessibilityIdentifier("plan.detail.repay")
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(.bar)
        }
    }

    /// 合并了好几期没还时写明是哪一期，免得以为点一下就全还了。
    private func primaryTitle(_ bill: Bill, hasMoreDue: Bool) -> String {
        if bill.isReminderItem { return hasMoreDue ? "办理 \(AppFormat.dueDate(bill.dueDate))一期" : "已办" }
        if bill.amountPending { return "填写本期金额" }
        let amount = AppFormat.currency(BillRules.remaining(amount: bill.amount, paid: bill.paidAmount))
        return hasMoreDue ? "还清 \(AppFormat.dueDate(bill.dueDate))一期 \(amount)" : "我已还清 \(amount)"
    }

    private func primaryAction(_ bill: Bill) {
        if bill.isReminderItem {
            run(recordsFullPayment: false) { try await $0.markDone(bill) }
        } else if bill.amountPending {
            fillAmountBill = bill
        } else {
            run(recordsFullPayment: true) { try await $0.markFullyPaid(bill) }
        }
    }

    /// 与单期详情相同：成功给撤销条；保存后有问题就弹提示，并且不请求评分。
    private func run(
        recordsFullPayment: Bool,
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
                Haptics.success()
                toast = UndoToastItem(message: outcome.message, undo: outcome.undo)
                let warning = quickActionWarning(outcome.report, scheduler: notificationScheduler)
                if let warning { message = warning }
                if recordsFullPayment, RatingPromptPolicy.recordFullyPaid(), warning == nil {
                    requestReview()
                }
            } catch {
                Haptics.failure()
                message = (error as? LocalizedError)?.errorDescription ?? "没有保存成功，请稍后重试。"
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
                    message = "已不再继续，但\(report.capacityDescription)"
                } else if !report.isSuccessful {
                    message = "已不再继续，但提醒没有全部更新，请稍后重开 App 再试。"
                }
            }
        } catch {
            message = "没有保存成功，账单没有变化，请稍后重试。"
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
            return
        }
        dismiss()
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
