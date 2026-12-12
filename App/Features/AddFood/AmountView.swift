import SwiftUI
import SwiftData

/// Количество, приём пищи и время. Работает и для новой записи, и для правки существующей.
struct AmountView: View {
    private let product: Product?
    private let entry: FoodEntry?
    private let onDone: () -> Void

    @Environment(\.modelContext) private var context
    @State private var amountText: String
    @State private var unit: AmountUnit
    @State private var meal: MealType
    @State private var date: Date

    /// Новая запись.
    init(product: Product, day: Date, meal: MealType, onDone: @escaping () -> Void) {
        self.product = product
        self.entry = nil
        self.onDone = onDone
        let hasServing = product.servingGrams != nil
        _amountText = State(initialValue: hasServing ? "1" : "100")
        _unit = State(initialValue: hasServing ? .servings : .grams)
        _meal = State(initialValue: meal)
        _date = State(initialValue: Self.defaultDate(for: day))
    }

    /// Правка существующей записи.
    init(entry: FoodEntry, onDone: @escaping () -> Void) {
        self.product = entry.product
        self.entry = entry
        self.onDone = onDone
        _amountText = State(initialValue: entry.amount.formatted(.number.grouping(.never)))
        _unit = State(initialValue: entry.unit)
        _meal = State(initialValue: entry.meal)
        _date = State(initialValue: entry.date)
    }

    private static func defaultDate(for day: Date) -> Date {
        if Calendar.current.isDateInToday(day) { return Date() }
        return Calendar.current.date(byAdding: .hour, value: 12, to: day) ?? day
    }

    private var units: [AmountUnit] {
        product?.servingGrams == nil ? [.grams, .milliliters] : [.grams, .milliliters, .servings, .pieces]
    }

    private var amount: Double {
        Double(amountText.replacingOccurrences(of: ",", with: ".")) ?? 0
    }

    private var grams: Double {
        switch unit {
        case .grams, .milliliters: return amount
        case .servings, .pieces: return amount * (product?.servingGrams ?? 0)
        }
    }

    private func per100(_ value: Double?) -> Double { (value ?? 0) * grams / 100 }

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 2) {
                    Text(product?.name ?? "Без названия").font(.headline)
                    if let brand = product?.brand, !brand.isEmpty {
                        Text(brand).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }
            Section("Количество") {
                TextField("Количество", text: $amountText)
                    .keyboardType(.decimalPad)
                    .font(.title2)
                Picker("Единица", selection: $unit) {
                    ForEach(units, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            Section("Когда") {
                Picker("Приём пищи", selection: $meal) {
                    ForEach(MealType.allCases) { Text($0.title).tag($0) }
                }
                DatePicker("Время", selection: $date)
            }
            if let product {
                dishSection(product)
                waterSection(product)
            }
            Section("Итого") {
                LabeledContent("Калории", value: "\(Int(per100(product?.kcalPer100).rounded())) ккал")
                LabeledContent("Белки", value: "\(per100(product?.proteinPer100).formatted(.number.precision(.fractionLength(0...1)))) г")
                LabeledContent("Жиры", value: "\(per100(product?.fatPer100).formatted(.number.precision(.fractionLength(0...1)))) г")
                LabeledContent("Углеводы", value: "\(per100(product?.carbsPer100).formatted(.number.precision(.fractionLength(0...1)))) г")
            }
        }
        .navigationTitle(entry == nil ? "Добавить" : "Запись")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Сохранить", action: save).disabled(grams <= 0)
            }
        }
    }

    /// Быстрый выбор части блюда: всё, половина, треть, четверть.
    @ViewBuilder
    private func dishSection(_ product: Product) -> some View {
        if let dish = (product.dishes ?? []).first, dish.weight > 0 {
            Section {
                HStack {
                    ForEach(DishFraction.all) { fraction in
                        Button(fraction.title) {
                            unit = .grams
                            amountText = String(Int((dish.weight * fraction.share).rounded()))
                        }
                        .buttonStyle(.bordered)
                    }
                }
            } header: {
                Text("Часть блюда")
            } footer: {
                Text("Всё блюдо — \(Int(dish.weight.rounded())) г, \(Int(dish.kcal.rounded())) ккал. Можно выбрать часть или ввести точный вес в граммах.")
            }
        }
    }

    @ViewBuilder
    private func waterSection(_ product: Product) -> some View {
        if product.waterPercent > 0 {
            Section {
                LabeledContent("Засчитается в воду", value: "\(Int((grams * product.waterPercent / 100).rounded())) мл")
            } footer: {
                Text("Водный эквивалент продукта — \(Int(product.waterPercent)) % объёма. Меняется в карточке продукта.")
            }
        } else if DrinkGuess.isDrink(product.name) && Prefs.countDrinkWater {
            Section {
                Button("Считать как воду: +\(Int(grams.rounded())) мл") { product.waterPercent = 100 }
            } footer: {
                Text("Похоже на напиток. Если нажать, этот продукт всегда будет добавлять воду по своему объёму.")
            }
        }
    }

    private func save() {
        let target: FoodEntry
        if let entry {
            // В «Здоровье» запись заменяется целиком: старые образцы удаляем, новые пишем ниже.
            HealthKitService.shared.delete(uid: entry.uid)
            DrinkWater.remove(sourceUID: entry.uid, in: context)
            entry.uid = UUID().uuidString
            entry.amount = amount
            entry.unitRaw = unit.rawValue
            entry.grams = grams
            entry.date = date
            entry.mealRaw = meal.rawValue
            target = entry
        } else {
            target = FoodEntry(product: product, amount: amount, unit: unit, grams: grams,
                               date: date, meal: meal)
            context.insert(target)
        }
        HealthKitService.shared.saveFood(target)
        DrinkWater.record(for: target, in: context)
        try? context.save()
        SnapshotService.refresh()
        onDone()
    }
}

/// Доля блюда для быстрого выбора порции.
struct DishFraction: Identifiable {
    let title: String
    let share: Double
    var id: String { title }

    static let all = [
        DishFraction(title: "Всё", share: 1),
        DishFraction(title: "1/2", share: 0.5),
        DishFraction(title: "1/3", share: 1.0 / 3.0),
        DishFraction(title: "1/4", share: 0.25),
    ]
}
