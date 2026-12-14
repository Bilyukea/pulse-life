import Foundation

/// Посекундная запись датчиков тренировки. Ключи короткие: запись уходит с часов файлом.
struct RunSample: Codable, Hashable {
    /// Секунды от старта.
    var t: TimeInterval
    /// Путь от старта, м.
    var d: Double? = nil
    /// Мгновенная скорость, м/с (GPS на улице, на дорожке — заданная).
    var v: Double? = nil
    /// Шаги от старта.
    var s: Int? = nil
    /// Высота по барометру относительно старта, м.
    var b: Double? = nil
    var lat: Double? = nil
    var lon: Double? = nil
    /// Горизонтальная точность GPS, м.
    var acc: Double? = nil
    /// Высота по карте, м (заполняет iPhone после тренировки).
    var m: Double? = nil
}

/// Усреднение темпа и каденса за окно, прогноз пульса, поправка темпа на уклон.
enum RunMath {
    static let windowRange: ClosedRange<Int> = 2...120
    static let defaultWindow = 30

    static func clampWindow(_ value: Int) -> Int {
        min(max(value, windowRange.lowerBound), windowRange.upperBound)
    }

    /// Индекс первой записи внутри окна `window` секунд, которое заканчивается записью `i`.
    static func windowStart(_ samples: [RunSample], at i: Int, window: Int) -> Int {
        let from = samples[i].t - Double(window)
        var j = i
        while j > 0, samples[j - 1].t >= from { j -= 1 }
        return j
    }

    /// Средняя скорость за окно, м/с.
    static func speed(_ samples: [RunSample], at i: Int, window: Int) -> Double? {
        guard samples.indices.contains(i) else { return nil }
        let j = windowStart(samples, at: i, window: window)
        // Сначала — среднее мгновенных скоростей (GPS или заданная скорость дорожки).
        var sum = 0.0
        var count = 0
        for k in j...i {
            if let v = samples[k].v {
                sum += v
                count += 1
            }
        }
        if count > 0, count * 2 >= i - j + 1 { return sum / Double(count) }
        // Иначе — путь за окно.
        guard let d1 = samples[i].d, let d0 = samples[j].d else { return nil }
        let dt = samples[i].t - samples[j].t
        guard dt >= 1 else { return nil }
        return max(0, (d1 - d0) / dt)
    }

    /// Каденс за окно, шагов в минуту.
    static func cadence(_ samples: [RunSample], at i: Int, window: Int) -> Double? {
        guard samples.indices.contains(i) else { return nil }
        let j = windowStart(samples, at: i, window: window)
        guard let s1 = samples[i].s, let s0 = samples[j].s else { return nil }
        let dt = samples[i].t - samples[j].t
        guard dt >= 1 else { return nil }
        return Double(s1 - s0) / dt * 60
    }

    /// Темп, секунд на километр. Медленнее 55 мин/км считается стоянием.
    static func pace(speed: Double?) -> Double? {
        guard let speed, speed > 0.3 else { return nil }
        return 1000 / speed
    }

    static func paceText(_ secondsPerKm: Double?) -> String {
        guard let p = secondsPerKm, p.isFinite, p < 3600 else { return "–:––" }
        return formatClock(p.rounded())
    }

    /// Наклон пульса (уд/мин за секунду) и прогноз через `ahead` секунд по последним `span` секундам.
    static func forecast(_ hr: [HRPoint], ahead: Double = 20, span: Double = 30) -> (slope: Double, value: Double)? {
        guard let last = hr.last else { return nil }
        let recent = hr.filter { $0.t >= last.t - span }
        guard recent.count >= 3, let first = recent.first, last.t - first.t >= 8 else { return nil }
        let n = Double(recent.count)
        let meanT = recent.reduce(0.0) { $0 + $1.t } / n
        let meanB = recent.reduce(0.0) { $0 + $1.bpm } / n
        var num = 0.0
        var den = 0.0
        for p in recent {
            let dt = p.t - meanT
            num += dt * (p.bpm - meanB)
            den += dt * dt
        }
        guard den > 0 else { return nil }
        let slope = num / den
        return (slope, last.bpm + slope * ahead)
    }

