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
