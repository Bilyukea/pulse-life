import Foundation
import CoreBluetooth
import SwiftData

/// Результат взвешивания с весов.
struct ScaleResult {
    var date: Date
    var weight: Double
    var impedance: Double?
}

/// Состав тела по весу, росту и импедансу.
/// Сухая масса — по уравнению NHANES III (Chumlea/Sun): мужчины −10,678 + 0,262·вес + 0,652·рост²/R + 0,015·R,
/// женщины −9,529 + 0,168·вес + 0,696·рост²/R + 0,016·R (рост в см, R в омах).
/// Весы меряют импеданс «стопа–стопа», а уравнение выведено для «рука–нога», поэтому результат — оценка.
struct BodyComposition {
    var fatPercent: Double?
    var leanKg: Double?
    var waterPercent: Double?
    var bmi: Double?

    static func estimate(weight: Double, impedance: Double?, heightCm: Double, male: Bool) -> BodyComposition {
        var result = BodyComposition()
        if heightCm > 100 {
            let meters = heightCm / 100
            result.bmi = weight / (meters * meters)
        }
        guard let r = impedance, r > 100, heightCm > 100, weight > 20 else { return result }
        let h2r = heightCm * heightCm / r
        let lean = male
            ? -10.678 + 0.262 * weight + 0.652 * h2r + 0.015 * r
            : -9.529 + 0.168 * weight + 0.696 * h2r + 0.016 * r
        guard lean > 0, lean < weight else { return result }
        let fat = min(max((weight - lean) / weight * 100, 3), 60)
        result.fatPercent = fat
        result.leanKg = weight * (1 - fat / 100)
        // В сухой массе около 73 % воды.
        result.waterPercent = (result.leanKg ?? 0) * 0.73 / weight * 100
        return result
    }
}

/// Весы Xiaomi Mi Body Composition Scale 2 (XMTZC05HM): читаем рассылку по Bluetooth без подключения
/// и без Zepp Life. Данные — сервис 0x181B, 13 байт: [0] единицы, [1] флаги, [2…8] дата,
/// [9…10] импеданс, [11…12] вес (little-endian).
final class ScaleService: NSObject, ObservableObject, CBCentralManagerDelegate {
    static let shared = ScaleService()

    @Published private(set) var status = "Весы не ищутся"
    @Published private(set) var liveWeight: Double?
    @Published private(set) var isScanning = false
    @Published private(set) var lastResult: ScaleResult?

    /// Вызывается на главном потоке, когда взвешивание завершено.
    var onResult: ((ScaleResult) -> Void)?

    private let service = CBUUID(string: "181B")
    private var central: CBCentralManager?
    private var sawLiveMeasurement = false
    private var pending: ScaleResult?
    private var pendingKey: String?
    private var lastSavedKey: String? {
        get { UserDefaults.standard.string(forKey: "scale.lastKey") }
        set { UserDefaults.standard.set(newValue, forKey: "scale.lastKey") }
    }

    func start() {
        sawLiveMeasurement = false
        liveWeight = nil
        if let central {
            if central.state == .poweredOn { scan() }
        } else {
            central = CBCentralManager(delegate: self, queue: .main)
        }
    }

    func stop() {
        central?.stopScan()
        isScanning = false
        status = "Весы не ищутся"
    }

    private func scan() {
        central?.scanForPeripherals(withServices: [service],
                                   options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        isScanning = true
        status = "Встаньте на весы босиком"
    }

    // MARK: - CBCentralManagerDelegate

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn: scan()
        case .poweredOff: status = "Bluetooth выключен"
        case .unauthorized: status = "Нет доступа к Bluetooth: Настройки → Pulse Life → Bluetooth"
        case .unsupported: status = "Bluetooth не поддерживается"
        default: status = "Bluetooth недоступен"
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard let serviceData = advertisementData[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data],
              let data = serviceData[service], data.count >= 13 else { return }
        handle([UInt8](data))
    }

