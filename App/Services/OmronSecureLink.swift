import Foundation
import CoreBluetooth
import CryptoKit
import CommonCrypto

// Прямое сопряжение с Omron M2+ Connect / X2+ Connect (HEM-7188T1) по фирменному шифрованному протоколу.
// Протокол перенесён из открытой интеграции eigger/hass-omron (лицензия MIT, © 2025 eigger), где он
// проверен на HEM-7188T1-LEO: файлы secure_session.py, secure_flow.py, memory_protocol.py,
// settings_mirror.py, record_parsers.py и профиль "HEM-7188T1" в device_catalog.py.
//
// Как это устроено:
//  1. Сервис FE4A. Управляющая характеристика B305B680 — рукопожатие, 49123040 — ответы, DB5B55E0 — команды.
//  2. Сопряжение (тонометр в режиме «P»): обмен ключами ECDH P-256, из общего секрета через AES-CMAC
//     получается постоянный ключ. Он хранится в связке ключей iPhone и нужен при каждом подключении.
//  3. Сеансовый ключ и взаимная проверка, дальше все пакеты идут в AES-128-CCM с 8-байтной подписью.
//  4. Память тонометра читается блоками: 30 записей по 16 байт с адреса 0x01C4.
//
// ВАЖНО: при сопряжении приложение ПИШЕТ в память тонометра два блока — копию служебного индекса
// (24 байта, адрес 0x0054) и запись часов (16 байт, адрес 0x0080). Без этого тонометр не принимает ключ.
// При обычном чтении замеров в тонометр ничего не пишется.

// MARK: - Ключ сопряжения

/// Постоянный ключ сопряжения с тонометром — в связке ключей iPhone.
enum OmronCredential {
    private static let account = "omron.secure.ltk"

    static var key: [UInt8]? {
        guard let text = KeychainStore.get(account), text.count == 32 else { return nil }
        var bytes: [UInt8] = []
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(index, offsetBy: 2)
            guard let byte = UInt8(text[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        return bytes
    }

    static func save(_ key: [UInt8]) {
        KeychainStore.set(key.map { String(format: "%02x", $0) }.joined(), for: account)
    }

    static func forget() {
        KeychainStore.set(nil, for: account)
    }
}

// MARK: - Шифрование

/// AES-CMAC (RFC 4493) и AES-CCM (RFC 3610, подпись 8 байт, nonce 13 байт) поверх блочного AES-128.
/// Алгоритмы сверены с эталонной библиотекой на случайных данных; `selfTest` проверяет их на устройстве.
enum OmronCrypto {
    static func random(_ count: Int) -> [UInt8] {
        (0..<count).map { _ in UInt8.random(in: 0...255) }
    }

    /// Один блок AES-128 (ECB, без дополнения). При сбое — nil.
    static func aesBlock(_ key: [UInt8], _ block: [UInt8]) -> [UInt8]? {
        guard key.count == 16, block.count == 16 else { return nil }
        var output = [UInt8](repeating: 0, count: 32)
        var moved = 0
        let status = CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionECBMode),
                             key, key.count, nil, block, block.count, &output, output.count, &moved)
        guard status == CCCryptorStatus(kCCSuccess), moved == 16 else { return nil }
        return Array(output[0..<16])
    }

    private static func xor(_ a: [UInt8], _ b: [UInt8]) -> [UInt8] {
        zip(a, b).map { $0 ^ $1 }
    }

    /// Удвоение в поле GF(2^128) — получение подключей CMAC.
    private static func doubled(_ block: [UInt8]) -> [UInt8] {
        var output = [UInt8](repeating: 0, count: 16)
        var carry: UInt8 = 0
        for index in stride(from: 15, through: 0, by: -1) {
            output[index] = (block[index] << 1) | carry
            carry = block[index] >> 7
        }
        if block[0] & 0x80 != 0 { output[15] ^= 0x87 }
        return output
    }

    static func cmac(_ key: [UInt8], _ message: [UInt8]) -> [UInt8]? {
        guard let zero = aesBlock(key, [UInt8](repeating: 0, count: 16)) else { return nil }
        let k1 = doubled(zero)
        let k2 = doubled(k1)
        let blocks = max(1, (message.count + 15) / 16)
        let complete = !message.isEmpty && message.count % 16 == 0
        var last = Array(message[((blocks - 1) * 16)...])
        if complete {
            last = xor(last, k1)
        } else {
            last.append(0x80)
            last += [UInt8](repeating: 0, count: 16 - last.count)
            last = xor(last, k2)
        }
        var state = [UInt8](repeating: 0, count: 16)
        for index in 0..<(blocks - 1) {
            guard let next = aesBlock(key, xor(state, Array(message[(index * 16)..<((index + 1) * 16)]))) else { return nil }
            state = next
        }
        return aesBlock(key, xor(state, last))
    }

    private static let tagSize = 8

    private static func padded(_ bytes: [UInt8]) -> [UInt8] {
        let rest = bytes.count % 16
        return rest == 0 ? bytes : bytes + [UInt8](repeating: 0, count: 16 - rest)
    }

