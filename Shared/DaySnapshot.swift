import Foundation

/// Итоги текущего дня для виджетов, часов и Siri. Источник правды — база в приложении,
/// снимок пересчитывается после каждого изменения.
struct DaySnapshot: Codable, Equatable {
    var date = Date()
    var kcal: Double = 0
    var protein: Double = 0
    var fat: Double = 0
    var carbs: Double = 0
    var kcalGoal: Double = 2200
    var proteinGoal: Double = 140
    var fatGoal: Double = 70
    var carbsGoal: Double = 240
    var waterMl: Double = 0
    var waterGoal: Double = 2500
    var cups: Double = 0
    var caffeineMg: Double = 0
    var lastCoffee: Date?

    var kcalLeft: Double { kcalGoal - kcal }

    /// Снимок прошлого дня обнуляется, цели остаются.
    func forToday(_ now: Date = Date()) -> DaySnapshot {
        if Calendar.current.isDate(date, inSameDayAs: now) { return self }
        var fresh = DaySnapshot()
        fresh.date = now
        fresh.kcalGoal = kcalGoal
        fresh.proteinGoal = proteinGoal
        fresh.fatGoal = fatGoal
        fresh.carbsGoal = carbsGoal
        fresh.waterGoal = waterGoal
        return fresh
    }
}

/// Избранный продукт для быстрой записи с часов и через Siri.
struct FavoriteFood: Codable, Hashable, Identifiable {
    /// Закодированный идентификатор продукта в базе iPhone.
    var id: String
    var name: String
    var grams: Double
    var kcal: Double
}

/// Вода, добавленная кнопкой виджета; приложение переносит её в базу при открытии.
struct PendingWater: Codable {
    var uid: String
    var ml: Double
    var date: Date
}

/// Общие настройки приложения, виджетов (и часов — на часах своя группа с тем же именем).
enum GroupStore {
    static var defaults: UserDefaults { UserDefaults(suiteName: AppIDs.group) ?? .standard }

    static func load<T: Decodable>(_ type: T.Type, key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    static func save<T: Encodable>(_ value: T, key: String) {
        if let data = try? JSONEncoder().encode(value) {
            defaults.set(data, forKey: key)
        }
    }

    static var snapshot: DaySnapshot {
        get { (load(DaySnapshot.self, key: "daySnapshot") ?? DaySnapshot()).forToday() }
        set { save(newValue, key: "daySnapshot") }
    }

    static var pendingWater: [PendingWater] {
        get { load([PendingWater].self, key: "pendingWater") ?? [] }
        set { save(newValue, key: "pendingWater") }
    }

    static func addPendingWater(_ ml: Double) {
        var list = pendingWater
        list.append(PendingWater(uid: UUID().uuidString, ml: ml, date: Date()))
        pendingWater = list
        var day = snapshot
        day.waterMl += ml
        snapshot = day
    }
}
