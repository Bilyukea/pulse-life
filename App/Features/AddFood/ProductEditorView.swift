import SwiftUI
import SwiftData

/// Что открыть в редакторе: новый продукт (возможно, с уже известным штрихкодом) или существующий.
struct ProductDraft: Identifiable {
    let id = UUID()
    var name = ""
    var barcode = ""
    var existing: Product?
}

struct ProductEditorView: View {
    let draft: ProductDraft
    let onSave: (Product) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context

    @State private var name: String
    @State private var brand: String
    @State private var barcode: String
    @State private var kcal: Double?
    @State private var protein: Double?
    @State private var fat: Double?
    @State private var carbs: Double?
    @State private var serving: Double?
    @State private var waterPercent: Double?

    init(draft: ProductDraft, onSave: @escaping (Product) -> Void) {
        self.draft = draft
        self.onSave = onSave
        let product = draft.existing
        _name = State(initialValue: product?.name ?? draft.name)
        _brand = State(initialValue: product?.brand ?? "")
        _barcode = State(initialValue: product?.barcode ?? draft.barcode)
        _kcal = State(initialValue: product?.kcalPer100)
        _protein = State(initialValue: product?.proteinPer100)
        _fat = State(initialValue: product?.fatPer100)
        _carbs = State(initialValue: product?.carbsPer100)
        _serving = State(initialValue: product?.servingGrams)
        let guessed = DrinkGuess.isDrink(product?.name ?? draft.name) ? 100.0 : nil
        _waterPercent = State(initialValue: product.map { $0.waterPercent > 0 ? $0.waterPercent : nil } ?? guessed)
    }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty && kcal != nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Продукт") {
                    TextField("Название", text: $name)
                    TextField("Бренд", text: $brand)
                    TextField("Штрихкод", text: $barcode)
                        .keyboardType(.numberPad)
                }
                Section("На 100 г") {
                    numberRow("Калории, ккал", value: $kcal)
                    numberRow("Белки, г", value: $protein)
                    numberRow("Жиры, г", value: $fat)
                    numberRow("Углеводы, г", value: $carbs)
                }
                Section {
                    numberRow("Вес порции или штуки, г", value: $serving)
                } footer: {
                    Text("Необязательно. Если указать, количество можно будет вводить в порциях и штуках.")
                }
                Section {
                    numberRow("Водный эквивалент, %", value: $waterPercent)
                    HStack {
                        ForEach([0.0, 50.0, 90.0, 100.0], id: \.self) { value in
                            Button("\(Int(value)) %") { waterPercent = value == 0 ? nil : value }
                                .buttonStyle(.bordered)
                        }
                    }
                } footer: {
                    Text("Какая часть объёма засчитывается как выпитая вода. Кола, сок, чай, вода — 100 %, молоко и кефир — около 90 %, еда — 0. Например, Coca-Cola 0,5 л при 100 % добавит 500 мл воды.")
                }
            }
            .navigationTitle(draft.existing == nil ? "Новый продукт" : "Продукт")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Сохранить", action: save).disabled(!canSave)
                }
            }
        }
    }

    private func numberRow(_ title: String, value: Binding<Double?>) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField("0", value: value, format: .number)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .frame(width: 90)
        }
    }

    private func save() {
        let product: Product
        if let existing = draft.existing {
            product = existing
        } else {
            product = Product(name: "")
            context.insert(product)
        }
        product.name = name.trimmingCharacters(in: .whitespaces)
        product.brand = brand.trimmingCharacters(in: .whitespaces)
        product.barcode = barcode.filter(\.isNumber)
        product.kcalPer100 = kcal ?? 0
        product.proteinPer100 = protein ?? 0
        product.fatPer100 = fat ?? 0
        product.carbsPer100 = carbs ?? 0
        product.servingGrams = (serving ?? 0) > 0 ? serving : nil
        product.waterPercent = min(max(waterPercent ?? 0, 0), 100)
        try? context.save()
        dismiss()
        onSave(product)
    }
}
