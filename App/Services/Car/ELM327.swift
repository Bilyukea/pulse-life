import Foundation

/// Стандартные параметры OBD2 (режим 01), которые читает журнал поездок.
enum OBDPid: String, CaseIterable, Identifiable {
    case speed = "0D"
    case rpm = "0C"
    case maf = "10"
    case coolant = "05"
    case fuelLevel = "2F"
    case runTime = "1F"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .speed: return "Скорость"
        case .rpm: return "Обороты двигателя"
        case .maf: return "Массовый расход воздуха"
        case .coolant: return "Температура охлаждающей жидкости"
        case .fuelLevel: return "Уровень топлива"
        case .runTime: return "Время работы двигателя"
        }
    }

    var unit: String {
        switch self {
        case .speed: return "км/ч"
        case .rpm: return "об/мин"
        case .maf: return "г/с"
        case .coolant: return "°C"
        case .fuelLevel: return "%"
        case .runTime: return "с"
        }
    }

    /// Номер параметра (0x0D → 13).
    var number: Int { Int(rawValue, radix: 16) ?? 0 }

    /// Быстрые параметры опрашиваются каждую секунду, медленные — по очереди раз в несколько секунд.
    var isFast: Bool { self == .speed || self == .rpm || self == .maf }

    /// Без скорости и оборотов поездку не записать — их нельзя выключить.
    var isRequired: Bool { self == .speed || self == .rpm }

    /// Значение из байтов данных ответа (без «41 xx»).
    func decode(_ bytes: [UInt8]) -> Double? {
        func a() -> Double? { bytes.count >= 1 ? Double(bytes[0]) : nil }
        func ab() -> Double? { bytes.count >= 2 ? Double(bytes[0]) * 256 + Double(bytes[1]) : nil }
        switch self {
        case .speed: return a()
        case .rpm: return ab().map { $0 / 4 }
        case .maf: return ab().map { $0 / 100 }
        case .coolant: return a().map { $0 - 40 }
        case .fuelLevel: return a().map { $0 * 100 / 255 }
        case .runTime: return ab()
        }
    }
}

/// Разбор ответов адаптера ELM327 и расчёты по ним.
enum ELM {
    /// Строки ответа без пробелов, приглашения «>» и пустых строк.
    static func lines(_ raw: String) -> [String] {
        raw.replacingOccurrences(of: ">", with: "")
            .components(separatedBy: CharacterSet(charactersIn: "\r\n"))
            .map { $0.replacingOccurrences(of: " ", with: "").uppercased() }
            .filter { !$0.isEmpty }
    }

    /// Адаптер ответил, но данных от машины нет (зажигание выключено, параметр не поддерживается).
    static func isNoData(_ raw: String) -> Bool {
        let text = raw.uppercased()
        return ["NO DATA", "NODATA", "UNABLE TO CONNECT", "UNABLETOCONNECT", "CAN ERROR", "CANERROR",
                "BUS INIT", "BUSINIT", "STOPPED", "ERROR", "?"].contains { text.contains($0) }
    }

    /// Байты данных из ответа на запрос режима 01: все строки вида «41 <pid> …» (отвечать могут
    /// несколько блоков машины).
    static func payloads(_ raw: String, pid: String) -> [[UInt8]] {
        let marker = "41" + pid.uppercased()
        return lines(raw).compactMap { line in
            guard let range = line.range(of: marker) else { return nil }
            let bytes = hexBytes(String(line[range.upperBound...]))
            return bytes.isEmpty ? nil : bytes
        }
    }

    static func value(_ raw: String, pid: OBDPid) -> Double? {
        payloads(raw, pid: pid.rawValue).lazy.compactMap { pid.decode($0) }.first
    }

    static func hexBytes(_ text: String) -> [UInt8] {
        var bytes: [UInt8] = []
        var index = text.startIndex
        while let next = text.index(index, offsetBy: 2, limitedBy: text.endIndex) {
            guard let byte = UInt8(text[index..<next], radix: 16) else { break }
            bytes.append(byte)
            index = next
        }
        return bytes
    }

    /// Номера поддерживаемых параметров из ответа на «01 00», «01 20», «01 40»…
    /// base — номер запроса (0x00, 0x20…): бит 7 первого байта — параметр base + 1.
    static func supported(_ raw: String, base: Int) -> Set<Int> {
        var result: Set<Int> = []
        let pid = String(format: "%02X", base)
        for bytes in payloads(raw, pid: pid) {
            for (byteIndex, byte) in bytes.prefix(4).enumerated() {
                for bit in 0..<8 where byte & (0x80 >> UInt8(bit)) != 0 {
                    result.insert(base + byteIndex * 8 + bit + 1)
                }
            }
        }
        return result
    }

    // Оценка расхода бензина по массовому расходу воздуха.
    /// Соотношение воздуха к топливу (стехиометрия для бензина).
    static let airFuelRatio = 14.7
    /// Плотность бензина, г/л.
    static let petrolDensity = 745.0

    /// Литры топлива за dt секунд при расходе воздуха maf г/с.
    static func fuelLiters(maf: Double, seconds dt: Double) -> Double {
        maf / airFuelRatio / petrolDensity * dt
    }
}
