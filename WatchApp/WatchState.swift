import Foundation
import WatchKit
import WidgetKit

/// Данные на часах: итоги дня, программы и избранное с iPhone плюс записи, сделанные на часах.
final class WatchState: ObservableObject {
    static let shared = WatchState()

    @Published var day: DaySnapshot
    @Published var programs: [TreadmillProgram]
    @Published var favorites: [FavoriteFood]

    init() {
        day = GroupStore.snapshot
        programs = GroupStore.load([TreadmillProgram].self, key: "programs") ?? TreadmillProgram.builtIn
        favorites = GroupStore.load([FavoriteFood].self, key: "favorites") ?? []
    }

    /// Пришли данные с iPhone.
    func apply(context: [String: Any]) {
        let decoder = JSONDecoder()
        if let data = context["snapshot"] as? Data, let snapshot = try? decoder.decode(DaySnapshot.self, from: data) {
            day = snapshot.forToday()
            GroupStore.snapshot = day
        }
        if let data = context["programs"] as? Data,
           let list = try? decoder.decode([TreadmillProgram].self, from: data), !list.isEmpty {
            programs = list
            GroupStore.save(list, key: "programs")
        }
        if let data = context["favorites"] as? Data, let list = try? decoder.decode([FavoriteFood].self, from: data) {
            favorites = list
            GroupStore.save(list, key: "favorites")
        }
        WidgetCenter.shared.reloadAllTimelines()
    }

    // MARK: - Быстрая запись

    func logWater(_ ml: Double) {
        update { $0.waterMl += ml }
        WatchLink.shared.send(["kind": "water", "uid": UUID().uuidString, "ml": ml, "date": Date()])
    }

    func logCoffee(_ drink: CoffeeDrink) {
        let now = Date()
        update {
            $0.cups += 1
            $0.caffeineMg += drink.caffeineMg
            $0.waterMl += drink.volumeMl
            $0.lastCoffee = now
        }
        WatchLink.shared.send(["kind": "coffee", "uid": UUID().uuidString, "drink": drink.rawValue,
                               "mg": drink.caffeineMg, "date": now])
    }

    func logFood(_ food: FavoriteFood) {
        update { $0.kcal += food.kcal }
        WatchLink.shared.send(["kind": "food", "uid": UUID().uuidString, "product": food.id,
                               "grams": food.grams, "date": Date()])
    }

    /// Сразу показываем запись на часах; точные итоги придут с iPhone.
    private func update(_ change: (inout DaySnapshot) -> Void) {
        var snapshot = day.forToday()
        snapshot.date = Date()
        change(&snapshot)
        day = snapshot
        GroupStore.snapshot = snapshot
        WidgetCenter.shared.reloadAllTimelines()
        WKInterfaceDevice.current().play(.click)
    }
}
