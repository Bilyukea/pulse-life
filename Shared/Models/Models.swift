import Foundation
import SwiftData

// Правила CloudKit: у каждого свойства значение по умолчанию или опционал,
// без @Attribute(.unique), связи опциональные и с обратной стороной.

enum ProductSource: String, CaseIterable {
    case openFoodFacts, usda, label, manual
    /// Продукт, представляющий блюдо (КБЖУ на 100 г готового блюда).
    case dish
    /// Встроенный справочник КБЖУ.
    case reference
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
    /// Водный эквивалент: сколько процентов объёма засчитывается как выпитая вода
    /// (кола, сок, чай — 100 %; 0 — не считать).
    var waterPercent: Double = 0
    var isFavorite: Bool = false
    var createdAt: Date = Date()
    @Relationship(deleteRule: .nullify, inverse: \FoodEntry.product)
    var entries: [FoodEntry]? = []
    /// Блюдо, для которого создан этот продукт (если продукт — блюдо).
    @Relationship(deleteRule: .nullify, inverse: \Dish.product)
    var dishes: [Dish]? = []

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
    /// uid записи еды или кофе, из которой посчитана эта вода; пусто — вода, добавленная вручную.
    var sourceUID: String = ""
    /// Что выпито: «Coca-Cola», «Чай чёрный»; пусто для обычной воды.
    var label: String = ""

    var isFromDrink: Bool { !sourceUID.isEmpty }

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
    var kcal: Double = 2150   // = 140·4 + 70·9 + 240·4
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

/// Измерение давления: одиночный замер или среднее по серии (обычно три замера подряд).
@Model
final class PressureReading {
    /// Идентификатор записи — по нему находятся образцы в «Здоровье».
    var uid: String = UUID().uuidString
    var date: Date = Date()
    /// Верхнее и нижнее давление, мм рт. ст.
    var systolic: Double = 0
    var diastolic: Double = 0
    /// Пульс, уд/мин.
    var pulse: Double?
    /// Сколько замеров усреднено; 1 — одиночный замер.
    var samples: Int = 1
    /// Исходные замеры серии: «128/82/64;126/80/63» (пульс может отсутствовать).
    var details: String = ""
    /// Откуда запись: "health" — из «Здоровья» (OMRON connect), "omron" — тонометр по Bluetooth,
    /// "manual" — введена вручную.
    var sourceRaw: String = "omron"
    /// Тонометр отметил нерегулярный пульс хотя бы в одном замере.
    var irregularPulse: Bool = false

    init(date: Date = Date(), systolic: Double, diastolic: Double, pulse: Double? = nil) {
        self.date = date
        self.systolic = systolic
        self.diastolic = diastolic
        self.pulse = pulse
    }

    /// «127/81»
    var pressureText: String { "\(Int(systolic.rounded()))/\(Int(diastolic.rounded()))" }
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

