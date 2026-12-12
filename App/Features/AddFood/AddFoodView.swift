import SwiftUI
import SwiftData

/// Найденный в интернете продукт, ещё не сохранённый в свою базу.
struct OnlineFood: Identifiable {
    let id = UUID()
    var name: String
    var detail: String
    var source: ProductSource
    var barcode: String = ""
    var kcal: Double
    var protein: Double
    var fat: Double
    var carbs: Double
    var servingGrams: Double?
    var waterPercent: Double = 0
}

/// Выбор продукта: своя база (избранное, недавние, частые), поиск в интернете, сканер, ручной ввод.
struct AddFoodView: View {
    let day: Date
    let meal: MealType

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query(sort: \Product.name) private var products: [Product]

    @State private var query = ""
    @State private var selected: Product?
    @State private var showScanner = false
    @State private var draft: ProductDraft?
    @State private var isLooking = false
    @State private var notice: String?

    @State private var usdaResults: [OnlineFood] = []
    @State private var offResults: [OnlineFood] = []
    @State private var usdaMessage: String?
    @State private var offMessage: String?
    @State private var isSearchingOnline = false
    @AppStorage(Prefs.usdaEnabled) private var usdaEnabled = false

    private var trimmed: String { query.trimmingCharacters(in: .whitespaces) }

    private var favorites: [Product] { products.filter(\.isFavorite) }

    private var dishes: [Product] { products.filter { $0.sourceRaw == ProductSource.dish.rawValue } }

    private var recent: [Product] {
        products
            .compactMap { product -> (Product, Date)? in
                guard let last = (product.entries ?? []).map(\.date).max() else { return nil }
                return (product, last)
            }
            .sorted { $0.1 > $1.1 }
            .prefix(10)
            .map { $0.0 }
    }

    private var frequent: [Product] {
        products
            .filter { ($0.entries ?? []).count > 1 }
            .sorted { ($0.entries ?? []).count > ($1.entries ?? []).count }
            .prefix(10)
            .map { $0 }
    }

    /// Встроенный справочник КБЖУ — основная база; то, что уже есть в своей базе, не дублируется.
    private var referenceResults: [OnlineFood] {
        let own = Set(products.map { ReferenceFoods.normalize($0.name) })
        return ReferenceFoods.search(trimmed)
            .filter { !own.contains(ReferenceFoods.normalize($0.name)) }
            .map { food in
                OnlineFood(name: food.name, detail: food.detail, source: .reference,
                           kcal: food.kcal, protein: food.protein, fat: food.fat, carbs: food.carbs,
                           servingGrams: food.pieceGrams, waterPercent: food.waterPercent)
            }
    }

    private var found: [Product] {
        products.filter {
            $0.name.localizedCaseInsensitiveContains(trimmed)
                || $0.brand.localizedCaseInsensitiveContains(trimmed)
                || $0.barcode == trimmed
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if isLooking {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("Ищу в Open Food Facts…").foregroundStyle(.secondary)
                    }
                }
                if let notice {
                    Text(notice).font(.footnote).foregroundStyle(.secondary)
                }
                if trimmed.isEmpty {
                    group("Избранное", favorites)
                    group("Блюда", dishes)
                    group("Недавние", recent)
                    group("Частые", frequent)
                    group("Все продукты", products)
                    if products.isEmpty {
                        Text("База пока пустая. Начните вводить название — поиск пойдёт и в интернете. Или отсканируйте штрихкод.")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    group("Своя база", found)
                    referenceSection
                    onlineSections
                    Section {
                        Button("Создать «\(trimmed)» вручную") { draft = ProductDraft(name: trimmed) }
                    }
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "Название, бренд или штрихкод")
            .task(id: trimmed) { await searchOnline() }
            .navigationTitle(meal.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") { dismiss() }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button { showScanner = true } label: {
                        Image(systemName: "barcode.viewfinder")
                    }
                    Button { draft = ProductDraft() } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .navigationDestination(item: $selected) { product in
                AmountView(product: product, day: day, meal: meal) { dismiss() }
            }
            .sheet(isPresented: $showScanner) {
                ScannerSheet { code in
                    showScanner = false
                    handle(barcode: code)
                }
            }
            .sheet(item: $draft) { draft in
                ProductEditorView(draft: draft) { product in
                    if draft.existing == nil { selected = product }
                }
            }
        }
    }

