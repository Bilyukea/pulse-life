import Foundation

/// Режим дорожки с момента `t` (секунды от старта).
struct TimelinePoint: Codable, Hashable {
    var t: TimeInterval
    var speed: Double
    var incline: Double
    var name: String
}

/// Итог тренировки на дорожке: приходит с часов, хранится в журнале.
struct TreadmillSummary: Codable {
    var uid: String
    var title: String
    var start: Date
    var duration: TimeInterval
    var hr: [HRPoint]
    var timeline: [TimelinePoint]
    var transitions: [TransitionLogEntry]

    var avgHR: Double { hr.isEmpty ? 0 : hr.map(\.bpm).reduce(0, +) / Double(hr.count) }
    var maxHR: Double { hr.map(\.bpm).max() ?? 0 }
}

struct StrengthSet: Codable, Hashable, Identifiable {
    var id = UUID()
    var weight: Double
    var reps: Int
}

struct StrengthExercise: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var sets: [StrengthSet]

    var volume: Double { sets.reduce(0) { $0 + $1.weight * Double($1.reps) } }
}

struct StrengthSession: Codable {
    var exercises: [StrengthExercise]
    var note: String = ""
}

extension StrengthExercise {
    static let defaultNames = [
        "Жим лёжа", "Приседания со штангой", "Становая тяга", "Жим ногами",
        "Тяга верхнего блока", "Тяга горизонтального блока", "Подтягивания",
        "Жим гантелей сидя", "Разводка гантелей", "Разгибания ног", "Сгибания ног",
        "Подъём на бицепс", "Французский жим", "Отжимания на брусьях", "Планка",
    ]
}