    /// Угадывает категорию по названию: сначала то, что пользователь уже исправлял,
    /// затем словарь русских и польских слов (в том числе кассовые сокращения Biedronka и Lidl).
    static func guess(_ name: String) -> FoodCategory {
        if let remembered = CategoryMemory.category(for: name) { return remembered }
        let text = String(name.lowercased().map { polishFold[$0] ?? $0 })
        // Кассовые названия часто без пробелов («SerRicottGalb»), поэтому для коротких корней — начало строки.
        let prefixRules: [(FoodCategory, [String])] = [
            (.dairy, ["ser", "jaj", "jog", "mlek", "masl"]),
            (.bakery, ["chleb", "bulk", "bagiet"]),
        ]
        let rules: [(FoodCategory, [String])] = [
            (.coffee, ["кофе", "чай", "kawa", "herbat", "cappucc", "espresso", "nescaf"]),
            (.fish, ["рыб", "лосос", "тунец", "треск", "сельд", "кревет", "ryba", "rybn", "losos", "tunczyk", "dorsz",
                     "sledz", "makrel", "krewet", "pstrag", "mintaj", "surimi"]),
            (.meat, ["мясо", "кури", "говя", "свин", "фарш", "колбас", "сосис", "ветчин", "бекон",
                     "mies", "kurcz", "wolow", "wieprz", "kielbas", "szynk", "parow", "boczek", "golonk", "schab",
                     "filet", "piers", "udk", "skrzyd", "mielon", "kabanos", "salami", "pasztet", "indyk", "karkow",
                     "poledwic", "parowk", "frankfurt"]),
            (.dairy, ["молок", "кефир", "йогурт", "творог", "сыр", "сметан", "сливк", "масло слив", "яйц",
                      "mleko", "kefir", "jogurt", "twarog", "smietan", "maslo", "jaja", "jajka", "mozzarel", "ricott",
                      "burrat", "gouda", "feta", "skyr", "maslank", "serek", "edam", "parmez", "camembert", "mascarpone",
                      "danone", "actimel", "zsiadle"]),
            (.produce, ["овощ", "фрукт", "яблок", "банан", "помидор", "огур", "картоф", "морков", "лук", "капуст",
                        "авокад", "ягод", "орех", "jabl", "banan", "pomidor", "ogor", "ziemniak", "marchew", "cebul",
                        "kapust", "awokado", "owoc", "warzyw", "papryk", "salat", "czosnek", "cytryn", "pomarancz",
                        "mandaryn", "kiwi", "winogr", "borowk", "malin", "truskaw", "brokul", "cukini", "pieczark",
                        "kalafior", "szpinak", "rzodkiew", "seler", "burak", "gruszk", "sliwk", "orzech", "migdal",
                        "pestki", "rukol", "koperek", "pietruszk", "limonk", "ananas", "mango", "arbuz", "granat"]),
            (.bakery, ["хлеб", "батон", "булк", "рис", "греч", "овся", "макарон", "мука", "pieczyw", "kajzer",
                       "ryz", "kasza", "platki", "makaron", "maka", "tortill", "musli", "owsian", "grahamk", "croissant",
                       "rogal", "kuskus", "bulgur", "spaghet", "penne"]),
            (.sweets, ["шоколад", "конфет", "печень", "торт", "мороже", "czekolad", "cukierk", "ciast", "lody",
                       "wafel", "wafl", "baton", "zelk", "chips", "paluszk", "draze", "pralin", "drozdzowk", "paczek",
                       "dzem", "miod", "nutella", "krem czek", "biszkopt", "herbatnik"]),
            (.drinks, ["вода", "сок", "пиво", "вино", "напит", "woda", "sok ", "soki", "piwo", "wino", "napoj",
                       "cola", "pepsi", "lemoniad", "nektar", "oranzad", "izoton", "energet", "tonic", "kombucha"]),
            (.ready, ["pizza", "pierog", "salatk", "kanapk", "zupa", "gotow", "hummus", "sushi", "kebab", "nalesnik",
                      "lazania", "lasagne", "frytk", "burger", "zapiekank", "готов", "пицц"]),
            (.household, ["бумаг", "мыло", "шампун", "порош", "губк", "papier", "mydlo", "szampon", "proszek",
                          "recznik", "worki", "plyn", "kapsulk", "chusteczk", "folia", "gabk", "tabletki", "pasta do",
                          "dezodor", "zel pod", "odswiez", "zmywak", "sciere", "baterie", "zarowk"]),
        ]
        for (category, words) in rules where words.contains(where: { text.contains($0) }) {
            return category
        }
        for (category, prefixes) in prefixRules where prefixes.contains(where: { text.hasPrefix($0) }) {
            return category
        }
        return .other
    }
}

private let polishFold: [Character: Character] = [
    "ą": "a", "ć": "c", "ę": "e", "ł": "l", "ń": "n", "ó": "o", "ś": "s", "ź": "z", "ż": "z",
]

/// Запоминает категории, которые пользователь исправил вручную, — чтобы следующий чек с тем же товаром
/// разложился правильно.
extension FoodCategory {
    /// Название категории для экрана: своё, если категорию переименовали, иначе встроенное.
    var title: String { CategoryNames.title(for: self) }
}

/// Свои названия категорий. Состав категорий фиксированный, меняются только названия.
enum CategoryNames {
    private static let key = "shopping.categoryNames"

