import SwiftUI
import SwiftData

/// Справочник базовых продуктов: продукты по категориям, их товары с чеков, переименование,
/// перенос между категориями и исправление привязок.
struct ProductDirectoryView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \Purchase.date) private var purchases: [Purchase]

    @State private var links = BaseProductMemory.all()
    /// Нормализованное название → как оно написано в чеке.
    @State private var names: [String: String] = [:]
    @State private var showCategories = false
    /// Меняется после правки названий категорий, чтобы список перерисовался.
    @State private var revision = 0

    private struct CategoryGroup: Identifiable {
        let category: FoodCategory
        let products: [String]
        var id: String { category.rawValue }
    }

    private var groups: [CategoryGroup] {
        var byCategory: [FoodCategory: [String]] = [:]
        for title in BaseProductMemory.titles(in: links) {
            byCategory[BaseProductCategories.category(for: title, links: links), default: []].append(title)
        }
        return FoodCategory.allCases.compactMap { category in
            byCategory[category].map { CategoryGroup(category: category, products: $0) }
        }
    }

    var body: some View {
        List {
            Section {
                NavigationLink {
                    BulkLinkView()
                } label: {
                    Label("Привязать товары группой", systemImage: "checklist")
                }
                Button {
                    showCategories = true
                } label: {
                    Label("Названия категорий", systemImage: "tag")
                }
            } footer: {
                Text("Продукт появляется здесь, когда к нему привязан хотя бы один товар — в чеке, в списке покупок или в «Что купить». Чтобы перенести продукт в другую категорию, удерживайте его или откройте карточку.")
            }
            if groups.isEmpty {
                Text("Пока нет ни одного базового продукта.").foregroundStyle(.secondary)
            }
            ForEach(groups) { group in
                Section(group.category.title) {
                    ForEach(group.products, id: \.self) { title in
                        NavigationLink {
                            // Список обновится при возврате (onAppear): менять его под открытой карточкой нельзя.
                            ProductDetailView(title: title, names: names) { }
                        } label: {
                            HStack {
                                Text(title)
                                Spacer()
                                Text("\(BaseProductMemory.items(of: title, in: links).count) тов.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .contextMenu {
                            ForEach(FoodCategory.allCases) { category in
                                Button("В «\(category.title)»") {
                                    ProductDirectory.move(title, to: category, context: context)
                                    reload()
                                }
                            }
                        }
                    }
                }
            }
        }
        .id(revision)
        .sheet(isPresented: $showCategories, onDismiss: { revision += 1 }) {
            NavigationStack { CategoryNamesView() }
        }
        .onAppear { reload() }
        .task { collectNames() }
    }

    private func reload() {
        links = BaseProductMemory.all()
        collectNames()
        revision += 1
    }

    /// Запоминает, как привязанные товары написаны в чеках, — чтобы показывать их в исходном виде.
    private func collectNames() {
        var found: [String: String] = [:]
        for purchase in purchases {
            for line in purchase.lines {
                let name = line.name.trimmingCharacters(in: .whitespaces)
                let key = CategoryMemory.normalized(name)
                if links[key] != nil { found[key] = name }
            }
        }
        names = found
    }
}

/// Действия справочника, которые меняют и память, и сохранённые чеки.
enum ProductDirectory {
    /// Переносит продукт в другую категорию: категория применяется ко всем его товарам во всех чеках.
    static func move(_ title: String, to category: FoodCategory, context: ModelContext) {
        BaseProductCategories.set(category, for: title)
        let keys = Set(BaseProductMemory.items(of: title, in: BaseProductMemory.all()))
        CategoryMemory.remember(category, for: title)
        for key in keys { CategoryMemory.remember(category, for: key) }
        guard !keys.isEmpty, let purchases = try? context.fetch(FetchDescriptor<Purchase>()) else { return }
        for purchase in purchases {
            var lines = purchase.lines
            var changed = false
            for index in lines.indices {
                guard keys.contains(CategoryMemory.normalized(lines[index].name.trimmingCharacters(in: .whitespaces))),
                      lines[index].category != category else { continue }
                lines[index].category = category
                changed = true
            }
            if changed { purchase.lines = lines }
        }
        try? context.save()
    }
}

/// Карточка продукта: название, категория и привязанные товары.
struct ProductDetailView: View {
    let names: [String: String]
    let onChange: () -> Void

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var name: String
    @State private var category: FoodCategory
    @State private var links = BaseProductMemory.all()
    @State private var linkTarget: LinkTarget?
    @State private var confirmDelete = false

    init(title: String, names: [String: String], onChange: @escaping () -> Void) {
        self.names = names
        self.onChange = onChange
        _title = State(initialValue: title)
        _name = State(initialValue: title)
        _category = State(initialValue: BaseProductCategories.category(for: title, links: BaseProductMemory.all()))
    }

    private var items: [String] { BaseProductMemory.items(of: title, in: links) }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        List {
            Section("Название") {
                TextField("Название продукта", text: $name)
                    .onSubmit(rename)
                if !trimmedName.isEmpty, trimmedName != title {
                    Button("Переименовать", action: rename)
                }
            }
            Section {
                Picker("Категория", selection: $category) {
                    ForEach(FoodCategory.allCases) { Text($0.title).tag($0) }
                }
            } footer: {
                Text("Категория применяется ко всем товарам продукта во всех чеках.")
            }
            Section {
                if items.isEmpty {
                    Text("К продукту не привязано ни одного товара.").foregroundStyle(.secondary)
                }
                ForEach(items, id: \.self) { key in
                    Button {
                        linkTarget = LinkTarget(name: names[key] ?? key)
                    } label: {
                        HStack {
                            Text(names[key] ?? key).foregroundStyle(Color.primary).lineLimit(1)
                            Spacer()
                            Image(systemName: "arrow.left.arrow.right").font(.caption)
                        }
                    }
                    .swipeActions {
                        Button("Отвязать", role: .destructive) {
                            links = BaseProductMemory.setLink(nil, for: key)
                            onChange()
                        }
                    }
                }
            } header: {
                Text("Товары с чеков")
            } footer: {
                Text("Нажмите на товар, чтобы привязать его к другому продукту. Смахните влево, чтобы отвязать.")
            }
            Section {
                Button("Удалить продукт", role: .destructive) { confirmDelete = true }
            } footer: {
                Text("Товары останутся в чеках, но перестанут объединяться.")
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: category) { _, newValue in
            ProductDirectory.move(title, to: newValue, context: context)
            onChange()
        }
        .sheet(item: $linkTarget) { target in
            BaseProductLinkSheet(target: target) { updated in
                links = updated
                onChange()
            }
        }
        .confirmationDialog("Удалить продукт «\(title)»?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Удалить", role: .destructive) {
                BaseProductMemory.removeProduct(title)
                BaseProductCategories.set(nil, for: title)
                onChange()
                dismiss()
            }
        }
    }

    private func rename() {
        let newTitle = trimmedName
        guard !newTitle.isEmpty, newTitle != title else { return }
        links = BaseProductMemory.rename(title, to: newTitle)
        BaseProductCategories.rename(title, to: newTitle)
        title = newTitle
        onChange()
    }
}