    /// Энергетическая цена бега по уклону (Minetti и др., 2002), Дж/кг/м. `grade` — доля: 0,05 = 5 %.
    static func runCost(grade: Double) -> Double {
        let i = min(max(grade, -0.3), 0.3)
        let i2 = i * i
        let i3 = i2 * i
        let i4 = i3 * i
        let i5 = i4 * i
        var cost = 155.4 * i5
        cost -= 30.4 * i4
        cost -= 43.3 * i3
        cost += 46.3 * i2
        cost += 19.5 * i
        cost += 3.6
        return cost
    }

    /// Скорость на ровном, равная по затратам бегу со скоростью `speed` на уклоне `gradePercent`.
    static func flatSpeed(speed: Double, gradePercent: Double) -> Double {
        speed * runCost(grade: gradePercent / 100) / runCost(grade: 0)
    }
}

/// Уклон: барометр даёт детали, карта убирает дрейф (раздел ТЗ «Уклон по барометру и профилю рельефа»).
struct GradeFusion {
    /// Постоянная сглаживания поправки, метров пути.
    var smoothMeters = 300.0
    /// Расхождение карты и барометра, после которого карта не учитывается (мост, эстакада).
    var bridgeMeters = 4.0
    /// Горизонтальная точность GPS, хуже которой карта не учитывается.
    var accuracyLimit = 15.0
    /// Сколько секунд подряд карта может быть отключена, прежде чем поправка привязывается заново.
    var reanchorSeconds = 90.0

    struct Fused {
        /// Итоговая высота, м. Без карты — барометр относительно старта.
        var altitude: [Double?]
        /// Карта учтена в этой точке.
        var mapUsed: [Bool]
        var hasMap: Bool
    }

    /// Барометр без коротких выбросов: скачок больше 1,5 м за 2 с почти без пути — порыв ветра.
    static func cleanBaro(_ samples: [RunSample]) -> [Double?] {
        var out: [Double?] = []
        out.reserveCapacity(samples.count)
        for (i, sample) in samples.enumerated() {
            guard let b = sample.b else {
                out.append(out.last ?? nil)
                continue
            }
            if i >= 2, let before = samples[i - 2].b, abs(b - before) > 1.5 {
                let moved = (sample.d ?? 0) - (samples[i - 2].d ?? 0)
                if moved < 5, let previous = out.last ?? nil {
                    out.append(previous)
                    continue
                }
            }
            out.append(b)
        }
        return out
    }

    private func pass(_ samples: [RunSample], baro: [Double?], order: [Int]) -> (offset: [Double?], used: [Bool]) {
        var offset = [Double?](repeating: nil, count: samples.count)
        var used = [Bool](repeating: false, count: samples.count)
        var estimate: Double?
        var previousD: Double?
        var previousT: Double?
        var untrustedSince: Double?
        for i in order {
            let sample = samples[i]
            defer {
                previousD = sample.d ?? previousD
                previousT = sample.t
            }
            guard let b = baro[i], let m = sample.m else {
                offset[i] = estimate
                continue
            }
            let e = m - b
            guard var current = estimate else {
                if (sample.acc ?? 0) <= accuracyLimit {
                    estimate = e
                    used[i] = true
                }
                offset[i] = estimate
                continue
            }
            var trusted = (sample.acc ?? 0) <= accuracyLimit && abs(e - current) <= bridgeMeters
            if trusted {
                untrustedSince = nil
            } else {
                let since = untrustedSince ?? sample.t
                untrustedSince = since
                // Долго не сходится — значит, поправка была привязана неверно.
                if abs(sample.t - since) >= reanchorSeconds, (sample.acc ?? 0) <= accuracyLimit {
                    current = e
                    trusted = true
                    untrustedSince = nil
                }
            }
            if trusted {
                var moved = 2.5
                if let d = sample.d, let pd = previousD {
                    moved = abs(d - pd)
                } else if let pt = previousT {
                    moved = abs(sample.t - pt) * 2.5
                }
                let k = min(1, moved / smoothMeters)
                current += k * (e - current)
                used[i] = true
            }
            estimate = current
            offset[i] = current
        }
        return (offset, used)
    }

