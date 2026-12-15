import AppIntents
import SwiftData

// Команды для Siri и «Быстрых команд». Выполняются в фоне внутри приложения.

struct LogWaterIntent: AppIntent {
    static let title: LocalizedStringResource = "Записать воду"
    static let description = IntentDescription("Добавляет воду в дневник Pulse Life.")

    @Parameter(title: "Объём, мл", default: 250)
    var milliliters: Int

    static var parameterSummary: some ParameterSummary {
        Summary("Записать \(\.$milliliters) мл воды")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let context = MainStore.shared.container.mainContext
        let entry = WaterEntry(milliliters: Double(milliliters))
        context.insert(entry)
        HealthKitService.shared.saveWater(uid: entry.uid, milliliters: entry.milliliters, date: entry.date)
        SnapshotService.refresh()
        let total = Int(GroupStore.snapshot.waterMl)
        return .result(dialog: "Записал \(milliliters) мл. За сегодня \(total) мл.")
    }
}

enum CoffeeChoice: String, AppEnum {
    case espresso, doubleEspresso, americano, cappuccino, latte, filter, instant, blackTea, greenTea

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Напиток"
    static let caseDisplayRepresentations: [CoffeeChoice: DisplayRepresentation] = [
        .espresso: "эспрессо",
        .doubleEspresso: "двойной эспрессо",
        .americano: "американо",
        .cappuccino: "капучино",
        .latte: "латте",
        .filter: "фильтр-кофе",
        .instant: "растворимый кофе",
        .blackTea: "чёрный чай",
        .greenTea: "зелёный чай",
    ]

    var drink: CoffeeDrink {
        switch self {
        case .espresso: return .espresso
        case .doubleEspresso: return .doubleEspresso
        case .americano: return .americano
        case .cappuccino: return .cappuccino
        case .latte: return .latte
        case .filter: return .filter
        case .instant: return .instant
        case .blackTea: return .blackTea
        case .greenTea: return .greenTea
        }
    }
}

struct LogCoffeeIntent: AppIntent {
    static let title: LocalizedStringResource = "Записать кофе"
    static let description = IntentDescription("Добавляет чашку кофе с кофеином в дневник Pulse Life.")

    @Parameter(title: "Напиток", default: .espresso)
    var drink: CoffeeChoice

    static var parameterSummary: some ParameterSummary {
        Summary("Записать \(\.$drink)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let context = MainStore.shared.container.mainContext
        let coffee = drink.drink
        let entry = CaffeineEntry(drink: coffee.rawValue, caffeineMg: coffee.caffeineMg)
        context.insert(entry)
        HealthKitService.shared.saveCaffeine(uid: entry.uid, milligrams: entry.caffeineMg, date: entry.date)
        DrinkWater.record(for: entry, in: context)
        try? context.save()
        SnapshotService.refresh()
        let day = GroupStore.snapshot
        return .result(dialog: "Записал: \(coffee.rawValue.lowercased()). Сегодня \(Int(day.cups)) чаш., \(Int(day.caffeineMg)) мг кофеина.")
    }
}

struct FavoriteFoodEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Продукт"
    static let defaultQuery = FavoriteFoodQuery()

    var id: String
    var name: String
    var grams: Double

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(Int(grams)) г")
    }
}

struct FavoriteFoodQuery: EntityQuery {
    @MainActor
    func entities(for identifiers: [String]) async throws -> [FavoriteFoodEntity] {
        all().filter { identifiers.contains($0.id) }
    }

    @MainActor
    func suggestedEntities() async throws -> [FavoriteFoodEntity] {
        all()
    }

    @MainActor
    private func all() -> [FavoriteFoodEntity] {
        SnapshotService.favorites(in: MainStore.shared.container.mainContext).map {
            FavoriteFoodEntity(id: $0.id, name: $0.name, grams: $0.grams)
        }
    }
}

struct LogFavoriteIntent: AppIntent {
    static let title: LocalizedStringResource = "Записать избранное"
    static let description = IntentDescription("Добавляет порцию избранного продукта в текущий приём пищи.")