/// Свои названия категорий.
struct CategoryNamesView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var titles: [String: String]

    init() {
        var initial: [String: String] = [:]
        for category in FoodCategory.allCases { initial[category.rawValue] = category.title }
        _titles = State(initialValue: initial)
    }

    var body: some View {
        Form {
            Section {
                ForEach(FoodCategory.allCases) { category in
                    TextField(category.rawValue, text: binding(category))
                }
            } footer: {
                Text("Пустое поле возвращает встроенное название. Состав категорий фиксированный: добавить или удалить категорию пока нельзя.")
            }
            Section {
                Button("Вернуть встроенные названия") {
                    for category in FoodCategory.allCases { titles[category.rawValue] = category.rawValue }
                }
            }
        }
        .navigationTitle("Категории")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Готово") {
                    for category in FoodCategory.allCases {
                        CategoryNames.rename(category, to: titles[category.rawValue] ?? "")
                    }
                    dismiss()
                }
            }
        }
    }

    private func binding(_ category: FoodCategory) -> Binding<String> {
        Binding(get: { titles[category.rawValue] ?? "" }, set: { titles[category.rawValue] = $0 })
    }
}

/// Привязка группой: отметить несколько товаров с чеков и привязать их к одному базовому продукту.
struct BulkLinkView: View {
    @Query(sort: \Purchase.date) private var purchases: [Purchase]

    @State private var links = BaseProductMemory.all()
    @State private var entries: [Entry] = []
    @State private var selected: Set<String> = []
    @State private var query = ""
    @State private var showLinked = false
    @State private var showPicker = false

    /// Товар с чеков: все покупки под одним названием.
    struct Entry: Identifiable {
        let id: String              // нормализованное название
        let name: String
        /// Название без польских диакритик — для поиска.
        let searchText: String
        let count: Int
        let category: FoodCategory
    }

    private var visible: [Entry] {
        let text = Self.folded(query.trimmingCharacters(in: .whitespaces))
        return entries.filter { entry in
            (showLinked || links[entry.id] == nil) && (text.isEmpty || entry.searchText.contains(text))
        }
    }

    private var allVisibleSelected: Bool {
        let shown = visible
        return !shown.isEmpty && shown.allSatisfy { selected.contains($0.id) }
    }

