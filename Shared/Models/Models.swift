import Foundation
import SwiftData

// Правила CloudKit: у каждого свойства значение по умолчанию или опционал,
// без @Attribute(.unique), связи опциональные и с обратной стороной.

enum ProductSource: String, CaseIterable {
    case openFoodFacts, usda, label, manual
}

enum MealType: String, CaseIterable, Identifiable {
    case breakfast, lunch, dinner, snack
    var id: String { rawValue }
    var title: String {
        switch self {
        case .breakfast: return "Завтрак"
        case .lunch: return "Обед"
        case .dinner: return "Ужин"
        case .snack: return "Перекус"
        }
    }

    /// Приём пищи по времени суток — подставляется по умолчанию.
    static func suggested(for date: Date = Date()) -> MealType {
        switch Calendar.current.component(.hour, from: date) {
        case ..<11: return .breakfast
        case ..<16: return .lunch
        case ..<21: return .dinner
        default: return .snack
        }
    }
}

enum AmountUnit: String, CaseIterable {
    case grams, milliliters, pieces, servings
    var title: String {
        switch self {
        case .grams: return "г"
        case .milliliters: return "мл"
        case .pieces: return "шт."
        case .servings: return "порц."
        }
    }
}

@Model
final class Product {
    var name: String = ""
    var brand: String = ""
    var barcode: String = ""
    var kcalPer100: Double = 0
    var proteinPer100: Double = 0
    var fatPer100: Double = 0
    var carbsPer100: Double = 0
    /// Вес одной порции или штуки в граммах, если известен.
    var servingGrams: Double?
    var sourceRaw: String = ProductSource.manual.rawValue
    /// Сокращённые названия этого продукта с чеков.
    var receiptAliases: [String] = []
    var isFavorite: Bool = false
    var createdAt: Date = Date()
    @Relationship(deleteRule: .nullify, inverse: \FoodEntry.product)
    var entries: [FoodEntry]? = []

    init(name: String, brand: String = "", barcode: String = "",
         kcal: Double = 0, protein: Double = 0, fat: Double = 0, carbs: Double = 0,
         servingGrams: Double? = nil, source: ProductSource = .manual) {
        self.name = name
        self.brand = brand
        self.barcode = barcode
        self.kcalPer100 = kcal
        self.proteinPer100 = protein
        self.fatPer100 = fat
        self.carbsPer100 = carbs
        self.servingGrams = servingGrams
        self.sourceRaw = source.rawValue
        self.createdAt = Date()
    }

    var source: ProductSource { ProductSource(rawValue: sourceRaw) ?? .manual }
}

@Model
final class FoodEntry {
    /// Идентификатор записи — по нему находятся образцы в «Здоровье».
    var uid: String = UUID().uuidString
    var product: Product?
    /// Количество в исходных единицах (как ввёл пользователь).
    var amount: Double = 0
    var unitRaw: String = AmountUnit.grams.rawValue
    /// То же количество, пересчитанное в граммы, — по нему считается КБЖУ.
    var grams: Double = 0
    var date: Date = Date()
    var mealRaw: String = MealType.snack.rawValue

    init(product: Product?, amount: Double, unit: AmountUnit = .grams, grams: Double,
         date: Date = Date(), meal: MealType) {
        self.product = product
        self.amount = amount
        self.unitRaw = unit.rawValue
        self.grams = grams
        self.date = date
        self.mealRaw = meal.rawValue
    }

    var meal: MealType { MealType(rawValue: mealRaw) ?? .snack }
    var unit: AmountUnit { AmountUnit(rawValue: unitRaw) ?? .grams }
    var kcal: Double { (product?.kcalPer100 ?? 0) * grams / 100 }
    var protein: Double { (product?.proteinPer100 ?? 0) * grams / 100 }
    var fat: Double { (product?.fatPer100 ?? 0) * grams / 100 }
    var carbs: Double { (product?.carbsPer100 ?? 0) * grams / 100 }
}