    func fuse(_ samples: [RunSample]) -> Fused {
        let baro = Self.cleanBaro(samples)
        let count = samples.count
        let hasBaro = baro.contains { $0 != nil }
        let hasMap = samples.contains { $0.m != nil }
        guard hasBaro else {
            return Fused(altitude: samples.map(\.m), mapUsed: samples.map { $0.m != nil }, hasMap: hasMap)
        }
        guard hasMap else {
            return Fused(altitude: baro, mapUsed: [Bool](repeating: false, count: count), hasMap: false)
        }
        // Проход вперёд и назад убирает запаздывание поправки.
        let forward = pass(samples, baro: baro, order: Array(0..<count))
        let backward = pass(samples, baro: baro, order: Array((0..<count).reversed()))
        var altitude = [Double?](repeating: nil, count: count)
        var used = [Bool](repeating: false, count: count)
        for i in 0..<count {
            guard let b = baro[i] else { continue }
            let f = forward.offset[i]
            let r = backward.offset[i]
            var offset: Double?
            if let f, let r {
                offset = (f + r) / 2
            } else {
                offset = f ?? r
            }
            if let offset { altitude[i] = b + offset } else { altitude[i] = b }
            used[i] = forward.used[i] || backward.used[i]
        }
        return Fused(altitude: altitude, mapUsed: used, hasMap: true)
    }

    /// Уклон в процентах за окно `window` секунд; nil — за окно пройдено меньше 10 м.
    static func grade(altitude: [Double?], samples: [RunSample], at i: Int, window: Int) -> Double? {
        guard samples.indices.contains(i), altitude.count == samples.count else { return nil }
        let j = RunMath.windowStart(samples, at: i, window: window)
        guard let h1 = altitude[i], let h0 = altitude[j],
              let d1 = samples[i].d, let d0 = samples[j].d else { return nil }
        let moved = d1 - d0
        guard moved >= 10 else { return nil }
        return (h1 - h0) / moved * 100
    }

    /// Уклон по одному барометру — для часов во время бега.
    static func baroGrade(_ samples: [RunSample], at i: Int, window: Int) -> Double? {
        guard samples.indices.contains(i) else { return nil }
        let j = RunMath.windowStart(samples, at: i, window: window)
        guard let h1 = samples[i].b, let h0 = samples[j].b,
              let d1 = samples[i].d, let d0 = samples[j].d else { return nil }
        let moved = d1 - d0
        guard moved >= 10 else { return nil }
        return (h1 - h0) / moved * 100
    }

    /// Набор и сброс высоты по точкам через каждые `step` секунд.
    static func gainLoss(altitude: [Double?], samples: [RunSample], step: Double = 10) -> (gain: Double, loss: Double) {
        var gain = 0.0
        var loss = 0.0
        var lastT = -Double.infinity
        var lastH: Double?
        for (i, sample) in samples.enumerated() {
            guard i < altitude.count, let h = altitude[i], sample.t - lastT >= step else { continue }
            if let previous = lastH {
                let diff = h - previous
                if diff > 0 { gain += diff } else { loss -= diff }
            }
            lastH = h
            lastT = sample.t
        }
        return (gain, loss)
    }
}

/// Отрезок бега в записи тренировки.
struct RunRepeat: Identifiable, Hashable {
    var id: Int
    var start: TimeInterval
    var duration: TimeInterval
    /// км/ч; 0 — скорость не задана (улица).
    var speed: Double
    var name: String
}

/// Показатели разбора тренировки.
struct RunAnalysis {
    var repeats: [RunRepeat] = []
    var runSeconds: TimeInterval = 0
    /// Доля времени бега с пульсом в коридоре, 0…1.
    var inCorridor: Double?
    /// Рост отношения пульса к скорости во второй половине бега, доля.
    var drift: Double?
    var cadence: Double?
    var avgRunHR: Double?

    init(summary: TreadmillSummary, low: Int, high: Int) {
        repeats = Self.repeats(in: summary)
        runSeconds = repeats.reduce(0) { $0 + $1.duration }
        guard !repeats.isEmpty else { return }

        func isRun(_ t: TimeInterval) -> Bool {
            repeats.contains { t >= $0.start && t < $0.start + $0.duration }
        }

        let runHR = summary.hr.filter { isRun($0.t) }
        if !runHR.isEmpty {
            let inside = runHR.filter { $0.bpm >= Double(low) && $0.bpm <= Double(high) }
            inCorridor = Double(inside.count) / Double(runHR.count)
            avgRunHR = runHR.reduce(0.0) { $0 + $1.bpm } / Double(runHR.count)
        }

        drift = Self.drift(summary: summary, runHR: runHR, repeats: repeats, runSeconds: runSeconds)

        if let samples = summary.samples {
            var steps = 0
            var seconds = 0.0
            for rep in repeats {
                let inside = samples.filter { $0.t >= rep.start && $0.t <= rep.start + rep.duration && $0.s != nil }
                guard let first = inside.first, let last = inside.last,
                      let s0 = first.s, let s1 = last.s, last.t - first.t >= 20 else { continue }
                steps += s1 - s0
                seconds += last.t - first.t
            }
            if seconds >= 30 { cadence = Double(steps) / seconds * 60 }
        }
    }

