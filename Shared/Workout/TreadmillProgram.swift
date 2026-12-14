import Foundation

/// Условие выхода из сегмента: по времени и/или по пульсу.
/// Если заданы и пульс, и время, сегмент заканчивается по тому, что наступит раньше.
struct ExitRule: Codable, Hashable {
    var maxSeconds: Int?
    var hrAbove: Int?
    var hrBelow: Int?

    var isHeartRateDriven: Bool { hrAbove != nil || hrBelow != nil }

    var summary: String {
        var parts: [String] = []
        if let a = hrAbove { parts.append("до пульса \(a)") }
        if let b = hrBelow { parts.append("до пульса \(b)") }
        if let s = maxSeconds {
            parts.append(isHeartRateDriven ? "макс. \(formatClock(Double(s)))" : formatClock(Double(s)))
        }
        return parts.joined(separator: " · ")
    }
}

struct Segment: Codable, Hashable, Identifiable {
    enum Kind: String, Codable, CaseIterable, Identifiable {
        case warmup, walk, run, recovery, cooldown

        var id: String { rawValue }

        var title: String {
            switch self {
            case .warmup: return "Разминка"
            case .walk: return "Ходьба"
            case .run: return "Бег"
            case .recovery: return "Восстановление"
            case .cooldown: return "Заминка"
            }
        }
    }

    var id: String
    var name: String
    var kind: Kind
    /// км/ч
    var speed: Double
    /// %
    var incline: Double
    var exit: ExitRule
    /// Целевой коридор пульса: вне его часы вибрируют и подсказывают, что сделать.
    var corridorLow: Int? = nil
    var corridorHigh: Int? = nil

    var corridorSummary: String? {
        switch (corridorLow, corridorHigh) {
        case let (low?, high?): return "коридор \(low)–\(high)"
        case let (low?, nil): return "пульс от \(low)"
        case let (nil, high?): return "пульс до \(high)"
        default: return nil
        }
    }
}

enum ProgramStep: Codable, Hashable {
    case single(Segment)
    /// Сегменты повторяются по кругу, пока блок не продлится `totalSeconds`;
    /// выход из блока — после последнего сегмента круга.
    case repeating(id: String, segments: [Segment], totalSeconds: Int)

    var segments: [Segment] {
        switch self {
        case .single(let s): return [s]
        case .repeating(_, let segs, _): return segs
        }
    }
}

struct TreadmillProgram: Codable, Hashable, Identifiable {
    var id: String
    var title: String
    var subtitle: String
    var steps: [ProgramStep]

    /// Оценка длительности по максимальному времени сегментов.
    var estimatedSeconds: Int {
        steps.reduce(0) { sum, step in
            switch step {
            case .single(let s): return sum + (s.exit.maxSeconds ?? 0)
            case .repeating(_, _, let total): return sum + total
            }
        }
    }
}

extension TreadmillProgram {
    static let a = TreadmillProgram(
        id: "A",
        title: "Программа А",
        subtitle: "Тест: ступени скорости, восстановление, 24 мин на дрейф",
        steps: [
            .single(Segment(id: "a1", name: "Разминка, ходьба", kind: .warmup, speed: 5.0, incline: 1, exit: ExitRule(maxSeconds: 300))),
            .single(Segment(id: "a2", name: "Быстрая ходьба", kind: .walk, speed: 6.0, incline: 1, exit: ExitRule(maxSeconds: 180, hrAbove: 160))),
            .single(Segment(id: "a3", name: "Бег 7 км/ч", kind: .run, speed: 7.0, incline: 1, exit: ExitRule(maxSeconds: 180, hrAbove: 160))),
            .single(Segment(id: "a4", name: "Бег 8 км/ч", kind: .run, speed: 8.0, incline: 1, exit: ExitRule(maxSeconds: 180, hrAbove: 160))),
            .single(Segment(id: "a5", name: "Восстановление", kind: .recovery, speed: 4.5, incline: 0, exit: ExitRule(maxSeconds: 120))),
            .single(Segment(id: "a6", name: "Ровный бег, дрейф", kind: .run, speed: 6.5, incline: 1, exit: ExitRule(maxSeconds: 1440, hrAbove: 160))),
            .single(Segment(id: "a7", name: "Заминка", kind: .cooldown, speed: 4.5, incline: 0, exit: ExitRule(maxSeconds: 180)))
        ]
    )

    static let b = TreadmillProgram(
        id: "B",
        title: "Программа Б",
        subtitle: "База: бег‑ходьба по пульсу в Z2",
        steps: [
            .single(Segment(id: "b1", name: "Разминка, ходьба", kind: .warmup, speed: 5.0, incline: 1, exit: ExitRule(maxSeconds: 300))),
            .single(Segment(id: "b2", name: "Ходьба в гору", kind: .walk, speed: 5.5, incline: 5, exit: ExitRule(maxSeconds: 300))),
            .repeating(id: "b-block", segments: [
                Segment(id: "b3", name: "Бег", kind: .run, speed: 6.3, incline: 1, exit: ExitRule(maxSeconds: 240, hrAbove: 140)),
                Segment(id: "b4", name: "Ходьба", kind: .walk, speed: 5.0, incline: 1, exit: ExitRule(maxSeconds: 180, hrBelow: 128))
            ], totalSeconds: 1800),
            .single(Segment(id: "b5", name: "Заминка", kind: .cooldown, speed: 4.5, incline: 0, exit: ExitRule(maxSeconds: 300)))
        ]
    )

    /// Как программа C веб‑трекера: бег на дорожке отрезками, трусца между ними.
    static let c = TreadmillProgram(
        id: "C",
        title: "Программа C",
        subtitle: "Бег: 3 × (8 мин бег + 2 мин трусца)",
        steps: [
            .single(Segment(id: "c1", name: "Разминка, ходьба", kind: .warmup, speed: 5.0, incline: 1, exit: ExitRule(maxSeconds: 180))),
            .single(Segment(id: "c2", name: "Трусца", kind: .run, speed: 5.5, incline: 1, exit: ExitRule(maxSeconds: 240))),
            .repeating(id: "c-block", segments: [
                Segment(id: "c3", name: "Бег", kind: .run, speed: 6.0, incline: 1, exit: ExitRule(maxSeconds: 480, hrAbove: 160)),
                Segment(id: "c4", name: "Трусца", kind: .recovery, speed: 5.5, incline: 1, exit: ExitRule(maxSeconds: 120))
            ], totalSeconds: 1800),
            .single(Segment(id: "c5", name: "Заминка", kind: .cooldown, speed: 4.5, incline: 0, exit: ExitRule(maxSeconds: 180)))
        ]
    )

    static let builtIn: [TreadmillProgram] = [.a, .b, .c]

    /// Свободный бег на улице в коридоре пульса: без отрезков, заканчивается вручную.
    static func outdoor(low: Int = 125, high: Int = 140) -> TreadmillProgram {
        TreadmillProgram(
            id: "outdoor",
            title: "Бег на улице",
            subtitle: "Свободный бег в коридоре \(low)–\(high)",
            steps: [
                .single(Segment(id: "o1", name: "Бег", kind: .run, speed: 0, incline: 0,
                                exit: ExitRule(), corridorLow: low, corridorHigh: high))
            ]
        )
    }
}