@Model
final class WaterEntry {
    var uid: String = UUID().uuidString
    var milliliters: Double = 0
    var date: Date = Date()

    init(milliliters: Double, date: Date = Date()) {
        self.milliliters = milliliters
        self.date = date
    }
}

@Model
final class CaffeineEntry {
    var uid: String = UUID().uuidString
    /// Тип напитка: «Эспрессо», «Американо» и т. п.
    var drink: String = ""
    var cups: Double = 1
    var caffeineMg: Double = 0
    var date: Date = Date()

    init(drink: String, cups: Double = 1, caffeineMg: Double, date: Date = Date()) {
        self.drink = drink
        self.cups = cups
        self.caffeineMg = caffeineMg
        self.date = date
    }
}

@Model
final class DailyGoal {
    var kcal: Double = 2200
    var protein: Double = 140
    var fat: Double = 70
    var carbs: Double = 240
    var waterMl: Double = 2500
    /// false — фиксированные цели, true — адаптивный пересчёт (этап 3).
    var isAdaptive: Bool = false
    var updatedAt: Date = Date()

    init() {
        self.updatedAt = Date()
    }
}

/// Программа дорожки. Шаги хранятся в JSON, чтобы структуру программ можно было менять без миграций.
@Model
final class ProgramRecord {
    var programID: String = UUID().uuidString
    var title: String = ""
    var subtitle: String = ""
    var stepsData: Data = Data()
    var sortIndex: Int = 0
    var updatedAt: Date = Date()

    init(program: TreadmillProgram, sortIndex: Int) {
        self.sortIndex = sortIndex
        update(program)
    }

    var program: TreadmillProgram? {
        guard let steps = try? JSONDecoder().decode([ProgramStep].self, from: stepsData) else { return nil }
        return TreadmillProgram(id: programID, title: title, subtitle: subtitle, steps: steps)
    }

    func update(_ program: TreadmillProgram) {
        programID = program.id
        title = program.title
        subtitle = program.subtitle
        stepsData = (try? JSONEncoder().encode(program.steps)) ?? Data()
        updatedAt = Date()
    }
}

/// Запись журнала тренировок: дорожка (с часов) или силовая (с телефона).
@Model
final class WorkoutLog {
    var uid: String = UUID().uuidString
    /// "treadmill" или "strength"
    var kindRaw: String = "treadmill"
    var title: String = ""
    var start: Date = Date()
    var duration: Double = 0
    var avgHR: Double = 0
    var maxHR: Double = 0
    /// TreadmillSummary или StrengthSession в JSON.
    var detailData: Data = Data()

    init(kind: String, title: String, start: Date, duration: Double) {
        self.kindRaw = kind
        self.title = title
        self.start = start
        self.duration = duration
    }

    var isStrength: Bool { kindRaw == "strength" }

    var treadmill: TreadmillSummary? { try? JSONDecoder().decode(TreadmillSummary.self, from: detailData) }
    var strength: StrengthSession? { try? JSONDecoder().decode(StrengthSession.self, from: detailData) }
}

// MARK: - Тело

/// Обхваты тела, раз в неделю.
@Model
final class BodyMeasurement {
    var date: Date = Date()
    var waist: Double?
    var hips: Double?
    var chest: Double?
    var arm: Double?
    var thigh: Double?
    var note: String = ""

    init(date: Date = Date()) {
        self.date = date
    }
}

/// Взвешивание на весах по Bluetooth: вес, импеданс и рассчитанный состав тела.
@Model
final class ScaleReading {
    var date: Date = Date()
    var weight: Double = 0
    var impedance: Double?
    var fatPercent: Double?
    var leanKg: Double?
    var waterPercent: Double?
    var bmi: Double?

    init(date: Date = Date(), weight: Double) {
        self.date = date
        self.weight = weight
    }
}

