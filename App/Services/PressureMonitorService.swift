import Foundation
import CoreBluetooth
import SwiftData

/// Один замер давления, полученный с тонометра или введённый вручную.
struct PressureSample: Identifiable {
    let id = UUID()
    /// Время замера: по часам тонометра, а если они не выставлены — время получения.
    var date: Date
    /// Время по часам тонометра, как оно пришло в записи; nil — тонометр время не прислал.
    var deviceDate: Date?
    var systolic: Double
    var diastolic: Double
    var pulse: Double?
    var irregularPulse = false
    /// Тонометр отметил движение во время замера.
    var bodyMovement = false
    /// Замер взят из «Здоровья» (его записал туда OMRON connect), а не получен по Bluetooth напрямую.
    var fromHealth = false

    var text: String {
        let pressure = "\(Int(systolic.rounded()))/\(Int(diastolic.rounded()))"
        guard let pulse else { return pressure }
        return "\(pressure) · пульс \(Int(pulse.rounded()))"
    }
}

/// Среднее по серии замеров.
struct PressureAverage {
    var date: Date
    var systolic: Double
    var diastolic: Double
    var pulse: Double?
    var count: Int
    var irregularPulse: Bool
    var details: String

    init?(_ samples: [PressureSample]) {
        guard !samples.isEmpty else { return nil }
        let n = Double(samples.count)
        let pulses = samples.compactMap(\.pulse)
        date = samples.map(\.date).max() ?? Date()
        systolic = (samples.reduce(0) { $0 + $1.systolic } / n).rounded()
        diastolic = (samples.reduce(0) { $0 + $1.diastolic } / n).rounded()
        pulse = pulses.isEmpty ? nil : (pulses.reduce(0, +) / Double(pulses.count)).rounded()
        count = samples.count
        irregularPulse = samples.contains { $0.irregularPulse }
        details = samples.map { sample in
            var parts = [String(Int(sample.systolic.rounded())), String(Int(sample.diastolic.rounded()))]
            if let pulse = sample.pulse { parts.append(String(Int(pulse.rounded()))) }
            return parts.joined(separator: "/")
        }.joined(separator: ";")
    }

    var text: String {
        let pressure = "\(Int(systolic))/\(Int(diastolic))"
        guard let pulse else { return pressure }
        return "\(pressure) · пульс \(Int(pulse))"
    }
}

/// Откуда приходят замеры серии.
enum PressureSource: String {
    /// Из «Здоровья»: тонометр синхронизируется с OMRON connect, а тот пишет давление в «Здоровье».
    /// Единственный путь для моделей с шифрованным обменом (M2+ Connect, HEM-7188T1).
    case health
    /// Напрямую по Bluetooth, стандартный профиль Blood Pressure.
    case bluetooth
    /// Напрямую по фирменному шифрованному протоколу Omron (M2+ Connect / X2+ Connect, HEM-7188T1).
    /// Нужно один раз сопрячь тонометр с приложением — см. `OmronSecureClient`.
    case direct

    static let key = "pressure.source"
    static var current: PressureSource {
        PressureSource(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .health
    }
}

/// Тонометр Omron. Два источника замеров (см. `PressureSource`); напрямую по Bluetooth —
/// стандартный профиль Blood Pressure (сервис 0x1810).
/// Тонометр сам включает Bluetooth после замера, отдаёт результат (характеристика 0x2A35, indicate)
/// и отключается. Запустить замер по Bluetooth нельзя: в профиле нет такой команды, накачка
/// начинается только кнопкой START на тонометре.
/// Серия: три замера подряд с паузой в минуту, в базу сохраняется их среднее.
final class PressureMonitorService: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    static let shared = PressureMonitorService()

    /// Сколько замеров в серии.
    static let seriesSize = 3
    /// Пауза между замерами серии, секунд.
    static let restSeconds: TimeInterval = 60

