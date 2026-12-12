import SwiftUI
import SwiftData

/// Заготовка блюда: из выбранных записей дня или из режима готовки.
struct DishDraft {
    var name = ""
    var ingredients: [DishIngredient] = []
    var methods: [CookMethod] = []
    var recipe = ""
    var cookMinutes: Double = 0
}

/// Создание и правка блюда: название, ингредиенты, вес готового блюда, способ и описание приготовления.
struct DishEditorView: View {
    private let existing: Dish?
    /// uid записей дневника, из которых собрано блюдо, — их можно убрать при сохранении.
    private let sourceEntryUIDs: [String]
    private let onSaved: (Dish) -> Void

    @Environment(\.modelContext) private var context
    @StateObject private var dictation = SpeechDictation()

    @State private var name: String
    @State private var ingredients: [DishIngredient]
    @State private var cookedText: String
    @State private var servingsText: String
    @State private var methods: Set<CookMethod>
    @State private var recipe: String
    @State private var cookMinutes: Double
    @State private var removeEntries = true
    @State private var showPicker = false
    @State private var recipeBase = ""
    @State private var recipeBackup: String?

    init(existing: Dish?, draft: DishDraft = DishDraft(), sourceEntryUIDs: [String] = [],
         onSaved: @escaping (Dish) -> Void) {
        self.existing = existing
        self.sourceEntryUIDs = sourceEntryUIDs
        self.onSaved = onSaved
        _name = State(initialValue: existing?.name ?? draft.name)
        _ingredients = State(initialValue: existing?.ingredients ?? draft.ingredients)
        let cooked = existing?.cookedGrams ?? 0
        _cookedText = State(initialValue: cooked > 0 ? String(Int(cooked.rounded())) : "")
        let servings = existing?.servings ?? 0
        _servingsText = State(initialValue: servings > 0 ? servings.formatted(.number.grouping(.never)) : "")
        _methods = State(initialValue: Set(existing?.methods ?? draft.methods))
        _recipe = State(initialValue: existing?.recipe ?? draft.recipe)
        _cookMinutes = State(initialValue: existing?.cookMinutes ?? draft.cookMinutes)
    }

    // MARK: - Расчёты

