import Foundation

/// Высоты рельефа Польши из сервиса GUGiK (модель NMT, сетка 1 м).
/// Точки передаются в системе PL‑1992 (EPSG:2180). За пределами Польши сервис возвращает нули — такие точки отбрасываются.
enum ElevationService {
    enum Failure: LocalizedError {
        case noCoordinates
        case badResponse
        case outsideCoverage

        var errorDescription: String? {
            switch self {
            case .noCoordinates: return "В записи нет координат GPS."
            case .badResponse: return "Сервис высот GUGiK ответил не так, как ожидалось."
            case .outsideCoverage: return "Сервис высот не вернул данных: возможно, маршрут за пределами Польши."
            }
        }
    }

    private static let endpoint = "https://services.gugik.gov.pl/nmt/?request=GetHByPointList&list="
    /// Шаг точек по пути, м: модель подробнее не нужна, а запросов меньше.
    private static let stepMeters = 5.0
    private static let pointsPerRequest = 200

    /// WGS84 → PL‑1992: `north` и `east` в метрах (поперечная проекция Меркатора, GRS80, осевой меридиан 19°).
    static func puwg1992(lat: Double, lon: Double) -> (north: Double, east: Double) {
        let a: Double = 6378137.0
        let f: Double = 1.0 / 298.257222101
        let e2: Double = f * (2.0 - f)
        let ep2: Double = e2 / (1.0 - e2)
        let e4: Double = e2 * e2
        let e6: Double = e4 * e2
        let phi: Double = lat * Double.pi / 180.0
        let lam: Double = (lon - 19.0) * Double.pi / 180.0
        let sinPhi: Double = sin(phi)
        let cosPhi: Double = cos(phi)
        let tanPhi: Double = tan(phi)
        let n: Double = a / sqrt(1.0 - e2 * sinPhi * sinPhi)
        let t: Double = tanPhi * tanPhi
        let c: Double = ep2 * cosPhi * cosPhi
        let A: Double = lam * cosPhi
        let A2: Double = A * A
        let A3: Double = A2 * A
        let A4: Double = A3 * A
        let A5: Double = A4 * A
        let A6: Double = A5 * A

        // Длина дуги меридиана.
        var m0: Double = 1.0 - e2 / 4.0
        m0 -= 3.0 * e4 / 64.0
        m0 -= 5.0 * e6 / 256.0
        var m2: Double = 3.0 * e2 / 8.0
        m2 += 3.0 * e4 / 32.0
        m2 += 45.0 * e6 / 1024.0
        let m4: Double = 15.0 * e4 / 256.0 + 45.0 * e6 / 1024.0
        let m6: Double = 35.0 * e6 / 3072.0
        var arc: Double = m0 * phi
        arc -= m2 * sin(2.0 * phi)
        arc += m4 * sin(4.0 * phi)
        arc -= m6 * sin(6.0 * phi)
        let M: Double = a * arc

        let k0: Double = 0.9993
        let eastTerm3: Double = (1.0 - t + c) * A3 / 6.0
        var e5: Double = 5.0 - 18.0 * t
        e5 += t * t
        e5 += 72.0 * c
        e5 -= 58.0 * ep2
        let eastTerm5: Double = e5 * A5 / 120.0
        let east: Double = 500000.0 + k0 * n * (A + eastTerm3 + eastTerm5)

        var n4: Double = 5.0 - t
        n4 += 9.0 * c
        n4 += 4.0 * c * c
        let northTerm4: Double = n4 * A4 / 24.0
        var n6: Double = 61.0 - 58.0 * t
        n6 += t * t
        n6 += 600.0 * c
        n6 -= 330.0 * ep2
        let northTerm6: Double = n6 * A6 / 720.0
        let series: Double = A2 / 2.0 + northTerm4 + northTerm6
        let north: Double = -5300000.0 + k0 * (M + n * tanPhi * series)
        return (north, east)
    }

    /// Заполняет высоту карты `m` в посекундной записи: точки берутся через каждые 5 м пути,
    /// между ними высота интерполируется по пути.
    static func fillMapHeights(_ samples: [RunSample]) async throws -> [RunSample] {
        // Опорные точки: индекс записи и её путь.
        var anchors: [Int] = []
        var lastD = -Double.infinity
        for (index, sample) in samples.enumerated() {
            guard sample.lat != nil, sample.lon != nil, let d = sample.d else { continue }
            if d - lastD >= stepMeters {
                anchors.append(index)
                lastD = d
            }
        }
        guard anchors.count >= 2 else { throw Failure.noCoordinates }

        var heights: [Double?] = []
        var start = 0
        while start < anchors.count {
            let end = min(start + pointsPerRequest, anchors.count)
            let chunk = Array(anchors[start..<end])
            let part = try await request(chunk.map { samples[$0] })
            heights.append(contentsOf: part)
            start = end
        }
        guard heights.contains(where: { $0 != nil }) else { throw Failure.outsideCoverage }

        var result = samples
        for index in result.indices { result[index].m = nil }
        // Линейная интерполяция по пути между опорными точками с известной высотой.
        var known: [(index: Int, d: Double, h: Double)] = []
        for (position, index) in anchors.enumerated() {
            if let h = heights[position], let d = samples[index].d {
                known.append((index, d, h))
            }
        }
        guard known.count >= 2 else { throw Failure.outsideCoverage }
        var segment = 0
        for index in result.indices {
            guard let d = samples[index].d, index >= known[0].index, index <= known[known.count - 1].index else { continue }
            while segment < known.count - 2, index > known[segment + 1].index { segment += 1 }
            let left = known[segment]
            let right = known[segment + 1]
            let span = right.d - left.d
            let share = span > 0 ? min(max((d - left.d) / span, 0), 1) : 0
            let h = left.h + (right.h - left.h) * share
            result[index].m = (h * 100).rounded() / 100
        }
        return result
    }

    private static func request(_ points: [RunSample]) async throws -> [Double?] {
        var parts: [String] = []
        for point in points {
            guard let lat = point.lat, let lon = point.lon else { continue }
            let xy = puwg1992(lat: lat, lon: lon)
            parts.append(String(format: "%.2f%%20%.2f", xy.north, xy.east))
        }
        guard !parts.isEmpty, let url = URL(string: endpoint + parts.joined(separator: ",")) else {
            throw Failure.badResponse
        }
        var attempt = 0
        while true {
            attempt += 1
            let (data, response) = try await URLSession.shared.data(from: url)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let text = String(data: data, encoding: .utf8) else { throw Failure.badResponse }
            let lowered = text.lowercased()
            if lowered.contains("error") || lowered.contains("warning") { throw Failure.badResponse }
            // Ответ: «север восток высота» через запятую, по одной записи на точку.
            let records = text.split(separator: ",")
            guard records.count == parts.count else { throw Failure.badResponse }
            let values: [Double?] = records.map { record in
                guard let last = record.split(separator: " ").last,
                      let h = Double(last.trimmingCharacters(in: .whitespacesAndNewlines)), h != 0 else { return nil }
                return h
            }
            // Сервис иногда отдаёт одни нули под нагрузкой — одна повторная попытка через пару секунд.
            if values.contains(where: { $0 != nil }) || attempt >= 2 { return values }
            try await Task.sleep(nanoseconds: 2_000_000_000)
        }
    }
}