    static func title(for category: FoodCategory) -> String {
        let map = UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
        return map[category.rawValue] ?? category.rawValue
    }

    /// Пустое название возвращает встроенное.
    static func rename(_ category: FoodCategory, to title: String) {
        var map = UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
        let cleaned = title.trimmingCharacters(in: .whitespacesAndNewlines)
        map[category.rawValue] = cleaned.isEmpty || cleaned == category.rawValue ? nil : cleaned
        UserDefaults.standard.set(map, forKey: key)
    }
}

enum CategoryMemory {
    private static let key = "shopping.categoryMemory"

    static func normalized(_ name: String) -> String {
        name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func category(for name: String) -> FoodCategory? {
        let map = UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
        return map[normalized(name)].flatMap(FoodCategory.init(rawValue:))
    }

    static func remember(_ category: FoodCategory, for name: String) {
        var map = UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
        map[normalized(name)] = category.rawValue
        UserDefaults.standard.set(map, forKey: key)
    }
}

struct PurchaseLine: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var quantity: Double = 1
    /// Цена за единицу (до скидки).
    var price: Double
    var category: FoodCategory = .other
    /// Скидка по строке, zł (из чеков магазинов).
    var discount: Double?
    /// Сколько реально заплачено за строку (после скидки), если известно.
    var paid: Double?
    var ean: String?
    var isWeight: Bool?
    /// Базовая единица количества (кг, л, шт.); nil — строка в базовую единицу не переведена.
    var baseUnit: BaseUnit?
    /// Сколько базовых единиц в одной единице строки: 0,25 для пачки 250 г, 1 для весового товара.
    var basePerItem: Double?

    var total: Double { paid ?? quantity * price }

    /// Количество в базовой единице, сохранённое в строке.
    var baseQuantity: Double? {
        guard baseUnit != nil, let basePerItem else { return nil }
        return quantity * basePerItem
    }

    /// Количество в базовой единице для анализа: сначала запомненное для товара (оно действует на все чеки),
    /// затем сохранённое в строке, а если нет ни того ни другого — рассчитанное по названию.
    func resolvedBase(memory: [String: String] = BaseUnitMemory.all()) -> (unit: BaseUnit, amount: Double) {
        if let remembered = BaseUnitMemory.amount(for: name, in: memory) {
            return (remembered.unit, quantity * remembered.perItem)
        }
        if let baseUnit, let basePerItem { return (baseUnit, quantity * basePerItem) }
        let auto = BaseUnitResolver.resolve(name: name, isWeight: isWeight, memory: memory)
        return (auto.unit, quantity * auto.perItem)
    }
}

// MARK: - Базовые единицы

/// Базовая единица, в которой считается количество купленного товара.
enum BaseUnit: String, Codable, CaseIterable, Identifiable {
    case kg, l, pcs

    var id: String { rawValue }
    var title: String {
        switch self {
        case .kg: return "кг"
        case .l: return "л"
        case .pcs: return "шт."
        }
    }
}

/// Перевод одной единицы строки чека в базовую единицу.
struct BaseAmount: Equatable {
    var unit: BaseUnit
    /// Сколько базовых единиц в одной единице строки.
    var perItem: Double
}

/// Запоминает перевод в базовую единицу, который пользователь исправил вручную, —
/// следующие чеки с этим товаром пересчитываются так же.
enum BaseUnitMemory {
    private static let key = "shopping.baseUnitMemory"

    static func all() -> [String: String] {
        UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
    }

    static func amount(for name: String, in memory: [String: String]) -> BaseAmount? {
        guard let parts = memory[CategoryMemory.normalized(name)]?.split(separator: "|"), parts.count == 2,
              let unit = BaseUnit(rawValue: String(parts[0])),
              let perItem = Double(String(parts[1])), perItem > 0 else { return nil }
        return BaseAmount(unit: unit, perItem: perItem)
    }

