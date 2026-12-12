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
/// Память весов (взвешивания без телефона рядом) читается по подключению: характеристика истории
/// 00002a2f-0000-3512-2118-0009af100700 в том же сервисе, записи в том же 13-байтном формате.
final class ScaleService: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    static let shared = ScaleService()

    @Published private(set) var status = "Весы не ищутся"
    @Published private(set) var liveWeight: Double?
    @Published private(set) var isScanning = false
    @Published private(set) var lastResult: ScaleResult?

    /// Что происходит с чтением памяти весов; nil — ещё не читали.
    @Published private(set) var historyStatus: String?
    @Published private(set) var isReadingHistory = false

    /// Вызывается на главном потоке, когда взвешивание завершено.
    var onResult: ((ScaleResult) -> Void)?
    /// Вызывается на главном потоке с записями из памяти весов (могут повторять уже сохранённые).
    var onHistory: (([ScaleResult]) -> Void)?

    private let service = CBUUID(string: "181B")
    private var central: CBCentralManager?
    private var sawLiveMeasurement = false
    private var pending: ScaleResult?
    private var pendingKey: String?
    // Память весов
    private let historyUUID = CBUUID(string: "00002A2F-0000-3512-2118-0009AF100700")
    private let currentTimeUUID = CBUUID(string: "2A2B")
    /// Последние увиденные весы — к ним подключаемся за памятью.
    private var scalePeripheral: CBPeripheral?
    private var historyPeripheral: CBPeripheral?
    private var historyCharacteristic: CBCharacteristic?
    private var historyRecords: [ScaleResult] = []
    private var historyCountAnnounced = false
    private var historySession = 0
    /// Прочитать память, как только весы появятся в эфире (кнопка «Прочитать память весов»).
    private var wantsHistory = false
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
        wantsHistory = false
        status = "Весы не ищутся"
    }

    /// Прочитать память весов: ждём, пока весы проснутся, и подключаемся к ним.
    func requestHistory() {
        guard !isReadingHistory else { return }
        wantsHistory = true
        historyStatus = "Коснитесь весов ногой, чтобы они включились…"
        start()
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
        scalePeripheral = peripheral
        if wantsHistory {
            wantsHistory = false
            connectForHistory()
            return
        }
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
        // Пока весы не уснули — забираем из их памяти взвешивания, сделанные без телефона.
        connectForHistory()
    }

    // MARK: - Память весов

    private func connectForHistory() {
        guard let central, central.state == .poweredOn, let peripheral = scalePeripheral,
              historyPeripheral == nil else { return }
        historySession += 1
        let session = historySession
        historyPeripheral = peripheral
        historyCharacteristic = nil
        historyRecords = []
        historyCountAnnounced = false
        isReadingHistory = true
        historyStatus = "Читаю память весов…"
        peripheral.delegate = self
        central.connect(peripheral)
        // Весы могут уснуть или не ответить — не ждём дольше 20 секунд.
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
            guard let self, self.historySession == session, self.historyPeripheral != nil else { return }
            self.finishHistory(failure: self.historyRecords.isEmpty ? "Весы не ответили — память не прочитана" : nil)
        }
    }

    private func finishHistory(failure: String? = nil) {
        guard let peripheral = historyPeripheral else { return }
        historyPeripheral = nil
        historyCharacteristic = nil
        isReadingHistory = false
        central?.cancelPeripheralConnection(peripheral)
        let records = historyRecords
        historyRecords = []
        if let failure {
            historyStatus = failure
        } else {
            historyStatus = records.isEmpty ? "В памяти весов нет записей" : "В памяти весов записей: \(records.count)"
            if !records.isEmpty { onHistory?(records) }
        }
    }

    /// Итог импорта — показывается под кнопкой.
    func reportHistoryImport(found: Int, added: Int) {
        historyStatus = added == 0
            ? "Память весов прочитана (\(found) зап.), новых взвешиваний нет"
            : "Из памяти весов добавлено взвешиваний: \(added)"
    }

    private func writeHistory(_ bytes: [UInt8]) {
        guard let peripheral = historyPeripheral, let characteristic = historyCharacteristic else { return }
        peripheral.writeValue(Data(bytes), for: characteristic, type: .withResponse)
    }

    /// Идентификатор «пользователя» для весов — случайный, один на установку.
    private var historyUserID: UInt16 {
        let key = "scale.historyUser"
        let stored = UserDefaults.standard.integer(forKey: key)
        if stored > 0 { return UInt16(stored) }
        let fresh = UInt16.random(in: 1...0xFFFE)
        UserDefaults.standard.set(Int(fresh), forKey: key)
        return fresh
    }

    /// Запрос записей: marker 0xFFFF — «с прошлого раза», 0x0000 — все.
    private func requestRecords(all: Bool) {
        let id = historyUserID
        let marker: UInt8 = all ? 0x00 : 0xFF
        writeHistory([0x01, 0x96, 0x8A, 0xBD, 0x62])                       // включить выдачу истории
        writeHistory([0x01, marker, marker, UInt8(id >> 8), UInt8(id & 0xFF)])
        writeHistory([0x02])                                               // начать передачу
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard peripheral === historyPeripheral else { return }
        peripheral.discoverServices([service])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard peripheral === historyPeripheral else { return }
        finishHistory(failure: "Не удалось подключиться к весам")
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard peripheral === historyPeripheral else { return }
        finishHistory(failure: historyRecords.isEmpty ? "Весы отключились — память не прочитана" : nil)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard peripheral === historyPeripheral else { return }
        guard let found = peripheral.services?.first(where: { $0.uuid == service }) else {
            finishHistory(failure: "Весы не отдают память измерений")
            return
        }
        peripheral.discoverCharacteristics([historyUUID, currentTimeUUID], for: found)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard peripheral === historyPeripheral else { return }
        let characteristics = service.characteristics ?? []
        guard let history = characteristics.first(where: { $0.uuid == historyUUID }) else {
            finishHistory(failure: "Весы не отдают память измерений")
            return
        }
        historyCharacteristic = history
        // Часы весов: по ним датируются записи в памяти, поэтому при каждом подключении сверяем их с телефоном.
        if let clock = characteristics.first(where: { $0.uuid == currentTimeUUID }) {
            let now = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: Date())
            let year = now.year ?? 2026
            let payload: [UInt8] = [UInt8(year & 0xFF), UInt8(year >> 8), UInt8(now.month ?? 1), UInt8(now.day ?? 1),
                                    UInt8(now.hour ?? 0), UInt8(now.minute ?? 0), UInt8(now.second ?? 0), 0x00, 0x00, 0x01]
            peripheral.writeValue(Data(payload), for: clock, type: .withResponse)
        }
        peripheral.setNotifyValue(true, for: history)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === historyPeripheral, characteristic.uuid == historyUUID else { return }
        guard error == nil, characteristic.isNotifying else {
            finishHistory(failure: "Весы не отдают память измерений")
            return
        }
        // Просим все записи, какие есть в памяти весов, а не только новые с прошлого раза.
        requestRecords(all: true)
        // Если прошивка на такой запрос не ответила — пробуем запрос «с прошлого раза».
        let session = historySession
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, self.historySession == session, self.historyPeripheral != nil,
                  !self.historyCountAnnounced, self.historyRecords.isEmpty else { return }
            self.requestRecords(all: false)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === historyPeripheral, characteristic.uuid == historyUUID,
              let data = characteristic.value, !data.isEmpty else { return }
        let bytes = [UInt8](data)
        if bytes.count == 1, bytes[0] == 0x03 {
            // Весы закончили передачу. Подтверждение (0x04) не отправляем: память на весах остаётся,
            // повторы отсекаются при сохранении.
            writeHistory([0x03])
            finishHistory()
            return
        }
        if bytes.count >= 6, bytes.count < 13, bytes[0] == 0x01 {
            historyCountAnnounced = true      // ответ с числом записей
            return
        }
        guard bytes.count % 13 == 0 else { return }
        for offset in stride(from: 0, to: bytes.count, by: 13) {
            if let record = Self.historyRecord(Array(bytes[offset..<offset + 13])) {
                historyRecords.append(record)
            }
        }
    }

    /// Запись из памяти весов (13 байт, как в рассылке): только устойчивый вес с правдоподобной датой.
    private static func historyRecord(_ bytes: [UInt8]) -> ScaleResult? {
        let unit = bytes[0]
        let flags = bytes[1]
        let stabilized = flags & (1 << 5) != 0
        let removed = flags & (1 << 7) != 0
        guard stabilized, !removed else { return nil }
        let raw = Double(UInt16(bytes[11]) | UInt16(bytes[12]) << 8)
        let isLbs = unit & 0x01 != 0
        let isCatty = flags & (1 << 6) != 0
        let weight = (isLbs ? raw * 0.01 * 0.453592 : isCatty ? raw * 0.01 / 2.0 : raw / 200.0).roundedTo50g
        guard weight > 10, weight < 300 else { return nil }

        var parts = DateComponents()
        parts.year = Int(bytes[2]) | Int(bytes[3]) << 8
        parts.month = Int(bytes[4])
        parts.day = Int(bytes[5])
        parts.hour = Int(bytes[6])
        parts.minute = Int(bytes[7])
        parts.second = Int(bytes[8])
        guard let date = Calendar.current.date(from: parts),
              date < Date().addingTimeInterval(3600),
              date > Date().addingTimeInterval(-3 * 365 * 86_400) else { return nil }

        let impedance = Double(UInt16(bytes[9]) | UInt16(bytes[10]) << 8)
        let hasImpedance = flags & (1 << 1) != 0 && impedance > 0 && impedance < 3000
        return ScaleResult(date: date, weight: weight, impedance: hasImpedance ? impedance : nil)
    }
}

