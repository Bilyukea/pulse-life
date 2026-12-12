import Foundation
import SwiftData

/// Продукт из встроенного справочника КБЖУ (значения на 100 г).
struct ReferenceFood: Decodable, Identifiable {
    let name: String
    let kcal: Double
    let protein: Double
    let fat: Double
    let carbs: Double
    let category: String
    /// Вес одной штуки, г (если указан).
    let pieceGrams: Double?
    let note: String?

    var id: String { name }

    private enum CodingKeys: String, CodingKey {
        case name = "n", kcal = "k", protein = "p", fat = "f", carbs = "c"
        case category = "g", pieceGrams = "w", note = "t"
    }

    /// Подпись под названием: «Овощи · сырой».
    var detail: String {
        if let note, !note.isEmpty { return "\(category) · \(note)" }
        return category
    }

    /// Напиток без алкоголя засчитывается в воду по объёму.
    var waterPercent: Double {
        guard category == "Напитки" else { return 0 }
        let text = ReferenceFoods.normalize(name + " " + (note ?? ""))
        return text.contains("алкогол") ? 0 : 100
    }
}

/// Встроенный справочник КБЖУ — основная база для поиска продуктов. Работает без интернета.
enum ReferenceFoods {
    static let all: [ReferenceFood] = load()

    private static func load() -> [ReferenceFood] {
        guard let url = Bundle.main.url(forResource: "ReferenceFoods", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let foods = try? JSONDecoder().decode([ReferenceFood].self, from: data) else { return [] }
        return foods
    }

    static func normalize(_ text: String) -> String {
        text.lowercased().replacingOccurrences(of: "ё", with: "е")
    }

    private static func words(_ text: String) -> [String] {
        normalize(text).split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    /// Основа слова для сравнения разных форм: «помидоры» и «помидор», «яйца» и «яйцо».
    private static func stem(_ word: String) -> String {
        if word.count >= 7 { return String(word.dropLast(2)) }
        if word.count >= 4 { return String(word.dropLast(1)) }
        return word
    }

    /// Поиск по названию, примечанию и категории. Все слова запроса должны найтись.
    static func search(_ query: String, limit: Int = 15) -> [ReferenceFood] {
        let queryText = normalize(query.trimmingCharacters(in: .whitespaces))
        let tokens = words(queryText)
        guard queryText.count >= 2, !tokens.isEmpty else { return [] }

        var scored: [(food: ReferenceFood, score: Int)] = []
        for food in all {
            let nameText = normalize(food.name)
            let nameWords = words(food.name)
            let extraWords = words(food.category + " " + (food.note ?? ""))
            var score = 0
            var matchedAll = true
            for token in tokens {
                let base = stem(token)
                if nameWords.contains(token) {
                    score += 30
                } else if nameWords.contains(where: { $0.hasPrefix(token) }) {
                    score += 24
                } else if nameWords.contains(where: { $0.hasPrefix(base) || stem($0) == base }) {
                    score += 18
                } else if token.count >= 3, nameText.contains(token) {
                    score += 10
                } else if token.count >= 5, nameWords.contains(where: { $0.hasPrefix(String(token.prefix(4))) }) {
                    score += 8                    // «курица» → «куриное филе»
                } else if extraWords.contains(where: { $0.hasPrefix(base) }) {
                    score += 4
                } else if token.allSatisfy(\.isNumber) {
                    continue                      // цифра не нашлась («творог 5») — не мешает
                } else {
                    matchedAll = false
                    break
                }
            }
            guard matchedAll else { continue }
            if nameText == queryText { score += 40 }
            if nameText.hasPrefix(queryText) { score += 20 }
            if let first = nameWords.first, first.hasPrefix(stem(tokens[0])) { score += 10 }
            score -= min(nameWords.count, 6)      // короткие названия выше: «Лук репчатый» раньше «Суп луковый»
            scored.append((food, score))
        }
        scored.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.food.name < rhs.food.name
        }
        return scored.prefix(limit).map { $0.food }
    }

    /// Продукт своей базы для записи из справочника: существующий с тем же названием или новый.
    @MainActor
    static func product(for food: ReferenceFood, in context: ModelContext) -> Product {
        let name = food.name
        let descriptor = FetchDescriptor<Product>(predicate: #Predicate { $0.name == name })
        if let existing = (try? context.fetch(descriptor))?.first(where: { $0.brand.isEmpty }) {
            return existing
        }
        let product = Product(name: food.name, kcal: food.kcal, protein: food.protein, fat: food.fat,
                              carbs: food.carbs, servingGrams: food.pieceGrams, source: .reference)
        product.waterPercent = food.waterPercent
        context.insert(product)
        try? context.save()
        return product
    }
}
