import Foundation

/// Перевод русского названия базового продукта в английский запрос для USDA.
/// Словарь из основ слов, чтобы находить разные окончания: «яйцо», «яйца», «яиц».
enum FoodTranslator {
    private static let stems: [(String, String)] = [
        // Фрукты и ягоды
        ("авокад", "avocado"), ("банан", "banana"), ("яблок", "apple"), ("груш", "pear"),
        ("апельсин", "orange"), ("мандарин", "tangerine"), ("лимон", "lemon"),
        ("грейпфрут", "grapefruit"), ("виноград", "grapes"), ("клубник", "strawberries"),
        ("малин", "raspberries"), ("черник", "blueberries"), ("голубик", "blueberries"),
        ("вишн", "cherries sour"), ("черешн", "cherries sweet"), ("персик", "peach"),
        ("абрикос", "apricot"), ("слив", "plum"), ("арбуз", "watermelon"), ("дын", "melon"),
        ("киви", "kiwifruit"), ("ананас", "pineapple"), ("манго", "mango"), ("гранат", "pomegranate"),
        ("финик", "dates"), ("изюм", "raisins"), ("курага", "apricots dried"), ("чернослив", "prunes"),
        ("кокос", "coconut"), ("оливк", "olives"), ("маслин", "olives"),
        // Овощи, бобовые, грибы
        ("огур", "cucumber"), ("помидор", "tomato"), ("томат", "tomato"), ("картоф", "potato"),
        ("картош", "potato"), ("морков", "carrot"), ("цветная капуст", "cauliflower"),
        ("капуст", "cabbage"), ("брокколи", "broccoli"), ("лук", "onion"), ("чеснок", "garlic"),
        ("перец", "peppers sweet"), ("перц", "peppers sweet"), ("кабач", "zucchini"),
        ("цукини", "zucchini"), ("баклажан", "eggplant"), ("тыкв", "pumpkin"), ("свекл", "beets"),
        ("шпинат", "spinach"), ("салат", "lettuce"), ("редис", "radishes"), ("кукуруз", "corn"),
        ("горош", "peas"), ("фасол", "beans"), ("чечевиц", "lentils"), ("нут", "chickpeas"),
        ("гриб", "mushrooms"), ("шампиньон", "mushrooms"), ("сельдере", "celery"),
        // Крупы, хлеб, сладкое
        ("рис", "rice"), ("гречк", "buckwheat"), ("гречн", "buckwheat"), ("овсян", "oats"),
        ("пшен", "millet"), ("булгур", "bulgur"), ("киноа", "quinoa"), ("макарон", "pasta"),
        ("спагетти", "spaghetti"), ("хлеб", "bread"), ("лаваш", "pita"), ("мука", "flour"),
        ("муки", "flour"), ("сахар", "sugar"), ("мед", "honey"), ("шоколад", "chocolate"),
        // Молочное и яйца
        ("яйц", "egg"), ("яиц", "egg"), ("молок", "milk"), ("молоч", "milk"), ("кефир", "kefir"),
        ("йогурт", "yogurt"), ("творог", "cottage cheese"), ("творож", "cottage cheese"),
        ("сметан", "sour cream"), ("сливк", "cream"), ("сливочное масл", "butter"),
        ("оливковое масл", "olive oil"), ("подсолнечное масл", "sunflower oil"), ("масл", "oil"),
        ("сырой", "raw"), ("сырая", "raw"), ("сырое", "raw"), ("сырые", "raw"), ("сыр", "cheese"),
        // Мясо и рыба
        ("курин", "chicken"), ("куриц", "chicken"), ("грудк", "breast"), ("бедр", "thigh"),
        ("индейк", "turkey"), ("говядин", "beef"), ("говяж", "beef"), ("свинин", "pork"),
        ("свин", "pork"), ("баранин", "lamb"), ("фарш", "ground"), ("ветчин", "ham"),
        ("колбас", "sausage"), ("сосиск", "frankfurter"), ("бекон", "bacon"), ("печен", "liver"),
        ("лосос", "salmon"), ("семг", "salmon"), ("тунец", "tuna"), ("тунц", "tuna"),
        ("треск", "cod"), ("скумбри", "mackerel"), ("сельд", "herring"), ("креветк", "shrimp"),
        ("кальмар", "squid"), ("минта", "pollock"), ("форел", "trout"),
        // Орехи и прочее
        ("орех", "nuts"), ("грецк", "walnuts"), ("миндал", "almonds"), ("арахис", "peanuts"),
        ("кешью", "cashew"), ("фундук", "hazelnuts"), ("семечк", "sunflower seeds"),
        ("чиа", "chia seeds"), ("тофу", "tofu"), ("хумус", "hummus"),
        // Способ приготовления
        ("варен", "cooked"), ("отварн", "cooked"), ("жарен", "fried"), ("запечен", "baked"),
    ].sorted { $0.0.count > $1.0.count }

    /// nil — если в запросе нет знакомых слов и он не латиницей.
    static func english(for query: String) -> String? {
        let text = query.lowercased().replacingOccurrences(of: "ё", with: "е")
            .trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        if text.unicodeScalars.allSatisfy({ $0.isASCII }) { return text }

        var found: [(position: Int, word: String, range: Range<String.Index>)] = []
        for (stem, word) in stems {
            var searchFrom = text.startIndex
            while let range = text.range(of: stem, range: searchFrom..<text.endIndex) {
                // Более длинная основа уже заняла это место — короткую пропускаем.
                if !found.contains(where: { $0.range.overlaps(range) }) {
                    found.append((text.distance(from: text.startIndex, to: range.lowerBound), word, range))
                }
                searchFrom = range.upperBound
            }
        }
        guard !found.isEmpty else { return nil }
        var words: [String] = []
        for item in found.sorted(by: { $0.position < $1.position }) where !words.contains(item.word) {
            words.append(item.word)
        }
        return words.joined(separator: " ")
    }
}