    @Published private(set) var status = "Тонометр не подключён"
    @Published private(set) var isListening = false
    @Published private(set) var isSeriesActive = false
    /// Замеры текущей серии.
    @Published private(set) var series: [PressureSample] = []
    /// Когда можно делать следующий замер серии.
    @Published private(set) var nextMeasurementAt: Date?
    /// Итог последней завершённой серии — показывается на экране до следующей.
    @Published private(set) var lastAverage: PressureAverage?
    @Published private(set) var deviceName: String? = UserDefaults.standard.string(forKey: "pressure.deviceName")
    /// Тонометр сопряжён с приложением по шифрованному протоколу (ключ лежит в связке ключей).
    @Published private(set) var isDirectPaired = OmronCredential.key != nil
    /// Идёт сопряжение по шифрованному протоколу.
    @Published private(set) var isPairing = false

    /// Вызывается на главном потоке с замерами завершённой серии.
    var onSeries: (([PressureSample]) -> Void)?
    /// Вызывается на главном потоке с записями из памяти тонометра, сделанными вне серии.
    var onStored: (([PressureSample]) -> Void)?

    private let pressureService = CBUUID(string: "1810")
    private let measurementUUID = CBUUID(string: "2A35")
    private let timeService = CBUUID(string: "1805")
    private let currentTimeUUID = CBUUID(string: "2A2B")

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var measurementCharacteristic: CBCharacteristic?
    private var timeCharacteristic: CBCharacteristic?
    private var pendingDiscoveries = 0
    private var batch: [PressureSample] = []
    /// Номер подключения: по нему отложенные проверки узнают, что подключение уже другое.
    private var connectionToken = 0
    private var quietToken = 0
    private var seriesStart: Date?
    private var lastBatchAt = Date.distantPast
    private var activeSource = PressureSource.health
    /// Замеры старше этой границы в серию не берутся.
    private var windowStart = Date.distantPast
    private var pollTimer: Timer?
    private var isPolling = false
    /// Замеры из «Здоровья», убранные из серии вручную, — чтобы следующий опрос не вернул их обратно.
    private var dismissed: Set<Date> = []
    /// Подключение по шифрованному протоколу; создаётся при первом обращении, работает на главном потоке.
    private var direct: OmronSecureClient?

    // MARK: - Управление

    /// Начать серию из трёх замеров. `lastSaved` — время последнего сохранённого измерения:
    /// замеры не новее него в серию из «Здоровья» не попадают.
    func startSeries(after lastSaved: Date? = nil) {
        let now = Date()
        series = []
        dismissed = []
        lastAverage = nil
        nextMeasurementAt = nil
        seriesStart = now
        activeSource = PressureSource.current
        isSeriesActive = true
        if activeSource == .health || activeSource == .direct {
            // Берём и замеры, сделанные за четверть часа до нажатия кнопки.
            var from = now.addingTimeInterval(-15 * 60)
            if let lastSaved, lastSaved >= from { from = lastSaved.addingTimeInterval(1) }
            windowStart = from
            isListening = true
            status = prompt
            if activeSource == .health { startPolling() } else { startDirect(.read) }
        } else {
            windowStart = now.addingTimeInterval(-120)
            listen()
        }
    }

    /// Усреднить то, что уже измерено, не дожидаясь всех трёх замеров.
    func finishSeries() {
        guard isSeriesActive, !series.isEmpty else { return }
        let done = series
        isSeriesActive = false
        seriesStart = nil
        nextMeasurementAt = nil
        lastAverage = PressureAverage(done)
        series = []
        stopListening()
        if let average = lastAverage {
            status = done.count > 1 ? "Готово: среднее по \(done.count) замерам — \(average.text)"
                                    : "Готово: \(average.text)"
        }
        onSeries?(done)
    }

    func cancelSeries() {
        isSeriesActive = false
        seriesStart = nil
        nextMeasurementAt = nil
        series = []
        stopListening()
        status = "Серия отменена"
    }