    // MARK: - Поиск в интернете

    @ViewBuilder
    private var referenceSection: some View {
        let results = referenceResults
        if !results.isEmpty {
            Section {
                ForEach(results) { food in onlineRow(food) }
            } header: {
                Text("Справочник КБЖУ")
            } footer: {
                Text("Значения на 100 г. У напитков — на 100 мл.")
            }
        }
    }

    @ViewBuilder
    private var onlineSections: some View {
        if isSearchingOnline {
            Section {
                HStack(spacing: 12) {
                    ProgressView()
                    Text(usdaEnabled ? "Ищу в Open Food Facts и USDA…" : "Ищу в Open Food Facts…").foregroundStyle(.secondary)
                }
            }
        }
        if !offResults.isEmpty || offMessage != nil {
            Section("Open Food Facts — упакованные") {
                ForEach(offResults) { food in onlineRow(food) }
                if let offMessage {
                    Text(offMessage).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        if !usdaResults.isEmpty || usdaMessage != nil {
            Section {
                ForEach(usdaResults) { food in onlineRow(food) }
                if let usdaMessage {
                    Text(usdaMessage).font(.footnote).foregroundStyle(.secondary)
                }
            } header: {
                Text("USDA — дополнительная база")
            } footer: {
                if !usdaResults.isEmpty { Text("Значения на 100 г, справочник Минсельхоза США.") }
            }
        }
    }

    private func onlineRow(_ food: OnlineFood) -> some View {
        Button { pick(food) } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(food.name).lineLimit(2)
                    Text("\(food.detail) · Б \(Int(food.protein.rounded())) · Ж \(Int(food.fat.rounded())) · У \(Int(food.carbs.rounded()))")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
                Text("\(Int(food.kcal.rounded())) ккал").foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// Запускается при каждом изменении запроса; пауза отсекает промежуточные буквы.
    private func searchOnline() async {
        usdaResults = []
        offResults = []
        usdaMessage = nil
        offMessage = nil
        let text = trimmed
        guard text.count >= 3, !text.allSatisfy(\.isNumber) else {
            isSearchingOnline = false
            return
        }
        try? await Task.sleep(for: .milliseconds(800))
        if Task.isCancelled { return }

        isSearchingOnline = true
        let english = FoodTranslator.english(for: text)

        let useUSDA = usdaEnabled
        async let usda = Self.searchUSDA(useUSDA ? english : nil)
        async let off = Self.searchOFF(text)
        let (usdaResult, offResult) = await (usda, off)
        if Task.isCancelled { return }
        isSearchingOnline = false

        // Русское название — то, что ввёл пользователь, если запрос переводился.
        let isLatin = text.unicodeScalars.allSatisfy(\.isASCII)
        switch usdaResult {
        case .success(let foods):
            usdaResults = foods.map { food in
                OnlineFood(name: isLatin ? food.description : "\(text.capitalizedFirst) · \(food.description)",
                           detail: "USDA", source: .usda,
                           kcal: food.kcal, protein: food.protein, fat: food.fat, carbs: food.carbs)
            }
            if !useUSDA {
                usdaMessage = nil
            } else if english == nil {
                usdaMessage = "Для поиска в USDA нет перевода этого слова — попробуйте написать по-английски (например, raspberries)."
            } else if foods.isEmpty {
                usdaMessage = "В USDA ничего не найдено по запросу «\(english ?? "")»."
            }
        case .failure(let error):
            usdaMessage = error.localizedDescription
        }
        switch offResult {
        case .success(let products):
            offResults = products.map { product in
                OnlineFood(name: product.name,
                           detail: product.brand.isEmpty ? "Open Food Facts" : product.brand,
                           source: .openFoodFacts, barcode: product.code,
                           kcal: product.kcal, protein: product.protein, fat: product.fat,
                           carbs: product.carbs, servingGrams: product.servingGrams)
            }
            if products.isEmpty { offMessage = "Ничего не найдено." }
        case .failure:
            offMessage = "Open Food Facts не ответил — возможно, нет сети или превышен лимит (10 запросов в минуту)."
        }
    }

    private static func searchUSDA(_ english: String?) async -> Result<[USDAFood], Error> {
        guard let english else { return .success([]) }
        do { return .success(try await USDAClient.search(english)) } catch { return .failure(error) }
    }

    private static func searchOFF(_ text: String) async -> Result<[OFFProduct], Error> {
        do { return .success(try await OpenFoodFactsClient.search(text)) } catch { return .failure(error) }
    }

    /// Сохраняет найденный продукт в свою базу (без дублей) и открывает ввод количества.
    private func pick(_ food: OnlineFood) {
        let isUSDA = food.source == .usda
        let name: String
        let brand: String
        if isUSDA, let dot = food.name.range(of: " · ") {
            name = String(food.name[..<dot.lowerBound])
            brand = "USDA: " + String(food.name[dot.upperBound...])
        } else {
            name = food.name
            if isUSDA {
                brand = "USDA"
            } else if food.source == .reference || food.detail == "Open Food Facts" {
                brand = ""
            } else {
                brand = food.detail
            }
        }
        if let existing = products.first(where: {
            (!food.barcode.isEmpty && $0.barcode == food.barcode)
                || ($0.name == name && $0.brand == brand)
        }) {
            selected = existing
            return
        }
        let product = Product(name: name, brand: brand, barcode: food.barcode,
                              kcal: food.kcal, protein: food.protein, fat: food.fat, carbs: food.carbs,
                              servingGrams: food.servingGrams, source: food.source)
        product.waterPercent = food.waterPercent
        context.insert(product)
        try? context.save()
        selected = product
    }

    // MARK: - Своя база

    @ViewBuilder
    private func group(_ title: String, _ items: [Product]) -> some View {
        if !items.isEmpty {
            Section(title) {
                ForEach(items) { product in
                    Button { selected = product } label: { ProductRow(product: product) }
                        .buttonStyle(.plain)
                        .swipeActions(edge: .trailing) {
                            Button("Изменить") { draft = ProductDraft(existing: product) }
                                .tint(.blue)
                        }
                        .swipeActions(edge: .leading) {
                            Button {
                                product.isFavorite.toggle()
                                SnapshotService.refresh()
                            } label: {
                                Image(systemName: product.isFavorite ? "star.slash" : "star")
                            }
                            .tint(.yellow)
                        }
                }
            }
        }
    }

    /// Штрихкод → своя база → Open Food Facts → ручной ввод.
    private func handle(barcode raw: String) {
        let code = raw.filter(\.isNumber)
        notice = nil
        if let local = products.first(where: { $0.barcode == code }) {
            selected = local
            return
        }
        isLooking = true
        Task {
            let result = await OpenFoodFactsClient.fetch(barcode: code)
            // Даём закрыться экрану сканера, прежде чем открывать следующий.
            try? await Task.sleep(for: .milliseconds(450))
            isLooking = false
            if let result {
                let product = Product(name: result.name, brand: result.brand, barcode: code,
                                      kcal: result.kcal, protein: result.protein,
                                      fat: result.fat, carbs: result.carbs,
                                      servingGrams: result.servingGrams, source: .openFoodFacts)
                context.insert(product)
                try? context.save()
                selected = product
            } else {
                notice = "Штрихкод \(code) не найден в Open Food Facts или нет сети. Заполните продукт вручную."
                draft = ProductDraft(barcode: code)
            }
        }
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

struct ProductRow: View {
    let product: Product

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(product.name)
                    if product.isFavorite {
                        Image(systemName: "star.fill").font(.caption2).foregroundStyle(.yellow)
                    }
                }
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
            Text("\(Int(product.kcalPer100.rounded())) ккал").foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
    }

    private var subtitle: String {
        let macros = "Б \(Int(product.proteinPer100.rounded())) · Ж \(Int(product.fatPer100.rounded())) · У \(Int(product.carbsPer100.rounded())) на 100 г"
        return product.brand.isEmpty ? macros : "\(product.brand) · \(macros)"
    }
}
