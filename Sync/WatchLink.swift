import Foundation
import WatchConnectivity

/// Связь iPhone и часов.
/// Часы → iPhone: записи (вода, кофе, еда, тренировка) через `transferUserInfo` — доставка
/// гарантирована и переживает выключенное приложение; если iPhone на связи, ещё и `sendMessage`,
/// чтобы запись появилась за секунды. Дубли iPhone отсекает по `uid`.
/// iPhone → часы: итоги дня, программы и избранное через `applicationContext`.
final class WatchLink: NSObject, WCSessionDelegate {
    static let shared = WatchLink()

    /// iPhone: пришла запись с часов. Вызывается на главном потоке.
    var onReceive: (([String: Any]) -> Void)?
    /// Часы: пришли новые данные с iPhone. Вызывается на главном потоке.
    var onContext: (([String: Any]) -> Void)?
    /// iPhone: пришёл файл с часов (итог тренировки с посекундной записью). Вызывается на главном потоке.
    var onFile: ((Data, [String: Any]) -> Void)?

    private var outbox: [[String: Any]] = []
    private var fileOutbox: [(url: URL, metadata: [String: Any])] = []

    func activate() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        session.delegate = self
        session.activate()
    }

    /// Часы → iPhone.
    func send(_ payload: [String: Any]) {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated else {
            outbox.append(payload)
            return
        }
        deliver(payload, via: session)
    }

    private func deliver(_ payload: [String: Any], via session: WCSession) {
        session.transferUserInfo(payload)
        if session.isReachable {
            session.sendMessage(payload, replyHandler: nil, errorHandler: nil)
        }
    }

    /// Живые данные тренировки, в обе стороны: уходят, только если вторая сторона сейчас на связи.
    func sendLive(_ payload: [String: Any]) {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated, session.isReachable else { return }
        session.sendMessage(payload, replyHandler: nil, errorHandler: nil)
    }

    /// Часы → iPhone: большие данные файлом (доставка гарантирована, размер не ограничен словарём).
    @discardableResult
    func sendFile(_ data: Data, metadata: [String: Any]) -> Bool {
        guard WCSession.isSupported() else { return false }
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let url = folder.appendingPathComponent("transfer-\(UUID().uuidString).json")
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            return false
        }
        let session = WCSession.default
        guard session.activationState == .activated else {
            fileOutbox.append((url, metadata))
            return true
        }
        session.transferFile(url, metadata: metadata)
        return true
    }

    /// iPhone → часы. Повторная отправка тех же данных ничего не стоит.
    func updateContext(_ context: [String: Any]) {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated else { return }
        #if os(iOS)
        guard session.isPaired, session.isWatchAppInstalled else { return }
        #endif
        try? session.updateApplicationContext(context)
    }

    // MARK: - WCSessionDelegate

    func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        guard state == .activated else { return }
        let pending = outbox
        let context = session.receivedApplicationContext
        DispatchQueue.main.async {
            self.outbox.removeAll()
            for payload in pending { self.deliver(payload, via: session) }
            let files = self.fileOutbox
            self.fileOutbox.removeAll()
            for file in files { session.transferFile(file.url, metadata: file.metadata) }
            if !context.isEmpty { self.onContext?(context) }
        }
    }

    #if os(iOS)
    func sessionDidBecomeInactive(_ session: WCSession) {}

    func sessionDidDeactivate(_ session: WCSession) {
        // Пользователь сменил часы — переподключаемся к новым.
        session.activate()
    }
    #endif

    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        DispatchQueue.main.async { self.onReceive?(userInfo) }
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        DispatchQueue.main.async { self.onReceive?(message) }
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        DispatchQueue.main.async { self.onContext?(applicationContext) }
    }

    func session(_ session: WCSession, didReceive file: WCSessionFile) {
        // Файл удаляется сразу после выхода из метода — читаем его здесь же.
        guard let data = try? Data(contentsOf: file.fileURL) else { return }
        let metadata = file.metadata ?? [:]
        DispatchQueue.main.async { self.onFile?(data, metadata) }
    }

    func session(_ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: Error?) {
        if error == nil {
            try? FileManager.default.removeItem(at: fileTransfer.file.fileURL)
        }
    }
}
