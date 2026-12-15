import Foundation
import SwiftData

/// Выгрузка дневника в CSV (открывается в Numbers, Excel, Google Таблицах).
@MainActor
enum ExportService {
    static func makeFiles() -> [URL] {
        let context = MainStore.shared.container.mainContext
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("PulseLifeExport", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let iso = ISO8601DateFormatter()
        iso.timeZone = .current
        func field(_ text: String) -> String { "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        func number(_ value: Double?) -> String {
            guard let value else { return "" }
            return String(format: "%.2f", value)
        }

        var files: [URL] = []
        func write(_ name: String, _ header: String, _ rows: [String]) {
            let url = folder.appendingPathComponent(name)
            let text = ([header] + rows).joined(separator: "\n")
            if (try? text.write(to: url, atomically: true, encoding: .utf8)) != nil { files.append(url) }
        }

        let food = (try? context.fetch(FetchDescriptor<FoodEntry>(sortBy: [SortDescriptor(\.date)]))) ?? []
        write("food.csv", "date,meal,product,brand,grams,kcal,protein,fat,carbs", food.map {
            [iso.string(from: $0.date), $0.meal.title, field($0.product?.name ?? ""), field($0.product?.brand ?? ""),
             number($0.grams), number($0.kcal), number($0.protein), number($0.fat), number($0.carbs)]
                .joined(separator: ",")
        })

        let water = (try? context.fetch(FetchDescriptor<WaterEntry>(sortBy: [SortDescriptor(\.date)]))) ?? []
        write("water.csv", "date,ml", water.map { "\(iso.string(from: $0.date)),\(Int($0.milliliters))" })

        let coffee = (try? context.fetch(FetchDescriptor<CaffeineEntry>(sortBy: [SortDescriptor(\.date)]))) ?? []
        write("coffee.csv", "date,drink,cups,caffeine_mg", coffee.map {
            "\(iso.string(from: $0.date)),\(field($0.drink)),\(number($0.cups)),\(number($0.caffeineMg))"
        })

        let scale = (try? context.fetch(FetchDescriptor<ScaleReading>(sortBy: [SortDescriptor(\.date)]))) ?? []
        write("scale.csv", "date,weight_kg,impedance,fat_percent,lean_kg,water_percent,bmi", scale.map {
            [iso.string(from: $0.date), number($0.weight), number($0.impedance), number($0.fatPercent),
             number($0.leanKg), number($0.waterPercent), number($0.bmi)].joined(separator: ",")
        })

        let pressure = (try? context.fetch(FetchDescriptor<PressureReading>(sortBy: [SortDescriptor(\.date)]))) ?? []
        write("pressure.csv", "date,systolic,diastolic,pulse,samples,details,source", pressure.map {
            [iso.string(from: $0.date), number($0.systolic), number($0.diastolic), number($0.pulse),
             String($0.samples), field($0.details), $0.sourceRaw].joined(separator: ",")
        })

        let body = (try? context.fetch(FetchDescriptor<BodyMeasurement>(sortBy: [SortDescriptor(\.date)]))) ?? []
        write("measurements.csv", "date,waist,hips,chest,arm,thigh", body.map {
            [iso.string(from: $0.date), number($0.waist), number($0.hips), number($0.chest),
             number($0.arm), number($0.thigh)].joined(separator: ",")
        })

        let purchases = (try? context.fetch(FetchDescriptor<Purchase>(sortBy: [SortDescriptor(\.date)]))) ?? []
        var purchaseRows: [String] = []
        for purchase in purchases {
            if purchase.lines.isEmpty {
                purchaseRows.append([iso.string(from: purchase.date), field(purchase.store), "", "", "", "",
                                     number(purchase.total), "", ""].joined(separator: ","))
            }
            for line in purchase.lines {
                purchaseRows.append([iso.string(from: purchase.date), field(purchase.store), field(line.name),
                                     field(line.category.rawValue), number(line.quantity), number(line.price),
                                     number(line.total), line.baseQuantity.map { String(format: "%.3f", $0) } ?? "",
                                     line.baseUnit?.rawValue ?? ""].joined(separator: ","))
            }
        }
        write("purchases.csv", "date,store,item,category,quantity,price,total,base_quantity,base_unit", purchaseRows)

        let workouts = (try? context.fetch(FetchDescriptor<WorkoutLog>(sortBy: [SortDescriptor(\.start)]))) ?? []
        write("workouts.csv", "start,kind,title,duration_min,avg_hr,max_hr", workouts.map {
            [iso.string(from: $0.start), $0.kindRaw, field($0.title), number($0.duration / 60),
             number($0.avgHR), number($0.maxHR)].joined(separator: ",")
        })

        let trips = (try? context.fetch(FetchDescriptor<Trip>(sortBy: [SortDescriptor(\.start)]))) ?? []
        let tripRows: [String] = trips.map { trip in
            let obdKm: Double? = trip.distanceOBD.map { $0 / 1000 }
            let gpsKm: Double? = trip.distanceGPS.map { $0 / 1000 }
            let places: [String] = [iso.string(from: trip.start), iso.string(from: trip.end),
                                    field(trip.startPlace), field(trip.endPlace)]
            let figures: [String] = [number(trip.distanceKm), number(obdKm), number(gpsKm),
                                     number(trip.duration / 60), number(trip.avgSpeed), number(trip.maxSpeed),
                                     number(trip.fuelLiters), number(trip.litersPer100),
                                     number(trip.odometerStart), number(trip.odometerEnd)]
            return (places + figures + [field(trip.note)]).joined(separator: ",")
        }
        write("trips.csv", "start,end,from,to,distance_km,obd_km,gps_km,duration_min,avg_kmh,max_kmh,fuel_l,l_per_100km,odometer_start,odometer_end,note", tripRows)
        return files
    }
}