    /// Отрезки бега: подряд идущие точки журнала с одним названием склеиваются (правка скорости на ходу).
    static func repeats(in summary: TreadmillSummary) -> [RunRepeat] {
        var result: [RunRepeat] = []
        var weighted = 0.0
        for (index, point) in summary.timeline.enumerated() {
            let end = index + 1 < summary.timeline.count ? summary.timeline[index + 1].t : summary.duration
            let length = max(0, end - point.t)
            let isRun: Bool
            if let kind = point.kind {
                isRun = kind == Segment.Kind.run.rawValue
            } else {
                isRun = point.name.lowercased().contains("бег")
            }
            guard isRun else { continue }
            if var last = result.last, abs(last.start + last.duration - point.t) < 0.5, last.name == point.name {
                weighted += point.speed * length
                last.duration += length
                if last.duration > 0 { last.speed = weighted / last.duration }
                result[result.count - 1] = last
            } else {
                weighted = point.speed * length
                result.append(RunRepeat(id: result.count + 1, start: point.t, duration: length,
                                        speed: point.speed, name: point.name))
            }
        }
        return result.filter { $0.duration >= 20 }
    }

    private static func drift(summary: TreadmillSummary, runHR: [HRPoint],
                              repeats: [RunRepeat], runSeconds: TimeInterval) -> Double? {
        guard runSeconds >= 600, runHR.count >= 20 else { return nil }
        // Скорость в момент t: из посекундной записи, иначе из журнала дорожки.
        func speed(at t: TimeInterval) -> Double? {
            if let samples = summary.samples, !samples.isEmpty {
                let index = min(samples.count - 1, max(0, Int(t.rounded())))
                if let v = RunMath.speed(samples, at: index, window: 30), v > 0.5 { return v }
            }
            if let rep = repeats.first(where: { t >= $0.start && t < $0.start + $0.duration }), rep.speed > 0 {
                return rep.speed / 3.6
            }
            return nil
        }
        var ratios: [Double] = []
        for point in runHR {
            if let v = speed(at: point.t) { ratios.append(point.bpm / v) }
        }
        guard ratios.count >= 20 else { return nil }
        let half = ratios.count / 2
        let first = ratios[..<half].reduce(0.0, +) / Double(half)
        let second = ratios[half...].reduce(0.0, +) / Double(ratios.count - half)
        guard first > 0 else { return nil }
        return second / first - 1
    }

    /// Совет на следующий раз по тому, как менялась длительность отрезков бега.
    func advice(high: Int) -> String? {
        let timed = repeats.filter { $0.speed > 0 }
        guard timed.count >= 3, let first = timed.first, let last = timed.last else { return nil }
        let topSpeed = timed.map(\.speed).max() ?? first.speed
        let fast = timed.filter { $0.speed >= topSpeed - 0.05 }
        let slow = timed.filter { $0.speed < topSpeed - 0.05 }
        if let fastFirst = fast.first, let fastLast = fast.last, fast.count >= 3,
           fastLast.duration < fastFirst.duration * 0.65,
           let best = slow.max(by: { $0.duration < $1.duration }), best.duration > fastLast.duration * 1.2 {
            return "Отрезки на \(topSpeed.short) км/ч укорачивались, а на \(best.speed.short) км/ч бег продержался \(formatClock(best.duration)). Начните бег сразу с \(best.speed.short) км/ч."
        }
        if last.duration < first.duration * 0.65 {
            let lower = max(topSpeed - 0.3, 4)
            return "К концу бег до \(high) уд/мин стал заметно короче. Попробуйте \(lower.short) км/ч, чтобы отрезки были ровнее."
        }
        if let share = inCorridor, share >= 0.85, last.duration >= first.duration * 0.9 {
            return "Отрезки ровные, пульс в коридоре. Можно прибавить 0,2 км/ч или удлинить блок на 5 минут."
        }
        return nil
    }
}
