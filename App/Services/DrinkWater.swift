import Foundation
import SwiftData

/// Водный эквивалент напитков: кола, сок, кофе, чай добавляют отдельную запись воды, связанную
/// с записью еды или кофе. Удалили или изменили напиток — связанная вода удаляется вместе с ним.
@MainActor
enum DrinkWater {
    /// Вода для записи еды: объём × водный эквивалент продукта.
    static func record(for entry: FoodEntry, in context: ModelContext) {
        guard let product = entry.product, product.waterPercent > 0 else { return }
        let ml = (entry.grams * product.waterPercent / 100).rounded()
        add(ml: ml, sourceUID: entry.uid, label: product.name, date: entry.date, in: context)
    }

    /// Вода для чашки кофе или чая: объём чашки.
    static func record(for entry: CaffeineEntry, in context: ModelContext) {
        guard let drink = CoffeeDrink(rawValue: entry.drink) else { return }
        add(ml: drink.volumeMl * max(entry.cups, 1), sourceUID: entry.uid, label: drink.rawValue,
            date: entry.date, in: context)
    }

    /// Удаляет воду, посчитанную из записи еды или кофе (и её образцы в «Здоровье»).
    static func remove(sourceUID: String, in context: ModelContext) {
        guard !sourceUID.isEmpty else { return }
        let descriptor = FetchDescriptor<WaterEntry>(predicate: #Predicate { $0.sourceUID == sourceUID })
        for water in (try? context.fetch(descriptor)) ?? [] {
            HealthKitService.shared.delete(uid: water.uid)
            context.delete(water)
        }
    }

    private static func add(ml: Double, sourceUID: String, label: String, date: Date, in context: ModelContext) {
        guard Prefs.countDrinkWater, ml > 0 else { return }
        remove(sourceUID: sourceUID, in: context)
        let water = WaterEntry(milliliters: ml, date: date)
        water.sourceUID = sourceUID
        water.label = label
        context.insert(water)
        HealthKitService.shared.saveWater(uid: water.uid, milliliters: ml, date: date)
    }
}
