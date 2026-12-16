import Foundation
import SwiftData

enum AppIDs {
    static let group = "group.pl.bilyukea.pulselife"
    static let cloud = "iCloud.pl.bilyukea.pulselife"
}

/// Единая точка создания базы для приложения, виджетов и часов.
struct Store {
    enum Mode: String {
        case cloud = "iCloud"
        case local = "Только на устройстве"
        case memory = "Временная (в памяти)"
    }

    let container: ModelContainer
    let mode: Mode

    static let schema = Schema([
        Product.self, FoodEntry.self, WaterEntry.self, CaffeineEntry.self, DailyGoal.self,
        ProgramRecord.self, WorkoutLog.self,
        BodyMeasurement.self, ScaleReading.self, Purchase.self, ShoppingItem.self,
        Dish.self, PressureReading.self, CarTrip.self, SavedPlace.self, ParkingSpot.self,
    ])

    /// - Parameters:
    ///   - cloud: синхронизировать через iCloud (только основное приложение).
    ///   - shared: хранить базу в общей папке App Group (приложение и виджеты).
    static func make(cloud: Bool, shared: Bool) -> Store {
        let group: ModelConfiguration.GroupContainer
        if shared, FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: AppIDs.group) != nil {
            group = .identifier(AppIDs.group)
        } else {
            group = .none
        }

        #if targetEnvironment(simulator)
        let useCloud = false   // в симуляторе сборка без подписи и без iCloud
        #else
        let useCloud = cloud
        #endif

        if useCloud {
            let config = ModelConfiguration(schema: schema, groupContainer: group,
                                            cloudKitDatabase: .private(AppIDs.cloud))
            if let container = try? ModelContainer(for: schema, configurations: [config]) {
                return Store(container: container, mode: .cloud)
            }
        }
        let local = ModelConfiguration(schema: schema, groupContainer: group, cloudKitDatabase: .none)
        if let container = try? ModelContainer(for: schema, configurations: [local]) {
            return Store(container: container, mode: .local)
        }
        let memory = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true,
                                        groupContainer: .none, cloudKitDatabase: .none)
        // В памяти контейнер создаётся всегда; если нет — это ошибка схемы, её нужно увидеть сразу.
        let container = try! ModelContainer(for: schema, configurations: [memory])
        return Store(container: container, mode: .memory)
    }
}

enum Day {
    static func start(of date: Date = Date()) -> Date {
        Calendar.current.startOfDay(for: date)
    }

    static func end(of date: Date = Date()) -> Date {
        let start = start(of: date)
        return Calendar.current.date(byAdding: .day, value: 1, to: start) ?? start
    }

    /// Сумма воды за день — используется виджетом.
    static func waterTotal(in context: ModelContext, date: Date = Date()) -> Double {
        let from = start(of: date), to = end(of: date)
        let descriptor = FetchDescriptor<WaterEntry>(
            predicate: #Predicate { $0.date >= from && $0.date < to })
        let entries = (try? context.fetch(descriptor)) ?? []
        return entries.reduce(0) { $0 + $1.milliliters }
    }

    static func waterGoal(in context: ModelContext) -> Double {
        var descriptor = FetchDescriptor<DailyGoal>(sortBy: [SortDescriptor(\.updatedAt, order: .reverse)])
        descriptor.fetchLimit = 1
        return (try? context.fetch(descriptor))?.first?.waterMl ?? 2500
    }
}