/// Сохраняет взвешивание в базу и в «Здоровье».
@MainActor
enum ScaleImporter {
    static func start() {
        ScaleService.shared.onResult = { result in
            Task { @MainActor in save(result) }
        }
        ScaleService.shared.onHistory = { records in
            Task { @MainActor in
                let added = saveHistory(records)
                ScaleService.shared.reportHistoryImport(found: records.count, added: added)
            }
        }
    }

    /// Сохраняет записи из памяти весов; уже известные взвешивания пропускает. Возвращает число новых.
    static func saveHistory(_ records: [ScaleResult]) -> Int {
        let context = MainStore.shared.container.mainContext
        let height = Prefs.double(Prefs.heightCm, Prefs.defaultHeight)
        var existing = (try? context.fetch(FetchDescriptor<ScaleReading>())) ?? []
        var added = 0
        for record in records.sorted(by: { $0.date < $1.date }) {
            let composition = BodyComposition.estimate(weight: record.weight, impedance: record.impedance,
                                                       heightCm: height, male: Prefs.isMale)
            // То же взвешивание уже есть: совпал вес, а время расходится не больше чем на 15 минут
            // (живое взвешивание датируется часами телефона, запись в памяти — часами весов).
            if let twin = existing.first(where: {
                abs($0.weight - record.weight) < 0.06 && abs($0.date.timeIntervalSince(record.date)) < 15 * 60
            }) {
                if twin.impedance == nil, let impedance = record.impedance {
                    twin.impedance = impedance
                    twin.fatPercent = composition.fatPercent
                    twin.leanKg = composition.leanKg
                    twin.waterPercent = composition.waterPercent
                    twin.bmi = composition.bmi
                    HealthKitService.shared.saveScaleReading(date: twin.date, weight: twin.weight,
                                                             fatPercent: composition.fatPercent, leanKg: composition.leanKg,
                                                             includeWeight: false)
                }
                continue
            }
            let reading = ScaleReading(date: record.date, weight: record.weight)
            reading.impedance = record.impedance
            reading.fatPercent = composition.fatPercent
            reading.leanKg = composition.leanKg
            reading.waterPercent = composition.waterPercent
            reading.bmi = composition.bmi
            context.insert(reading)
            existing.append(reading)
            added += 1
            HealthKitService.shared.saveScaleReading(date: record.date, weight: record.weight,
                                                     fatPercent: composition.fatPercent, leanKg: composition.leanKg)
        }
        try? context.save()
        return added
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
