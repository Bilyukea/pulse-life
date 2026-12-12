import SwiftUI
import SwiftData

struct ShoppingView: View {
    private enum Tab: String, CaseIterable, Identifiable {
        case list = "Список"
        case purchases = "Покупки"
        case analysis = "Анализ"
        var id: String { rawValue }
    }

    @State private var tab = Tab.list

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Раздел", selection: $tab) {
                    ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.bottom, 8)

                switch tab {
                case .list: ShoppingListView()
                case .purchases: PurchaseListView()
                case .analysis: ShoppingAnalysisView()
                }
            }
            .navigationTitle("Покупки")
        }
    }
}

// MARK: - Список покупок

private struct ShoppingListView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \ShoppingItem.createdAt) private var items: [ShoppingItem]

    @State private var newName = ""
    @State private var newStore = ""
    @State private var receiptDraft: PurchaseDraft?

    private var stores: [String] {
        var list = Prefs.storeList
        for item in items where !item.store.isEmpty && !list.contains(item.store) { list.append(item.store) }
        return list
    }

    private struct StoreGroup: Identifiable {
        let store: String
        let items: [ShoppingItem]
        var id: String { store }
    }

    private var grouped: [StoreGroup] {
        let keys = [""] + stores
        return keys.compactMap { store in
            let group = items.filter { $0.store == store }
            return group.isEmpty ? nil : StoreGroup(store: store, items: group)
        }
    }

    private var bought: [ShoppingItem] { items.filter(\.isBought) }

    var body: some View {
        List {
            Section {
                HStack {
                    TextField("Что купить", text: $newName)
                        .onSubmit(add)
                    Menu {
                        Button("Любой магазин") { newStore = "" }
                        ForEach(stores, id: \.self) { store in
                            Button(store) { newStore = store }
                        }
                    } label: {
                        Text(newStore.isEmpty ? "Магазин" : newStore)
                            .font(.caption)
                            .lineLimit(1)
                    }
                    Button(action: add) { Image(systemName: "plus.circle.fill") }
                        .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            } footer: {
                Text("Можно и голосом: «Добавь молоко в список покупок в Pulse Life».")
            }

            ForEach(grouped) { group in
                Section(group.store.isEmpty ? "Любой магазин" : group.store) {
                    ForEach(group.items) { item in
                        Button {
                            item.isBought.toggle()
                            item.boughtAt = item.isBought ? Date() : nil
                            try? context.save()
                        } label: {
                            HStack {
                                Image(systemName: item.isBought ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(item.isBought ? .green : .secondary)
                                Text(item.name)
                                    .strikethrough(item.isBought)
                                    .foregroundStyle(item.isBought ? .secondary : .primary)
                                Spacer()
                                if !item.quantity.isEmpty {
                                    Text(item.quantity).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .swipeActions {
                            Button("Удалить", role: .destructive) {
                                context.delete(item)
                                try? context.save()
                            }
                        }
                    }
                }
            }

            if !bought.isEmpty {
                Section {
                    Button {
                        receiptDraft = PurchaseDraft(
                            store: bought.first(where: { !$0.store.isEmpty })?.store ?? "",
                            lines: bought.map { PurchaseLine(name: $0.name, price: 0, category: FoodCategory.guess($0.name)) })
                    } label: {
                        Label("Записать чек по купленному", systemImage: "doc.text")
                    }
                    Button("Убрать купленное (\(bought.count))", role: .destructive) {
                        for item in bought { context.delete(item) }
                        try? context.save()
                    }
                }
            }
        }
        .sheet(item: $receiptDraft) { draft in
            NavigationStack {
                PurchaseEditorView(purchase: nil, draft: draft) {
                    for item in bought { context.delete(item) }
                    try? context.save()
                }
            }
        }
    }

    private func add() {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        context.insert(ShoppingItem(name: name, store: newStore))
        try? context.save()
        newName = ""
    }
}

// MARK: - Покупки (чеки)

struct PurchaseDraft: Identifiable {
    let id = UUID()
    var store: String = ""
    var lines: [PurchaseLine] = []
}

private struct PurchaseListView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \Purchase.date, order: .reverse) private var purchases: [Purchase]
    @State private var newDraft: PurchaseDraft?

    private struct MonthGroup: Identifiable {
        let month: Date
        let items: [Purchase]
        var id: Date { month }
    }

    private var months: [MonthGroup] {
        let groups = Dictionary(grouping: purchases) { purchase in
            Calendar.current.date(from: Calendar.current.dateComponents([.year, .month], from: purchase.date)) ?? purchase.date
        }
        return groups.keys.sorted(by: >).map { MonthGroup(month: $0, items: groups[$0] ?? []) }
    }

    var body: some View {
        List {
            Section {
                Button {
                    newDraft = PurchaseDraft()
                } label: {
                    Label("Новая покупка", systemImage: "plus")
                }
            } footer: {
                Text("Чек можно ввести построчно или только суммой. Чеки Biedronka и Lidl приходят сами с сервера (Настройки → Чеки Biedronka и Lidl); потяните список вниз, чтобы обновить.")
            }
            ForEach(months) { group in
                Section {
                    ForEach(group.items) { purchase in
                        NavigationLink {
                            PurchaseEditorView(purchase: purchase, draft: nil, onSaved: nil)
                        } label: {
                            HStack {
                                ChainBadge(chain: purchase.chain)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(purchase.store.isEmpty ? "Без магазина" : purchase.store)
                                    Text(purchase.date.formatted(date: .abbreviated, time: purchase.isImported ? .shortened : .omitted) +
                                         (purchase.lines.isEmpty ? "" : " · \(purchase.lines.count) поз.") +
                                         (purchase.branch.isEmpty ? "" : " · \(purchase.branch)"))
                                        .font(.caption).foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                VStack(alignment: .trailing, spacing: 2) {
                                    Text(money(purchase.total))
                                    if purchase.discount > 0 {
                                        Text("−\(money(purchase.discount))").font(.caption).foregroundStyle(.green)
                                    }
                                }
                            }
                        }
                    }
                    .onDelete { offsets in
                        for index in offsets { context.delete(group.items[index]) }
                        try? context.save()
                    }
                } header: {
                    HStack {
                        Text(group.month.formatted(.dateTime.month(.wide).year()))
                        Spacer()
                        Text(money(group.items.reduce(0) { $0 + $1.total }))
                    }
                }
            }
        }
        .refreshable {
            await ReceiptsService.shared.syncWithServerFetch()
        }
        .sheet(item: $newDraft) { draft in
            NavigationStack { PurchaseEditorView(purchase: nil, draft: draft, onSaved: nil) }
        }
    }
}

/// Значок сети в списке чеков.
struct ChainBadge: View {
    let chain: String

    var body: some View {
        switch chain {
        case "biedronka":
            badge("B", color: .red)
        case "lidl":
            badge("L", color: .blue)
        default:
            Image(systemName: "cart").foregroundStyle(.secondary).frame(width: 26)
        }
    }

    private func badge(_ letter: String, color: Color) -> some View {
        Text(letter)
            .font(.caption.bold())
            .foregroundStyle(.white)
            .frame(width: 26, height: 26)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: 6))
    }
}

