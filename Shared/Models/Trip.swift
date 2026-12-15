import Foundation
import SwiftData

/// Точка маршрута поездки (GPS телефона).
struct TripPoint: Codable, Hashable {
    /// Секунды от начала поездки.
    var t: Double
    var lat: Double
    var lon: Double
}

/// Посекундная запись параметров с адаптера OBD2.
struct TripSample: Codable, Hashable {
    /// Секунды от начала поездки.
    var t: Double
    /// Скорость, км/ч.
    var speed: Double?
    /// Обороты двигателя, об/мин.
    var rpm: Double?
    /// Массовый расход воздуха, г/с.
    var maf: Double?
    /// Температура охлаждающей жидкости, °C.
    var coolant: Double?
    /// Уровень топлива, %.
    var fuelLevel: Double?
}

/// Поездка на машине из журнала пробегов.
@Model
final class Trip {
    var uid: String = UUID().uuidString
    var start: Date = Date()
    var end: Date = Date()

    /// Пробег по скорости с адаптера (интегрирование по времени), метры.
    var distanceOBD: Double?
    /// Сколько секунд поездки адаптер отдавал скорость.
    var obdSeconds: Double = 0
    /// Пробег по треку GPS, метры.
    var distanceGPS: Double?
    /// Пробег, исправленный вручную, метры.
    var distanceManual: Double?

    /// Показания одометра в начале и в конце, км (если машина их отдаёт или введены вручную).
    var odometerStart: Double?
    var odometerEnd: Double?

    /// Оценка расхода топлива за поездку по массовому расходу воздуха, литры.
    var fuelLiters: Double?
    /// Максимальная скорость, км/ч.
    var maxSpeed: Double = 0

    var startLat: Double?
    var startLon: Double?
    var endLat: Double?
    var endLon: Double?
    /// Адреса начала и конца («Улица, город»); пусто, если определить не удалось.
    var startPlace: String = ""
    var endPlace: String = ""

    var note: String = ""

    /// Маршрут: [TripPoint] в JSON. Хранится без срока.
    @Attribute(.externalStorage) var trackData: Data?
    /// Посекундные данные адаптера: [TripSample] в JSON. Удаляются через заданный срок.
    @Attribute(.externalStorage) var samplesData: Data?

    init(start: Date, end: Date) {
        self.start = start
        self.end = end
    }

    var duration: TimeInterval { max(0, end.timeIntervalSince(start)) }

    /// Пробег поездки, метры: ручная правка → разница одометра → адаптер (если он молчал
    /// не больше десятой части поездки) → GPS → адаптер.
    var distance: Double {
        if let distanceManual { return distanceManual }
        if let a = odometerStart, let b = odometerEnd, b >= a { return (b - a) * 1000 }
        if let obd = distanceOBD, duration > 0, obdSeconds >= duration * 0.9 { return obd }
        return distanceGPS ?? distanceOBD ?? 0
    }

    var distanceKm: Double { distance / 1000 }

    /// Средняя скорость за поездку, км/ч.
    var avgSpeed: Double { duration > 0 ? distance / duration * 3.6 : 0 }

    /// Расход, л/100 км.
    var litersPer100: Double? {
        guard let fuelLiters, distance > 500 else { return nil }
        return fuelLiters / (distance / 1000) * 100
    }

    /// Пробег по адаптеру и по GPS расходится больше чем на 5 %.
    var distanceMismatch: Bool {
        guard let a = distanceOBD, let b = distanceGPS, max(a, b) > 0 else { return false }
        return abs(a - b) / max(a, b) > 0.05
    }

    var track: [TripPoint] {
        get { trackData.flatMap { try? JSONDecoder().decode([TripPoint].self, from: $0) } ?? [] }
        set { trackData = Self.encode(newValue) }
    }

    var samples: [TripSample] {
        get { samplesData.flatMap { try? JSONDecoder().decode([TripSample].self, from: $0) } ?? [] }
        set { samplesData = Self.encode(newValue) }
    }

    private static func encode<T: Encodable>(_ items: [T]) -> Data? {
        guard !items.isEmpty else { return nil }
        return try? JSONEncoder().encode(items)
    }

    /// «Откуда → куда» для списка.
    var routeText: String {
        switch (startPlace.isEmpty, endPlace.isEmpty) {
        case (false, false): return "\(startPlace) → \(endPlace)"
        case (false, true): return startPlace
        case (true, false): return "→ \(endPlace)"
        default: return "Поездка"
        }
    }
}
