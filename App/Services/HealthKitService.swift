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
    /// Активность за сегодня.
    @Published private(set) var activeKcal: Double = 0
    @Published private(set) var basalKcal: Double = 0
    @Published private(set) var steps: Double = 0

    private let store = HKHealthStore()
    private static let idKey = "PulseLifeEntryID"

    private let energy = HKQuantityType(.dietaryEnergyConsumed)
    private let protein = HKQuantityType(.dietaryProtein)
    private let fat = HKQuantityType(.dietaryFatTotal)
    private let carbs = HKQuantityType(.dietaryCarbohydrates)
    private let water = HKQuantityType(.dietaryWater)
    private let caffeine = HKQuantityType(.dietaryCaffeine)
    private let bodyMass = HKQuantityType(.bodyMass)
    private let activeEnergy = HKQuantityType(.activeEnergyBurned)
    private let basalEnergy = HKQuantityType(.basalEnergyBurned)
    private let stepCount = HKQuantityType(.stepCount)
    private let bodyFat = HKQuantityType(.bodyFatPercentage)
    private let leanMass = HKQuantityType(.leanBodyMass)
    private let sleep = HKCategoryType(.sleepAnalysis)
    private let restingHR = HKQuantityType(.restingHeartRate)

    private var writeTypes: [HKQuantityType] { [energy, protein, fat, carbs, water, caffeine] }

    var isAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    func requestAuthorization() async {
        guard isAvailable else { return }
        let share: Set<HKSampleType> = [energy, protein, fat, carbs, water, caffeine, HKObjectType.workoutType(),
                                        bodyMass, bodyFat, leanMass]
        let read: Set<HKObjectType> = [bodyMass, activeEnergy, basalEnergy, stepCount, HKObjectType.workoutType(),
                                       bodyFat, leanMass, sleep, restingHR]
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

    // MARK: Активность

    func loadActivity() async {
        guard isAvailable else { return }
        async let active = todaySum(activeEnergy, unit: .kilocalorie())
        async let basal = todaySum(basalEnergy, unit: .kilocalorie())
        async let walked = todaySum(stepCount, unit: .count())
        let (a, b, s) = await (active, basal, walked)
        await MainActor.run {
            self.activeKcal = a
            self.basalKcal = b
            self.steps = s
        }
    }

    private func todaySum(_ type: HKQuantityType, unit: HKUnit) async -> Double {
        let predicate = HKQuery.predicateForSamples(withStart: Day.start(), end: Date())
        let store = self.store
        return await withCheckedContinuation { continuation in
            let query = HKStatisticsQuery(quantityType: type, quantitySamplePredicate: predicate,
                                          options: .cumulativeSum) { _, statistics, _ in
                continuation.resume(returning: statistics?.sumQuantity()?.doubleValue(for: unit) ?? 0)
            }
            store.execute(query)
        }
    }

    // MARK: Силовая тренировка

    func saveStrengthWorkout(start: Date, end: Date) async {
        guard isAvailable else { return }
        let configuration = HKWorkoutConfiguration()
        configuration.activityType = .traditionalStrengthTraining
        configuration.locationType = .indoor
        let builder = HKWorkoutBuilder(healthStore: store, configuration: configuration, device: .local())
        do {
            try await builder.beginCollection(at: start)
            try await builder.endCollection(at: end)
            _ = try await builder.finishWorkout()
        } catch {
            // «Здоровье» — копия; журнал в приложении уже сохранён.
        }
    }

    // MARK: Состав тела

    /// Значения за `days` дней: вес в кг или процент жира (0–100).
    func series(_ kind: BodySeries, days: Int) async -> [WeightPoint] {
        guard isAvailable else { return [] }
        let type = kind == .weight ? bodyMass : bodyFat
        let unit: HKUnit = kind == .weight ? .gramUnit(with: .kilo) : .percent()
        let factor = kind == .weight ? 1.0 : 100.0
        let from = Calendar.current.date(byAdding: .day, value: -days, to: Date()) ?? Date()
        let predicate = HKQuery.predicateForSamples(withStart: from, end: nil)
        let store = self.store
        let samples: [HKQuantitySample] = await withCheckedContinuation { continuation in
            let sort = NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)
            let query = HKSampleQuery(sampleType: type, predicate: predicate,
                                      limit: HKObjectQueryNoLimit, sortDescriptors: [sort]) { _, result, _ in
                continuation.resume(returning: (result as? [HKQuantitySample]) ?? [])
            }
            store.execute(query)
        }
        return samples.map { WeightPoint(date: $0.startDate, kg: $0.quantity.doubleValue(for: unit) * factor) }
    }

    enum BodySeries { case weight, fatPercent }

    /// Взвешивание с весов: вес, процент жира и сухая масса.
    /// Удаляет из «Здоровья» вес, % жира и сухую массу, которые Pulse Life записал для этого взвешивания.
    func deleteScaleReading(date: Date) {
        guard isAvailable else { return }
        let predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            HKQuery.predicateForSamples(withStart: date.addingTimeInterval(-1), end: date.addingTimeInterval(1), options: []),
            HKQuery.predicateForObjects(from: HKSource.default()),
        ])
        for type in [bodyMass, bodyFat, leanMass] {
            store.deleteObjects(of: type, predicate: predicate) { _, _, _ in }
        }
    }

    func saveScaleReading(date: Date, weight: Double, fatPercent: Double?, leanKg: Double?, includeWeight: Bool = true) {
        var samples: [HKObject] = []
        if includeWeight {
            samples.append(HKQuantitySample(type: bodyMass,
                                            quantity: HKQuantity(unit: .gramUnit(with: .kilo), doubleValue: weight),
                                            start: date, end: date))
        }
        if let fatPercent {
            samples.append(HKQuantitySample(type: bodyFat,
                                            quantity: HKQuantity(unit: .percent(), doubleValue: fatPercent / 100),
                                            start: date, end: date))
        }
        if let leanKg {
            samples.append(HKQuantitySample(type: leanMass,
                                            quantity: HKQuantity(unit: .gramUnit(with: .kilo), doubleValue: leanKg),
                                            start: date, end: date))
        }
        save(samples)
    }

    // MARK: Давление

    /// Давление записывается в «Здоровье» парой «верхнее + нижнее», пульс тонометра туда не пишем.
    func saveBloodPressure(uid: String, date: Date, systolic: Double, diastolic: Double) {
        guard isAvailable, systolic > 0, diastolic > 0 else { return }
        let store = self.store
        let systolicType = HKQuantityType(.bloodPressureSystolic)
        let diastolicType = HKQuantityType(.bloodPressureDiastolic)
        let metadata: [String: Any] = [Self.idKey: uid]
        Task {
            // Доступ к новому типу данных запрашивается при первой записи.
            try? await store.requestAuthorization(toShare: [systolicType, diastolicType], read: [])
            let unit = HKUnit.millimeterOfMercury()
            let high = HKQuantitySample(type: systolicType, quantity: HKQuantity(unit: unit, doubleValue: systolic),
                                        start: date, end: date, metadata: metadata)
            let low = HKQuantitySample(type: diastolicType, quantity: HKQuantity(unit: unit, doubleValue: diastolic),
                                       start: date, end: date, metadata: metadata)
            let pair = HKCorrelation(type: HKCorrelationType(.bloodPressure), start: date, end: date,
                                     objects: [high, low], metadata: metadata)
            try? await store.save(pair)
        }
    }

    private var pressureReadRequested = false

    /// Давление, которое записали в «Здоровье» другие приложения (OMRON connect), начиная с `since`,
    /// от старых к новым. Пульс берётся из записи того же приложения с тем же временем.
    func externalBloodPressure(since: Date) async -> [PressureSample] {
        guard isAvailable else { return [] }
        let store = self.store
        let systolicType = HKQuantityType(.bloodPressureSystolic)
        let diastolicType = HKQuantityType(.bloodPressureDiastolic)
        let heartRateType = HKQuantityType(.heartRate)
        if !pressureReadRequested {
            pressureReadRequested = true
            try? await store.requestAuthorization(toShare: [], read: [systolicType, diastolicType, heartRateType])
        }
        let predicate = HKQuery.predicateForSamples(withStart: since, end: nil)
        let pairs: [HKCorrelation] = await withCheckedContinuation { continuation in
            let sort = NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)
            let query = HKSampleQuery(sampleType: HKCorrelationType(.bloodPressure), predicate: predicate,
                                      limit: HKObjectQueryNoLimit, sortDescriptors: [sort]) { _, result, _ in
                continuation.resume(returning: (result as? [HKCorrelation]) ?? [])
            }
            store.execute(query)
        }
        guard !pairs.isEmpty else { return [] }
        let pulses: [HKQuantitySample] = await withCheckedContinuation { continuation in
            let query = HKSampleQuery(sampleType: heartRateType, predicate: predicate,
                                      limit: HKObjectQueryNoLimit, sortDescriptors: nil) { _, result, _ in
                continuation.resume(returning: (result as? [HKQuantitySample]) ?? [])
            }
            store.execute(query)
        }
        let own = HKSource.default()
        let mmHg = HKUnit.millimeterOfMercury()
        let perMinute = HKUnit.count().unitDivided(by: .minute())
        var result: [PressureSample] = []
        for pair in pairs {
            let source = pair.sourceRevision.source
            guard source != own,
                  let high = pair.objects(for: systolicType).first as? HKQuantitySample,
                  let low = pair.objects(for: diastolicType).first as? HKQuantitySample else { continue }
            let pulse = pulses.first {
                $0.sourceRevision.source == source && abs($0.startDate.timeIntervalSince(pair.startDate)) < 2
            }
            var sample = PressureSample(date: pair.startDate, deviceDate: pair.startDate,
                                        systolic: high.quantity.doubleValue(for: mmHg),
                                        diastolic: low.quantity.doubleValue(for: mmHg),
                                        pulse: pulse?.quantity.doubleValue(for: perMinute))
            sample.fromHealth = true
            result.append(sample)
        }
        return result
    }

    /// Удаляет из «Здоровья» давление, записанное для этой записи приложения.
    func deleteBloodPressure(uid: String) {
        guard isAvailable else { return }
        let predicate = HKQuery.predicateForObjects(withMetadataKey: Self.idKey, allowedValues: [uid])
        let store = self.store
        Task {
            // Вместе с парой удаляются и входящие в неё значения.
            _ = try? await store.deleteObjects(of: HKCorrelationType(.bloodPressure), predicate: predicate)
        }
    }

    // MARK: Пульс покоя

    /// Последнее значение пульса покоя за неделю и среднее за эту неделю.
    func restingHeartRate() async -> (latest: Double, average: Double)? {
        guard isAvailable else { return nil }
        // Доступ к новому типу данных запрашивается при первом обращении.
        let store = self.store
        let type = restingHR
        try? await store.requestAuthorization(toShare: [], read: [type])
        let from = Calendar.current.date(byAdding: .day, value: -7, to: Date()) ?? Date()
        let predicate = HKQuery.predicateForSamples(withStart: from, end: nil)
        let samples: [HKQuantitySample] = await withCheckedContinuation { continuation in
            let sort = NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)
            let query = HKSampleQuery(sampleType: type, predicate: predicate,
                                      limit: HKObjectQueryNoLimit, sortDescriptors: [sort]) { _, result, _ in
                continuation.resume(returning: (result as? [HKQuantitySample]) ?? [])
            }
            store.execute(query)
        }
        let unit = HKUnit.count().unitDivided(by: .minute())
        let values = samples.map { $0.quantity.doubleValue(for: unit) }
        guard let latest = values.last else { return nil }
        return (latest, values.reduce(0, +) / Double(values.count))
    }

    // MARK: Сон

    /// Ночи за `days` дней. Записи разных источников (часы, iPhone) объединяются без двойного счёта.
    func sleepNights(days: Int) async -> [SleepNight] {
        guard isAvailable else { return [] }
        let from = Calendar.current.date(byAdding: .day, value: -days - 1, to: Day.start()) ?? Date()
        let predicate = HKQuery.predicateForSamples(withStart: from, end: nil)
        let type = sleep
        let store = self.store
        let samples: [HKCategorySample] = await withCheckedContinuation { continuation in
            let query = HKSampleQuery(sampleType: type, predicate: predicate,
                                      limit: HKObjectQueryNoLimit, sortDescriptors: nil) { _, result, _ in
                continuation.resume(returning: (result as? [HKCategorySample]) ?? [])
            }
            store.execute(query)
        }
        return SleepNight.build(from: samples)
    }
}

