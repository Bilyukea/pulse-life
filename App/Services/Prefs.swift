import Foundation

/// Ключи и значения по умолчанию для настроек приложения.
enum Prefs {
    // Профиль
    static let sex = "profile.sex"                 // "male" / "female"
    static let birthYear = "profile.birthYear"
    static let heightCm = "profile.heightCm"
    static let defaultSex = "male"
    static let defaultBirthYear = 1984
    static let defaultHeight = 178.0

    // Вода и кофе
    static let waterButton1 = "water.button1"
    static let waterButton2 = "water.button2"
    static let caffeineLimit = "coffee.limitMg"
    static let coffeeCutoffHour = "coffee.cutoffHour"
    static let defaultWater1 = 250
    static let defaultWater2 = 500
    static let defaultCaffeineLimit = 400
    static let defaultCoffeeCutoff = 15
    /// Искать продукты ещё и в американской базе USDA (по умолчанию выключено).
    static let usdaEnabled = "search.usdaEnabled"
    /// Засчитывать в воду напитки (продукты с водным эквивалентом, кофе и чай).
    static let drinkWater = "water.countDrinks"
    static var countDrinkWater: Bool { UserDefaults.standard.object(forKey: drinkWater) as? Bool ?? true }

    // Сон
    static let sleepTarget = "sleep.targetHours"
    static let bedtimeReminder = "sleep.bedtimeReminder"
    static let bedtimeMinutes = "sleep.bedtimeMinutes"
    static let defaultSleepTarget = 7.5
    static let defaultBedtime = 23 * 60

    // Напоминания
    static let waterReminder = "reminders.water"
    static let waterReminderHours = "reminders.waterHours"
    static let weighReminder = "reminders.weigh"
    static let weighWeekday = "reminders.weighWeekday"   // 1 = воскресенье … 7 = суббота
    static let weighMinutes = "reminders.weighMinutes"
    static let defaultWaterHours = 2
    static let defaultWeighWeekday = 2
    static let defaultWeighMinutes = 8 * 60

    // Пульсовые зоны
    static let z2Low = "hr.z2Low"
    static let z2High = "hr.z2High"
    static let maxHR = "hr.max"
    static let defaultZ2Low = 125
    static let defaultZ2High = 140
    static let defaultMaxHR = 178

    // Покупки
    static let monthlyBudget = "shopping.budget"
    static let stores = "shopping.stores"
    static let defaultBudget = 2000.0
    static let defaultStores = "Biedronka, Lidl, Auchan, Kaufland, Żabka, Рынок"
    /// Переводить количество в строках чеков в базовые единицы (кг, л, шт.).
    static let convertToBase = "shopping.convertToBase"
    /// «Что купить»: категории выпадающим списком (иначе — лентой сверху).
    static let plannerCategoryMenu = "planner.categoryMenu"
    /// «Что купить»: по нажатию на продукт можно взять конкретный товар.
    static let plannerPickVariant = "planner.pickVariant"
    /// «Что купить»: какие сведения показывать в строке позиции.
    static let plannerShowFrequency = "planner.show.frequency"
    static let plannerShowLast = "planner.show.last"
    static let plannerShowStore = "planner.show.store"
    static let plannerShowPrice = "planner.show.price"
    static let plannerShowWeekly = "planner.show.weekly"
    /// По умолчанию включено.
    static var convertsToBase: Bool { UserDefaults.standard.object(forKey: convertToBase) as? Bool ?? true }

    // Машина: журнал поездок
    /// Через сколько минут без оборотов двигателя и без связи поездка считается законченной.
    static let carEndMinutes = "car.endMinutes"
    /// Поездки короче этого расстояния (метры) в журнал не попадают.
    static let carMinDistance = "car.minDistance"
    /// Сколько дней хранить посекундные данные адаптера.
    static let carRawDays = "car.rawDays"
    /// Выключенные параметры OBD2 — коды через запятую («2F,1F»).
    static let carDisabledPids = "car.disabledPids"
    /// Параметры, которые поддерживает машина, — номера через запятую (из ответа на 01 00).
    static let carSupportedPids = "car.supportedPids"
    static let defaultCarEndMinutes = 3
    static let defaultCarMinDistance = 200
    static let defaultCarRawDays = 90

    private static var defaults: UserDefaults { .standard }

    static func int(_ key: String, _ fallback: Int) -> Int {
        defaults.object(forKey: key) == nil ? fallback : defaults.integer(forKey: key)
    }

    static func double(_ key: String, _ fallback: Double) -> Double {
        defaults.object(forKey: key) == nil ? fallback : defaults.double(forKey: key)
    }

    static func bool(_ key: String) -> Bool { defaults.bool(forKey: key) }

    static var storeList: [String] {
        (defaults.string(forKey: stores) ?? defaultStores)
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    static var isMale: Bool { (defaults.string(forKey: sex) ?? defaultSex) == "male" }
}