// MARK: - Покупки

enum FoodCategory: String, CaseIterable, Identifiable, Codable {
    case meat = "Мясо"
    case fish = "Рыба"
    case dairy = "Молочное и яйца"
    case produce = "Овощи и фрукты"
    case bakery = "Хлеб и крупы"
    case sweets = "Сладкое"
    case drinks = "Напитки"
    case coffee = "Кофе и чай"
    case ready = "Готовая еда"
    case household = "Бытовое"
    case other = "Другое"

    var id: String { rawValue }

    /// Угадывает категорию по названию (русские и польские слова).
    static func guess(_ name: String) -> FoodCategory {
        let text = name.lowercased()
        let rules: [(FoodCategory, [String])] = [
            (.coffee, ["кофе", "kawa", "чай", "herbata"]),
            (.meat, ["мясо", "кури", "говя", "свин", "фарш", "колбас", "сосис", "ветчин", "бекон",
                     "mięs", "kurcz", "wołow", "wieprz", "kiełbas", "szynk", "parów", "boczek"]),
            (.fish, ["рыб", "лосос", "тунец", "треск", "сельд", "кревет", "ryba", "łosoś", "tuńczyk", "dorsz", "śledź"]),
            (.dairy, ["молок", "кефир", "йогурт", "творог", "сыр", "сметан", "сливк", "масло слив", "яйц",
                      "mleko", "kefir", "jogurt", "twaróg", "ser ", "śmietan", "masło", "jaja", "jajka"]),
            (.produce, ["овощ", "фрукт", "яблок", "банан", "помидор", "огур", "картоф", "морков", "лук", "капуст",
                        "авокад", "ягод", "jabł", "banan", "pomidor", "ogór", "ziemniak", "marchew", "cebul",
                        "kapust", "awokado", "owoc", "warzyw"]),
            (.bakery, ["хлеб", "батон", "булк", "рис", "греч", "овся", "макарон", "мука", "chleb", "bułk",
                       "ryż", "kasza", "płatki", "makaron", "mąka"]),
            (.sweets, ["шоколад", "конфет", "печень", "торт", "мороже", "czekolad", "cukierk", "ciastk", "lody"]),
            (.drinks, ["вода", "сок", "пиво", "вино", "напит", "woda", "sok", "piwo", "wino", "napój"]),
            (.household, ["бумаг", "мыло", "шампун", "порош", "губк", "papier", "mydło", "szampon", "proszek"]),
        ]
        for (category, words) in rules where words.contains(where: { text.contains($0) }) {
            return category
        }
        return .other
    }
}

struct PurchaseLine: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var quantity: Double = 1
    /// Цена за единицу.
    var price: Double
    var category: FoodCategory = .other

    var total: Double { quantity * price }
}

/// Покупка (чек): магазин, дата, сумма и, по возможности, строки.
@Model
final class Purchase {
    var uid: String = UUID().uuidString
    var date: Date = Date()
    var store: String = ""
    var total: Double = 0
    var note: String = ""
    var linesData: Data = Data()

    init(date: Date = Date(), store: String, total: Double) {
        self.date = date
        self.store = store
        self.total = total
    }

    var lines: [PurchaseLine] {
        get { (try? JSONDecoder().decode([PurchaseLine].self, from: linesData)) ?? [] }
        set {
            linesData = (try? JSONEncoder().encode(newValue)) ?? Data()
            if !newValue.isEmpty { total = newValue.reduce(0) { $0 + $1.total } }
        }
    }
}

/// Строка списка покупок.
@Model
final class ShoppingItem {
    var name: String = ""
    var quantity: String = ""
    var store: String = ""
    var isBought: Bool = false
    var createdAt: Date = Date()
    var boughtAt: Date?

    init(name: String, quantity: String = "", store: String = "") {
        self.name = name
        self.quantity = quantity
        self.store = store
        self.createdAt = Date()
    }
}
