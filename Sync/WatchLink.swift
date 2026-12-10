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

    private var outbox: [[String: Any]] = []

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
}
