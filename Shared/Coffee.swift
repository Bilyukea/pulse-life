import Foundation

/// Напитки и типичное содержание кофеина в одной чашке.
enum CoffeeDrink: String, CaseIterable, Identifiable {
    case espresso = "Эспрессо"
    case doubleEspresso = "Двойной эспрессо"
    case americano = "Американо"
    case cappuccino = "Капучино"
    case latte = "Латте"
    case filter = "Фильтр"
    case instant = "Растворимый"

    var id: String { rawValue }

    var caffeineMg: Double {
        switch self {
        case .espresso, .cappuccino, .latte: return 65
        case .doubleEspresso: return 130
        case .americano: return 95
        case .filter: return 120
        case .instant: return 60
        }
    }
}
