import Foundation
import HealthKit

struct WeightPoint: Identifiable {
    let date: Date
    let kg: Double
    var id: Date { date }
}

/// Обмен с «Здоровьем»: пишем еду, воду и кофеин, читаем вес.
/// Ошибки записи не мешают учёту: своя база — основная, «Здоровье» — копия.
final class HealthKitService: ObservableObject {
    static let shared = HealthKitService()

    /// Вес за последние 30 дней, от старых к новым.
    @Published private(set) var weights: [WeightPoint] = []

    private let store = HKHealthStore()
    private static let idKey = "PulseLifeEntryID"

    private let energy = HKQuantityType(.dietaryEnergyConsumed)
    private let protein = HKQuantityType(.dietaryProtein)
    private let fat = HKQuantityType(.dietaryFatTotal)
    private let carbs = HKQuantityType(.dietaryCarbohydrates)
    private let water = HKQuantityType(.dietaryWater)
    private let caffeine = HKQuantityType(.dietaryCaffeine)
    private let bodyMass = HKQuantityType(.bodyMass)

    private var writeTypes: [HKQuantityType] { [energy, protein, fat, carbs, water, caffeine] }

    var isAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    func requestAuthorization() async {
        guard isAvailable else { return }
        let share: Set<HKSampleType> = [energy, protein, fat, carbs, water, caffeine]
        let read: Set<HKObjectType> = [bodyMass]
        try? await store.requestAuthorization(toShare: share, read: read)
    }

    // MARK: Запись

    func saveFood(_ entry: FoodEntry) {
        let uid = entry.uid
        let date = entry.date
        let name = entry.product?.name ?? ""
        let values: [(HKQuantityType, HKUnit, Double)] = [
            (energy, .kilocalorie(), entry.kcal),
            (protein, .gram(), entry.protein),
            (fat, .gram(), entry.fat),
            (carbs, .gram(), entry.carbs),
        ]
        var samples: [HKObject] = []
        for (type, unit, value) in values where value > 0 {
            samples.append(HKQuantitySample(
                type: type,
                quantity: HKQuantity(unit: unit, doubleValue: value),
                start: date, end: date,
                metadata: [Self.idKey: uid, HKMetadataKeyFoodType: name]))
        }
        save(samples)
    }

    func saveWater(uid: String, milliliters: Double, date: Date) {
        guard milliliters > 0 else { return }
        save([HKQuantitySample(
            type: water,
            quantity: HKQuantity(unit: .literUnit(with: .milli), doubleValue: milliliters),
            start: date, end: date, metadata: [Self.idKey: uid])])
    }

    func saveCaffeine(uid: String, milligrams: Double, date: Date) {
        guard milligrams > 0 else { return }
        save([HKQuantitySample(
            type: caffeine,
            quantity: HKQuantity(unit: .gramUnit(with: .milli), doubleValue: milligrams),
            start: date, end: date, metadata: [Self.idKey: uid])])
    }

    /// Удаляет из «Здоровья» всё, что было записано для этой записи приложения.
    func delete(uid: String) {
        guard isAvailable else { return }
        let predicate = HKQuery.predicateForObjects(withMetadataKey: Self.idKey, allowedValues: [uid])
        let types = writeTypes
        let store = self.store
        Task {
            for type in types {
                _ = try? await store.deleteObjects(of: type, predicate: predicate)
            }
        }
    }

    private func save(_ samples: [HKObject]) {
        guard isAvailable, !samples.isEmpty else { return }
        let store = self.store
        Task { try? await store.save(samples) }
    }

    // MARK: Вес

    func loadWeights() async {
        guard isAvailable else { return }
        let from = Calendar.current.date(byAdding: .day, value: -30, to: Date()) ?? Date()
        let predicate = HKQuery.predicateForSamples(withStart: from, end: nil)
        let type = bodyMass
        let store = self.store
        let samples: [HKQuantitySample] = await withCheckedContinuation { continuation in
            let sort = NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)
            let query = HKSampleQuery(sampleType: type, predicate: predicate,
                                      limit: HKObjectQueryNoLimit, sortDescriptors: [sort]) { _, result, _ in
                continuation.resume(returning: (result as? [HKQuantitySample]) ?? [])
            }
            store.execute(query)
        }
        let points = samples.map {
            WeightPoint(date: $0.startDate, kg: $0.quantity.doubleValue(for: .gramUnit(with: .kilo)))
        }
        await MainActor.run { self.weights = points }
    }

    /// Изменение за неделю: среднее за последние 7 дней минус среднее за предыдущие 7.
    var weeklyTrend: Double? {
        let now = Date()
        guard let weekAgo = Calendar.current.date(byAdding: .day, value: -7, to: now),
              let twoWeeksAgo = Calendar.current.date(byAdding: .day, value: -14, to: now) else { return nil }
        let recent = weights.filter { $0.date >= weekAgo }.map(\.kg)
        let before = weights.filter { $0.date >= twoWeeksAgo && $0.date < weekAgo }.map(\.kg)
        guard !recent.isEmpty, !before.isEmpty else { return nil }
        return recent.reduce(0, +) / Double(recent.count) - before.reduce(0, +) / Double(before.count)
    }
}
