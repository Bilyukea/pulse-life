import SwiftUI
import SwiftData

struct CoffeeSection: View {
    let entries: [CaffeineEntry]
    /// Время, которым помечается новая чашка.
    let stamp: Date

    @Environment(\.modelContext) private var context
    @AppStorage(Prefs.caffeineLimit) private var limit = Prefs.defaultCaffeineLimit
    @AppStorage(Prefs.coffeeCutoffHour) private var cutoff = Prefs.defaultCoffeeCutoff

    private var lateCup: Bool {
        guard let last = entries.map(\.date).max() else { return false }
        return Calendar.current.component(.hour, from: last) >= cutoff
    }

    private var cups: Double { entries.reduce(0) { $0 + $1.cups } }
    private var caffeine: Double { entries.reduce(0) { $0 + $1.caffeineMg } }

    var body: some View {
        Section("Кофе и чай") {
            HStack {
                VStack(alignment: .leading) {
                    Text("\(cups.formatted()) чашек").font(.title3.bold())
                    Text("\(Int(caffeine)) мг кофеина").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Menu {
                    ForEach(CoffeeDrink.allCases) { drink in
                        Button("\(drink.rawValue) · \(Int(drink.caffeineMg)) мг · \(Int(drink.volumeMl)) мл") { add(drink) }
                    }
                } label: {
                    Label("Чашка", systemImage: "plus")
                }
                .buttonStyle(.bordered)
            }
            if caffeine > Double(limit) {
                Label("Больше \(limit) мг кофеина за день", systemImage: "exclamationmark.triangle")
                    .font(.footnote).foregroundStyle(.orange)
            } else if lateCup {
                Label("Кофе после \(cutoff):00 может ухудшить сон", systemImage: "moon.zzz")
                    .font(.footnote).foregroundStyle(.orange)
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
        HealthKitService.shared.saveCaffeine(uid: entry.uid, milligrams: entry.caffeineMg, date: entry.date)
        DrinkWater.record(for: entry, in: context)
        try? context.save()
        SnapshotService.refresh()
    }

    private func delete(_ entry: CaffeineEntry) {
        HealthKitService.shared.delete(uid: entry.uid)
        DrinkWater.remove(sourceUID: entry.uid, in: context)
        context.delete(entry)
        try? context.save()
        SnapshotService.refresh()
    }
}
