import SwiftUI
import SwiftData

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

struct CoffeeSection: View {
    let entries: [CaffeineEntry]
    /// Время, которым помечается новая чашка.
    let stamp: Date

    @Environment(\.modelContext) private var context

    private var cups: Double { entries.reduce(0) { $0 + $1.cups } }
    private var caffeine: Double { entries.reduce(0) { $0 + $1.caffeineMg } }

    var body: some View {
        Section("Кофе") {
            HStack {
                VStack(alignment: .leading) {
                    Text("\(cups.formatted()) чашек").font(.title3.bold())
                    Text("\(Int(caffeine)) мг кофеина").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Menu {
                    ForEach(CoffeeDrink.allCases) { drink in
                        Button("\(drink.rawValue) · \(Int(drink.caffeineMg)) мг") { add(drink) }
                    }
                } label: {
                    Label("Чашка", systemImage: "plus")
                }
                .buttonStyle(.bordered)
            }
            ForEach(entries) { entry in
                HStack {
                    Text(entry.drink)
                    Spacer()
                    Text("\(Int(entry.caffeineMg)) мг · \(entry.date.formatted(date: .omitted, time: .shortened))")
                        .foregroundStyle(.secondary)
                }
                .font(.subheadline)
                .swipeActions {
                    Button("Удалить", role: .destructive) { delete(entry) }
                }
            }
        }
    }

    private func add(_ drink: CoffeeDrink) {
        let entry = CaffeineEntry(drink: drink.rawValue, caffeineMg: drink.caffeineMg, date: stamp)
        context.insert(entry)
        try? context.save()
        HealthKitService.shared.saveCaffeine(uid: entry.uid, milligrams: entry.caffeineMg, date: entry.date)
    }

    private func delete(_ entry: CaffeineEntry) {
        HealthKitService.shared.delete(uid: entry.uid)
        context.delete(entry)
        try? context.save()
    }
}