    /// Забрать из памяти тонометра замеры, сделанные без телефона (без серии).
    func readMemory() {
        guard !isSeriesActive, !isPairing else { return }
        activeSource = PressureSource.current
        if activeSource == .direct {
            isListening = true
            status = "Жду тонометр: нажмите на нём кнопку Bluetooth или сделайте замер"
            startDirect(.read)
        } else {
            listen()
        }
    }

    func stop() {
        if isSeriesActive { cancelSeries() } else { stopListening(); status = "Тонометр не подключён" }
    }

    // MARK: - Шифрованный протокол Omron (M2+ Connect)

    private static let pairedAtKey = "omron.secure.pairedAt"

    /// Сопрячь тонометр с приложением. Тонометр должен быть в режиме «P».
    func pairDirect() {
        guard !isSeriesActive, !isPairing else { return }
        stopListening()
        isPairing = true
        isListening = true
        status = "Удерживайте кнопку Bluetooth на тонометре, пока не замигает «P»"
        startDirect(.pair)
    }

    /// Забыть ключ сопряжения. В самом тонометре при этом ничего не меняется.
    func forgetDirect() {
        stopListening()
        OmronCredential.forget()
        isDirectPaired = false
        status = "Сопряжение забыто"
    }

    private func startDirect(_ mode: OmronSecureClient.Mode) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let client = self.direct ?? self.makeDirect()
            client.start(mode)
        }
    }

    private func stopDirect() {
        Task { @MainActor [weak self] in self?.direct?.stop() }
    }

    @MainActor
    private func makeDirect() -> OmronSecureClient {
        let client = OmronSecureClient()
        client.onStatus = { [weak self] text in self?.status = text }
        client.onFailure = { [weak self] text in
            guard let self else { return }
            self.status = text
            if self.isPairing {
                self.isPairing = false
                self.isListening = false
            }
        }
        client.onPaired = { [weak self] in
            guard let self else { return }
            self.isPairing = false
            self.isListening = false
            self.isDirectPaired = true
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.pairedAtKey)
            self.status = "Тонометр сопряжён. Нажмите на нём START/STOP, чтобы выйти из режима «P»"
        }
        client.onRecords = { [weak self] records in self?.acceptDirect(records) }
        direct = client
        return client
    }

    /// Память тонометра после очередного подключения: всегда все записи, поэтому отбираем сами.
    private func acceptDirect(_ records: [PressureSample]) {
        // Замеры, сделанные до сопряжения с Pulse Life, не берём: их уже забрал OMRON connect,
        // а часы тонометра до сопряжения могли идти неверно.
        let pairedAt = Date(timeIntervalSince1970: UserDefaults.standard.double(forKey: Self.pairedAtKey))
        let usable = records.filter { record in
            guard let date = record.deviceDate, date >= pairedAt else { return false }
            return !dismissed.contains(date)
        }
        if usable.isEmpty {
            if !isSeriesActive {
                status = "В памяти тонометра замеров нет"
                stopListening()
            }
            return
        }
        accept(usable)
        // Вне серии хватает одного чтения памяти.
        if !isSeriesActive, isListening { stopListening() }
    }

    /// Замер, введённый вручную, — если тонометр не передал результат.
    func addManual(systolic: Double, diastolic: Double, pulse: Double?) {
        guard isSeriesActive else { return }
        accept([PressureSample(date: Date(), deviceDate: nil, systolic: systolic, diastolic: diastolic, pulse: pulse)])
    }

    func removeFromSeries(_ id: UUID) {
        if let date = series.first(where: { $0.id == id })?.deviceDate { dismissed.insert(date) }
        series.removeAll { $0.id == id }
        if series.isEmpty { nextMeasurementAt = nil }
        if isSeriesActive { status = prompt }
    }

    private var prompt: String {
        guard activeSource == .health else {
            return "Замер \(min(series.count + 1, Self.seriesSize)) из \(Self.seriesSize): нажмите START на тонометре"
        }
        return series.isEmpty
            ? "Сделайте \(Self.seriesSize) замера с паузой в минуту, затем откройте OMRON connect — он передаст их в «Здоровье»"
            : "Получено \(series.count) из \(Self.seriesSize). Сделайте следующий замер и снова откройте OMRON connect"
    }

    // MARK: - Замеры из «Здоровья»

    private func startPolling() {
        pollTimer?.invalidate()
        pollHealth()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in
            self?.pollHealth()
        }
    }

    /// Забирает из «Здоровья» замеры других приложений, появившиеся в окне серии.
    private func pollHealth() {
        guard isSeriesActive, activeSource == .health, !isPolling else { return }
        isPolling = true
        let from = windowStart
        Task { @MainActor [weak self] in
            let found = await HealthKitService.shared.externalBloodPressure(since: from)
            guard let self else { return }
            self.isPolling = false
            guard self.isSeriesActive, self.activeSource == .health else { return }
            let fresh = found.filter { sample in
                guard let date = sample.deviceDate, !self.dismissed.contains(date) else { return false }
                return !self.series.contains { $0.deviceDate == date }
            }
            if !fresh.isEmpty { self.accept(fresh) }
        }
    }

    private func listen() {
        isListening = true
        if let central {
            if central.state == .poweredOn { scan() } else { centralManagerDidUpdateState(central) }
        } else {
            central = CBCentralManager(delegate: self, queue: .main)
        }
    }

    private func scan() {
        guard let central, central.state == .poweredOn else { return }
        isListening = true
        status = isSeriesActive ? prompt : "Жду тонометр: нажмите на нём кнопку Bluetooth или сделайте замер"
        guard peripheral == nil else { return }
        // Тонометр виден в эфире только пока передаёт данные, поэтому слушаем всё время работы экрана.
        startScan()
    }

    /// Повторы включены: тонометр выходит в эфир заново после каждого замера.
    private func startScan() {
        central?.scanForPeripherals(withServices: nil,
                                    options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
    }

    private func stopListening() {
        isListening = false
        isPairing = false
        stopDirect()
        pollTimer?.invalidate()
        pollTimer = nil
        central?.stopScan()
        connectionToken += 1
        if let peripheral {
            self.peripheral = nil
            central?.cancelPeripheralConnection(peripheral)
        }
        batch = []
    }

    // MARK: - CBCentralManagerDelegate

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            if isListening || isSeriesActive { scan() }
        case .poweredOff: status = "Bluetooth выключен"
        case .unauthorized: status = "Нет доступа к Bluetooth: Настройки → Pulse Life → Bluetooth"
        case .unsupported: status = "Bluetooth не поддерживается"
        default: status = "Bluetooth недоступен"
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard self.peripheral == nil, Date().timeIntervalSince(lastBatchAt) > 5 else { return }
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? ""
        let services = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []
        // Тонометры Omron называются «BLEsmart_…»; остальные узнаём по сервису давления.
        guard services.contains(pressureService) || name.lowercased().hasPrefix("blesmart") else { return }

        central.stopScan()
        connectionToken += 1
        let token = connectionToken
        self.peripheral = peripheral
        measurementCharacteristic = nil
        timeCharacteristic = nil
        batch = []
        peripheral.delegate = self
        if !name.isEmpty {
            deviceName = name
            UserDefaults.standard.set(name, forKey: "pressure.deviceName")
        }
        status = "Тонометр найден, подключаюсь…"
        central.connect(peripheral)
        // Тонометр может уснуть раньше, чем отдаст данные, — не ждём дольше 30 секунд.
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
            guard let self, self.connectionToken == token, self.peripheral != nil else { return }
            self.finishBatch(failure: self.batch.isEmpty ? "Тонометр не ответил — попробуйте ещё раз" : nil)
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard peripheral === self.peripheral else { return }
        status = "Получаю данные с тонометра…"
        peripheral.discoverServices([pressureService, timeService])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard peripheral === self.peripheral else { return }
        finishBatch(failure: "Не удалось подключиться к тонометру")
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard peripheral === self.peripheral else { return }
        // Отключение после передачи — штатное завершение: тонометр сам рвёт связь.
        finishBatch(failure: batch.isEmpty ? "Тонометр отключился, новых замеров не передал" : nil)
    }

    // MARK: - CBPeripheralDelegate

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard peripheral === self.peripheral else { return }
        let services = peripheral.services ?? []
        guard services.contains(where: { $0.uuid == pressureService }) else {
            finishBatch(failure: "Этот тонометр не отдаёт замеры по стандартному профилю Bluetooth")
            return
        }
        pendingDiscoveries = 0
        for service in services {
            if service.uuid == pressureService {
                pendingDiscoveries += 1
                peripheral.discoverCharacteristics([measurementUUID], for: service)
            } else if service.uuid == timeService {
                pendingDiscoveries += 1
                peripheral.discoverCharacteristics([currentTimeUUID], for: service)
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard peripheral === self.peripheral else { return }
        for characteristic in service.characteristics ?? [] {
            if characteristic.uuid == measurementUUID { measurementCharacteristic = characteristic }
            if characteristic.uuid == currentTimeUUID { timeCharacteristic = characteristic }
        }
        pendingDiscoveries -= 1
        guard pendingDiscoveries <= 0 else { return }

        guard let measurement = measurementCharacteristic else {
            finishBatch(failure: "Этот тонометр не отдаёт замеры по стандартному профилю Bluetooth")
            return
        }
        // Сначала сверяем часы тонометра с телефоном (по ним датируются замеры), потом просим данные.
        if let clock = timeCharacteristic, clock.properties.contains(.write) {
            peripheral.writeValue(Self.currentTimePayload(), for: clock, type: .withResponse)
        }
        peripheral.setNotifyValue(true, for: measurement)
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        // Часы выставляются не на всех моделях и не в любом режиме — отказ не мешает получить замеры.
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === self.peripheral, characteristic.uuid == measurementUUID else { return }
        if error != nil {
            finishBatch(failure: "Тонометр не сопряжён с телефоном: удерживайте на нём кнопку Bluetooth, пока не замигает «P», и повторите")
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === self.peripheral, characteristic.uuid == measurementUUID,
              let data = characteristic.value, let sample = Self.parse([UInt8](data)) else { return }
        batch.append(sample)
        // Тонометр шлёт записи подряд; две секунды тишины — передача закончена.
        quietToken += 1
        let token = quietToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, self.quietToken == token, self.peripheral != nil else { return }
            self.finishBatch()
        }
    }

    // MARK: - Разбор и серия

    private func finishBatch(failure: String? = nil) {
        guard let peripheral else { return }
        self.peripheral = nil
        connectionToken += 1
        quietToken += 1
        lastBatchAt = Date()
        central?.cancelPeripheralConnection(peripheral)
        let records = batch
        batch = []

        if records.isEmpty {
            if let failure { status = failure }
        } else {
            accept(records)
        }
        guard isListening else { return }
        if isSeriesActive {
            // Сообщение об ошибке оставляем на экране, слушать продолжаем.
            startScan()
        } else {
            // Память прочитана — вне серии больше не слушаем.
            isListening = false
        }
    }

    /// Раскладывает полученные записи: свежие — в серию, остальные — в историю как одиночные замеры.
    private func accept(_ records: [PressureSample]) {
        var stored = records
        if isSeriesActive, seriesStart != nil {
            let from = windowStart
            let to = Date().addingTimeInterval(120)
            var fresh = records.filter { record in
                guard let date = record.deviceDate else { return false }
                return date >= from && date <= to
            }
            // Стандартный профиль или ручной ввод без времени тонометра — свежим считаем последний из переданных.
            // Шифрованный протокол и «Здоровье» каждый раз отдают и старые записи, там так делать нельзя.
            let undated = activeSource == .bluetooth || records.allSatisfy({ $0.deviceDate == nil })
            if fresh.isEmpty, undated, var last = records.last {
                last.date = Date()
                fresh = [last]
            }
            let freshIDs = Set(fresh.map(\.id))
            stored = records.filter { !freshIDs.contains($0.id) }

            let before = series.count
            for sample in fresh where series.count < Self.seriesSize {
                let duplicate = series.contains {
                    $0.deviceDate != nil && $0.deviceDate == sample.deviceDate
                        && $0.systolic == sample.systolic && $0.diastolic == sample.diastolic
                }
                if !duplicate { series.append(sample) }
            }
            if series.count >= Self.seriesSize {
                finishSeries()
            } else if series.count == before {
                status = prompt
            } else if activeSource == .health {
                status = prompt
            } else {
                nextMeasurementAt = Date().addingTimeInterval(Self.restSeconds)
                status = "Замер \(series.count) из \(Self.seriesSize) получен. Посидите спокойно минуту и нажмите START ещё раз"
            }
        } else {
            status = "Из памяти тонометра получено замеров: \(records.count)"
        }

        // В историю идут только записи с правдоподобной датой по часам тонометра.
        let dated = stored.filter { record in
            guard let date = record.deviceDate else { return false }
            return date < Date().addingTimeInterval(3600) && date > Date().addingTimeInterval(-3 * 365 * 86_400)
        }
        if !dated.isEmpty { onStored?(dated) }
    }

    /// Blood Pressure Measurement (0x2A35): [0] флаги, затем верхнее, нижнее и среднее давление (SFLOAT),
    /// по флагам — время (7 байт), пульс (SFLOAT), номер пользователя (1 байт), состояние замера (2 байта).
    static func parse(_ bytes: [UInt8]) -> PressureSample? {
        guard bytes.count >= 7 else { return nil }
        let flags = bytes[0]
        let inKPa = flags & 0x01 != 0
        let hasTime = flags & 0x02 != 0
        let hasPulse = flags & 0x04 != 0
        let hasUser = flags & 0x08 != 0
        let hasStatus = flags & 0x10 != 0

        guard var systolic = sfloat(bytes[1], bytes[2]), var diastolic = sfloat(bytes[3], bytes[4]) else { return nil }
        if inKPa {
            systolic *= 7.50062
            diastolic *= 7.50062
        }
        guard systolic > 40, systolic < 300, diastolic > 20, diastolic < 200, systolic > diastolic else { return nil }

        var offset = 7
        var deviceDate: Date?
        if hasTime {
            guard bytes.count >= offset + 7 else { return nil }
            var parts = DateComponents()
            parts.year = Int(bytes[offset]) | Int(bytes[offset + 1]) << 8
            parts.month = Int(bytes[offset + 2])
            parts.day = Int(bytes[offset + 3])
            parts.hour = Int(bytes[offset + 4])
            parts.minute = Int(bytes[offset + 5])
            parts.second = Int(bytes[offset + 6])
            if (parts.year ?? 0) > 2000 { deviceDate = Calendar.current.date(from: parts) }
            offset += 7
        }
        var pulse: Double?
        if hasPulse {
            guard bytes.count >= offset + 2 else { return nil }
            if let value = sfloat(bytes[offset], bytes[offset + 1]), value > 20, value < 250 { pulse = value }
            offset += 2
        }
        if hasUser { offset += 1 }
        var irregular = false
        var movement = false
        if hasStatus, bytes.count >= offset + 2 {
            movement = bytes[offset] & 0x01 != 0
            irregular = bytes[offset] & 0x04 != 0
        }
        return PressureSample(date: deviceDate ?? Date(), deviceDate: deviceDate, systolic: systolic, diastolic: diastolic,
                              pulse: pulse, irregularPulse: irregular, bodyMovement: movement)
    }

    /// IEEE 11073 SFLOAT: 12 бит мантиссы и 4 бита порядка, оба со знаком. Служебные значения («нет числа») — nil.
    private static func sfloat(_ low: UInt8, _ high: UInt8) -> Double? {
        let raw = Int(low) | Int(high) << 8
        var mantissa = raw & 0x0FFF
        var exponent = raw >> 12
        if mantissa >= 0x07FE && mantissa <= 0x0802 { return nil }
        if mantissa >= 0x0800 { mantissa -= 0x1000 }
        if exponent >= 0x08 { exponent -= 0x10 }
        return Double(mantissa) * pow(10, Double(exponent))
    }

    /// Current Time (0x2A2B): год (2 байта), месяц, день, часы, минуты, секунды, день недели (1 — понедельник),
    /// доли секунды, причина изменения.
    private static func currentTimePayload() -> Data {
        let calendar = Calendar.current
        let now = Date()
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second, .weekday], from: now)
        let year = parts.year ?? 2026
        // В календаре 1 — воскресенье, в Bluetooth 1 — понедельник, 7 — воскресенье.
        let weekday = ((parts.weekday ?? 2) + 5) % 7 + 1
        let bytes: [UInt8] = [UInt8(year & 0xFF), UInt8(year >> 8), UInt8(parts.month ?? 1), UInt8(parts.day ?? 1),
                              UInt8(parts.hour ?? 0), UInt8(parts.minute ?? 0), UInt8(parts.second ?? 0),
                              UInt8(weekday), 0x00, 0x01]
        return Data(bytes)
    }
}

