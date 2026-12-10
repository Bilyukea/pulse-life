import SwiftUI
import SwiftData

@main
struct PulseLifeWatchApp: App {
    // На часах база своя; обмен с телефоном — через WatchConnectivity (этап 2).
    private let store = Store.make(cloud: false, shared: false)

    var body: some Scene {
        WindowGroup {
            WatchHomeView()
        }
        .modelContainer(store.container)
    }
}

struct WatchHomeView: View {
    @Environment(\.modelContext) private var context
    @Query private var water: [WaterEntry]

    init() {
        let from = Day.start(), to = Day.end()
        _water = Query(filter: #Predicate<WaterEntry> { $0.date >= from && $0.date < to })
    }

    private var total: Double { water.reduce(0) { $0 + $1.milliliters } }

    var body: some View {
        VStack(spacing: 8) {
            Label("Вода", systemImage: "drop.fill").foregroundStyle(.cyan)
            Text("\(Int(total)) мл").font(.title2.bold())
            HStack {
                Button("+250") { context.insert(WaterEntry(milliliters: 250)) }
                Button("+500") { context.insert(WaterEntry(milliliters: 500)) }
            }
        }
    }
}
