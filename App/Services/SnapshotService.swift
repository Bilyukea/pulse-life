import Foundation
import SwiftData
import WidgetKit

/// Пересчитывает итоги дня и раздаёт их виджетам и часам.
/// Вызывается после любого изменения еды, воды, кофе, целей, избранного и программ.
@MainActor
enum SnapshotService {
    static func refresh() {
        let context = MainStore.shared.container.mainContext
        try? context.save()

        var day = DaySnapshot()
        let from = Day.start(), to = Day.end()

        let food = (try? context.fetch(FetchDescriptor<FoodEntry>(
            predicate: #Predicate { $0.date >= from && $0.date < to }))) ?? []
        day.kcal = food.reduce(0) { $0 + $1.kcal }
        day.protein = food.reduce(0) { $0 + $1.protein }
        day.fat = food.reduce(0) { $0 + $1.fat }
        day.carbs = food.reduce(0) { $0 + $1.carbs }

        let water = (try? context.fetch(FetchDescriptor<WaterEntry>(
            predicate: #Predicate { $0.date >= from && $0.date < to }))) ?? []
        let pending = GroupStore.pendingWater.filter { $0.date >= from && $0.date < to }
        day.waterMl = water.reduce(0) { $0 + $1.milliliters } + pending.reduce(0) { $0 + $1.ml }

        let coffee = (try? context.fetch(FetchDescriptor<CaffeineEntry>(
            predicate: #Predicate { $0.date >= from && $0.date < to },
            sortBy: [SortDescriptor(\.date)]))) ?? []
        day.cups = coffee.reduce(0) { $0 + $1.cups }
        day.caffeineMg = coffee.reduce(0) { $0 + $1.caffeineMg }
        day.lastCoffee = coffee.last?.date

        var goalQuery = FetchDescriptor<DailyGoal>(sortBy: [SortDescriptor(\.updatedAt, order: .reverse)])
        goalQuery.fetchLimit = 1
        if let goal = (try? context.fetch(goalQuery))?.first {
            day.kcalGoal = goal.kcal
            day.proteinGoal = goal.protein
            day.fatGoal = goal.fat
            day.carbsGoal = goal.carbs
            day.waterGoal = goal.waterMl
        }

        GroupStore.snapshot = day
        WidgetCenter.shared.reloadAllTimelines()

        var context2watch: [String: Any] = ["at": Date()]
        let encoder = JSONEncoder()
        if let data = try? encoder.encode(day) { context2watch["snapshot"] = data }
        if let data = try? encoder.encode(programs(in: context)) { context2watch["programs"] = data }
        if let data = try? encoder.encode(favorites(in: context)) { context2watch["favorites"] = data }
        WatchLink.shared.updateContext(context2watch)
        // Siri узнаёт актуальный список избранного для фразы «Запиши … в Pulse Life».
        PulseLifeShortcuts.updateAppShortcutParameters()
    }

    static func programs(in context: ModelContext) -> [TreadmillProgram] {
        let records = (try? context.fetch(FetchDescriptor<ProgramRecord>(
            sortBy: [SortDescriptor(\.sortIndex)]))) ?? []
        let programs = records.compactMap(\.program)
        return programs.isEmpty ? TreadmillProgram.builtIn : programs
    }

    static func favorites(in context: ModelContext) -> [FavoriteFood] {
        let products = (try? context.fetch(FetchDescriptor<Product>(
            predicate: #Predicate { $0.isFavorite == true },
            sortBy: [SortDescriptor(\.name)]))) ?? []
        return products.compactMap { product in
            guard let id = encodeID(product.persistentModelID) else { return nil }
            let grams = product.servingGrams ?? 100
            return FavoriteFood(id: id, name: product.name, grams: grams,
                                kcal: product.kcalPer100 * grams / 100)
        }
    }

    static func encodeID(_ id: PersistentIdentifier) -> String? {
        (try? JSONEncoder().encode(id))?.base64EncodedString()
    }

    static func product(withID encoded: String, in context: ModelContext) -> Product? {
        guard let data = Data(base64Encoded: encoded),
              let id = try? JSONDecoder().decode(PersistentIdentifier.self, from: data) else { return nil }
        var query = FetchDescriptor<Product>(predicate: #Predicate { $0.persistentModelID == id })
        query.fetchLimit = 1
        return (try? context.fetch(query))?.first
    }
}
