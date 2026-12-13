import SwiftUI
import SwiftData

/// Ключ сети по названию магазина — для значка B / L.
func storeChain(_ store: String) -> String {
    let text = store.lowercased()
    if text.contains("biedronka") { return "biedronka" }
    if text.contains("lidl") { return "lidl" }
    return ""
}

/// Список покупок: по категориям или по магазинам. Нажатие на строку — плюс одна штука,
/// кружок слева — «куплено».
struct ShoppingListView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \ShoppingItem.createdAt) private var items: [ShoppingItem]
    @AppStorage("shopping.groupByStore") private var groupByStore = false

    @State private var newName = ""
    @State private var newStore = ""
    @State private var receiptDraft: PurchaseDraft?
    @State private var showPlanner = false
    /// Привязки «товар → базовый продукт» и товар, для которого открыт выбор.
    @State private var links = BaseProductMemory.all()
    @State private var linkTarget: LinkTarget?

    private struct ItemGroup: Identifiable {
        let title: String
        let items: [ShoppingItem]
        var id: String { title }
    }

    private var stores: [String] {
        var list = Prefs.storeList
        for item in items where !item.store.isEmpty && !list.contains(item.store) {
            list.append(item.store)
        }
        return list
    }

    private var grouped: [ItemGroup] {
        var result: [ItemGroup] = []
        if groupByStore {
            for store in [""] + stores {
                let group = items.filter { $0.store == store }
                if !group.isEmpty {
                    result.append(ItemGroup(title: store.isEmpty ? "Любой магазин" : store, items: group))
                }
            }
        } else {
            for category in FoodCategory.allCases {
                let group = items.filter { $0.category == category }
                if !group.isEmpty {
                    result.append(ItemGroup(title: category.rawValue, items: group))
                }
            }
        }
        return result
    }

    private var bought: [ShoppingItem] { items.filter(\.isBought) }

    private var remaining: [ShoppingItem] { items.filter { !$0.isBought } }

    private var remainingCost: Double {
        var sum = 0.0
        for item in remaining { sum += item.priceHint * Double(item.count) }
        return sum
    }

    var body: some View {
        List {
            Section {
                Button {
                    showPlanner = true
                } label: {
                    Label("Составить по истории чеков", systemImage: "wand.and.stars")
                }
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
                        .buttonStyle(.borderless)
                        .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if !items.isEmpty {
                    Picker("Группировать", selection: $groupByStore) {
                        Text("По категориям").tag(false)
                        Text("По магазинам").tag(true)
                    }
                    .pickerStyle(.segmented)
                }
            } footer: {
                if items.isEmpty {
                    Text("«Составить по истории чеков» предложит всё, что вы покупали за год, начиная с самого частого. Можно и голосом: «Добавь молоко в список покупок в Pulse Life».")
                } else if remainingCost > 0 {
                    Text("Осталось купить: \(remaining.count) поз., примерно \(money(remainingCost)). Нажатие на строку — плюс одна штука, кружок слева — куплено.")
                } else {
                    Text("Осталось купить: \(remaining.count) поз. Нажатие на строку — плюс одна штука, кружок слева — куплено.")
                }
            }

            ForEach(grouped) { group in
                Section(group.title) {
                    ForEach(group.items) { item in
                        row(item)
                    }
                }
            }

            if !bought.isEmpty {
                Section {
                    Button {
                        receiptDraft = PurchaseDraft(
                            store: bought.first(where: { !$0.store.isEmpty })?.store ?? "",
                            lines: bought.map {
                                PurchaseLine(name: $0.name, quantity: Double(max($0.count, 1)),
                                             price: $0.priceHint, category: $0.category)
                            })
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
        .fullScreenCover(isPresented: $showPlanner, onDismiss: { links = BaseProductMemory.all() }) {
            ShoppingPlannerView { showPlanner = false }
        }
        .sheet(item: $linkTarget) { target in
            BaseProductLinkSheet(target: target) { links = $0 }
        }
    }

    private func row(_ item: ShoppingItem) -> some View {
        HStack(spacing: 10) {
            Button {
                item.isBought.toggle()
                item.boughtAt = item.isBought ? Date() : nil
                try? context.save()
            } label: {
                Image(systemName: item.isBought ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(item.isBought ? Color.green : Color.secondary)
            }
            .buttonStyle(.borderless)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .strikethrough(item.isBought)
                    .foregroundStyle(item.isBought ? Color.secondary : Color.primary)
                    .lineLimit(2)
                let details = subtitle(item)
                if !details.isEmpty {
                    Text(details).font(.caption).foregroundStyle(.secondary)
                }
                if !item.isBought {
                    let base = BaseProductMemory.title(for: item.name, in: links)
                    if base == nil, isBaseProduct(item.name) {
                        TagLabel(text: "продукт", color: .green)
                    } else {
                        HStack(spacing: 6) {
                            BaseProductChip(title: base) {
                                linkTarget = LinkTarget(name: item.name)
                            }
                            if base != nil { TagLabel(text: "конкретный товар", color: .orange) }
                        }
                    }
                }
            }
            Spacer()
            if item.count > 1 {
                Button {
                    change(item, by: -1)
                } label: {
                    Image(systemName: "minus.circle")
                }
                .buttonStyle(.borderless)
            }
            Text("×\(item.count)")
                .font(.headline)
                .monospacedDigit()
                .foregroundStyle(item.count > 1 ? Color.primary : Color.secondary)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            change(item, by: 1)
        }
        .swipeActions {
            Button("Удалить", role: .destructive) {
                context.delete(item)
                try? context.save()
            }
        }
    }

    /// Позиция — сам базовый продукт (к нему привязаны товары с чеков), а не конкретный товар.
    private func isBaseProduct(_ name: String) -> Bool {
        let wanted = name.trimmingCharacters(in: .whitespaces).lowercased()
        return links.values.contains { $0.lowercased() == wanted }
    }

    /// Вторая строка: где брать (или категория, если список сгруппирован по магазинам), цена, заметка.
    private func subtitle(_ item: ShoppingItem) -> String {
        var parts: [String] = []
        if groupByStore {
            parts.append(item.category.rawValue)
        } else if !item.store.isEmpty {
            parts.append(item.store)
        }
        if item.priceHint > 0 {
            parts.append(item.count > 1
                         ? "\(money(item.priceHint)) × \(item.count) = \(money(item.priceHint * Double(item.count)))"
                         : money(item.priceHint))
        }
        if !item.quantity.isEmpty { parts.append(item.quantity) }
        return parts.joined(separator: " · ")
    }

    private func change(_ item: ShoppingItem, by delta: Int) {
        item.count = min(max(item.count + delta, 1), 99)
        try? context.save()
    }

    private func add() {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        let item = ShoppingItem(name: name, store: newStore)
        item.categoryRaw = FoodCategory.guess(name).rawValue
        context.insert(item)
        try? context.save()
        newName = ""
    }
}