func money(_ value: Double) -> String {
    value.formatted(.currency(code: "PLN").locale(Locale(identifier: "pl_PL")))
}

struct PurchaseEditorView: View {
    let purchase: Purchase?
    let onSaved: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @State private var date: Date
    @State private var store: String
    @State private var manualTotal: Double?
    @State private var lines: [PurchaseLine]

    init(purchase: Purchase?, draft: PurchaseDraft?, onSaved: (() -> Void)?) {
        self.purchase = purchase
        self.onSaved = onSaved
        _date = State(initialValue: purchase?.date ?? Date())
        _store = State(initialValue: purchase?.store ?? draft?.store ?? "")
        let existing = purchase?.lines ?? draft?.lines ?? []
        _lines = State(initialValue: existing)
        _manualTotal = State(initialValue: existing.isEmpty ? purchase?.total : nil)
    }

    private var total: Double {
        lines.isEmpty ? (manualTotal ?? 0) : lines.reduce(0) { $0 + $1.total }
    }

    var body: some View {
        Form {
            Section {
                DatePicker("Дата", selection: $date)
                HStack {
                    TextField("Магазин", text: $store)
                    Menu {
                        ForEach(Prefs.storeList, id: \.self) { name in
                            Button(name) { store = name }
                        }
                    } label: {
                        Image(systemName: "chevron.down.circle")
                    }
                }
            }
            Section {
                ForEach($lines) { $line in
                    VStack(alignment: .leading, spacing: 6) {
                        TextField("Товар", text: $line.name)
                            .onChange(of: line.name) { _, name in
                                if line.category == .other { line.category = FoodCategory.guess(name) }
                            }
                        Menu {
                            Picker("Категория", selection: $line.category) {
                                ForEach(FoodCategory.allCases) { Text($0.rawValue).tag($0) }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "tag")
                                Text(line.category.rawValue)
                                Image(systemName: "chevron.up.chevron.down").font(.caption2)
                            }
                            .font(.caption)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.accentColor.opacity(0.15), in: Capsule())
                        }
                        if let discount = line.discount, discount > 0 {
                            Text("скидка \(money(discount)) · оплачено \(money(line.total))")
                                .font(.caption).foregroundStyle(.green)
                        }
                        HStack {
                            TextField("1", value: $line.quantity, format: .number)
                                .keyboardType(.decimalPad)
                                .frame(width: 50)
                                .onChange(of: line.quantity) { _, _ in line.paid = nil; line.discount = nil }
                            Text("×")
                            TextField("0,00", value: $line.price, format: .number.precision(.fractionLength(2)))
                                .keyboardType(.decimalPad)
                                .frame(width: 80)
                                .onChange(of: line.price) { _, _ in line.paid = nil; line.discount = nil }
                            Text("zł")
                            Spacer()
                            Text(money(line.total))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        .font(.subheadline)
                    }
                    .contextMenu {
                        Button("Удалить строку", role: .destructive) {
                            let id = line.id
                            lines.removeAll { $0.id == id }
                        }
                    }
                }
                Button {
                    lines.append(PurchaseLine(name: "", price: 0))
                } label: {
                    Label("Добавить строку", systemImage: "plus")
                }
            } header: {
                Text("Строки чека")
            } footer: {
                Text("Цена — за единицу; по строкам строится история цен. Категорию можно поменять — приложение запомнит её для этого товара. Удалить строку: долгое нажатие на неё.")
            }
            if lines.isEmpty {
                Section("Или только сумма") {
                    TextField("Сумма, zł", value: $manualTotal, format: .number.precision(.fractionLength(2)))
                        .keyboardType(.decimalPad)
                }
            }
            Section {
                LabeledContent("Итого", value: money(total))
                if let purchase, purchase.discount > 0 {
                    LabeledContent("Скидки по чеку", value: money(purchase.discount))
                }
                if let purchase, !purchase.branch.isEmpty {
                    LabeledContent("Магазин", value: purchase.branch)
                }
            } footer: {
                if purchase?.isImported == true {
                    Text("Чек загружен с сервера. Можно поправить категории — приложение их запомнит для следующих чеков.")
                }
            }
        }
        .navigationTitle(purchase == nil ? "Новая покупка" : "Покупка")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if purchase == nil {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Сохранить", action: save).disabled(total <= 0)
            }
        }
    }

    private func save() {
        let target = purchase ?? {
            let created = Purchase(date: date, store: "", total: 0)
            context.insert(created)
            return created
        }()
        target.date = date
        target.store = store.trimmingCharacters(in: .whitespaces)
        let cleaned = lines.filter { !$0.name.trimmingCharacters(in: .whitespaces).isEmpty && $0.price > 0 }
        // Запоминаем исправленные вручную категории — следующие чеки с этим товаром разложатся так же.
        let before = Dictionary((purchase?.lines ?? []).map { ($0.id, $0.category) }, uniquingKeysWith: { a, _ in a })
        for line in cleaned where before[line.id].map({ $0 != line.category }) ?? (line.category != .other) {
            CategoryMemory.remember(line.category, for: line.name)
        }
        let importedTotal = target.isImported && cleaned.allSatisfy({ $0.paid != nil }) ? target.total : nil
        target.lines = cleaned
        if cleaned.isEmpty { target.total = manualTotal ?? 0 }
        if let importedTotal, cleaned.count == (purchase?.lines.count ?? -1) { target.total = importedTotal }
        try? context.save()
        onSaved?()
        dismiss()
    }
}