    static func remember(_ amount: BaseAmount, for name: String) {
        var map = all()
        map[CategoryMemory.normalized(name)] = "\(amount.unit.rawValue)|\(amount.perItem)"
        UserDefaults.standard.set(map, forKey: key)
    }

    /// Убирает запомненный перевод — товар снова пересчитывается автоматически.
    static func forget(_ name: String) {
        var map = all()
        guard map.removeValue(forKey: CategoryMemory.normalized(name)) != nil else { return }
        UserDefaults.standard.set(map, forKey: key)
    }
}

/// Привязка товаров с чеков к базовому продукту: разные яблоки → «Яблоки».
/// Ключ — название товара с чека, значение — название базового продукта.
enum BaseProductMemory {
    private static let key = "shopping.baseProductMemory"

    static func all() -> [String: String] {
        UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
    }

    static func save(_ map: [String: String]) {
        UserDefaults.standard.set(map, forKey: key)
    }

    /// Названия всех базовых продуктов по алфавиту.
    static func titles(in map: [String: String]) -> [String] {
        Set(map.values).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    static func title(for name: String, in map: [String: String]) -> String? {
        map[CategoryMemory.normalized(name)]
    }

    /// Привязывает товар к базовому продукту (nil или пустая строка — убрать привязку) и сразу сохраняет.
    /// Привязка идёт по названию, поэтому действует на все чеки с этим товаром. Возвращает обновлённую карту.
    @discardableResult
    static func setLink(_ title: String?, for name: String) -> [String: String] {
        var map = all()
        let key = CategoryMemory.normalized(name.trimmingCharacters(in: .whitespaces))
        guard !key.isEmpty else { return map }
        let cleaned = (title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        map[key] = cleaned.isEmpty ? nil : cleaned
        save(map)
        // Товар перенимает категорию продукта, если она задана в справочнике.
        if !cleaned.isEmpty, let category = BaseProductCategories.explicit(for: cleaned) {
            CategoryMemory.remember(category, for: key)
        }
        return map
    }

    /// Товары (нормализованные названия с чеков), привязанные к продукту.
    static func items(of title: String, in map: [String: String]) -> [String] {
        let wanted = title.lowercased()
        return map.filter { $0.value.lowercased() == wanted }.keys.sorted()
    }

    /// Переименовывает продукт во всех привязках. Возвращает обновлённую карту.
    @discardableResult
    static func rename(_ old: String, to new: String) -> [String: String] {
        var map = all()
        let cleaned = new.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return map }
        for key in items(of: old, in: map) { map[key] = cleaned }
        save(map)
        return map
    }

    /// Удаляет продукт: все его товары становятся непривязанными. Возвращает обновлённую карту.
    @discardableResult
    static func removeProduct(_ title: String) -> [String: String] {
        var map = all()
        for key in items(of: title, in: map) { map[key] = nil }
        save(map)
        return map
    }
}

/// Категории базовых продуктов, заданные в справочнике продуктов.
enum BaseProductCategories {
    private static let key = "shopping.baseProductCategories"

    private static func all() -> [String: String] {
        UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
    }

    /// Категория, явно заданная для продукта.
    static func explicit(for title: String) -> FoodCategory? {
        all()[title.lowercased()].flatMap(FoodCategory.init(rawValue:))
    }

    /// Категория продукта: заданная в справочнике, иначе самая частая среди его товаров, иначе по названию.
    static func category(for title: String, links: [String: String]) -> FoodCategory {
        if let explicit = explicit(for: title) { return explicit }
        var counts: [FoodCategory: Int] = [:]
        for item in BaseProductMemory.items(of: title, in: links) {
            let category = FoodCategory.guess(item)
            if category != .other { counts[category, default: 0] += 1 }
        }
        var best: FoodCategory?
        var bestCount = 0
        for category in FoodCategory.allCases where (counts[category] ?? 0) > bestCount {
            best = category
            bestCount = counts[category] ?? 0
        }
        return best ?? FoodCategory.guess(title)
    }

