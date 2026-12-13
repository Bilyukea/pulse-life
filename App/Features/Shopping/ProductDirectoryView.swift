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