/// Одна ночь сна. `day` — день пробуждения.
struct SleepNight: Identifiable {
    var day: Date
    var asleep: TimeInterval = 0
    var inBed: TimeInterval = 0
    var awake: TimeInterval = 0
    var core: TimeInterval = 0
    var deep: TimeInterval = 0
    var rem: TimeInterval = 0
    var start: Date?
    var end: Date?

    var id: Date { day }
    var hasStages: Bool { core + deep + rem > 0 }

    static func build(from samples: [HKCategorySample]) -> [SleepNight] {
        // Сон, закончившийся до 18:00, относится к этому дню; позже — к следующему.
        func key(_ sample: HKCategorySample) -> Date {
            Calendar.current.startOfDay(for: sample.endDate.addingTimeInterval(6 * 3600))
        }
        var groups: [Date: [HKCategorySample]] = [:]
        for sample in samples { groups[key(sample), default: []].append(sample) }

        return groups.map { entry -> SleepNight in
            let day = entry.key
            let items = entry.value
            func intervals(_ values: Set<Int>) -> [(Date, Date)] {
                items.filter { values.contains($0.value) }.map { ($0.startDate, $0.endDate) }
            }
            let asleepValues: Set<Int> = [
                HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue,
                HKCategoryValueSleepAnalysis.asleepCore.rawValue,
                HKCategoryValueSleepAnalysis.asleepDeep.rawValue,
                HKCategoryValueSleepAnalysis.asleepREM.rawValue,
            ]
            let asleepIntervals = intervals(asleepValues)
            var night = SleepNight(day: day)
            night.asleep = unionLength(asleepIntervals)
            night.inBed = unionLength(intervals([HKCategoryValueSleepAnalysis.inBed.rawValue]))
            night.awake = unionLength(intervals([HKCategoryValueSleepAnalysis.awake.rawValue]))
            night.core = unionLength(intervals([HKCategoryValueSleepAnalysis.asleepCore.rawValue]))
            night.deep = unionLength(intervals([HKCategoryValueSleepAnalysis.asleepDeep.rawValue]))
            night.rem = unionLength(intervals([HKCategoryValueSleepAnalysis.asleepREM.rawValue]))
            night.start = asleepIntervals.map { $0.0 }.min()
            night.end = asleepIntervals.map { $0.1 }.max()
            return night
        }
        .filter { $0.asleep > 0 || $0.inBed > 0 }
        .sorted { $0.day < $1.day }
    }

    /// Длина объединения интервалов: перекрывающиеся записи считаются один раз.
    private static func unionLength(_ intervals: [(Date, Date)]) -> TimeInterval {
        let sorted = intervals.sorted { $0.0 < $1.0 }
        var total: TimeInterval = 0
        var current: (Date, Date)?
        for interval in sorted {
            if let open = current, interval.0 <= open.1 {
                current = (open.0, max(open.1, interval.1))
            } else {
                if let open = current { total += open.1.timeIntervalSince(open.0) }
                current = interval
            }
        }
        if let open = current { total += open.1.timeIntervalSince(open.0) }
        return total
    }
}

func formatHours(_ seconds: TimeInterval) -> String {
    let minutes = Int((seconds / 60).rounded())
    return "\(minutes / 60) ч \(String(format: "%02d", minutes % 60)) мин"
}