    static func set(_ category: FoodCategory?, for title: String) {
        var map = all()
        map[title.lowercased()] = category?.rawValue
        UserDefaults.standard.set(map, forKey: key)
    }

    static func rename(_ old: String, to new: String) {
        guard let category = explicit(for: old) else { return }
        set(nil, for: old)
        set(category, for: new)
    }
}

/// Определяет базовую единицу и количество в ней для строки чека.
enum BaseUnitResolver {
    /// «250g», «1,5 l», «4x100g», «10szt» — размер упаковки в названии товара.
    private static let sizePattern = try? NSRegularExpression(
        pattern: #"(?<![\d.,])(?:(\d{1,3})\s*[x×*]\s*)?(\d+(?:[.,]\d+)?)\s*(kg|dag|gr|g|ml|cl|l|szt|кг|мл|гр|г|л|шт)(?!\p{L})"#)

    /// Порядок: исправленное вручную → весовой товар (количество уже в кг) → размер упаковки из названия → штуки.
    static func resolve(name: String, isWeight: Bool?, memory: [String: String] = BaseUnitMemory.all()) -> BaseAmount {
        detect(name: name, isWeight: isWeight, memory: memory) ?? BaseAmount(unit: .pcs, perItem: 1)
    }

    /// То же, но nil, если о товаре ничего не известно (штуки по умолчанию не подставляются).
    static func detect(name: String, isWeight: Bool?, memory: [String: String] = BaseUnitMemory.all()) -> BaseAmount? {
        if let remembered = BaseUnitMemory.amount(for: name, in: memory) { return remembered }
        if isWeight == true { return BaseAmount(unit: .kg, perItem: 1) }
        return parse(name)
    }

    /// Размер упаковки из названия; если их несколько — берётся последний.
    static func parse(_ name: String) -> BaseAmount? {
        guard let sizePattern else { return nil }
        let text = name.lowercased() as NSString
        let range = NSRange(location: 0, length: text.length)
        guard let match = sizePattern.matches(in: text as String, range: range).last else { return nil }
        func group(_ index: Int) -> String? {
            let found = match.range(at: index)
            return found.location == NSNotFound ? nil : text.substring(with: found)
        }
        guard let numberText = group(2), let unitText = group(3),
              let number = Double(numberText.replacingOccurrences(of: ",", with: ".")), number > 0
        else { return nil }
        let count = max(group(1).flatMap { Double($0) } ?? 1, 1)
        let size = number * count
        switch unitText {
        case "kg", "кг": return BaseAmount(unit: .kg, perItem: size)
        case "dag": return BaseAmount(unit: .kg, perItem: size / 100)
        case "g", "gr", "г", "гр": return BaseAmount(unit: .kg, perItem: size / 1000)
        case "l", "л": return BaseAmount(unit: .l, perItem: size)
        case "cl": return BaseAmount(unit: .l, perItem: size / 100)
        case "ml", "мл": return BaseAmount(unit: .l, perItem: size / 1000)
        default: return BaseAmount(unit: .pcs, perItem: size)
        }
    }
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
    /// Идентификатор чека на сервере сбора («lidl:…», «biedronka:…»); пусто для введённых вручную.
    var externalId: String = ""
    /// Сеть: "biedronka" / "lidl" / "".
    var chain: String = ""
    /// Адрес или номер магазина сети.
    var branch: String = ""
    /// Общая скидка по чеку, zł.
    var discount: Double = 0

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

    var isImported: Bool { !externalId.isEmpty }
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
    /// Сколько штук купить.
    var count: Int = 1
    /// Категория (rawValue FoodCategory); пусто — угадывается по названию.
    var categoryRaw: String = ""
    /// Ориентировочная цена за единицу по последнему чеку, zł. 0 — неизвестна.
    var priceHint: Double = 0

    init(name: String, quantity: String = "", store: String = "") {
        self.name = name
        self.quantity = quantity
        self.store = store
        self.createdAt = Date()
    }

    var category: FoodCategory {
        FoodCategory(rawValue: categoryRaw) ?? FoodCategory.guess(name)
    }
}