    /// CBC-MAC по заголовку, дополнительным данным и сообщению — первые 8 байт.
    private static func ccmMac(_ key: [UInt8], _ nonce: [UInt8], _ aad: [UInt8], _ message: [UInt8]) -> [UInt8]? {
        let flags = UInt8((aad.isEmpty ? 0 : 0x40) | (((tagSize - 2) / 2) << 3) | 1)
        var data: [UInt8] = [flags]
        data += nonce
        data += [UInt8(message.count >> 8), UInt8(message.count & 0xFF)]
        if !aad.isEmpty {
            data += padded([UInt8(aad.count >> 8), UInt8(aad.count & 0xFF)] + aad)
        }
        data += padded(message)
        var state = [UInt8](repeating: 0, count: 16)
        for offset in stride(from: 0, to: data.count, by: 16) {
            guard let next = aesBlock(key, xor(state, Array(data[offset..<(offset + 16)]))) else { return nil }
            state = next
        }
        return Array(state[0..<tagSize])
    }

    private static func ccmStream(_ key: [UInt8], _ nonce: [UInt8], _ index: Int) -> [UInt8]? {
        var block: [UInt8] = [0x01]
        block += nonce
        block += [UInt8(index >> 8), UInt8(index & 0xFF)]
        return aesBlock(key, block)
    }

    private static func ccmXor(_ key: [UInt8], _ nonce: [UInt8], _ data: [UInt8]) -> [UInt8]? {
        var output: [UInt8] = []
        for offset in stride(from: 0, to: data.count, by: 16) {
            guard let stream = ccmStream(key, nonce, offset / 16 + 1) else { return nil }
            output += xor(Array(data[offset..<min(offset + 16, data.count)]), stream)
        }
        return output
    }

    /// Шифрует сообщение; результат — шифртекст и 8 байт подписи.
    static func ccmEncrypt(key: [UInt8], nonce: [UInt8], message: [UInt8], aad: [UInt8]) -> [UInt8]? {
        guard nonce.count == 13, message.count < 0xFF00,
              let mac = ccmMac(key, nonce, aad, message),
              let first = ccmStream(key, nonce, 0),
              let cipher = ccmXor(key, nonce, message) else { return nil }
        return cipher + xor(mac, Array(first[0..<tagSize]))
    }

    /// Расшифровывает и проверяет подпись; при несовпадении — nil.
    static func ccmDecrypt(key: [UInt8], nonce: [UInt8], packet: [UInt8], aad: [UInt8]) -> [UInt8]? {
        guard nonce.count == 13, packet.count >= tagSize else { return nil }
        let cipher = Array(packet[0..<(packet.count - tagSize)])
        let tag = Array(packet[(packet.count - tagSize)...])
        guard let message = ccmXor(key, nonce, cipher),
              let mac = ccmMac(key, nonce, aad, message),
              let first = ccmStream(key, nonce, 0),
              xor(mac, Array(first[0..<tagSize])) == tag else { return nil }
        return message
    }

    private static func bytes(_ hex: String) -> [UInt8] {
        var output: [UInt8] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            output.append(UInt8(hex[index..<next], radix: 16) ?? 0)
            index = next
        }
        return output
    }

    /// Проверка на эталонных значениях (RFC 4493 и вектор, посчитанный эталонной библиотекой).
    /// Если она не проходит, с тонометром не разговариваем вовсе.
    static let selfTest: Bool = {
        let key = bytes("2b7e151628aed2a6abf7158809cf4f3c")
        let long = bytes("6bc1bee22e409f96e93d7e117393172aae2d8a571e03ac9c9eb76fac45af8e5130c81c46a35ce411")
        guard cmac(key, []) == bytes("bb1d6929e95937287fa37d129b756746"),
              cmac(key, long) == bytes("dfa66747de9ae63030ca32611497c827") else { return false }
        let nonce = [UInt8](0x10...0x1C)
        let aad: [UInt8] = [1, 0, 0, 0]
        let message = [UInt8](0..<36)
        let expected = bytes("a4f4ea113b593a911c597bfb04c28698e4f088754fd819a85680ba0dadbf6dab0c0a3b9a04815c1839b4537d")
        guard ccmEncrypt(key: key, nonce: nonce, message: message, aad: aad) == expected,
              ccmDecrypt(key: key, nonce: nonce, packet: expected, aad: aad) == message else { return false }
        var broken = expected
        broken[3] ^= 0x01
        return ccmDecrypt(key: key, nonce: nonce, packet: broken, aad: aad) == nil
    }()
}

// MARK: - Защищённый сеанс

enum OmronLinkError: LocalizedError {
    /// Тонометр не ответил вовремя — такой шаг можно повторить.
    case timeout(String)
    case failed(String)
    /// Тонометр ответил на чтение кодом отказа вместо данных: связь в порядке, но этот адрес он не отдаёт.
    /// Так он отвечает на чтение ещё не записанных ячеек памяти.
    case refused(address: Int, code: UInt8)

    var errorDescription: String? {
        switch self {
        case .timeout(let step): return "Тонометр не ответил (\(step))"
        case .failed(let text): return text
        case .refused(let address, let code):
            return "Тонометр отказал в чтении памяти \(String(format: "%04X", address)) (код \(String(format: "%02X", code)))"
        }
    }
}

/// Рукопожатие и шифрование пакетов. Новое сопряжение — без ключа, повторное подключение — с сохранённым.
final class OmronSecureSession {
    private static let protocolSalt: [UInt8] = [0x6C, 0x88, 0x83, 0x91, 0xAA, 0xF5, 0xA5, 0x38,
                                                0x60, 0x37, 0x0B, 0xDB, 0x5A, 0x60, 0x83, 0xBE]

    let isBonding: Bool
    private(set) var key: [UInt8]?
    private(set) var isReady = false

