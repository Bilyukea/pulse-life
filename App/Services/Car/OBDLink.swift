import Foundation
import CoreBluetooth

enum OBDError: LocalizedError {
    case notConnected, timeout, busy

    var errorDescription: String? {
        switch self {
        case .notConnected: return "Адаптер не подключён"
        case .timeout: return "Адаптер не ответил"
        case .busy: return "Адаптер занят другой командой"
        }
    }
}

/// Связь с адаптером OBD2 (ELM327) по Bluetooth LE.
///
/// Приложение держит постоянный запрос на соединение с сохранённым адаптером: когда адаптер
/// появляется в эфире, система сама соединяется и будит Pulse Life (фоновый режим Bluetooth
/// и восстановление состояния). Сервис и характеристики обмена у адаптеров разные, поэтому
/// они определяются при каждом соединении: пробуем известные пары, затем любые подходящие.
/// Всё выполняется на главном потоке.
@MainActor
final class OBDLink: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    static let shared = OBDLink()

    struct Found: Identifiable, Hashable {
        let id: UUID
        var name: String
        var rssi: Int
    }

    enum State: Equatable {
        case idle, bluetoothOff, unauthorized, waiting, connecting, setup, ready
    }

    @Published private(set) var state = State.idle
    @Published private(set) var found: [Found] = []
    @Published private(set) var isDiscovering = false
    /// Что ответил адаптер на ATI («ELM327 v1.5»).
    @Published private(set) var adapterInfo = ""
    /// Текст последней ошибки настройки; пусто — всё в порядке.
    @Published private(set) var problem = ""

    /// Соединение установлено и адаптер настроен.
    var onReady: (() -> Void)?
    var onDisconnect: (() -> Void)?

    private static let restoreID = "pl.bilyukea.pulselife.obd"
    private static let idKey = "car.adapterID"
    private static let nameKey = "car.adapterName"

    static var savedID: UUID? { UserDefaults.standard.string(forKey: idKey).flatMap(UUID.init(uuidString:)) }
    static var savedName: String { UserDefaults.standard.string(forKey: nameKey) ?? "" }
    static var hasSavedAdapter: Bool { savedID != nil }

    /// Известные пары «сервис: (уведомления, запись)» у распространённых адаптеров.
    private static let known: [(service: String, notify: String, write: String)] = [
        ("FFF0", "FFF1", "FFF2"),
        ("FFE0", "FFE1", "FFE1"),
        ("18F0", "2AF0", "2AF1"),
        ("E7810A71-73AE-499D-8C15-FAA9AEF0C3F2", "BEF8D6C9-9C21-4C9E-B632-BD58C1009F9F",
         "BEF8D6C9-9C21-4C9E-B632-BD58C1009F9F"),
        ("6E400001-B5A3-F393-E0A9-E50E24DCCA9E", "6E400003-B5A3-F393-E0A9-E50E24DCCA9E",
         "6E400002-B5A3-F393-E0A9-E50E24DCCA9E"),
    ]
    /// Стандартные сервисы, в которых обмена с ELM327 не бывает.
    private static let systemServices: Set<CBUUID> = [CBUUID(string: "1800"), CBUUID(string: "1801"),
                                                      CBUUID(string: "180A"), CBUUID(string: "180F")]

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var seen: [UUID: CBPeripheral] = [:]
    private var pendingServices = 0
    private var notifyChar: CBCharacteristic?
    private var writeChar: CBCharacteristic?
    private var setupTask: Task<Void, Never>?

    private var buffer = ""
    private var waiter: CheckedContinuation<String, Error>?
    private var commandID = 0

    var isReady: Bool { state == .ready }

    var statusText: String {
        switch state {
        case .idle: return Self.hasSavedAdapter ? "Не запущено" : "Адаптер не выбран"
        case .bluetoothOff: return "Bluetooth выключен"
        case .unauthorized: return "Нет доступа к Bluetooth: Настройки → Pulse Life → Bluetooth"
        case .waiting: return "Жду адаптер. Если к нему подключён Infocar — закройте его"
        case .connecting: return "Соединяюсь…"
        case .setup: return "Настраиваю адаптер…"
        case .ready: return "Подключён"
        }
    }

    // MARK: - Управление

    /// Создаёт менеджер Bluetooth (первый вызов показывает системный запрос доступа)
    /// и ставит постоянный запрос на соединение с сохранённым адаптером.
    func activate() {
        if let central {
            if central.state == .poweredOn { connectSaved() }
        } else {
            central = CBCentralManager(delegate: self, queue: .main,
                                       options: [CBCentralManagerOptionRestoreIdentifierKey: Self.restoreID])
        }
    }

    /// Поиск адаптеров рядом для первого сопряжения.
    func startDiscovery() {
        found = []
        isDiscovering = true
        activate()
        if central?.state == .poweredOn {
            central?.scanForPeripherals(withServices: nil, options: nil)
        }
    }

    func stopDiscovery() {
        isDiscovering = false
        central?.stopScan()
    }

    /// Выбрать адаптер из найденных: запоминаем его и соединяемся.
    func pair(_ item: Found) {
        guard let target = seen[item.id] else { return }
        stopDiscovery()
        drop()
        UserDefaults.standard.set(item.id.uuidString, forKey: Self.idKey)
        UserDefaults.standard.set(item.name, forKey: Self.nameKey)
        connect(target)
    }

    /// Забыть адаптер и разорвать связь.
    func forget() {
        UserDefaults.standard.removeObject(forKey: Self.idKey)
        UserDefaults.standard.removeObject(forKey: Self.nameKey)
        drop()
        state = .idle
        adapterInfo = ""
        problem = ""
    }

    private func drop() {
        setupTask?.cancel()
        failWaiter(OBDError.notConnected)
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
        peripheral = nil
        notifyChar = nil
        writeChar = nil
    }

    private func connectSaved() {
        guard let central, central.state == .poweredOn, let id = Self.savedID else { return }
        if let peripheral, peripheral.identifier == id {
            switch peripheral.state {
            case .connected:
                if state != .ready && state != .setup { discover(peripheral) }
            case .connecting:
                state = .waiting
            default:
                connect(peripheral)
            }
            return
        }
        if let known = central.retrievePeripherals(withIdentifiers: [id]).first {
            connect(known)
        } else {
            state = .waiting
            problem = "Система не помнит этот адаптер — выберите его заново"
        }
    }

    private func connect(_ target: CBPeripheral) {
        guard let central, central.state == .poweredOn else { return }
        peripheral = target
        target.delegate = self
        state = .waiting
        // Запрос без срока: система соединится, когда адаптер появится, и разбудит приложение.
        central.connect(target, options: nil)
    }

    private func discover(_ target: CBPeripheral) {
        state = .setup
        notifyChar = nil
        writeChar = nil
        target.delegate = self
        target.discoverServices(nil)
    }

    // MARK: - Команды

    /// Отправляет команду и ждёт ответ до приглашения «>». Команды идут строго по одной.
    func send(_ command: String, timeout: TimeInterval = 3) async throws -> String {
        var waited = 0.0
        while waiter != nil {
            if waited > 8 { throw OBDError.busy }
            try await Task.sleep(nanoseconds: 20_000_000)
            waited += 0.02
        }
        guard let peripheral, peripheral.state == .connected, let writeChar else { throw OBDError.notConnected }
        buffer = ""
        commandID += 1
        let id = commandID
        let data = Data((command + "\r").utf8)
        let type: CBCharacteristicWriteType =
            writeChar.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            guard let self, self.commandID == id else { return }
            self.failWaiter(OBDError.timeout)
        }
        return try await withCheckedThrowingContinuation { continuation in
            waiter = continuation
            peripheral.writeValue(data, for: writeChar, type: type)
        }
    }

    private func failWaiter(_ error: Error) {
        guard let current = waiter else { return }
        waiter = nil
        current.resume(throwing: error)
    }

    /// Настройка адаптера после соединения: сброс, без эха, без переводов строк и пробелов,
    /// без заголовков, автоопределение протокола.
    func initialize() async -> Bool {
        _ = try? await send("ATZ", timeout: 4)
        var answered = false
        for command in ["ATE0", "ATL0", "ATS0", "ATH0", "ATSP0"] {
            if let reply = try? await send(command, timeout: 2), reply.uppercased().contains("OK") {
                answered = true
            }
        }
        if let info = try? await send("ATI", timeout: 2) {
            adapterInfo = ELM.lines(info).last(where: { $0 != "OK" && $0 != "ATI" }) ?? ""
        }
        return answered
    }

    /// Перебор пар характеристик: рабочая та, на которой адаптер ответил на AT-команду.
    private func setup(_ target: CBPeripheral) async {
        var pairs: [(CBCharacteristic, CBCharacteristic)] = []
        let services = target.services ?? []
        for entry in Self.known {
            guard let service = services.first(where: { $0.uuid == CBUUID(string: entry.service) }),
                  let notify = service.characteristics?.first(where: { $0.uuid == CBUUID(string: entry.notify) }),
                  let write = service.characteristics?.first(where: { $0.uuid == CBUUID(string: entry.write) })
            else { continue }
            pairs.append((notify, write))
        }
        for service in services where !Self.systemServices.contains(service.uuid) {
            let all = service.characteristics ?? []
            guard let notify = all.first(where: { !$0.properties.isDisjoint(with: [.notify, .indicate]) }),
                  let write = all.first(where: { !$0.properties.isDisjoint(with: [.write, .writeWithoutResponse]) })
            else { continue }
            if !pairs.contains(where: { $0.0 === notify && $0.1 === write }) { pairs.append((notify, write)) }
        }

        for (notify, write) in pairs {
            if Task.isCancelled || target.state != .connected { return }
            notifyChar = notify
            writeChar = write
            target.setNotifyValue(true, for: notify)
            try? await Task.sleep(nanoseconds: 400_000_000)
            // Быстрая проверка: на чужой паре характеристик ответа не будет совсем.
            let alive = (try? await send("ATI", timeout: 2)) != nil
            if alive, await initialize() {
                problem = ""
                state = .ready
                onReady?()
                return
            }
            target.setNotifyValue(false, for: notify)
        }
        if Task.isCancelled || target.state != .connected { return }
        notifyChar = nil
        writeChar = nil
        problem = pairs.isEmpty
            ? "У устройства нет характеристик для обмена — похоже, это не адаптер OBD2"
            : "Устройство не отвечает на команды ELM327"
        state = .waiting
        central?.cancelPeripheralConnection(target)
    }

    // MARK: - CBCentralManagerDelegate

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            if isDiscovering { central.scanForPeripherals(withServices: nil, options: nil) }
            connectSaved()
        case .poweredOff:
            state = .bluetoothOff
            failWaiter(OBDError.notConnected)
        case .unauthorized:
            state = .unauthorized
        default:
            break
        }
    }

    /// Система перезапустила приложение ради адаптера: забираем восстановленное устройство.
    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        let restored = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] ?? []
        guard let id = Self.savedID, let target = restored.first(where: { $0.identifier == id }) else { return }
        peripheral = target
        target.delegate = self
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard isDiscovering else { return }
        let name = peripheral.name ?? advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? ""
        guard !name.isEmpty else { return }
        seen[peripheral.identifier] = peripheral
        let item = Found(id: peripheral.identifier, name: name, rssi: RSSI.intValue)
        if let index = found.firstIndex(where: { $0.id == item.id }) {
            found[index] = item
        } else {
            found.append(item)
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard peripheral.identifier == self.peripheral?.identifier, state != .setup else { return }
        discover(peripheral)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard peripheral.identifier == self.peripheral?.identifier else { return }
        if Self.hasSavedAdapter { connect(peripheral) }
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
                        error: Error?) {
        guard peripheral.identifier == self.peripheral?.identifier else { return }
        setupTask?.cancel()
        failWaiter(OBDError.notConnected)
        notifyChar = nil
        writeChar = nil
        let wasReady = state == .ready
        state = .waiting
        if wasReady { onDisconnect?() }
        // Снова ждём адаптер: следующее появление в эфире разбудит приложение.
        if Self.hasSavedAdapter { connect(peripheral) }
    }

    // MARK: - CBPeripheralDelegate

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        let services = peripheral.services ?? []
        pendingServices = services.count
        if services.isEmpty {
            problem = "У устройства нет сервисов Bluetooth LE"
            central?.cancelPeripheralConnection(peripheral)
            return
        }
        for service in services { peripheral.discoverCharacteristics(nil, for: service) }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        pendingServices -= 1
        guard pendingServices == 0 else { return }
        setupTask?.cancel()
        setupTask = Task { @MainActor [weak self] in await self?.setup(peripheral) }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic === notifyChar, let data = characteristic.value else { return }
        buffer += String(decoding: data, as: UTF8.self)
        guard buffer.contains(">"), let current = waiter else { return }
        waiter = nil
        current.resume(returning: buffer)
        buffer = ""
    }
}
