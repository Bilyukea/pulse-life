import Foundation
import CoreBluetooth

/// Адаптер, найденный при поиске.
struct OBDAdapterCandidate: Identifiable, Hashable {
    let id: UUID
    var name: String
    var rssi: Int
}

/// Связь с адаптером OBD2 (ELM327) по Bluetooth LE: поиск, сопряжение, очередь команд.
///
/// Работает в фоне: приложение держит постоянный запрос на соединение с сохранённым адаптером,
/// и когда адаптер появляется в эфире (завели машину), система будит приложение — даже если оно
/// было выгружено (восстановление состояния Bluetooth). Не работает только после того, как
/// приложение смахнули из списка запущенных.
///
/// Все вызовы и обратные вызовы — на главном потоке.
final class OBDLink: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    static let shared = OBDLink()

    enum State: Equatable {
        /// Связь выключена.
        case off
        /// Ждём, пока адаптер появится в эфире.
        case waiting
        /// Соединяемся и настраиваем адаптер.
        case preparing
        /// Адаптер готов принимать команды.
        case ready
    }

    @Published private(set) var state: State = .off
    /// Что не так с Bluetooth; nil — всё в порядке.
    @Published private(set) var bluetoothProblem: String?
    @Published private(set) var found: [OBDAdapterCandidate] = []
    @Published private(set) var isScanning = false
    /// Версия адаптера из ответа на сброс («ELM327 v1.5»).
    @Published private(set) var adapterVersion = ""

    /// Адаптер настроен и готов к запросам.
    var onReady: (() -> Void)?
    /// Связь с адаптером пропала.
    var onDisconnect: (() -> Void)?

    static let adapterIDKey = "car.adapterID"
    static let adapterNameKey = "car.adapterName"
    private static let restoreID = "pl.bilyukea.pulselife.obd"

    static var savedAdapterID: UUID? {
        UserDefaults.standard.string(forKey: adapterIDKey).flatMap(UUID.init(uuidString:))
    }
    static var savedAdapterName: String {
        UserDefaults.standard.string(forKey: adapterNameKey) ?? ""
    }

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var writeCharacteristic: CBCharacteristic?
    private var notifyCharacteristic: CBCharacteristic?
    private var pendingServices = 0
    private var seen: [UUID: CBPeripheral] = [:]
    /// Держать соединение с сохранённым адаптером.
    private var wantsLink = false
    private var wantsScan = false

    // Очередь команд: адаптер отвечает на одну команду за раз, конец ответа — символ «>».
    private struct Command {
        let text: String
        let timeout: TimeInterval
        let done: (String?) -> Void
    }
    private var queue: [Command] = []
    private var current: Command?
    private var buffer = ""
    private var commandSerial = 0

    var isReady: Bool { state == .ready }

    // MARK: - Управление

    /// Включить связь с сохранённым адаптером (вызывается при запуске приложения и после сопряжения).
    func activate() {
        guard Self.savedAdapterID != nil else { return }
        wantsLink = true
        ensureCentral()
        if central?.state == .poweredOn { connectSaved() }
    }

    /// Выключить связь: соединение разрывается, приложение перестаёт ждать адаптер.
    func deactivate() {
        wantsLink = false
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
        failAll()
        writeCharacteristic = nil
        notifyCharacteristic = nil
        state = .off
    }

    /// Начать поиск адаптеров для сопряжения (только при открытом приложении).
    func startScan() {
        found = []
        seen = [:]
        wantsScan = true
        ensureCentral()
        if central?.state == .poweredOn { scan() }
    }

    func stopScan() {
        wantsScan = false
        central?.stopScan()
        isScanning = false
    }

    /// Запомнить выбранный адаптер и соединиться с ним.
    func pair(_ candidate: OBDAdapterCandidate) {
        stopScan()
        if let peripheral, peripheral.identifier != candidate.id {
            central?.cancelPeripheralConnection(peripheral)
        }
        UserDefaults.standard.set(candidate.id.uuidString, forKey: Self.adapterIDKey)
        UserDefaults.standard.set(candidate.name, forKey: Self.adapterNameKey)
        peripheral = seen[candidate.id]
        activate()
    }

    /// Забыть адаптер.
    func forget() {
        deactivate()
        peripheral = nil
        UserDefaults.standard.removeObject(forKey: Self.adapterIDKey)
        UserDefaults.standard.removeObject(forKey: Self.adapterNameKey)
        UserDefaults.standard.removeObject(forKey: "car.busProtocol")
        adapterVersion = ""
    }

    private func ensureCentral() {
        guard central == nil else { return }
        central = CBCentralManager(delegate: self, queue: .main,
                                   options: [CBCentralManagerOptionRestoreIdentifierKey: Self.restoreID])
    }

    private func scan() {
        central?.scanForPeripherals(withServices: nil, options: nil)
        isScanning = true
    }

    private func connectSaved() {
        guard wantsLink, let central, central.state == .poweredOn, let id = Self.savedAdapterID else { return }
        if peripheral?.identifier != id {
            peripheral = central.retrievePeripherals(withIdentifiers: [id]).first
        }
        guard let peripheral else {
            // Система не помнит такой адаптер — нужно сопрячь заново.
            state = .off
            bluetoothProblem = "Адаптер не найден — выполните сопряжение заново"
            return
        }
        peripheral.delegate = self
        switch peripheral.state {
        case .connected:
            // Уже настроенное соединение не трогаем.
            if state == .off || state == .waiting { beginDiscovery(peripheral) }
        case .connecting:
            state = .waiting
        default:
            // Запрос без срока давности: сработает, когда адаптер появится в эфире, в том числе в фоне.
            state = .waiting
            central.connect(peripheral, options: nil)
        }
    }

    private func beginDiscovery(_ peripheral: CBPeripheral) {
        state = .preparing
        writeCharacteristic = nil
        notifyCharacteristic = nil
        pendingServices = 0
        peripheral.discoverServices(nil)
    }

    // MARK: - Команды

    /// Отправить команду адаптеру. `done` получает ответ целиком (без «>») или nil, если ответа нет.
    func send(_ text: String, timeout: TimeInterval = 3, done: @escaping (String?) -> Void) {
        guard writeCharacteristic != nil, state == .ready || state == .preparing else {
            done(nil)
            return
        }
        queue.append(Command(text: text, timeout: timeout, done: done))
        pump()
    }

    /// Отправить несколько команд подряд, без чужих команд между ними. Ответы — в том же порядке.
    func sendSequence(_ commands: [String], timeout: TimeInterval = 3, done: @escaping ([String?]) -> Void) {
        guard !commands.isEmpty else {
            done([])
            return
        }
        var responses: [String?] = []
        for (index, text) in commands.enumerated() {
            send(text, timeout: timeout) { response in
                responses.append(response)
                if index == commands.count - 1 { done(responses) }
            }
        }
    }

    private func pump() {
        guard current == nil, !queue.isEmpty,
              let peripheral, let characteristic = writeCharacteristic else { return }
        let command = queue.removeFirst()
        current = command
        buffer = ""
        commandSerial += 1
        let serial = commandSerial
        let type: CBCharacteristicWriteType =
            characteristic.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
        peripheral.writeValue(Data((command.text + "\r").utf8), for: characteristic, type: type)
        DispatchQueue.main.asyncAfter(deadline: .now() + command.timeout) { [weak self] in
            guard let self, self.commandSerial == serial, self.current != nil else { return }
            self.complete(nil)
        }
    }

    private func complete(_ response: String?) {
        guard let command = current else { return }
        current = nil
        buffer = ""
        command.done(response)
        pump()
    }

    private func failAll() {
        let waiting = queue
        queue = []
        let active = current
        current = nil
        buffer = ""
        commandSerial += 1
        active?.done(nil)
        waiting.forEach { $0.done(nil) }
    }

    /// Настройка адаптера после соединения: сброс, без эха, без пробелов и заголовков, автовыбор протокола.
    private func prepareAdapter() {
        send("ATZ", timeout: 5) { [weak self] response in
            guard let self, let response else { return }
            let lines = OBDMath.clean(response).components(separatedBy: "\n")
            if let line = lines.first(where: { $0.contains("ELM") }) {
                self.adapterVersion = line
            }
        }
        sendSequence(["ATE0", "ATL0", "ATS0", "ATH0", "ATSP0"]) { [weak self] responses in
            guard let self, self.state == .preparing, self.writeCharacteristic != nil else { return }
            // Адаптер ни на что не ответил — это не ELM327 или не та характеристика.
            if responses.allSatisfy({ $0 == nil }) {
                self.bluetoothProblem = "Адаптер не отвечает на команды"
                if let peripheral = self.peripheral { self.central?.cancelPeripheralConnection(peripheral) }
                return
            }
            self.bluetoothProblem = nil
            self.state = .ready
            self.onReady?()
        }
    }

    // MARK: - CBCentralManagerDelegate

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            bluetoothProblem = nil
            if wantsScan { scan() }
            connectSaved()
        case .poweredOff:
            bluetoothProblem = "Bluetooth выключен"
            linkDropped()
        case .unauthorized:
            bluetoothProblem = "Нет доступа к Bluetooth: Настройки → Pulse Life → Bluetooth"
        case .unsupported:
            bluetoothProblem = "Bluetooth не поддерживается"
        default:
            bluetoothProblem = "Bluetooth недоступен"
        }
    }

    /// Система перезапустила приложение в фоне ради адаптера: забираем восстановленное соединение.
    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        guard let restored = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral],
              let id = Self.savedAdapterID,
              let match = restored.first(where: { $0.identifier == id }) else { return }
        peripheral = match
        match.delegate = self
        wantsLink = true
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let advertised = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        guard let name = advertised ?? peripheral.name, !name.isEmpty else { return }
        seen[peripheral.identifier] = peripheral
        let candidate = OBDAdapterCandidate(id: peripheral.identifier, name: name, rssi: RSSI.intValue)
        if let index = found.firstIndex(where: { $0.id == candidate.id }) {
            // Уровень сигнала обновляем редко, чтобы список не дёргался.
            if abs(found[index].rssi - candidate.rssi) > 8 || found[index].name != name {
                found[index] = candidate
            }
        } else {
            found.append(candidate)
            found.sort { Self.looksLikeOBD($0.name) && !Self.looksLikeOBD($1.name) }
        }
    }

    /// Похоже на адаптер OBD2 — такие показываем в начале списка.
    static func looksLikeOBD(_ name: String) -> Bool {
        let upper = name.uppercased()
        return ["OBD", "ELM", "VLINK", "V-LINK", "VEEPEAK", "VGATE", "ICAR", "KONNWEI", "INFOCAR", "CARISTA", "VIECAR"]
            .contains { upper.contains($0) }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard peripheral.identifier == Self.savedAdapterID else { return }
        self.peripheral = peripheral
        peripheral.delegate = self
        beginDiscovery(peripheral)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard peripheral.identifier == Self.savedAdapterID else { return }
        linkDropped()
        connectSaved()
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard peripheral.identifier == Self.savedAdapterID else { return }
        linkDropped()
        connectSaved()
    }

    private func linkDropped() {
        let wasLinked = state == .ready || state == .preparing
        failAll()
        writeCharacteristic = nil
        notifyCharacteristic = nil
        state = wantsLink ? .waiting : .off
        if wasLinked { onDisconnect?() }
    }

    // MARK: - CBPeripheralDelegate

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard peripheral === self.peripheral else { return }
        let services = (peripheral.services ?? []).filter { !Self.standardServices.contains($0.uuid) }
        guard !services.isEmpty else {
            bluetoothProblem = "У адаптера нет канала данных Bluetooth LE"
            central?.cancelPeripheralConnection(peripheral)
            return
        }
        pendingServices = services.count
        services.forEach { peripheral.discoverCharacteristics(nil, for: $0) }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard peripheral === self.peripheral, notifyCharacteristic == nil else { return }
        pendingServices -= 1
        // Ждём все сервисы, затем берём лучший: сначала известные адаптерам, потом любой подходящий.
        guard pendingServices <= 0 else { return }
        let services = (peripheral.services ?? [])
            .filter { !Self.standardServices.contains($0.uuid) }
            .sorted { Self.knownServices.contains($0.uuid) && !Self.knownServices.contains($1.uuid) }
        for candidate in services {
            let characteristics = candidate.characteristics ?? []
            let notify = characteristics.first { $0.properties.contains(.notify) }
                ?? characteristics.first { $0.properties.contains(.indicate) }
            let write = characteristics.first { $0.properties.contains(.writeWithoutResponse) }
                ?? characteristics.first { $0.properties.contains(.write) }
            if let notify, let write {
                notifyCharacteristic = notify
                writeCharacteristic = write
                peripheral.setNotifyValue(true, for: notify)
                return
            }
        }
        bluetoothProblem = "У адаптера нет канала данных Bluetooth LE"
        central?.cancelPeripheralConnection(peripheral)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === self.peripheral, characteristic === notifyCharacteristic, state == .preparing else { return }
        guard error == nil, characteristic.isNotifying else {
            bluetoothProblem = "Адаптер не включил передачу данных"
            central?.cancelPeripheralConnection(peripheral)
            return
        }
        prepareAdapter()
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === self.peripheral, characteristic === notifyCharacteristic,
              let data = characteristic.value, current != nil else { return }
        buffer += String(decoding: data, as: UTF8.self)
        guard let end = buffer.firstIndex(of: ">") else { return }
        complete(String(buffer[..<end]))
    }

    /// Служебные сервисы Bluetooth — в них данных адаптера нет.
    private static let standardServices: Set<CBUUID> = [
        CBUUID(string: "1800"), CBUUID(string: "1801"), CBUUID(string: "180A"), CBUUID(string: "180F"),
    ]

    /// Сервисы данных распространённых адаптеров ELM327 BLE (Vgate, Veepeak, Viecar, OBDLink и клоны).
    private static let knownServices: Set<CBUUID> = [
        CBUUID(string: "FFF0"), CBUUID(string: "FFE0"), CBUUID(string: "18F0"),
        CBUUID(string: "E7810A71-73AE-499D-8C15-FAA9AEF0C3F2"),
    ]
}