    private var privateKey: P256.KeyAgreement.PrivateKey?
    private var ownSalt: [UInt8] = []
    private var ownChallenge: [UInt8] = []
    private var peerSalt: [UInt8] = []
    private var peerChallenge: [UInt8] = []
    private var peerPublic: [UInt8] = []
    private var encChallenge: [UInt8] = []
    private var encSalt: [UInt8] = []
    private var nonceTail: [UInt8] = []
    private var sessionKey: [UInt8] = []
    private var ownCounter: UInt32 = 0
    private var peerCounter: UInt32 = 0

    init(storedKey: [UInt8]?) {
        key = storedKey
        isBonding = storedKey == nil
    }

    /// Запрос сопряжения: 70 01, соль (7), вызов (16), открытый ключ (X и Y по 32 байта, младшим байтом вперёд).
    func pairRequest() -> [UInt8] {
        let fresh = P256.KeyAgreement.PrivateKey()
        privateKey = fresh
        let raw = [UInt8](fresh.publicKey.rawRepresentation)
        ownSalt = OmronCrypto.random(7)
        ownChallenge = OmronCrypto.random(16)
        var packet: [UInt8] = [0x70, 0x01]
        packet += ownSalt
        packet += ownChallenge
        packet += Array(raw[0..<32].reversed())
        packet += Array(raw[32..<64].reversed())
        return packet
    }

    /// Ответ на запрос сопряжения: F0 81, соль, вызов и открытый ключ тонометра.
    func acceptPairResponse(_ response: [UInt8]) throws {
        guard response.count == 89, response[0] == 0xF0, response[1] == 0x81 else {
            throw OmronLinkError.failed("Неожиданный ответ тонометра на запрос сопряжения")
        }
        peerSalt = Array(response[2..<9])
        peerChallenge = Array(response[9..<25])
        peerPublic = Array(response[25..<57].reversed()) + Array(response[57..<89].reversed())
    }

    /// Запрос шифрования: 70 05, вызов (16), соль (28). При новом сопряжении перед этим выводится постоянный ключ.
    func startEncryptionRequest() throws -> [UInt8] {
        if isBonding {
            guard let privateKey,
                  let peer = try? P256.KeyAgreement.PublicKey(rawRepresentation: Data(peerPublic)),
                  let secret = try? privateKey.sharedSecretFromKeyAgreement(with: peer) else {
                throw OmronLinkError.failed("Не удалось согласовать ключ с тонометром")
            }
            let shared = secret.withUnsafeBytes { [UInt8]($0) }
            guard let macKey = OmronCrypto.cmac(Self.protocolSalt, shared) else {
                throw OmronLinkError.failed("Сбой шифрования")
            }
            // 01, «btle», оба вызова, обе соли, 01 00.
            var material: [UInt8] = [0x01]
            material += Array("btle".utf8)
            material += ownChallenge
            material += peerChallenge
            material += ownSalt
            material += peerSalt
            material += [0x01, 0x00]
            key = OmronCrypto.cmac(macKey, material)
        }
        guard key?.count == 16 else { throw OmronLinkError.failed("Нет ключа сопряжения") }
        encChallenge = OmronCrypto.random(16)
        encSalt = OmronCrypto.random(12) + [UInt8](repeating: 0, count: 16)
        var packet: [UInt8] = [0x70, 0x05]
        packet += encChallenge
        packet += encSalt
        return packet
    }

    /// По ответу F0 85 выводит сеансовый ключ и строит зашифрованное подтверждение 70 06.
    func challengeRequest(_ response: [UInt8]) throws -> [UInt8] {
        guard response.count == 46, response[0] == 0xF0, response[1] == 0x85, let key else {
            throw OmronLinkError.failed("Неожиданный ответ тонометра на запрос шифрования")
        }
        let peerEncChallenge = Array(response[2..<18])
        let peerEncSalt = Array(response[18..<46])
        // Хвост nonce: 4 байта тонометра и 4 байта телефона.
        nonceTail = Array(peerEncSalt[8..<12]) + Array(encSalt[8..<12])
        guard let derived = OmronCrypto.cmac(key, Array(peerEncSalt[0..<8]) + Array(encSalt[0..<8])) else {
            throw OmronLinkError.failed("Сбой шифрования")
        }
        sessionKey = derived
        ownCounter = 0
        peerCounter = 0
        var payload = peerEncChallenge
        payload += [UInt8](repeating: 0, count: 16)
        payload += OmronCrypto.random(4)
        var nonce: [UInt8] = [0, 0, 0, 0, 0x80]
        nonce += nonceTail
        guard let cipher = OmronCrypto.ccmEncrypt(key: sessionKey, nonce: nonce, message: payload, aad: [0, 0, 0, 0]) else {
            throw OmronLinkError.failed("Сбой шифрования")
        }
        var packet: [UInt8] = [0x70, 0x06]
        packet += cipher
        return packet
    }

    /// Ответ F0 86: тонометр должен вернуть наш вызов — так проверяется, что ключ у него тот же.
    func acceptChallengeResponse(_ response: [UInt8]) throws {
        guard response.count == 46, response[0] == 0xF0, response[1] == 0x86 else {
            throw OmronLinkError.failed("Неожиданный ответ тонометра на подтверждение")
        }
        var nonce: [UInt8] = [0, 0, 0, 0, 0x00]
        nonce += nonceTail
        guard let plain = OmronCrypto.ccmDecrypt(key: sessionKey, nonce: nonce, packet: Array(response[2...]), aad: [0, 0, 0, 0]),
              plain.count >= 16, Array(plain[0..<16]) == encChallenge else {
            throw OmronLinkError.failed("Тонометр не принял ключ сопряжения — сопрягите его заново")
        }
        isReady = true
    }