/// Сохраняет давление в базу и в «Здоровье».
@MainActor
enum PressureImporter {
    static func start() {
        PressureMonitorService.shared.onSeries = { samples in
            Task { @MainActor in saveSeries(samples) }
        }
        PressureMonitorService.shared.onStored = { samples in
            Task { @MainActor in saveStored(samples) }
        }
    }

    /// Серия замеров сохраняется одной записью — средним; исходные замеры остаются в `details`.
    static func saveSeries(_ samples: [PressureSample]) {
        guard let average = PressureAverage(samples) else { return }
        let context = MainStore.shared.container.mainContext
        let reading = PressureReading(date: average.date, systolic: average.systolic,
                                      diastolic: average.diastolic, pulse: average.pulse)
        reading.samples = average.count
        reading.details = average.details
        reading.irregularPulse = average.irregularPulse
        let fromHealth = samples.contains { $0.fromHealth }
        reading.sourceRaw = fromHealth ? "health" : (samples.allSatisfy({ $0.deviceDate == nil }) ? "manual" : "omron")
        context.insert(reading)
        try? context.save()
        // Замеры из «Здоровья» там уже лежат — среднее поверх них не пишем, чтобы не было лишней записи.
        guard !fromHealth else { return }
        HealthKitService.shared.saveBloodPressure(uid: reading.uid, date: reading.date,
                                                  systolic: reading.systolic, diastolic: reading.diastolic)
    }

