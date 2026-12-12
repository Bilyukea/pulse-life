import Foundation
import SwiftData

/// Забирает чеки Biedronka и Lidl с сервера Pulse Receipts и раскладывает их в «Покупки».
@MainActor
final class ReceiptsService: ObservableObject {
    static let shared = ReceiptsService()

    static let defaultURL = "https://receipts.restasystem-portal.com"
    private static let urlKey = "receipts.url"
    private static let sinceKey = "receipts.since"
    private static let sinceIdKey = "receipts.sinceId"
    private static let cursorVersionKey = "receipts.cursorVersion"
    /// 2 — курсор (updated_at, id). В 0.4.1 курсор терял чеки, сохранённые сервером в одну секунду,
    /// поэтому при переходе на версию 2 чеки один раз загружаются заново (без дублей).
    private static let cursorVersion = 2
    private static let lastSyncKey = "receipts.lastSync"
    private static let tokenAccount = "receipts.apiToken"

    @Published private(set) var isSyncing = false
    @Published private(set) var lastError: String?
    @Published private(set) var lastResult: String?
    @Published private(set) var status: ServerStatus?

    var baseURL: String {
        get { UserDefaults.standard.string(forKey: Self.urlKey) ?? Self.defaultURL }
        set { UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Self.urlKey) }
    }

    var token: String {
        get { KeychainStore.get(Self.tokenAccount) ?? "" }
        set {
            KeychainStore.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), for: Self.tokenAccount)
            objectWillChange.send()
        }
    }

    var isConfigured: Bool { !token.isEmpty && URL(string: baseURL) != nil }

    var lastSync: Date? {
        let t = UserDefaults.standard.double(forKey: Self.lastSyncKey)
        return t > 0 ? Date(timeIntervalSince1970: t) : nil
    }

    // MARK: - Модели ответа сервера

    struct ServerStatus: Decodable {
        struct Source: Decodable {
            let connected: Bool
            let receipts: Int
            let last_ok: String?
            let last_error: String?
        }
        let version: String
        let sources: [String: Source]
        let next_sync: String?
    }

    private struct ReceiptsPage: Decodable {
        let receipts: [ReceiptDTO]
        let next_since: String?
        let next_since_id: String?
        let has_more: Bool
    }

    private struct ReceiptDTO: Decodable {
        struct Store: Decodable { let name: String?; let address: String? }
        struct Item: Decodable {
            let name: String
            let quantity: Double
            let is_weight: Bool?
            let unit_price: Double
            let discount: Double?
            let total: Double
            let ean: String?
        }
        let id: String
        let chain: String
        let date: String
        let store: Store
        let total: Double
        let discount: Double?
        let items: [Item]
    }

    // MARK: - Запросы

    private func request(_ path: String, query: [URLQueryItem] = [], method: String = "GET") throws -> URLRequest {
        guard var components = URLComponents(string: baseURL.hasSuffix("/") ? String(baseURL.dropLast()) + path : baseURL + path)
        else { throw ReceiptsError.message("Неверный адрес сервера") }
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url else { throw ReceiptsError.message("Неверный адрес сервера") }
        var req = URLRequest(url: url, timeoutInterval: 60)
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        return req
    }

    private func load<T: Decodable>(_ req: URLRequest, as type: T.Type) async throws -> T {
        let (data, response) = try await URLSession.shared.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch code {
        case 200: break
        case 401: throw ReceiptsError.message("Сервер не принял токен — проверьте API_TOKEN")
        case 503: throw ReceiptsError.message("Сервер чеков недоступен (503)")
        default: throw ReceiptsError.message("Сервер ответил кодом \(code)")
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw ReceiptsError.message("Не удалось разобрать ответ сервера")
        }
    }

    enum ReceiptsError: LocalizedError {
        case message(String)
        var errorDescription: String? { if case .message(let text) = self { return text }; return nil }
    }

    func refreshStatus() async {
        guard isConfigured else { return }
        do {
            status = try await load(try request("/api/status"), as: ServerStatus.self)
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Синхронизация при открытии приложения — не чаще раза в 2 часа.
    func syncIfNeeded() {
        guard isConfigured, !isSyncing else { return }
        let cursorOutdated = UserDefaults.standard.integer(forKey: Self.cursorVersionKey) < Self.cursorVersion
        if !cursorOutdated, let last = lastSync, Date().timeIntervalSince(last) < 2 * 3600 { return }
        Task { await sync() }
    }

    /// Просит сервер забрать новые чеки из магазинов прямо сейчас, затем загружает их в приложение.
    func syncWithServerFetch() async {
        guard isConfigured else { return }
        isSyncing = true
        do {
            _ = try await URLSession.shared.data(for: try request("/api/sync", method: "POST"))
        } catch {
            // не критично: ниже всё равно заберём то, что уже есть на сервере
        }
        isSyncing = false
        await sync()
    }

    /// Полная перезагрузка: заново проходит все чеки на сервере (дубли не появятся).
    func resyncAll() async {
        resetCursor()
        await sync()
    }

    private func resetCursor() {
        UserDefaults.standard.removeObject(forKey: Self.sinceKey)
        UserDefaults.standard.removeObject(forKey: Self.sinceIdKey)
    }

    func sync() async {
        guard isConfigured, !isSyncing else { return }
        isSyncing = true
        lastError = nil
        defer { isSyncing = false }
        if UserDefaults.standard.integer(forKey: Self.cursorVersionKey) < Self.cursorVersion {
            resetCursor()
            UserDefaults.standard.set(Self.cursorVersion, forKey: Self.cursorVersionKey)
        }
        let context = MainStore.shared.container.mainContext
        var added = 0, updated = 0
        do {
            var existing = try existingImported(context)
            var since = UserDefaults.standard.string(forKey: Self.sinceKey)
            var sinceId = UserDefaults.standard.string(forKey: Self.sinceIdKey)
            for _ in 0..<50 {
                var query = [URLQueryItem(name: "limit", value: "2000")]
                if let since { query.append(URLQueryItem(name: "since", value: since)) }
                if let sinceId { query.append(URLQueryItem(name: "since_id", value: sinceId)) }
                let page = try await load(try request("/api/receipts", query: query), as: ReceiptsPage.self)
                for dto in page.receipts {
                    if let purchase = existing[dto.id] {
                        apply(dto, to: purchase)
                        updated += 1
                    } else {
                        let purchase = Purchase(date: Date(), store: "", total: 0)
                        apply(dto, to: purchase)
                        context.insert(purchase)
                        existing[dto.id] = purchase
                        added += 1
                    }
                }
                try context.save()
                if let next = page.next_since {
                    since = next
                    UserDefaults.standard.set(next, forKey: Self.sinceKey)
                }
                if let nextId = page.next_since_id {
                    sinceId = nextId
                    UserDefaults.standard.set(nextId, forKey: Self.sinceIdKey)
                }
                if !page.has_more || page.receipts.isEmpty { break }
            }
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.lastSyncKey)
            lastResult = added + updated == 0 ? "Новых чеков нет" : "Новых чеков: \(added)" + (updated > 0 ? ", обновлено: \(updated)" : "")
            await refreshStatus()
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func existingImported(_ context: ModelContext) throws -> [String: Purchase] {
        let descriptor = FetchDescriptor<Purchase>(predicate: #Predicate { $0.externalId != "" })
        var map: [String: Purchase] = [:]
        for purchase in try context.fetch(descriptor) { map[purchase.externalId] = purchase }
        return map
    }

    private func apply(_ dto: ReceiptDTO, to purchase: Purchase) {
        purchase.externalId = dto.id
        purchase.chain = dto.chain
        purchase.store = Self.chainTitle(dto.chain)
        purchase.branch = Self.branch(from: dto.store, chain: dto.chain)
        purchase.date = Self.parseDate(dto.date) ?? purchase.date
        purchase.discount = dto.discount ?? 0
        let convert = Prefs.bool(Prefs.convertToBase)
        let unitMemory = BaseUnitMemory.all()
        purchase.lines = dto.items.map { item in
            var line = PurchaseLine(name: item.name,
                                    quantity: item.quantity,
                                    price: item.unit_price,
                                    category: FoodCategory.guess(item.name),
                                    discount: (item.discount ?? 0) > 0 ? item.discount : nil,
                                    paid: item.total,
                                    ean: item.ean,
                                    isWeight: item.is_weight)
            if convert {
                let base = BaseUnitResolver.resolve(name: item.name, isWeight: item.is_weight, memory: unitMemory)
                line.baseUnit = base.unit
                line.basePerItem = base.perItem
            }
            return line
        }
        purchase.total = dto.total   // итог чека, как на кассе
    }

    nonisolated static func chainTitle(_ chain: String) -> String {
        switch chain {
        case "biedronka": return "Biedronka"
        case "lidl": return "Lidl"
        default: return chain.capitalized
        }
    }

    private static func branch(from store: ReceiptDTO.Store, chain: String) -> String {
        if let address = store.address, !address.isEmpty { return address }
        guard var name = store.name else { return "" }
        for prefix in ["Biedronka — ", "Lidl — "] where name.hasPrefix(prefix) {
            name.removeFirst(prefix.count)
        }
        return name == chainTitle(chain) ? "" : name
    }

    private static func parseDate(_ text: String) -> Date? {
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let date = plain.date(from: text) { return date }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: text)
    }
}
