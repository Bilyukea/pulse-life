import Foundation

struct USDAFood {
    var fdcId: Int
    var description: String
    var kcal: Double
    var protein: Double
    var fat: Double
    var carbs: Double
}

enum USDAError: LocalizedError {
    case rateLimited, failed

    var errorDescription: String? {
        switch self {
        case .rateLimited:
            return "Лимит запросов USDA исчерпан (общий ключ — 30 в час). Добавьте свой бесплатный ключ в настройках."
        case .failed:
            return "USDA не ответил. Проверьте сеть."
        }
    }
}

/// USDA FoodData Central: базовые продукты без упаковки (фрукты, мясо, крупы).
/// Пока сервера нет, запрос идёт прямо с телефона: с общим ключом DEMO_KEY
/// или со своим бесплатным ключом из настроек. На этапе 3 запросы переедут на сервер.
enum USDAClient {
    static let keyDefaultsName = "usdaApiKey"

    static func search(_ englishQuery: String) async throws -> [USDAFood] {
        let stored = UserDefaults.standard.string(forKey: keyDefaultsName)?
            .trimmingCharacters(in: .whitespaces) ?? ""
        var components = URLComponents(string: "https://api.nal.usda.gov/fdc/v1/foods/search")!
        components.queryItems = [
            URLQueryItem(name: "api_key", value: stored.isEmpty ? "DEMO_KEY" : stored),
            URLQueryItem(name: "query", value: englishQuery),
            URLQueryItem(name: "dataType", value: "Foundation,SR Legacy"),
            URLQueryItem(name: "pageSize", value: "15"),
        ]
        guard let url = components.url else { return [] }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw USDAError.failed
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 429 { throw USDAError.rateLimited }
        guard status == 200,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { throw USDAError.failed }

        let foods = root["foods"] as? [[String: Any]] ?? []
        return foods.compactMap(parse)
    }

    private static func parse(_ food: [String: Any]) -> USDAFood? {
        guard let id = food["fdcId"] as? Int,
              let description = food["description"] as? String else { return nil }
        var byId: [Int: (value: Double, unit: String)] = [:]
        for nutrient in food["foodNutrients"] as? [[String: Any]] ?? [] {
            guard let nid = nutrient["nutrientId"] as? Int,
                  let value = OpenFoodFactsClient.number(nutrient["value"]) else { continue }
            byId[nid] = (value, (nutrient["unitName"] as? String ?? "").uppercased())
        }
        let protein = byId[1003]?.value ?? 0
        let fat = byId[1004]?.value ?? 0
        let carbs = byId[1005]?.value ?? 0
        // Энергия: 1008 — ккал; у продуктов Foundation бывает только 2047/2048 (по Этуотеру).
        var kcal: Double?
        for nid in [1008, 2047, 2048] {
            if let entry = byId[nid], entry.unit == "KCAL" { kcal = entry.value; break }
        }
        if kcal == nil, protein + fat + carbs > 0 {
            kcal = protein * 4 + carbs * 4 + fat * 9
        }
        guard let energy = kcal, energy > 0 else { return nil }
        return USDAFood(fdcId: id, description: description,
                        kcal: energy, protein: protein, fat: fat, carbs: carbs)
    }
}
