import Foundation

/// Напитки с кофеином: типичное содержание кофеина и объём одной чашки (для водного баланса).
enum CoffeeDrink: String, CaseIterable, Identifiable {
    case espresso = "Эспрессо"
    case doubleEspresso = "Двойной эспрессо"
    case americano = "Американо"
    case cappuccino = "Капучино"
    case latte = "Латте"
    case filter = "Фильтр"
    case instant = "Растворимый"
    case blackTea = "Чай чёрный"
    case greenTea = "Чай зелёный"

    var id: String { rawValue }

    var caffeineMg: Double {
        switch self {
        case .espresso, .cappuccino, .latte: return 65
        case .doubleEspresso: return 130
        case .americano: return 95
        case .filter: return 120
        case .instant: return 60
        case .blackTea: return 45
        case .greenTea: return 30
        }
    }

    /// Объём чашки, мл — засчитывается в выпитую воду.
    var volumeMl: Double {
        switch self {
        case .espresso: return 30
        case .doubleEspresso: return 60
        case .cappuccino: return 180
        case .americano, .filter, .instant, .latte: return 250
        case .blackTea, .greenTea: return 350
        }
    }

    var isTea: Bool { self == .blackTea || self == .greenTea }
}

/// Угадывает, что продукт — напиток, который стоит засчитывать как воду.
enum DrinkGuess {
    private static let words = [
        "cola", "кола", "pepsi", "пепси", "sprite", "fanta", "фанта", "tonic", "тоник", "lemoniad", "лимонад",
        "napój", "napoj", "напиток", "напій", "sok ", "soki", "сок", "juice", "nektar", "нектар", "woda", "вода",
        "water", "herbata", "чай", "tea", "kawa", "кофе", "coffee", "kompot", "компот", "izoton", "изотоник",
        "energ", "энергет", "oranżad", "oranzad", "kombucha", "комбуча", "mors", "морс", "kwas chlebowy", "квас",
    ]

    static func isDrink(_ name: String) -> Bool {
        let text = " " + name.lowercased() + " "
        return words.contains { text.contains($0) }
    }
}
