import Foundation
import SwiftData

/// Принимает записи с часов и из виджета и переносит их в базу iPhone (с записью в «Здоровье»).
@MainActor
enum WatchImporter {
    static func start() {
        WatchLink.shared.onReceive = { payload in
            Task { @MainActor in handle(payload) }
        }
        // Итог тренировки с посекундной записью приходит файлом.
        WatchLink.shared.onFile = { data, metadata in
            let kind = metadata["kind"] as? String ?? "workout"
            Task { @MainActor in handle(["kind": kind, "data": data]) }
        }
        WatchLink.shared.activate()
    }

    static func handle(_ payload: [String: Any]) {
        let context = MainStore.shared.container.mainContext
        let uid = payload["uid"] as? String ?? UUID().uuidString
        let date = payload["date"] as? Date ?? Date()

        switch payload["kind"] as? String {
        case "live":
            LiveWorkoutStore.shared.apply(payload)
            return

        case "water":
            guard let ml = payload["ml"] as? Double, !waterExists(uid, context) else { return }
            let entry = WaterEntry(milliliters: ml, date: date)
            entry.uid = uid
            context.insert(entry)
            HealthKitService.shared.saveWater(uid: uid, milliliters: ml, date: date)

        case "coffee":
            guard let mg = payload["mg"] as? Double, !coffeeExists(uid, context) else { return }
            let entry = CaffeineEntry(drink: payload["drink"] as? String ?? "Кофе", caffeineMg: mg, date: date)
            entry.uid = uid
            context.insert(entry)
            HealthKitService.shared.saveCaffeine(uid: uid, milligrams: mg, date: date)
            DrinkWater.record(for: entry, in: context)

        case "food":
            guard let productID = payload["product"] as? String,
                  let grams = payload["grams"] as? Double,
                  !foodExists(uid, context),
                  let product = SnapshotService.product(withID: productID, in: context) else { return }
            let hasServing = product.servingGrams != nil
            let entry = FoodEntry(product: product,
                                  amount: hasServing ? 1 : grams,
                                  unit: hasServing ? .servings : .grams,
                                  grams: grams, date: date, meal: MealType.suggested(for: date))
            entry.uid = uid
            context.insert(entry)
            HealthKitService.shared.saveFood(entry)
            DrinkWater.record(for: entry, in: context)

        case "workout":
            guard let data = payload["data"] as? Data,
                  let summary = try? JSONDecoder().decode(TreadmillSummary.self, from: data),
                  !workoutExists(summary.uid, context) else { return }
            let log = WorkoutLog(kind: "treadmill", title: summary.title,
                                 start: summary.start, duration: summary.duration)
            log.uid = summary.uid
            log.avgHR = summary.avgHR
            log.maxHR = summary.maxHR
            log.detailData = data
            context.insert(log)

        default:
            return
        }
        SnapshotService.refresh()
    }

    /// Вода из кнопки виджета.
    static func importPendingWater() {
        let pending = GroupStore.pendingWater
        guard !pending.isEmpty else { return }
        let context = MainStore.shared.container.mainContext
        for item in pending where !waterExists(item.uid, context) {
            let entry = WaterEntry(milliliters: item.ml, date: item.date)
            entry.uid = item.uid
            context.insert(entry)
            HealthKitService.shared.saveWater(uid: item.uid, milliliters: item.ml, date: item.date)
        }
        try? context.save()
        GroupStore.pendingWater = []
    }

    private static func waterExists(_ uid: String, _ context: ModelContext) -> Bool {
        let query = FetchDescriptor<WaterEntry>(predicate: #Predicate { $0.uid == uid })
        return ((try? context.fetchCount(query)) ?? 0) > 0
    }

    private static func coffeeExists(_ uid: String, _ context: ModelContext) -> Bool {
        let query = FetchDescriptor<CaffeineEntry>(predicate: #Predicate { $0.uid == uid })
        return ((try? context.fetchCount(query)) ?? 0) > 0
    }

    private static func foodExists(_ uid: String, _ context: ModelContext) -> Bool {
        let query = FetchDescriptor<FoodEntry>(predicate: #Predicate { $0.uid == uid })
        return ((try? context.fetchCount(query)) ?? 0) > 0
    }

    private static func workoutExists(_ uid: String, _ context: ModelContext) -> Bool {
        let query = FetchDescriptor<WorkoutLog>(predicate: #Predicate { $0.uid == uid })
        return ((try? context.fetchCount(query)) ?? 0) > 0
    }
}
