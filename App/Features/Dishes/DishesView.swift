import SwiftUI
import SwiftData

/// Список своих блюд: открыть, добавить порцию в дневник, изменить, удалить.
struct DishesView: View {
    let day: Date

    @Environment(\.modelContext) private var context
    @Query(sort: \Dish.updatedAt, order: .reverse) private var dishes: [Dish]
    @State private var creating = false

    var body: some View {
        List {
            if dishes.isEmpty {
                Section {
                    Text("Блюд пока нет. Соберите блюдо из записей дня (меню «…» у приёма пищи), начните готовку на экране дня или создайте блюдо кнопкой «+».")
                        .foregroundStyle(.secondary)
                }
            }
            ForEach(dishes) { dish in
                NavigationLink {
                    DishDetailView(dish: dish, day: day)
                } label: {
                    DishRow(dish: dish)
                }
            }
            .onDelete { offsets in
                let doomed = offsets.map { dishes[$0] }
                for dish in doomed {
                    DishStore.delete(dish, in: context)
                }
                SnapshotService.refresh()
            }
        }
        .navigationTitle("Мои блюда")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    creating = true
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
        .sheet(isPresented: $creating) {
            NavigationStack {
                DishEditorView(existing: nil) { _ in creating = false }
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Отмена") { creating = false }
                        }
                    }
            }
        }
    }
}

private struct DishRow: View {
    let dish: Dish

    var body: some View {
        let weight = dish.weight
        let per100 = weight > 0 ? dish.kcal / weight * 100 : 0
        VStack(alignment: .leading, spacing: 2) {
            Text(dish.name)
            Text("\(Int(weight.rounded())) г · \(Int(dish.kcal.rounded())) ккал · \(Int(per100.rounded())) ккал/100 г")
                .font(.caption).foregroundStyle(.secondary)
            if !dish.methods.isEmpty {
                Text(dish.methods.map(\.title).joined(separator: ", "))
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }
}

/// Карточка блюда: состав, КБЖУ, способ и описание приготовления.
struct DishDetailView: View {
    @Bindable var dish: Dish
    let day: Date

    @Environment(\.modelContext) private var context
    @State private var adding = false
    @State private var editing = false

    private func one(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...1)))
    }

    var body: some View {
        let weight = dish.weight
        let factor = weight > 0 ? 100 / weight : 0
        List {
            Section {
                Button {
                    if dish.product == nil {
                        DishStore.syncProduct(for: dish, in: context)
                        try? context.save()
                    }
                    adding = true
                } label: {
                    Label("Добавить в дневник", systemImage: "plus.circle.fill")
                }
            }
            Section("Блюдо целиком") {
                LabeledContent("Вес", value: "\(Int(weight.rounded())) г")
                LabeledContent("Калории", value: "\(Int(dish.kcal.rounded())) ккал")
                LabeledContent("Белки / жиры / углеводы",
                               value: "\(one(dish.protein)) / \(one(dish.fat)) / \(one(dish.carbs)) г")
                if dish.servings > 0, weight > 0 {
                    LabeledContent("Порция", value: "\(Int((weight / dish.servings).rounded())) г (\(one(dish.servings)) порц.)")
                }
            }
            Section("На 100 г") {
                LabeledContent("Калории", value: "\(Int((dish.kcal * factor).rounded())) ккал")
                LabeledContent("Белки / жиры / углеводы",
                               value: "\(one(dish.protein * factor)) / \(one(dish.fat * factor)) / \(one(dish.carbs * factor)) г")
            }
            Section("Ингредиенты") {
                ForEach(dish.ingredients) { item in
                    HStack {
                        Text(item.name).lineLimit(2)
                        Spacer()
                        Text("\(Int(item.grams.rounded())) г · \(Int(item.kcal.rounded())) ккал")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    .font(.subheadline)
                }
            }
            if !dish.methods.isEmpty || dish.cookMinutes >= 1 {
                Section("Приготовление") {
                    if !dish.methods.isEmpty {
                        LabeledContent("Способ", value: dish.methods.map(\.title).joined(separator: ", "))
                    }
                    if dish.cookMinutes >= 1 {
                        LabeledContent("Время", value: "\(Int(dish.cookMinutes.rounded())) мин")
                    }
                }
            }
            if !dish.recipe.isEmpty {
                Section("Как готовить") {
                    Text(dish.recipe)
                        .textSelection(.enabled)
                }
            }
        }
        .navigationTitle(dish.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Изменить") { editing = true }
            }
        }
        .sheet(isPresented: $adding) {
            NavigationStack {
                if let product = dish.product {
                    AmountView(product: product, day: day, meal: MealType.suggested()) { adding = false }
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Отмена") { adding = false }
                            }
                        }
                }
            }
        }
        .sheet(isPresented: $editing) {
            NavigationStack {
                DishEditorView(existing: dish) { _ in editing = false }
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Отмена") { editing = false }
                        }
                    }
            }
        }
    }
}