    @Parameter(title: "Продукт")
    var food: FavoriteFoodEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Записать \(\.$food)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let context = MainStore.shared.container.mainContext
        guard let product = SnapshotService.product(withID: food.id, in: context) else {
            return .result(dialog: "Не нашёл этот продукт в избранном.")
        }
        let hasServing = product.servingGrams != nil
        let grams = product.servingGrams ?? 100
        let entry = FoodEntry(product: product, amount: hasServing ? 1 : grams,
                              unit: hasServing ? .servings : .grams, grams: grams,
                              meal: MealType.suggested())
        context.insert(entry)
        HealthKitService.shared.saveFood(entry)
        DrinkWater.record(for: entry, in: context)
        try? context.save()
        SnapshotService.refresh()
        let left = Int(GroupStore.snapshot.kcalLeft.rounded())
        return .result(dialog: "Записал \(product.name), \(Int(entry.kcal)) ккал. Осталось \(left) ккал.")
    }
}

struct AddShoppingItemIntent: AppIntent {
    static let title: LocalizedStringResource = "Добавить в список покупок"
    static let description = IntentDescription("Добавляет товар в список покупок Pulse Life.")

    @Parameter(title: "Товар")
    var name: String

    static var parameterSummary: some ParameterSummary {
        Summary("Добавить \(\.$name) в список покупок")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let context = MainStore.shared.container.mainContext
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        context.insert(ShoppingItem(name: trimmed.prefix(1).uppercased() + trimmed.dropFirst()))
        try? context.save()
        let count = (try? context.fetchCount(FetchDescriptor<ShoppingItem>(
            predicate: #Predicate { $0.isBought == false }))) ?? 0
        return .result(dialog: "Добавил «\(trimmed)». В списке \(count) поз.")
    }
}

/// Для автоматизации «при подключении к Bluetooth машины»: будит журнал пробегов.
struct StartCarTripIntent: AppIntent {
    static let title: LocalizedStringResource = "Начать поездку"
    static let description = IntentDescription("Будит журнал пробегов Pulse Life: приложение соединяется с адаптером OBD2 и начинает запись, когда работает двигатель.")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard CarPrefs.isEnabled, OBDLink.savedAdapterID != nil else {
            return .result(dialog: "Журнал пробегов не настроен: включите его и сопрягите адаптер в Pulse Life.")
        }
        CarTripService.shared.wake()
        // Даём адаптеру несколько секунд на соединение, пока система не усыпила приложение.
        try? await Task.sleep(nanoseconds: 5_000_000_000)
        let status = CarTripService.shared.status
        return .result(dialog: "\(status)")
    }
}

struct PulseLifeShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: LogWaterIntent(),
            phrases: [
                "Запиши воду в \(.applicationName)",
                "Запиши стакан воды в \(.applicationName)",
                "Добавь воду в \(.applicationName)",
            ],
            shortTitle: "Вода",
            systemImageName: "drop.fill")
        AppShortcut(
            intent: LogCoffeeIntent(),
            phrases: [
                "Запиши кофе в \(.applicationName)",
                "Запиши \(\.$drink) в \(.applicationName)",
            ],
            shortTitle: "Кофе",
            systemImageName: "cup.and.saucer.fill")
        AppShortcut(
            intent: LogFavoriteIntent(),
            phrases: [
                "Запиши еду в \(.applicationName)",
                "Запиши \(\.$food) в \(.applicationName)",
            ],
            shortTitle: "Избранное",
            systemImageName: "star.fill")
        AppShortcut(
            intent: AddShoppingItemIntent(),
            phrases: [
                "Добавь в список покупок \(.applicationName)",
                "Добавь покупку в \(.applicationName)",
            ],
            shortTitle: "Список покупок",
            systemImageName: "cart.badge.plus")
        AppShortcut(
            intent: StartCarTripIntent(),
            phrases: [
                "Начни поездку в \(.applicationName)",
                "Запиши поездку в \(.applicationName)",
            ],
            shortTitle: "Поездка",
            systemImageName: "car.fill")
    }
}
