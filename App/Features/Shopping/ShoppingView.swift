import SwiftUI
import SwiftData

struct ShoppingView: View {
    private enum Tab: String, CaseIterable, Identifiable {
        case list = "Список"
        case purchases = "Покупки"
        case analysis = "Анализ"
        case products = "Продукты"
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
                case .products: ProductDirectoryView()
                }
            }
            .navigationTitle("Покупки")
        }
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
    /// Переводить количество в базовые единицы — общая настройка, действует и для следующих чеков.
    @AppStorage(Prefs.convertToBase) private var convertToBase = true
    /// Привязки «товар с чека → базовый продукт»; записываются при сохранении чека.
    @State private var links = BaseProductMemory.all()
    /// Строка, для которой открыт выбор базового продукта.
    @State private var pickerLine: PurchaseLine?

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
                Toggle("Переводить в базовые единицы", isOn: $convertToBase)
            } footer: {
                Text("Количество каждой строки пересчитывается в кг, л или шт.: «Mleko 1L» × 2 → 2 л, весовой товар — в кг. Включено по умолчанию и действует для всех чеков, в том числе загружаемых с сервера. Отдельный товар можно оставить в штуках переключателем «Не переводить» в строке; исправленные количество и единица тоже запоминаются для товара.")
            }
            Section {
                ForEach($lines) { $line in
                    VStack(alignment: .leading, spacing: 6) {
                        TextField("Товар", text: $line.name)
                            .onChange(of: line.name) { _, name in
                                if line.category == .other { line.category = FoodCategory.guess(name) }
                                if convertToBase, let base = BaseUnitResolver.detect(name: name, isWeight: line.isWeight) {
                                    line.baseUnit = base.unit
                                    line.basePerItem = base.perItem
                                }
                            }
                        HStack(spacing: 6) {
                            Menu {
                                Picker("Категория", selection: $line.category) {
                                    ForEach(FoodCategory.allCases) { Text($0.title).tag($0) }
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "tag")
                                    Text(line.category.title)
                                    Image(systemName: "chevron.up.chevron.down").font(.caption2)
                                }
                                .font(.caption)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.accentColor.opacity(0.15), in: Capsule())
                            }
                            baseProductMenu(for: line)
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
                        if convertToBase {
                            HStack {
                                Image(systemName: "scalemass")
                                Text("Всего:")
                                TextField("0", value: baseQuantity($line), format: .number.precision(.fractionLength(0...3)))
                                    .keyboardType(.decimalPad)
                                    .frame(width: 70)
                                Picker("Единица", selection: baseUnit($line)) {
                                    ForEach(BaseUnit.allCases) { Text($0.title).tag($0) }
                                }
                                .pickerStyle(.menu)
                                .labelsHidden()
                                Spacer()
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            if hasPackSize(line) {
                                Toggle("Не переводить, считать в штуках", isOn: keepsReceiptUnits($line))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .controlSize(.mini)
                            }
                        }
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
                    if convertToBase { fillBase() }
                } label: {
                    Label("Добавить строку", systemImage: "plus")
                }
            } header: {
                Text("Строки чека")
            } footer: {
                Text("Цена — за единицу; по строкам строится история цен. Категорию можно поменять — приложение запомнит её для этого товара. «Базовый продукт» объединяет разные названия в одну позицию (разные яблоки → «Яблоко») для анализа количества; он выбирается из справочника продуктов дневника питания. Удалить строку: долгое нажатие на неё.")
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
        .onAppear { if convertToBase { fillBase() } }
        .onChange(of: convertToBase) { _, isOn in
            if isOn { fillBase() }
        }
        .sheet(item: $pickerLine) { line in
            NavigationStack {
                BaseProductPicker(lineName: line.name,
                                  current: BaseProductMemory.title(for: line.name, in: links),
                                  known: BaseProductMemory.titles(in: links)) { title in
                    setLink(title ?? "", for: line.name)
                }
            }
        }
    }

    // MARK: Базовые продукты и единицы

    /// Кнопка привязки строки к базовому продукту; открывает выбор из справочника.
    private func baseProductMenu(for line: PurchaseLine) -> some View {
        let current = BaseProductMemory.title(for: line.name, in: links)
        return Button {
            pickerLine = line
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "link")
                Text(current ?? "Базовый продукт")
                    .lineLimit(1)
            }
            .font(.caption)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background((current == nil ? Color.secondary : Color.green).opacity(0.15), in: Capsule())
        }
        .buttonStyle(.borderless)
        .disabled(line.name.trimmingCharacters(in: .whitespaces).isEmpty)
    }

    private func setLink(_ title: String, for name: String) {
        let key = CategoryMemory.normalized(name)
        guard !key.isEmpty else { return }
        let cleaned = title.trimmingCharacters(in: .whitespacesAndNewlines)
        links[key] = cleaned.isEmpty ? nil : cleaned
    }

    /// Подставляет базовую единицу строкам, у которых её ещё нет.
    private func fillBase() {
        let memory = BaseUnitMemory.all()
        for index in lines.indices where lines[index].baseUnit == nil || lines[index].basePerItem == nil {
            let base = BaseUnitResolver.resolve(name: lines[index].name, isWeight: lines[index].isWeight, memory: memory)
            lines[index].baseUnit = base.unit
            lines[index].basePerItem = base.perItem
        }
    }

    /// Количество всей строки в базовой единице; правка пересчитывает «сколько в одной единице».
    private func baseQuantity(_ line: Binding<PurchaseLine>) -> Binding<Double> {
        Binding(
            get: { line.wrappedValue.quantity * (line.wrappedValue.basePerItem ?? 1) },
            set: { value in
                let quantity = line.wrappedValue.quantity
                line.wrappedValue.basePerItem = quantity > 0 ? value / quantity : value
                if line.wrappedValue.baseUnit == nil { line.wrappedValue.baseUnit = .pcs }
            }
        )
    }

    /// В названии есть размер упаковки («60g»), то есть строку можно и не переводить.
    private func hasPackSize(_ line: PurchaseLine) -> Bool {
        line.isWeight != true && BaseUnitResolver.parse(line.name) != nil
    }

    /// «Не переводить»: количество остаётся как в чеке, в штуках. Выключение возвращает автоматический пересчёт.
    private func keepsReceiptUnits(_ line: Binding<PurchaseLine>) -> Binding<Bool> {
        Binding(
            get: { line.wrappedValue.baseUnit == .pcs && line.wrappedValue.basePerItem == 1 },
            set: { keep in
                let amount = keep
                    ? BaseAmount(unit: .pcs, perItem: 1)
                    : BaseUnitResolver.resolve(name: line.wrappedValue.name, isWeight: line.wrappedValue.isWeight, memory: [:])
                line.wrappedValue.baseUnit = amount.unit
                line.wrappedValue.basePerItem = amount.perItem
            }
        )
    }

    private func baseUnit(_ line: Binding<PurchaseLine>) -> Binding<BaseUnit> {
        Binding(
            get: { line.wrappedValue.baseUnit ?? .pcs },
            set: { unit in
                line.wrappedValue.baseUnit = unit
                if line.wrappedValue.basePerItem == nil { line.wrappedValue.basePerItem = 1 }
            }
        )
    }

    private func save() {
        let target = purchase ?? {
            let created = Purchase(date: date, store: "", total: 0)
            context.insert(created)
            return created
        }()
        target.date = date
        target.store = store.trimmingCharacters(in: .whitespaces)
        var cleaned = lines.filter { !$0.name.trimmingCharacters(in: .whitespaces).isEmpty && $0.price > 0 }
        if convertToBase {
            // Запоминаем перевод, исправленный вручную, — следующие чеки с этим товаром пересчитаются так же.
            let memory = BaseUnitMemory.all()
            for index in cleaned.indices {
                let name = cleaned[index].name
                if let unit = cleaned[index].baseUnit, let perItem = cleaned[index].basePerItem, perItem > 0 {
                    // Сравниваем с автоматическим пересчётом (без памяти): отличается — запоминаем, совпал — забываем.
                    let auto = BaseUnitResolver.resolve(name: name, isWeight: cleaned[index].isWeight, memory: [:])
                    if unit != auto.unit || abs(perItem - auto.perItem) > 0.0005 {
                        BaseUnitMemory.remember(BaseAmount(unit: unit, perItem: perItem), for: name)
                    } else {
                        BaseUnitMemory.forget(name)
                    }
                } else {
                    let auto = BaseUnitResolver.resolve(name: name, isWeight: cleaned[index].isWeight, memory: memory)
                    cleaned[index].baseUnit = auto.unit
                    cleaned[index].basePerItem = auto.perItem
                }
            }
        } else {
            for index in cleaned.indices {
                cleaned[index].baseUnit = nil
                cleaned[index].basePerItem = nil
            }
        }
        BaseProductMemory.save(links)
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