// MARK: - Сбор блюда из записей дня

/// Запись дневника в виде простого значения — экран выбора не держит ссылок на объекты базы.
struct EntrySnapshot: Identifiable {
    let id: String          // uid записи
    let name: String
    let mealRaw: String
    let date: Date
    let ingredient: DishIngredient

    init?(_ entry: FoodEntry) {
        guard let product = entry.product, entry.grams > 0 else { return nil }
        id = entry.uid
        name = product.name
        mealRaw = entry.mealRaw
        date = entry.date
        ingredient = DishIngredient(product: product, grams: entry.grams)
    }
}

/// Шаг 1: отметить записи дня, из которых состоит блюдо. Шаг 2: редактор блюда.
struct DishComposerView: View {
    let rows: [EntrySnapshot]
    let onFinished: (Product?) -> Void

    @State private var selected: Set<String>
    @State private var showEditor = false

    init(rows: [EntrySnapshot], preselected: Set<String>, onFinished: @escaping (Product?) -> Void) {
        self.rows = rows
        self.onFinished = onFinished
        _selected = State(initialValue: preselected)
    }

    private var chosen: [EntrySnapshot] { rows.filter { selected.contains($0.id) } }

    private var chosenGrams: Double {
        var sum = 0.0
        for row in chosen { sum += row.ingredient.grams }
        return sum
    }

    private var chosenKcal: Double {
        var sum = 0.0
        for row in chosen { sum += row.ingredient.kcal }
        return sum
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(rows) { row in
                        Button {
                            if selected.contains(row.id) {
                                selected.remove(row.id)
                            } else {
                                selected.insert(row.id)
                            }
                        } label: {
                            HStack {
                                Image(systemName: selected.contains(row.id) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selected.contains(row.id) ? Color.accentColor : Color.secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(row.name).lineLimit(2)
                                    Text("\(MealType(rawValue: row.mealRaw)?.title ?? "") · \(row.date.formatted(date: .omitted, time: .shortened))")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text("\(Int(row.ingredient.grams.rounded())) г · \(Int(row.ingredient.kcal.rounded())) ккал")
                                    .font(.caption).foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("Записи дня")
                } footer: {
                    Text("Отметьте продукты, из которых приготовлено блюдо. Выбрано: \(chosen.count), \(Int(chosenGrams.rounded())) г, \(Int(chosenKcal.rounded())) ккал.")
                }
            }
            .navigationTitle("Собрать блюдо")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { onFinished(nil) }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Далее") { showEditor = true }
                        .disabled(chosen.isEmpty)
                }
            }
            .navigationDestination(isPresented: $showEditor) {
                DishEditorView(existing: nil,
                               draft: DishDraft(ingredients: chosen.map(\.ingredient)),
                               sourceEntryUIDs: chosen.map(\.id)) { dish in
                    onFinished(dish.product)
                }
            }
        }
    }
}