    private func counterBytes(_ value: UInt32) -> [UInt8] {
        [UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF), UInt8((value >> 16) & 0xFF), UInt8((value >> 24) & 0xFF)]
    }

    /// Пакет данных: C0, счётчик (4 байта), шифртекст с подписью.
    func encrypt(_ plain: [UInt8]) throws -> [UInt8] {
        guard isReady, plain.count <= 231 else { throw OmronLinkError.failed("Защищённый сеанс не установлен") }
        ownCounter += 1
        let counter = counterBytes(ownCounter)
        var nonce = counter
        nonce.append(0x80)
        nonce += nonceTail
        guard let cipher = OmronCrypto.ccmEncrypt(key: sessionKey, nonce: nonce, message: plain, aad: counter) else {
            throw OmronLinkError.failed("Сбой шифрования")
        }
        var packet: [UInt8] = [0xC0]
        packet += counter
        packet += cipher
        return packet
    }

    /// Расшифровывает пакет тонометра; повторы и пакеты с неверной подписью — nil.
    func decrypt(_ packet: [UInt8]) -> [UInt8]? {
        guard isReady, packet.count >= 5, packet[0] == 0xC0 else { return nil }
        let counter = Array(packet[1..<5])
        let value = UInt32(counter[0]) | UInt32(counter[1]) << 8 | UInt32(counter[2]) << 16 | UInt32(counter[3]) << 24
        var nonce = counter
        nonce.append(0x00)
        nonce += nonceTail
        guard value > peerCounter,
              let plain = OmronCrypto.ccmDecrypt(key: sessionKey, nonce: nonce,
                                                 packet: Array(packet[5...]), aad: counter) else { return nil }
        peerCounter = value
        return plain
    }
}

// MARK: - Подключение к тонометру

