import Foundation

struct OFFProduct {
    var code: String = ""
    var name: String
    var brand: String
    var kcal: Double
    var protein: Double
    var fat: Double
    var carbs: Double
    var servingGrams: Double?
}

/// Open Food Facts: поиск упакованного продукта по штрихкоду и по названию.
enum OpenFoodFactsClient {
    private static let userAgent = "PulseLife/0.3 (personal iOS app; github.com/Bilyukea)"
    private static let fields = "code,product_name,product_name_pl,product_name_ru,product_name_en,brands,nutriments,serving_quantity"

    static func fetch(barcode: String) async -> OFFProduct? {
        let code = barcode.filter(\.isNumber)
        guard !code.isEmpty,
              let url = URL(string: "https://world.openfoodfacts.org/api/v2/product/\(code).json?fields=\(fields)"),
              let root = await json(url),
              let product = root["product"] as? [String: Any]
        else { return nil }
        var result = parse(product)
        result?.code = code
        if result?.name.isEmpty == true { result?.name = "Продукт \(code)" }
        return result
    }

    /// Поиск по названию. Лимит Open Food Facts — около 10 таких запросов в минуту.
    static func search(_ text: String) async throws -> [OFFProduct] {
        var components = URLComponents(string: "https://world.openfoodfacts.org/cgi/search.pl")!
        components.queryItems = [
            URLQueryItem(name: "search_terms", value: text),
            URLQueryItem(name: "search_simple", value: "1"),
            URLQueryItem(name: "action", value: "process"),
            URLQueryItem(name: "json", value: "1"),
            URLQueryItem(name: "page_size", value: "20"),
            URLQueryItem(name: "fields", value: fields),
        ]
        guard let url = components.url else { return [] }
        guard let root = await json(url, timeout: 20) else { throw URLError(.cannotLoadFromNetwork) }
        let products = root["products"] as? [[String: Any]] ?? []
        return products.compactMap { item in
            guard var product = parse(item), !product.name.isEmpty, product.kcal > 0 else { return nil }
            product.code = (item["code"] as? String ?? "").filter(\.isNumber)
            return product
        }
    }

    // MARK: - Разбор

    private static func json(_ url: URL, timeout: TimeInterval = 15) async -> [String: Any]? {
        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = timeout
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let object = try? JSONSerialization.jsonObject(with: data)
        else { return nil }
        return object as? [String: Any]
    }

    private static func parse(_ product: [String: Any]) -> OFFProduct? {
        let names = ["product_name_pl", "product_name_ru", "product_name", "product_name_en"]
        let name = names.compactMap { product[$0] as? String }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? ""
        let nutriments = product["nutriments"] as? [String: Any] ?? [:]

        var kcal = number(nutriments["energy-kcal_100g"])
        if kcal == nil, let kilojoules = number(nutriments["energy_100g"]) {
            kcal = kilojoules / 4.184
        }
        // Без названия и без калорий запись бесполезна — пусть пользователь заполнит сам.
        guard !name.isEmpty || kcal != nil else { return nil }

        let brand = (product["brands"] as? String)?
            .split(separator: ",").first
            .map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        let serving = number(product["serving_quantity"]).flatMap { $0 > 0 ? $0 : nil }

        return OFFProduct(
            name: name,
            brand: brand,
            kcal: kcal ?? 0,
            protein: number(nutriments["proteins_100g"]) ?? 0,
            fat: number(nutriments["fat_100g"]) ?? 0,
            carbs: number(nutriments["carbohydrates_100g"]) ?? 0,
            servingGrams: serving)
    }

    /// В ответах числа приходят то числом, то строкой.
    static func number(_ value: Any?) -> Double? {
        if let number = value as? NSNumber { return number.doubleValue }
        if let string = value as? String {
            return Double(string.replacingOccurrences(of: ",", with: "."))
        }
        return nil
    }
}
