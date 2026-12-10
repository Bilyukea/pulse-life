import Foundation

struct OFFProduct {
    var name: String
    var brand: String
    var kcal: Double
    var protein: Double
    var fat: Double
    var carbs: Double
    var servingGrams: Double?
}

/// Поиск упакованного продукта по штрихкоду в Open Food Facts.
enum OpenFoodFactsClient {
    private static let userAgent = "PulseLife/0.2 (personal iOS app; github.com/Bilyukea)"

    static func fetch(barcode: String) async -> OFFProduct? {
        let code = barcode.filter(\.isNumber)
        guard !code.isEmpty,
              let url = URL(string: "https://world.openfoodfacts.org/api/v2/product/\(code).json"
                + "?fields=product_name,product_name_pl,product_name_en,brands,nutriments,serving_quantity")
        else { return nil }

        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 15

        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let object = try? JSONSerialization.jsonObject(with: data),
              let root = object as? [String: Any],
              let product = root["product"] as? [String: Any]
        else { return nil }

        let names = ["product_name_pl", "product_name", "product_name_en"]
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
            name: name.isEmpty ? "Продукт \(code)" : name,
            brand: brand,
            kcal: kcal ?? 0,
            protein: number(nutriments["proteins_100g"]) ?? 0,
            fat: number(nutriments["fat_100g"]) ?? 0,
            carbs: number(nutriments["carbohydrates_100g"]) ?? 0,
            servingGrams: serving)
    }

    /// В ответах числа приходят то числом, то строкой.
    private static func number(_ value: Any?) -> Double? {
        if let number = value as? NSNumber { return number.doubleValue }
        if let string = value as? String {
            return Double(string.replacingOccurrences(of: ",", with: "."))
        }
        return nil
    }
}