/// Один проход «найти тонометр → подключиться → рукопожатие → сопряжение или чтение памяти».
/// Всё выполняется на главном потоке; шаги протокола записаны подряд через async/await.
@MainActor
final class OmronSecureClient: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    enum Mode { case pair, read }

    var onStatus: ((String) -> Void)?
    /// Все записи из памяти тонометра после удачного чтения, от старых к новым.
    var onRecords: (([PressureSample]) -> Void)?
    var onPaired: (() -> Void)?
    var onFailure: ((String) -> Void)?

    // Профиль HEM-7188T1 (M2+ Connect / X2+ Connect).
    private static let recordsAddress = 0x01C4
    private static let recordSize = 16
    private static let recordCount = 30
    private static let blockSize = 0x38
    private static let settingsReadAddress = 0x0010
    private static let settingsWriteAddress = 0x0054
    private static let indexSize = 0x18
    private static let clockOffset = 0x2C
    private static let clockSize = 16

    private let omronService = CBUUID(string: "FE4A")
    private let infoService = CBUUID(string: "180A")
    private let unlockUUID = CBUUID(string: "B305B680-AEE7-11E1-A730-0002A5D5C51B")
    private let rxUUID = CBUUID(string: "49123040-AEE8-11E1-A74D-0002A5D5C51B")
    private let txUUID = CBUUID(string: "DB5B55E0-AEE7-11E1-965E-0002A5D5C51B")
    private let noticeUUID = CBUUID(string: "8858EB40-AEE8-11E1-BB67-0002A5D5C51B")
    private let modelUUID = CBUUID(string: "2A24")
    private let firmwareUUID = CBUUID(string: "2A26")
    private let softwareUUID = CBUUID(string: "2A28")

    private var central: CBCentralManager?
    private var device: CBPeripheral?
    private var characteristics: [CBUUID: CBCharacteristic] = [:]
    private var crypto: OmronSecureSession?
    private var mode = Mode.read
    private var isActive = false
    private var sessionTask: Task<Void, Never>?
    private var lastSessionAt = Date.distantPast

    // MARK: Управление

    func start(_ mode: Mode) {
        self.mode = mode
        isActive = true
        guard OmronCrypto.selfTest else {
            fail("Проверка шифрования не прошла — подключение к тонометру отключено")
            isActive = false
            return
        }
        if let central {
            if central.state == .poweredOn { scan() } else { centralManagerDidUpdateState(central) }
        } else {
            central = CBCentralManager(delegate: self, queue: .main)
        }
    }

    func stop() {
        isActive = false
        central?.stopScan()
        sessionTask?.cancel()
        failWaiter(OmronLinkError.failed("Остановлено"))
        closeLink()
    }

    private func scan() {
        guard isActive, device == nil, let central, central.state == .poweredOn else { return }
        // Тонометр выходит в эфир после замера или по кнопке Bluetooth — повторы нужны, чтобы увидеть каждый выход.
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
    }

    private func closeLink() {
        if let device { central?.cancelPeripheralConnection(device) }
        device = nil
        crypto = nil
        characteristics = [:]
        lastSessionAt = Date()
    }

    private func say(_ text: String) { onStatus?(text) }
    private func fail(_ text: String) { onFailure?(text) }

    // MARK: Ожидание ответов

    private enum Event: Equatable {
        case connected
        case services
        case characteristics(CBUUID)
        case subscribed(CBUUID)
        case value(CBUUID)
        case frame
    }

    private struct Waiter {
        let id: Int
        let event: Event
        let accept: (Data) -> Bool
        let continuation: CheckedContinuation<Data, Error>
    }

    private var waiter: Waiter?
    private var waiterID = 0

    /// Выполняет действие и ждёт событие от тонометра; по истечении времени — ошибка `timeout`.
    private func wait(_ event: Event, timeout: TimeInterval, step: String,
                      accept: @escaping (Data) -> Bool = { _ in true },
                      action: () -> Void) async throws -> Data {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
            waiterID += 1
            let id = waiterID
            waiter = Waiter(id: id, event: event, accept: accept, continuation: continuation)
            action()
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                guard let self, let current = self.waiter, current.id == id else { return }
                self.waiter = nil
                current.continuation.resume(throwing: OmronLinkError.timeout(step))
            }
        }
    }

    private func deliver(_ event: Event, _ data: Data = Data()) {
        guard let current = waiter, current.event == event, current.accept(data) else { return }
        waiter = nil
        current.continuation.resume(returning: data)
    }

    private func failWaiter(_ error: Error) {
        guard let current = waiter else { return }
        waiter = nil
        current.continuation.resume(throwing: error)
    }

    private func pause(_ seconds: TimeInterval) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    // MARK: CBCentralManagerDelegate

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn: scan()
        case .poweredOff: say("Bluetooth выключен")
        case .unauthorized: say("Нет доступа к Bluetooth: Настройки → Pulse Life → Bluetooth")
        case .unsupported: say("Bluetooth не поддерживается")
        default: say("Bluetooth недоступен")
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard isActive, device == nil, Date().timeIntervalSince(lastSessionAt) > 5 else { return }
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? ""
        let services = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []
        let maker = [UInt8]((advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data) ?? Data())
        // Код производителя Omron — 0x020E (в рассылке младшим байтом вперёд).
        let isOmron = maker.count >= 2 && maker[0] == 0x0E && maker[1] == 0x02
        guard isOmron || services.contains(omronService) || name.lowercased().hasPrefix("blesmart") else { return }

        // Во втором байте служебных данных бит 0x08 — тонометр в режиме сопряжения («P»).
        let pairingMode: Bool? = isOmron && maker.count >= 4 ? (maker[3] & 0x08 != 0) : nil
        if mode == .pair, pairingMode == false {
            say("Тонометр найден, но не в режиме сопряжения: удерживайте кнопку Bluetooth, пока не замигает «P»")
            return
        }
        if mode == .read, pairingMode == true {
            say("Тонометр в режиме сопряжения «P». Нажмите START/STOP, чтобы выйти из него, и сделайте замер")
            return
        }

        central.stopScan()
        device = peripheral
        peripheral.delegate = self
        sessionTask = Task { [weak self] in await self?.runSession(peripheral) }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard peripheral === device else { return }
        deliver(.connected)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard peripheral === device else { return }
        failWaiter(OmronLinkError.failed("Не удалось подключиться к тонометру"))
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard peripheral === device else { return }
        failWaiter(OmronLinkError.failed("Тонометр разорвал соединение"))
    }

    // MARK: CBPeripheralDelegate

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard peripheral === device else { return }
        deliver(.services)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard peripheral === device else { return }
        deliver(.characteristics(service.uuid))
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === device, waiter?.event == .subscribed(characteristic.uuid) else { return }
        if let error {
            failWaiter(OmronLinkError.failed("Тонометр не разрешил обмен (\(error.localizedDescription)). Подтвердите создание пары на телефоне и повторите"))
        } else {
            deliver(.subscribed(characteristic.uuid))
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === device, let error else { return }
        failWaiter(OmronLinkError.failed("Тонометр отклонил запись (\(error.localizedDescription))"))
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === device else { return }
        if error != nil {
            if waiter?.event == .value(characteristic.uuid) {
                failWaiter(OmronLinkError.failed("Тонометр не отдал служебные данные"))
            }
            return
        }
        guard let data = characteristic.value else { return }
        if characteristic.uuid == rxUUID {
            // Ответы памяти приходят зашифрованными; внутри — длина, тип, адрес, данные и контрольный XOR.
            guard let frame = crypto?.decrypt([UInt8](data)), frame.count >= 8, Int(frame[0]) == frame.count,
                  frame.reduce(0, ^) == 0 else { return }
            deliver(.frame, Data(frame))
        } else {
            deliver(.value(characteristic.uuid), data)
        }
    }

    // MARK: Сеанс

    private func runSession(_ peripheral: CBPeripheral) async {
        let pairing = mode == .pair
        do {
            say("Тонометр найден, подключаюсь…")
            _ = try await wait(.connected, timeout: 15, step: "подключение") { central?.connect(peripheral) }
            try await discover(peripheral)
            if pairing { try await checkModel(peripheral) }
            let session = OmronSecureSession(storedKey: pairing ? nil : OmronCredential.key)
            if !pairing, session.key == nil {
                throw OmronLinkError.failed("Тонометр ещё не сопряжён с Pulse Life")
            }
            crypto = session
            try await handshake(peripheral, session)
            if pairing {
                say("Ключ согласован, регистрирую приложение в тонометре…")
                try await registerPairing(peripheral)
                guard let key = session.key, key.count == 16 else {
                    throw OmronLinkError.failed("Тонометр не выдал ключ сопряжения")
                }
                OmronCredential.save(key)
                isActive = false
                closeLink()
                onPaired?()
                return
            }
            say("Читаю память тонометра…")
            let records = try await readRecords(peripheral)
            closeLink()
            onRecords?(records)
        } catch {
            closeLink()
            if isActive { fail(error.localizedDescription) }
            if pairing { isActive = false }
        }
        // При чтении продолжаем слушать: следующий замер серии придёт новым выходом тонометра в эфир.
        if isActive { scan() }
    }

    private func discover(_ peripheral: CBPeripheral) async throws {
        _ = try await wait(.services, timeout: 15, step: "поиск сервисов") {
            peripheral.discoverServices([omronService, infoService])
        }
        for service in peripheral.services ?? [] {
            _ = try await wait(.characteristics(service.uuid), timeout: 15, step: "поиск характеристик") {
                peripheral.discoverCharacteristics(nil, for: service)
            }
            for characteristic in service.characteristics ?? [] {
                characteristics[characteristic.uuid] = characteristic
            }
        }
        guard characteristics[unlockUUID] != nil, characteristics[rxUUID] != nil, characteristics[txUUID] != nil else {
            throw OmronLinkError.failed("Это не M2+ Connect: у тонометра нет нужных каналов обмена")
        }
    }

    /// Перед сопряжением (оно пишет в память тонометра) убеждаемся, что это именно M2+ / X2+ Connect.
    private func checkModel(_ peripheral: CBPeripheral) async throws {
        guard let characteristic = characteristics[modelUUID] else {
            throw OmronLinkError.failed("Тонометр не сообщил модель — сопряжение отменено, в тонометр ничего не записано")
        }
        let data = try await wait(.value(modelUUID), timeout: 10, step: "модель") {
            peripheral.readValue(for: characteristic)
        }
        let model = (String(data: data, encoding: .utf8) ?? "").trimmingCharacters(in: .controlCharacters.union(.whitespaces))
        let known = ["7188", "7183", "M2+", "X2+"].contains { model.uppercased().contains($0) }
        guard known else {
            throw OmronLinkError.failed("Модель «\(model)» не проверена для прямого сопряжения — отменено, в тонометр ничего не записано")
        }
    }

    private func write(_ peripheral: CBPeripheral, _ bytes: [UInt8], to uuid: CBUUID) {
        guard let characteristic = characteristics[uuid] else { return }
        peripheral.writeValue(Data(bytes), for: characteristic, type: .withResponse)
    }

    /// Запрос по управляющему каналу и ответ с нужным началом; FF xx — отказ тонометра.
    private func exchange(_ peripheral: CBPeripheral, _ packet: [UInt8], prefix: [UInt8], step: String) async throws -> [UInt8] {
        let data = try await wait(.value(unlockUUID), timeout: 8, step: step, accept: { reply in
            reply.starts(with: prefix) || (reply.count >= 2 && reply[reply.startIndex] == 0xFF)
        }) {
            write(peripheral, packet, to: unlockUUID)
        }
        let reply = [UInt8](data)
        guard reply.starts(with: prefix) else {
            let code = reply.count > 1 ? String(format: "%02X", reply[1]) : "?"
            throw OmronLinkError.failed(mode == .pair
                ? "Тонометр отклонил сопряжение (код \(code)): он не в режиме «P» или привязан к другому приложению"
                : "Тонометр не принял сохранённый ключ (код \(code)) — сопрягите его заново")
        }
        return reply
    }

    private func handshake(_ peripheral: CBPeripheral, _ session: OmronSecureSession) async throws {
        // Эталонная реализация перед рукопожатием читает версии прошивки — повторяем, ошибки не важны.
        for uuid in [firmwareUUID, softwareUUID] {
            guard let characteristic = characteristics[uuid] else { continue }
            _ = try? await wait(.value(uuid), timeout: 5, step: "версия") { peripheral.readValue(for: characteristic) }
        }
        // Подписки включаются один раз и держатся до конца: иначе тонометр отклоняет запрос сопряжения.
        // При первом подключении здесь же iPhone спрашивает разрешение на создание пары — ждём дольше.
        for uuid in [unlockUUID, rxUUID, noticeUUID] {
            guard let characteristic = characteristics[uuid] else { continue }
            _ = try await wait(.subscribed(uuid), timeout: mode == .pair ? 45 : 20, step: "подписка") {
                peripheral.setNotifyValue(true, for: characteristic)
            }
        }
        await pause(0.75)

        // Обмен случайным числом: 11 + 4 байта + 15 нулей, в ответ 91 00 и те же 4 байта.
        let token = OmronCrypto.random(4)
        let greeting: [UInt8] = [0x11] + token + [UInt8](repeating: 0, count: 15)
        let expected: [UInt8] = [0x91, 0x00] + token
        _ = try await wait(.value(unlockUUID), timeout: 8, step: "приветствие", accept: { reply in
            reply.count >= 6 && [UInt8](reply.prefix(6)) == expected
        }) {
            write(peripheral, greeting, to: unlockUUID)
        }

        if session.isBonding {
            let response = try await exchange(peripheral, session.pairRequest(), prefix: [0xF0, 0x81], step: "обмен ключами")
            try session.acceptPairResponse(response)
        }
        let started = try await exchange(peripheral, try session.startEncryptionRequest(), prefix: [0xF0, 0x85], step: "шифрование")
        let confirmed = try await exchange(peripheral, try session.challengeRequest(started), prefix: [0xF0, 0x86], step: "проверка ключа")
        try session.acceptChallengeResponse(confirmed)

        // Авторизация: 20 01 00 + 17 нулей; ответ A0 01 xx и состояние (0 — ждать, 1 — готово, 2 — отказ).
        let deadline = Date().addingTimeInterval(30)
        while true {
            var authorize: [UInt8] = [0x20, 0x01, 0x00]
            authorize += [UInt8](repeating: 0, count: 17)
            let request = try session.encrypt(authorize)
            let reply = try await exchange(peripheral, request, prefix: [0xC0], step: "авторизация")
            guard let plain = session.decrypt(reply), plain.count == 4, plain[0] == 0xA0, plain[2] == 0, plain[3] != 2 else {
                throw OmronLinkError.failed("Тонометр отказал в авторизации")
            }
            if plain[3] == 1 { break }
            guard Date() < deadline else { throw OmronLinkError.failed("Тонометр не завершил авторизацию") }
            await pause(0.5)
        }
    }

    // MARK: Память тонометра

    /// Команда памяти и ответ на неё. Каждая попытка шифруется заново: счётчик пакета тонометр дважды не примет.
    private func command(_ peripheral: CBPeripheral, _ plain: [UInt8]) async throws -> [UInt8] {
        guard let session = crypto, let tx = characteristics[txUUID] else {
            throw OmronLinkError.failed("Защищённый сеанс не установлен")
        }
        let closeType: [UInt8] = [0x8F, 0x00]
        let expectedType: [UInt8] = plain[1] == 0x0F ? closeType : [plain[1] | 0x80, plain[2]]
        let address = Array(plain[3..<5])
        let type: CBCharacteristicWriteType = tx.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
        var attempt = 0
        while true {
            attempt += 1
            let packet = try session.encrypt(plain)
            do {
                let data = try await wait(.frame, timeout: 5, step: "память", accept: { reply in
                    let frame = [UInt8](reply)
                    let replyType = Array(frame[1..<3])
                    // 8F 00 — и подтверждение закрытия, и отказ: принимаем всегда.
                    return replyType == closeType || (replyType == expectedType && Array(frame[3..<5]) == address)
                }) {
                    peripheral.writeValue(Data(packet), for: tx, type: type)
                }
                let frame = [UInt8](data)
                if Array(frame[1..<3]) == closeType, expectedType != closeType {
                    throw OmronLinkError.failed("Тонометр отклонил команду (код \(String(format: "%02X", frame[6])))")
                }
                return frame
            } catch OmronLinkError.timeout(let step) {
                guard attempt < 3, peripheral.state == .connected else { throw OmronLinkError.timeout(step) }
                await pause(0.25)
            }
        }
    }

    private func checksum(_ bytes: [UInt8]) -> UInt8 { bytes.reduce(0, ^) }

    private func openMemory(_ peripheral: CBPeripheral) async throws {
        let frame = try await command(peripheral, [0x08, 0x00, 0x00, 0x00, 0x00, 0x10, 0x00, 0x18])
        guard frame[1] == 0x80, frame[2] == 0x00, frame[frame.count - 2] == 0 else {
            throw OmronLinkError.failed("Тонометр не открыл доступ к памяти")
        }
    }

    /// Закрывает сеанс памяти; возвращает код результата (0 — принято).
    @discardableResult
    private func closeMemory(_ peripheral: CBPeripheral, failed: Bool) async throws -> UInt8 {
        let frame = try await command(peripheral, failed ? [0x08, 0x0F, 0xFF, 0xFF, 0xFF, 0x00, 0x00, 0xF8]
                                                         : [0x08, 0x0F, 0x00, 0x00, 0x00, 0x00, 0x00, 0x07])
        return frame[6]
    }

    private func readBlock(_ peripheral: CBPeripheral, address: Int, size: Int) async throws -> [UInt8] {
        var request: [UInt8] = [0x08, 0x01, 0x00, UInt8(address >> 8), UInt8(address & 0xFF), UInt8(size)]
        request += [0x00, checksum(request)]
        let frame = try await command(peripheral, request)
        let length = Int(frame[5])
        guard frame[1] == 0x81, frame[2] == 0x00 else {
            throw OmronLinkError.failed("Неожиданный ответ тонометра на чтение памяти \(String(format: "%04X", address))")
        }
        // Короткий ответ с ненулевым кодом вместо данных — отказ, а не сбой связи.
        if frame.count == 8, frame[6] != 0 {
            throw OmronLinkError.refused(address: address, code: frame[6])
        }
        guard length == size, frame.count >= length + 8 else {
            throw OmronLinkError.failed("Тонометр отдал блок памяти \(String(format: "%04X", address)) не целиком (\(length) из \(size) байт)")
        }
        return Array(frame[6..<(6 + length)])
    }

    private func writeBlock(_ peripheral: CBPeripheral, address: Int, data: [UInt8]) async throws {
        var request: [UInt8] = [UInt8(data.count + 8), 0x01, 0xC0, UInt8(address >> 8), UInt8(address & 0xFF), UInt8(data.count)]
        request += data
        request += [0x00, checksum(request)]
        let frame = try await command(peripheral, request)
        guard frame[1] == 0x81, frame[2] == 0xC0, frame[frame.count - 2] == 0 else {
            throw OmronLinkError.failed("Тонометр не принял запись в блок \(String(format: "%04X", address))")
        }
    }

    /// Регистрация приложения при сопряжении: копия индекса и запись часов с текущим временем.
    /// Пишем только после того, как оба блока целиком прочитаны и запись часов собрана.
    private func registerPairing(_ peripheral: CBPeripheral) async throws {
        try await openMemory(peripheral)
        do {
            let head = try await readBlock(peripheral, address: Self.settingsReadAddress, size: Self.clockOffset)
            let tail = try await readBlock(peripheral, address: Self.settingsReadAddress + Self.clockOffset,
                                           size: max(Self.clockSize, Self.indexSize))
            let clock = try Self.clockRecord(tail, now: Date())
            try await writeBlock(peripheral, address: Self.settingsWriteAddress, data: Array(head[0..<Self.indexSize]))
            try await writeBlock(peripheral, address: Self.settingsWriteAddress + Self.clockOffset, data: clock)
        } catch {
            _ = try? await closeMemory(peripheral, failed: true)
            throw error
        }
        guard try await closeMemory(peripheral, failed: false) == 0 else {
            throw OmronLinkError.failed("Тонометр не подтвердил регистрацию — сопряжение не сохранено")
        }
    }

    /// Запись часов: флаг в байте 4, время в байтах 8…13 (год−2000, месяц, день, час, минута, секунда),
    /// в байте 14 — сумма первых четырнадцати.
    static func clockRecord(_ tail: [UInt8], now: Date) throws -> [UInt8] {
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: now)
        guard tail.count >= clockSize, let year = parts.year, year >= 2000, year <= 2255 else {
            throw OmronLinkError.failed("Не удалось собрать запись часов — в тонометр ничего не записано")
        }
        var block = Array(tail[0..<clockSize])
        block[4] |= 1
        block[8] = UInt8(year - 2000)
        block[9] = UInt8(parts.month ?? 1)
        block[10] = UInt8(parts.day ?? 1)
        block[11] = UInt8(parts.hour ?? 0)
        block[12] = UInt8(parts.minute ?? 0)
        block[13] = UInt8(parts.second ?? 0)
        block[14] = UInt8(block[0..<14].reduce(0) { ($0 + Int($1)) & 0xFF })
        return block
    }

    /// Читает все 30 ячеек памяти. В тонометр ничего не пишет.
    private func readRecords(_ peripheral: CBPeripheral) async throws -> [PressureSample] {
        try await openMemory(peripheral)
        var raw: [UInt8] = []
        do {
            let total = Self.recordCount * Self.recordSize
            var refused = false
            while raw.count < total, !refused {
                let size = min(Self.blockSize, total - raw.count)
                do {
                    raw += try await readBlock(peripheral, address: Self.recordsAddress + raw.count, size: size)
                } catch OmronLinkError.refused {
                    refused = true
                }
            }
            if refused {
                // Блок задел ещё не записанные ячейки. Дочитываем по одной ячейке, пока тонометр их отдаёт:
                // первый отказ или пустая ячейка — конец записанных замеров.
                raw.removeLast(raw.count % Self.recordSize)
                while raw.count < total {
                    do {
                        let slot = try await readBlock(peripheral, address: Self.recordsAddress + raw.count,
                                                       size: Self.recordSize)
                        if slot.allSatisfy({ $0 == 0xFF }) { break }
                        raw += slot
                    } catch OmronLinkError.refused {
                        break
                    }
                }
            }
        } catch {
            _ = try? await closeMemory(peripheral, failed: true)
            throw error
        }
        _ = try? await closeMemory(peripheral, failed: false)

        var records: [PressureSample] = []
        for offset in stride(from: 0, to: raw.count, by: Self.recordSize) {
            if let sample = Self.record(Array(raw[offset..<(offset + Self.recordSize)])) { records.append(sample) }
        }
        return records.sorted { $0.date < $1.date }
    }

    /// Ячейка памяти: [0] верхнее − 25 (больше 0xE1 — пусто), [1] нижнее, [2] пульс, [3] год − 2000 (6 бит),
    /// [4…5] час, день, месяц, нерегулярный пульс, движение; [6…7] секунды и минуты.
    static func record(_ bytes: [UInt8]) -> PressureSample? {
        guard bytes.count >= 8, bytes[0] <= 0xE1 else { return nil }
        let flags1 = Int(bytes[4]) | Int(bytes[5]) << 8
        let flags2 = Int(bytes[6]) | Int(bytes[7]) << 8
        if bytes[1] == 0, bytes[2] == 0, bytes[3] & 0x3F == 0, flags1 == 0, flags2 == 0 { return nil }

        var parts = DateComponents()
        parts.year = 2000 + Int(bytes[3] & 0x3F)
        parts.month = (flags1 >> 10) & 0x0F
        parts.day = (flags1 >> 5) & 0x1F
        parts.hour = flags1 & 0x1F
        parts.minute = min((flags2 >> 6) & 0x3F, 59)
        parts.second = min(flags2 & 0x3F, 59)
        guard let month = parts.month, (1...12).contains(month), let day = parts.day, (1...31).contains(day),
              let hour = parts.hour, hour < 24, let date = Calendar.current.date(from: parts),
              date < Date().addingTimeInterval(2 * 86_400), (parts.year ?? 0) >= 2010 else { return nil }

        let systolic = Double(Int(bytes[0]) + 25)
        let diastolic = Double(bytes[1])
        guard systolic > 40, systolic < 300, diastolic > 20, diastolic < 200, systolic > diastolic else { return nil }
        let pulse = Double(bytes[2])
        return PressureSample(date: date, deviceDate: date, systolic: systolic, diastolic: diastolic,
                              pulse: pulse > 20 && pulse < 250 ? pulse : nil,
                              irregularPulse: (flags1 >> 14) & 0x01 != 0, bodyMovement: (flags1 >> 15) & 0x01 != 0)
    }
}