    private func number(_ text: String) -> Double {
        Double(text.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)) ?? 0
    }

    private var rawGrams: Double {
        var sum = 0.0
        for item in ingredients { sum += item.grams }
        return sum
    }

    private var weight: Double {
        let cooked = number(cookedText)
        return cooked > 0 ? cooked : rawGrams
    }

    private var totalKcal: Double {
        var sum = 0.0
        for item in ingredients { sum += item.kcal }
        return sum
    }

    private var totalProtein: Double {
        var sum = 0.0
        for item in ingredients { sum += item.protein }
        return sum
    }

    private var totalFat: Double {
        var sum = 0.0
        for item in ingredients { sum += item.fat }
        return sum
    }

    private var totalCarbs: Double {
        var sum = 0.0
        for item in ingredients { sum += item.carbs }
        return sum
    }

    private func per100(_ total: Double) -> Double {
        weight > 0 ? total / weight * 100 : 0
    }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty && !ingredients.isEmpty && rawGrams > 0
    }

    // MARK: - Экран

    var body: some View {
        Form {
            Section("Блюдо") {
                TextField("Название, например «Лапша с овощами»", text: $name)
            }
            ingredientsSection
            weightSection
            totalsSection
            methodsSection
            recipeSection
            if !sourceEntryUIDs.isEmpty {
                Section {
                    Toggle("Убрать эти записи из дневника", isOn: $removeEntries)
                } footer: {
                    Text("Выбранные продукты записаны в дневник целиком. Если убрать их, после сохранения останется только съеденная часть блюда — её вы укажете на следующем шаге.")
                }
            }
        }
        .navigationTitle(existing == nil ? "Новое блюдо" : "Блюдо")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Сохранить", action: save).disabled(!canSave)
            }
        }
        .sheet(isPresented: $showPicker) {
            IngredientPickerView { ingredient in
                ingredients.append(ingredient)
            }
        }
        .onChange(of: dictation.text) { _, text in
            if text.isEmpty {
                recipe = recipeBase
            } else {
                recipe = recipeBase.isEmpty ? text : recipeBase + "\n" + text
            }
        }
        .onDisappear { dictation.stop() }
    }

    private var ingredientsSection: some View {
        Section {
            ForEach(ingredients) { item in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name).lineLimit(2)
                        Text("\(Int(item.kcal.rounded())) ккал")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    TextField("0", value: gramsBinding(item.id), format: .number)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 70)
                    Text("г").foregroundStyle(.secondary)
                }
            }
            .onDelete { offsets in
                ingredients.remove(atOffsets: offsets)
            }
            Button {
                showPicker = true
            } label: {
                Label("Добавить ингредиент", systemImage: "plus")
            }
        } header: {
            Text("Ингредиенты")
        } footer: {
            Text("Всего \(Int(rawGrams.rounded())) г сырых продуктов, \(Int(totalKcal.rounded())) ккал. Вес ингредиента можно поправить, смахнуть влево — удалить.")
        }
    }

    private var weightSection: some View {
        Section {
            HStack {
                Text("Вес готового блюда")
                Spacer()
                TextField("\(Int(rawGrams.rounded()))", text: $cookedText)
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 80)
                Text("г").foregroundStyle(.secondary)
            }
            HStack {
                Text("Порций в блюде")
                Spacer()
                TextField("не задано", text: $servingsText)
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 100)
            }
        } footer: {
            Text("По умолчанию вес блюда — сумма ингредиентов. Если взвесили готовое (вода выкипела или впиталась), впишите вес — калорийность на 100 г пересчитается. Если указать число порций, блюдо можно будет добавлять порциями.")
        }
    }

    private var totalsSection: some View {
        Section("На 100 г готового блюда") {
            LabeledContent("Калории", value: "\(Int(per100(totalKcal).rounded())) ккал")
            LabeledContent("Белки / жиры / углеводы",
                           value: "\(one(per100(totalProtein))) / \(one(per100(totalFat))) / \(one(per100(totalCarbs))) г")
            LabeledContent("Всё блюдо", value: "\(Int(weight.rounded())) г · \(Int(totalKcal.rounded())) ккал")
        }
    }

    private var methodsSection: some View {
        Section("Способ приготовления") {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 8)], spacing: 8) {
                ForEach(CookMethod.allCases) { method in
                    Button {
                        if methods.contains(method) {
                            methods.remove(method)
                        } else {
                            methods.insert(method)
                        }
                    } label: {
                        Label(method.title, systemImage: method.symbol)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(methods.contains(method) ? .orange : .gray)
                }
            }
            if cookMinutes >= 1 {
                LabeledContent("Время приготовления", value: "\(Int(cookMinutes.rounded())) мин")
            }
        }
    }

    private var recipeSection: some View {
        Section {
            TextEditor(text: $recipe)
                .frame(minHeight: 150)
            Button {
                toggleDictation()
            } label: {
                Label(dictation.isRecording ? "Остановить запись" : "Надиктовать голосом",
                      systemImage: dictation.isRecording ? "stop.circle.fill" : "mic")
            }
            .tint(dictation.isRecording ? .red : .accentColor)
            if dictation.isRecording {
                Text("Говорите — текст появляется выше.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if let error = dictation.errorMessage {
                Text(error).font(.footnote).foregroundStyle(.red)
            }
            Button("Упорядочить текст по шагам") {
                recipeBackup = recipe
                recipe = RecipeFormatter.tidy(recipe)
            }
            .disabled(recipe.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || dictation.isRecording)
            if let backup = recipeBackup {
                Button("Вернуть как было") {
                    recipe = backup
                    recipeBackup = nil
                }
            }
        } header: {
            Text("Как готовить")
        } footer: {
            Text("Расскажите голосом, как готовили, — речь превратится в текст. «Упорядочить» уберёт слова-паразиты и разобьёт рассказ на пронумерованные шаги; текст можно править вручную.")
        }
    }

    // MARK: - Действия

    private func one(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...1)))
    }

    private func gramsBinding(_ id: UUID) -> Binding<Double> {
        Binding(
            get: { ingredients.first(where: { $0.id == id })?.grams ?? 0 },
            set: { newValue in
                if let index = ingredients.firstIndex(where: { $0.id == id }) {
                    ingredients[index].grams = max(newValue, 0)
                }
            }
        )
    }

    private func toggleDictation() {
        if dictation.isRecording {
            dictation.stop()
        } else {
            recipeBase = recipe.trimmingCharacters(in: .whitespacesAndNewlines)
            Task { await dictation.start() }
        }
    }

    private func save() {
        dictation.stop()
        let dish = DishStore.save(
            existing: existing,
            name: name.trimmingCharacters(in: .whitespaces),
            ingredients: ingredients.filter { $0.grams > 0 },
            cookedGrams: number(cookedText),
            servings: number(servingsText),
            methods: Array(methods),
            recipe: recipe,
            cookMinutes: cookMinutes,
            in: context)
        if removeEntries, !sourceEntryUIDs.isEmpty {
            let uids = sourceEntryUIDs
            let descriptor = FetchDescriptor<FoodEntry>(predicate: #Predicate { uids.contains($0.uid) })
            for entry in (try? context.fetch(descriptor)) ?? [] {
                HealthKitService.shared.delete(uid: entry.uid)
                DrinkWater.remove(sourceUID: entry.uid, in: context)
                context.delete(entry)
            }
            try? context.save()
        }
        SnapshotService.refresh()
        onSaved(dish)
    }
}