    private var selectedHasLinks: Bool {
        selected.contains { links[$0] != nil }
    }

    var body: some View {
        List {
            Section {
                Toggle("Показывать уже привязанные", isOn: $showLinked)
            } footer: {
                Text("Отметьте товары и нажмите «Привязать»: все они получат один базовый продукт, и привязка сразу применится во всех чеках. Поиск помогает собрать похожие — например, «jabl» найдёт все яблоки.")
            }
            Section {
                if visible.isEmpty {
                    Text(entries.isEmpty ? "В чеках пока нет товаров." : "Ничего не найдено.")
                        .foregroundStyle(.secondary)
                }
                ForEach(visible) { entry in
                    Button {
                        toggle(entry.id)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: selected.contains(entry.id) ? "checkmark.circle.fill" : "circle")
                                .font(.title3)
                                .foregroundStyle(selected.contains(entry.id) ? Color.accentColor : Color.secondary)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(entry.name).foregroundStyle(Color.primary).lineLimit(1)
                                Text(subtitle(entry)).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 5, leading: 14, bottom: 5, trailing: 14))
                }
            } header: {
                HStack {
                    Text("Товары: \(visible.count)")
                    Spacer()
                    Button(allVisibleSelected ? "Снять все" : "Выбрать все") { toggleAll() }
                        .font(.caption)
                        .disabled(visible.isEmpty)
                }
                .textCase(nil)
            }
        }
        .environment(\.defaultMinListRowHeight, 0)
        .searchable(text: $query, prompt: "Поиск по названию с чека")
        .navigationTitle("Привязка группой")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) { bar }
        .sheet(isPresented: $showPicker) {
            NavigationStack {
                BaseProductPicker(lineName: entries.first(where: { selected.contains($0.id) })?.name ?? "",
                                  current: nil,
                                  known: BaseProductMemory.titles(in: links)) { title in
                    apply(title)
                }
            }
        }
        .task { build() }
    }

    private var bar: some View {
        HStack {
            Text("Выбрано: \(selected.count)").font(.subheadline.bold())
            Spacer()
            if selectedHasLinks {
                Button("Отвязать") { apply(nil) }
                    .buttonStyle(.bordered)
            }
            Button("Привязать…") { showPicker = true }
                .buttonStyle(.borderedProminent)
                .disabled(selected.isEmpty)
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private func subtitle(_ entry: Entry) -> String {
        var parts = ["\(entry.count)× в чеках", entry.category.title]
        if let product = links[entry.id] { parts.append("→ \(product)") }
        return parts.joined(separator: " · ")
    }

    private func toggle(_ id: String) {
        if selected.contains(id) {
            selected.remove(id)
        } else {
            selected.insert(id)
        }
    }

    private func toggleAll() {
        let ids = visible.map(\.id)
        if allVisibleSelected {
            for id in ids { selected.remove(id) }
        } else {
            for id in ids { selected.insert(id) }
        }
    }

    /// Привязывает все отмеченные товары к продукту; nil — отвязывает.
    private func apply(_ title: String?) {
        for id in selected { BaseProductMemory.setLink(title, for: id) }
        links = BaseProductMemory.all()
        selected = []
    }

    /// Собирает из всех чеков товары с числом покупок, самые частые сверху.
    private func build() {
        struct Stats {
            var name = ""
            var latest = Date.distantPast
            var count = 0
            var category = FoodCategory.other
        }
        var stats: [String: Stats] = [:]
        for purchase in purchases {
            for line in purchase.lines {
                let name = line.name.trimmingCharacters(in: .whitespaces)
                let key = CategoryMemory.normalized(name)
                guard !key.isEmpty, !ShoppingPlanner.serviceWords.contains(where: { key.contains($0) }) else { continue }
                var item = stats[key] ?? Stats()
                item.count += 1
                if purchase.date >= item.latest {
                    item.latest = purchase.date
                    item.name = name
                    item.category = CategoryMemory.category(for: name)
                        ?? (line.category == .other ? FoodCategory.guess(name) : line.category)
                }
                stats[key] = item
            }
        }
        entries = stats.map { key, item in
            Entry(id: key, name: item.name, searchText: Self.folded(key), count: item.count, category: item.category)
        }
        .sorted { $0.count != $1.count ? $0.count > $1.count : $0.name < $1.name }
    }

    /// Нижний регистр без польских диакритик: «Jabłka» → «jablka».
    private static func folded(_ text: String) -> String {
        let map: [Character: Character] = ["ą": "a", "ć": "c", "ę": "e", "ł": "l", "ń": "n", "ó": "o", "ś": "s", "ź": "z", "ż": "z"]
        return String(text.lowercased().map { map[$0] ?? $0 })
    }
}
