import Foundation
import SwiftData

/// Создание и обновление блюд. У каждого блюда есть связанный продукт с КБЖУ на 100 г
/// готового блюда — через него порции блюда попадают в дневник.
@MainActor
enum DishStore {
    @discardableResult
    static func save(existing: Dish?, name: String, ingredients: [DishIngredient], cookedGrams: Double,
                     servings: Double, methods: [CookMethod], recipe: String, cookMinutes: Double,
                     in context: ModelContext) -> Dish {
        let dish: Dish
        if let existing {
            dish = existing
        } else {
            dish = Dish(name: name)
            context.insert(dish)
        }
        dish.name = name
        dish.ingredients = ingredients
        dish.cookedGrams = max(cookedGrams, 0)
        dish.servings = max(servings, 0)
        dish.methods = CookMethod.allCases.filter { methods.contains($0) }
        dish.recipe = recipe.trimmingCharacters(in: .whitespacesAndNewlines)
        dish.cookMinutes = cookMinutes
        dish.updatedAt = Date()
        syncProduct(for: dish, in: context)
        try? context.save()
        return dish
    }

    /// Пересчитывает продукт блюда: КБЖУ на 100 г готового блюда и вес порции.
    static func syncProduct(for dish: Dish, in context: ModelContext) {
        let product: Product
        if let linked = dish.product {
            product = linked
        } else {
            product = Product(name: dish.name, source: .dish)
            context.insert(product)
            dish.product = product
        }
        let weight = dish.weight
        let factor = weight > 0 ? 100 / weight : 0
        product.name = dish.name
        product.sourceRaw = ProductSource.dish.rawValue
        product.kcalPer100 = dish.kcal * factor
        product.proteinPer100 = dish.protein * factor
        product.fatPer100 = dish.fat * factor
        product.carbsPer100 = dish.carbs * factor
        if dish.servings > 0, weight > 0 {
            product.servingGrams = (weight / dish.servings).rounded()
        } else {
            product.servingGrams = nil
        }
    }

    /// Удаляет блюдо из списка. Продукт остаётся, если он уже есть в дневнике, — история не теряется.
    static func delete(_ dish: Dish, in context: ModelContext) {
        if let product = dish.product, (product.entries ?? []).isEmpty {
            context.delete(product)
        }
        dish.product = nil
        context.delete(dish)
        try? context.save()
    }
}

/// Приводит надиктованное описание приготовления в порядок: убирает слова-паразиты,
/// делит на шаги по предложениям и словам «потом», «затем», «после этого», нумерует.
enum RecipeFormatter {
    private static let connectives = [
        "после этого", "после чего", "следующим шагом", "в самом конце", "под конец", "в конце",
        "первым делом", "для начала", "сначала", "вначале", "потом", "затем", "далее",
    ]
    /// Связки, которые в начале шага не нужны: порядок и так задан нумерацией.
    private static let droppedLeads = ["после этого", "после чего", "следующим шагом", "потом", "затем", "далее", "дальше"]
    private static let fillers = [
        "ну вот", "ну", "значит", "короче говоря", "короче", "в общем-то", "в общем", "как бы",
        "это самое", "так сказать", "собственно говоря", "э+м*", "хм+",
    ]

    static func tidy(_ text: String) -> String {
        var work = text.replacingOccurrences(of: "\r", with: "\n")
        // «а потом», «и затем» → «потом», «затем»
        work = replace(work, pattern: "(?i)(?<![\\p{L}])[аи]\\s+(потом|затем|далее|дальше|после этого)(?![\\p{L}])", with: "$1")
        // слова-паразиты
        let fillerPattern = "(?i)(?<![\\p{L}])(?:" + fillers.joined(separator: "|") + ")(?![\\p{L}])\\s*,?\\s*"
        work = replace(work, pattern: fillerPattern, with: " ")
        // перенос строки перед связками
        let connectivePattern = "(?i)[,;:]?\\s+(?=(?:" + connectives.joined(separator: "|") + ")(?![\\p{L}]))"
        work = replace(work, pattern: connectivePattern, with: "\n")
        // перенос строки после конца предложения
        work = replace(work, pattern: "([.!?…])\\s+", with: "$1\n")

        var steps: [String] = []
        for line in work.components(separatedBy: "\n") {
            var step = replace(line, pattern: "^\\s*(?:\\d+[.)]|[-–—•*])\\s*", with: "")
            step = replace(step, pattern: "^\\s*\\[[^\\]]*\\]\\s*", with: "")
            for lead in droppedLeads {
                step = replace(step, pattern: "(?i)^\\s*" + lead + "(?![\\p{L}])\\s*,?\\s*", with: "")
            }
            step = replace(step, pattern: "\\s+", with: " ")
            step = replace(step, pattern: "\\s+([,.!?;:])", with: "$1")
            step = step.trimmingCharacters(in: CharacterSet(charactersIn: " ,;:-–—"))
            guard step.count > 1 else { continue }
            step = step.prefix(1).uppercased() + step.dropFirst()
            if let last = step.last, !".!?…".contains(last) { step += "." }
            steps.append(step)
        }
        guard !steps.isEmpty else { return text.trimmingCharacters(in: .whitespacesAndNewlines) }
        var lines: [String] = []
        for (index, step) in steps.enumerated() {
            lines.append("\(index + 1). \(step)")
        }
        return lines.joined(separator: "\n")
    }

    private static func replace(_ text: String, pattern: String, with template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]) else { return text }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: template)
    }
}