// MARK: - Выбор ингредиента

/// Выбор продукта из своей базы и его веса для блюда.
struct IngredientPickerView: View {
    let onAdd: (DishIngredient) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query(sort: \Product.name) private var products: [Product]
    @State private var query = ""
    @State private var picked: Product?
    @State private var draft: ProductDraft?

    private var trimmed: String { query.trimmingCharacters(in: .whitespaces) }

    private var shown: [Product] {
        if trimmed.isEmpty { return products }
        return products.filter {
            $0.name.localizedCaseInsensitiveContains(trimmed) || $0.brand.localizedCaseInsensitiveContains(trimmed)
        }
    }

    /// Встроенный справочник: то, чего ещё нет в своей базе.
    private var referenceShown: [ReferenceFood] {
        let own = Set(products.map { ReferenceFoods.normalize($0.name) })
        return ReferenceFoods.search(trimmed).filter { !own.contains(ReferenceFoods.normalize($0.name)) }
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(shown) { product in
                    Button {
                        picked = product
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(product.name)
                                if !product.brand.isEmpty {
                                    Text(product.brand).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Text("\(Int(product.kcalPer100.rounded())) ккал/100 г")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                }
                if !referenceShown.isEmpty {
                    Section("Справочник КБЖУ") {
                        ForEach(referenceShown) { food in
                            Button {
                                picked = ReferenceFoods.product(for: food, in: context)
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(food.name)
                                        Text(food.detail).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text("\(Int(food.kcal.rounded())) ккал/100 г")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                Section {
                    Button("Создать новый продукт") {
                        draft = ProductDraft(name: trimmed)
                    }
                } footer: {
                    Text("Здесь ваша база и встроенный справочник КБЖУ. Упакованный товар из интернета или по штрихкоду сначала добавьте через «Добавить» на экране дня — он появится и здесь.")
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Название продукта")
            .navigationTitle("Ингредиент")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") { dismiss() }
                }
            }
            .navigationDestination(item: $picked) { product in
                IngredientAmountView(product: product) { ingredient in
                    onAdd(ingredient)
                    dismiss()
                }
            }
            .sheet(item: $draft) { draft in
                ProductEditorView(draft: draft) { product in
                    picked = product
                }
            }
        }
    }
}

private struct IngredientAmountView: View {
    let product: Product
    let onAdd: (DishIngredient) -> Void

    @State private var gramsText: String

    init(product: Product, onAdd: @escaping (DishIngredient) -> Void) {
        self.product = product
        self.onAdd = onAdd
        let start = product.servingGrams ?? 100
        _gramsText = State(initialValue: String(Int(start.rounded())))
    }

    private var grams: Double {
        Double(gramsText.replacingOccurrences(of: ",", with: ".")) ?? 0
    }

    var body: some View {
        Form {
            Section {
                Text(product.name).font(.headline)
            }
            Section("Сколько положили") {
                HStack {
                    TextField("Вес", text: $gramsText)
                        .keyboardType(.decimalPad)
                        .font(.title2)
                    Text("г").foregroundStyle(.secondary)
                }
            }
            Section {
                LabeledContent("Калории", value: "\(Int((product.kcalPer100 * grams / 100).rounded())) ккал")
            }
        }
        .navigationTitle("Вес ингредиента")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Добавить") {
                    onAdd(DishIngredient(product: product, grams: grams))
                }
                .disabled(grams <= 0)
            }
        }
    }
}