    private func handle(_ bytes: [UInt8]) {
        let unit = bytes[0]
        let flags = bytes[1]
        let raw = Double(UInt16(bytes[11]) | UInt16(bytes[12]) << 8)
        // Весы считают с шагом 5 г; храним и показываем вес с точностью 50 г.
        let weight = (unit == 0x03 ? raw * 0.01 * 0.453592 : raw * 0.01 / 2.0).roundedTo50g
        let hasImpedance = flags & (1 << 1) != 0
        let stabilized = flags & (1 << 5) != 0
        let removed = flags & (1 << 7) != 0
        let impedance = Double(UInt16(bytes[9]) | UInt16(bytes[10]) << 8)
        let key = bytes[2...8].map { String($0) }.joined(separator: "-") + "-\(Int(raw))"

        if !removed, weight > 10 {
            liveWeight = weight
            if !stabilized { sawLiveMeasurement = true }
        }
        // Пока не видели живого взвешивания — весы рассылают прошлый результат, его не берём.
        guard sawLiveMeasurement, stabilized, !removed, weight > 10, key != lastSavedKey else {
            if removed, pending != nil { finishPending() }
            return
        }
        if hasImpedance, impedance > 0, impedance < 3000 {
            finish(ScaleResult(date: Date(), weight: weight, impedance: impedance), key: key)
        } else if pendingKey != key {
            // Импеданс приходит через пару секунд после веса; если не придёт — сохраним только вес.
            pending = ScaleResult(date: Date(), weight: weight, impedance: nil)
            pendingKey = key
            status = "Стойте спокойно — измеряю состав тела…"
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
                guard let self, self.pendingKey == key else { return }
                self.finishPending()
            }
        }
    }

    private func finishPending() {
        guard let pending, let pendingKey else { return }
        finish(pending, key: pendingKey)
    }

    private func finish(_ result: ScaleResult, key: String) {
        pending = nil
        pendingKey = nil
        lastSavedKey = key
        sawLiveMeasurement = false
        lastResult = result
        status = "Готово: \(result.weight.bodyMassText)"
        onResult?(result)
    }
}

/// Сохраняет взвешивание в базу и в «Здоровье».
@MainActor
enum ScaleImporter {
    static func start() {
        ScaleService.shared.onResult = { result in
            Task { @MainActor in save(result) }
        }
    }

    static func save(_ result: ScaleResult) {
        let height = Prefs.double(Prefs.heightCm, Prefs.defaultHeight)
        let composition = BodyComposition.estimate(weight: result.weight, impedance: result.impedance,
                                                   heightCm: height, male: Prefs.isMale)
        let context = MainStore.shared.container.mainContext
        // Защита от двойной записи одного взвешивания (весы повторяют рассылку результата).
        let since = result.date.addingTimeInterval(-120)
        let recent = (try? context.fetch(FetchDescriptor<ScaleReading>(predicate: #Predicate { $0.date >= since }))) ?? []
        if let twin = recent.first(where: { abs($0.weight - result.weight) < 0.06 }) {
            if twin.impedance == nil, let impedance = result.impedance {
                // Пришёл тот же вес, но уже с импедансом — дополняем запись, а не создаём новую.
                let better = BodyComposition.estimate(weight: result.weight, impedance: impedance,
                                                      heightCm: height, male: Prefs.isMale)
                twin.impedance = impedance
                twin.fatPercent = better.fatPercent
                twin.leanKg = better.leanKg
                twin.waterPercent = better.waterPercent
                twin.bmi = better.bmi
                try? context.save()
                // Вес в «Здоровье» уже записан — добавляем только состав тела.
                HealthKitService.shared.saveScaleReading(date: twin.date, weight: twin.weight,
                                                         fatPercent: better.fatPercent, leanKg: better.leanKg,
                                                         includeWeight: false)
            }
            return
        }
        let reading = ScaleReading(date: result.date, weight: result.weight)
        reading.impedance = result.impedance
        reading.fatPercent = composition.fatPercent
        reading.leanKg = composition.leanKg
        reading.waterPercent = composition.waterPercent
        reading.bmi = composition.bmi
        context.insert(reading)
        try? context.save()
        HealthKitService.shared.saveScaleReading(date: result.date, weight: result.weight,
                                                 fatPercent: composition.fatPercent, leanKg: composition.leanKg)
    }
}
