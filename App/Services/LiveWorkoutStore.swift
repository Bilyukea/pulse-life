import Foundation
import Combine

/// Тренировка, которая сейчас идёт на часах: часы присылают состояние раз в пару секунд.
/// Все обращения идут с главного потока.
final class LiveWorkoutStore: ObservableObject {
    static let shared = LiveWorkoutStore()

    struct State: Equatable {
        var t: TimeInterval = 0
        var segment = ""
        var next: String?
        var hint: String?
        var hr: Double?
        var forecast: Double?
        /// Изменение пульса за 20 секунд.
        var trend: Double?
        var low = 125.0
        var high = 140.0
        var speed = 0.0
        var incline = 0.0
        var cadence: Double?
        var pace: Double?
        var grade: Double?
        var outdoor = false
        var window = RunMath.defaultWindow
    }

    @Published private(set) var state: State?
    @Published private(set) var updatedAt: Date?
    /// Когда режим дорожки последний раз меняли с телефона.
    @Published private(set) var modeSentAt: Date?

    /// Данные свежие: часы на связи и тренировка идёт.
    func isActive(at date: Date = Date()) -> Bool {
        guard let updatedAt else { return false }
        return date.timeIntervalSince(updatedAt) < 15
    }

    func apply(_ payload: [String: Any]) {
        var next = State()
        next.t = payload["t"] as? Double ?? 0
        next.segment = payload["segment"] as? String ?? ""
        next.next = payload["next"] as? String
        next.hint = payload["hint"] as? String
        next.hr = payload["hr"] as? Double
        next.forecast = payload["forecast"] as? Double
        next.trend = payload["trend"] as? Double
        next.low = payload["low"] as? Double ?? 125
        next.high = payload["high"] as? Double ?? 140
        next.speed = payload["speed"] as? Double ?? 0
        next.incline = payload["incline"] as? Double ?? 0
        next.cadence = payload["cadence"] as? Double
        next.pace = payload["pace"] as? Double
        next.grade = payload["grade"] as? Double
        next.outdoor = payload["outdoor"] as? Bool ?? false
        next.window = payload["window"] as? Int ?? RunMath.defaultWindow
        // Сразу после правки с телефона часы могут прислать ещё старый режим — не откатываем его на экране.
        if let sent = modeSentAt, Date().timeIntervalSince(sent) < 3, let current = state {
            next.speed = current.speed
            next.incline = current.incline
        }
        state = next
        updatedAt = Date()
    }

    /// Правка скорости и наклона в журнале дорожки с телефона.
    func setMode(speed: Double, incline: Double) {
        guard var current = state else { return }
        current.speed = min(max((speed * 10).rounded() / 10, 1), 20)
        current.incline = min(max((incline * 2).rounded() / 2, 0), 15)
        state = current
        modeSentAt = Date()
        WatchLink.shared.sendLive(["kind": "setMode", "speed": current.speed, "incline": current.incline])
    }
}