    /// Замеры из памяти тонометра, сделанные вне серии, — одиночными записями; уже известные пропускаются.
    static func saveStored(_ samples: [PressureSample]) {
        let context = MainStore.shared.container.mainContext
        var existing = (try? context.fetch(FetchDescriptor<PressureReading>())) ?? []
        for sample in samples.sorted(by: { $0.date < $1.date }) {
            let systolic = sample.systolic.rounded()
            let diastolic = sample.diastolic.rounded()
            let raw = "\(Int(systolic))/\(Int(diastolic))"
            let known = existing.contains { item in
                let gap = abs(item.date.timeIntervalSince(sample.date))
                if item.samples == 1 { return gap < 60 && item.systolic == systolic && item.diastolic == diastolic }
                // Замер уже вошёл в усреднённую серию.
                return gap < 15 * 60 && item.details.contains(raw)
            }
            if known { continue }
            let reading = PressureReading(date: sample.date, systolic: systolic, diastolic: diastolic,
                                          pulse: sample.pulse?.rounded())
            reading.details = raw
            reading.irregularPulse = sample.irregularPulse
            context.insert(reading)
            existing.append(reading)
            HealthKitService.shared.saveBloodPressure(uid: reading.uid, date: reading.date,
                                                      systolic: systolic, diastolic: diastolic)
        }
        try? context.save()
    }
}
