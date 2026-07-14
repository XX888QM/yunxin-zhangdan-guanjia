import SwiftData
import SwiftUI

struct CardListView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: [
        SortDescriptor(\CreditCard.bankName),
        SortDescriptor(\CreditCard.nickname)
    ]) private var cards: [CreditCard]

    let notificationScheduler: NotificationScheduler

    @State private var showsAddCard = false
    @State private var cardToDelete: CreditCard?
    @State private var deletionError: String?

    var body: some View {
        NavigationStack {
            Group {
                if cards.isEmpty {
                    ContentUnavailableView {
                        Label("还没有信用卡", systemImage: "creditcard")
                    } description: {
                        Text("添加信用卡后即可记录账单和还款日")
                    } actions: {
                        Button("添加信用卡") {
                            showsAddCard = true
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .accessibilityIdentifier("card.add")
                    }
                    .accessibilityIdentifier("card.empty")
                } else {
                    List {
                        ForEach(cards) { card in
                            NavigationLink {
                                CardFormView(
                                    card: card,
                                    notificationScheduler: notificationScheduler
                                )
                            } label: {
                                CardRow(card: card)
                            }
                            .accessibilityIdentifier("card.row")
                        }
                        .onDelete { offsets in
                            cardToDelete = offsets.first.map { cards[$0] }
                        }
                    }
                }
            }
            .navigationTitle("卡片")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("添加信用卡", systemImage: "plus") {
                        showsAddCard = true
                    }
                    .accessibilityIdentifier("card.add")
                }
            }
            .sheet(isPresented: $showsAddCard) {
                NavigationStack {
                    CardFormView(notificationScheduler: notificationScheduler)
                }
            }
            .confirmationDialog(
                "删除这张信用卡？",
                isPresented: Binding(
                    get: { cardToDelete != nil },
                    set: { if !$0 { cardToDelete = nil } }
                ),
                presenting: cardToDelete
            ) { card in
                Button("删除信用卡和关联账单", role: .destructive) {
                    delete(card)
                }
                Button("取消", role: .cancel) {}
            } message: { card in
                Text("将同时删除 \(card.bills.count) 条关联账单，此操作无法撤销。")
            }
            .alert(
                "删除失败",
                isPresented: Binding(
                    get: { deletionError != nil },
                    set: { if !$0 { deletionError = nil } }
                )
            ) {
                Button("好", role: .cancel) {}
            } message: {
                Text(deletionError ?? "请稍后重试")
            }
        }
    }

    private func delete(_ card: CreditCard) {
        let billIDs = card.bills.map(\.id)
        modelContext.delete(card)
        do {
            try modelContext.save()
            cardToDelete = nil
            let cancellation = notificationScheduler.cancel(billIDs: billIDs)
            Task {
                await cancellation.value
                _ = await NotificationCoordinator(
                    modelContext: modelContext,
                    scheduler: notificationScheduler
                ).reconcile()
            }
        } catch {
            modelContext.rollback()
            deletionError = "信用卡未删除，请稍后重试。"
        }
    }
}

private struct CardRow: View {
    let card: CreditCard

