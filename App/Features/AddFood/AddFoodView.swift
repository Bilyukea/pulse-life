import SwiftUI
import SwiftData

/// Выбор продукта: своя база (избранное, недавние, частые), сканер, ручной ввод.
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

    private var favorites: [Product] { products.filter(\.isFavorite) }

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

    private var found: [Product] {
        let text = query.trimmingCharacters(in: .whitespaces)
        return products.filter {
            $0.name.localizedCaseInsensitiveContains(text)
                || $0.brand.localizedCaseInsensitiveContains(text)
                || $0.barcode == text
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
                if query.trimmingCharacters(in: .whitespaces).isEmpty {
                    group("Избранное", favorites)
                    group("Недавние", recent)
                    group("Частые", frequent)
                    group("Все продукты", products)
                    if products.isEmpty {
                        Text("База пока пустая. Отсканируйте штрихкод или добавьте продукт вручную.")
                            .foregroundStyle(.secondary)
                    }
                } else if found.isEmpty {
                    Text("В своей базе ничего не найдено.").foregroundStyle(.secondary)
                    Button("Создать «\(query)»") { draft = ProductDraft(name: query) }
                } else {
                    group("Найдено", found)
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "Название, бренд или штрихкод")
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
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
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
