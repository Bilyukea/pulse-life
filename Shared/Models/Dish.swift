import Foundation
import SwiftData

/// Способ приготовления блюда.
enum CookMethod: String, CaseIterable, Identifiable, Codable {
    case boil, fry, stew, bake, steam, grill, microwave, raw

    var id: String { rawValue }

    var title: String {
        switch self {
        case .boil: return "Варка"
        case .fry: return "Жарка"
        case .stew: return "Тушение"
        case .bake: return "Запекание"
        case .steam: return "На пару"
        case .grill: return "Гриль"
        case .microwave: return "СВЧ"
        case .raw: return "Без нагрева"
        }
    }

    var symbol: String {
        switch self {
        case .boil: return "drop"
        case .fry: return "frying.pan"
        case .stew: return "flame"
        case .bake: return "oven"
        case .steam: return "cloud"
        case .grill: return "flame.fill"
        case .microwave: return "microwave"
        case .raw: return "leaf"
        }
    }
}

/// Ингредиент блюда: сколько граммов и какая пищевая ценность на 100 г.
/// Значения копируются из продукта, поэтому блюдо не зависит от дальнейших правок продукта.
struct DishIngredient: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var grams: Double
    var kcalPer100: Double
    var proteinPer100: Double
    var fatPer100: Double
    var carbsPer100: Double

    init(name: String, grams: Double, kcalPer100: Double, proteinPer100: Double, fatPer100: Double, carbsPer100: Double) {
        self.name = name
        self.grams = grams
        self.kcalPer100 = kcalPer100
        self.proteinPer100 = proteinPer100
        self.fatPer100 = fatPer100
        self.carbsPer100 = carbsPer100
    }

    init(product: Product, grams: Double) {
        self.init(name: product.name, grams: grams, kcalPer100: product.kcalPer100,
                  proteinPer100: product.proteinPer100, fatPer100: product.fatPer100,
                  carbsPer100: product.carbsPer100)
    }

    var kcal: Double { kcalPer100 * grams / 100 }
    var protein: Double { proteinPer100 * grams / 100 }
    var fat: Double { fatPer100 * grams / 100 }
    var carbs: Double { carbsPer100 * grams / 100 }
}

/// Блюдо: несколько ингредиентов, вес готового блюда, способ и описание приготовления.
/// Для дневника блюдо представлено связанным продуктом с КБЖУ на 100 г готового блюда —
/// поэтому порцию блюда можно добавлять так же, как любой продукт.
@Model
final class Dish {
    var uid: String = UUID().uuidString
    var name: String = ""
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
    var ingredientsData: Data = Data()
    /// Вес готового блюда, г. 0 — считать суммой ингредиентов.
    var cookedGrams: Double = 0
    /// На сколько порций рассчитано блюдо. 0 — не задано.
    var servings: Double = 0
    /// Способы приготовления через запятую (rawValue).
    var methodsRaw: String = ""
    /// Описание приготовления.
    var recipe: String = ""
    /// Сколько минут заняло приготовление (из режима готовки). 0 — неизвестно.
    var cookMinutes: Double = 0
    var product: Product?

    init(name: String) {
        self.name = name
    }

    var ingredients: [DishIngredient] {
        get { (try? JSONDecoder().decode([DishIngredient].self, from: ingredientsData)) ?? [] }
        set { ingredientsData = (try? JSONEncoder().encode(newValue)) ?? Data() }
    }

    var methods: [CookMethod] {
        get { methodsRaw.split(separator: ",").compactMap { CookMethod(rawValue: String($0)) } }
        set { methodsRaw = newValue.map(\.rawValue).joined(separator: ",") }
    }

    /// Сумма весов ингредиентов.
    var rawGrams: Double {
        var sum = 0.0
        for item in ingredients { sum += item.grams }
        return sum
    }

    /// Вес готового блюда: заданный вручную или сумма ингредиентов.
    var weight: Double { cookedGrams > 0 ? cookedGrams : rawGrams }

    var kcal: Double {
        var sum = 0.0
        for item in ingredients { sum += item.kcal }
        return sum
    }

    var protein: Double {
        var sum = 0.0
        for item in ingredients { sum += item.protein }
        return sum
    }

    var fat: Double {
        var sum = 0.0
        for item in ingredients { sum += item.fat }
        return sum
    }

    var carbs: Double {
        var sum = 0.0
        for item in ingredients { sum += item.carbs }
        return sum
    }
}