    var body: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 6)
                .fill(card.color)
                .frame(width: 38, height: 28)
                .overlay {
                    Image(systemName: "creditcard.fill")
                        .font(.caption)
                        .foregroundStyle(.white)
                }
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(card.nickname.isEmpty ? card.bankName : card.nickname)
                    .font(.headline)
                Text(card.summary)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct CardFormView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    private let card: CreditCard?
    private let notificationScheduler: NotificationScheduler

    @State private var draft: CardDraft
    @State private var statementDayText: String
    @State private var dueDayText: String
    @State private var validationError: ValidationError?
    @State private var persistenceError: String?

    init(
        card: CreditCard? = nil,
        notificationScheduler: NotificationScheduler
    ) {
        self.card = card
        self.notificationScheduler = notificationScheduler
        _draft = State(initialValue: CardDraft(
            bankName: card?.bankName ?? "",
            nickname: card?.nickname ?? "",
            lastFour: card?.lastFour ?? "",
            creditLimitText: card?.creditLimit.map(String.init(describing:)) ?? "",
            statementDay: card?.statementDay ?? 0,
            dueDay: card?.dueDay ?? 0,
            colorName: card?.colorName ?? "blue"
        ))
        _statementDayText = State(initialValue: card.map { String($0.statementDay) } ?? "")
        _dueDayText = State(initialValue: card.map { String($0.dueDay) } ?? "")
    }

    var body: some View {
        Form {
            Section("基本信息") {
                TextField("银行名称", text: $draft.bankName)
                    .textContentType(.organizationName)
                    .accessibilityIdentifier("card.form.bankName")
                validationMessage(for: .emptyBankName, text: "请输入银行名称")

                TextField("卡片昵称", text: $draft.nickname)
                    .accessibilityIdentifier("card.form.nickname")

                TextField("卡号后四位（可选）", text: $draft.lastFour)
                    .keyboardType(.numberPad)
                    .accessibilityIdentifier("card.form.lastFour")
                validationMessage(for: .invalidLastFour, text: "请输入 4 位数字")

                TextField("信用额度（可选）", text: $draft.creditLimitText)
                    .keyboardType(.decimalPad)
                    .accessibilityIdentifier("card.form.creditLimit")
                if validationError == .invalidAmount || validationError == .negativeAmount {
                    errorText("请输入大于或等于 0 的额度")
                }
            }

            Section("账单日期") {
                TextField("账单日（1–31）", text: $statementDayText)
                    .keyboardType(.numberPad)
                    .accessibilityIdentifier("card.form.statementDay")
                validationMessage(for: .invalidStatementDay, text: "账单日应为 1 到 31")

                TextField("还款日（1–31）", text: $dueDayText)
                    .keyboardType(.numberPad)
                    .accessibilityIdentifier("card.form.dueDay")
                validationMessage(for: .invalidDueDay, text: "还款日应为 1 到 31")
            }

            Section("卡片颜色") {
                Picker("颜色", selection: $draft.colorName) {
                    ForEach(CardColor.allCases, id: \.rawValue) { color in
                        Label(color.title, systemImage: "circle.fill")
                            .foregroundStyle(color.color)
                            .tag(color.rawValue)
                    }
                }
                .accessibilityIdentifier("card.form.color")
            }

            if let persistenceError {
                Section {
                    errorText(persistenceError)
                }
            }
        }
        .navigationTitle(card == nil ? "添加信用卡" : "编辑信用卡")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("取消") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") { save() }
                    .accessibilityIdentifier("card.form.save")
            }
        }
    }

    @ViewBuilder
    private func validationMessage(for error: ValidationError, text: String) -> some View {
        if validationError == error {
            errorText(text)
        }
    }

    private func errorText(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.red)
            .accessibilityIdentifier("card.form.error")
    }

    private func save() {
        validationError = nil
        persistenceError = nil
        draft.statementDay = Int(statementDayText) ?? 0
        draft.dueDay = Int(dueDayText) ?? 0

        do {
            let value = try draft.validated()
            if let card {
                card.bankName = value.bankName
                card.nickname = value.nickname
                card.lastFour = value.lastFour
                card.creditLimit = value.creditLimit
                card.statementDay = value.statementDay
                card.dueDay = value.dueDay
                card.colorName = value.colorName
            } else {
                modelContext.insert(CreditCard(
                    bankName: value.bankName,
                    nickname: value.nickname,
                    lastFour: value.lastFour,
                    creditLimit: value.creditLimit,
                    statementDay: value.statementDay,
                    dueDay: value.dueDay,
                    colorName: value.colorName
                ))
            }
            try modelContext.save()
            Task {
                _ = await NotificationCoordinator(
                    modelContext: modelContext,
                    scheduler: notificationScheduler
                ).reconcile()
            }
            dismiss()
        } catch let error as ValidationError {
            validationError = error
        } catch {
            modelContext.rollback()
            persistenceError = "保存失败，输入内容仍保留，请稍后重试。"
        }
    }
}

private enum CardColor: String, CaseIterable {
    case blue, green, orange, purple, gray

    var title: String {
        switch self {
        case .blue: "蓝色"
        case .green: "绿色"
        case .orange: "橙色"
        case .purple: "紫色"
        case .gray: "灰色"
        }
    }

    var color: Color {
        switch self {
        case .blue: .blue
        case .green: .green
        case .orange: .orange
        case .purple: .purple
        case .gray: .gray
        }
    }
}

private extension CreditCard {
    var color: Color {
        CardColor(rawValue: colorName)?.color ?? .blue
    }

    var summary: String {
        let number = lastFour.map { " •••• \($0)" } ?? ""
        return "\(bankName)\(number) · \(dueDay) 日还款"
    }
}
