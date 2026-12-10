import WidgetKit
import SwiftUI
import SwiftData

struct WaterSnapshot: TimelineEntry {
    let date: Date
    let milliliters: Double
    let goal: Double
}

struct WaterProvider: TimelineProvider {
    func placeholder(in context: Context) -> WaterSnapshot {
        WaterSnapshot(date: Date(), milliliters: 1250, goal: 2500)
    }

    func getSnapshot(in context: Context, completion: @escaping (WaterSnapshot) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : load())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<WaterSnapshot>) -> Void) {
        // Обновление в полночь: счётчик дня обнуляется сам.
        completion(Timeline(entries: [load()], policy: .after(Day.end())))
    }

    private func load() -> WaterSnapshot {
        let store = Store.make(cloud: false, shared: true)
        let context = ModelContext(store.container)
        return WaterSnapshot(date: Date(),
                             milliliters: Day.waterTotal(in: context),
                             goal: Day.waterGoal(in: context))
    }
}

struct WaterWidgetView: View {
    let entry: WaterSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Вода", systemImage: "drop.fill")
                .font(.caption).foregroundStyle(.cyan)
            Text("\(Int(entry.milliliters)) мл")
                .font(.title2.bold())
                .minimumScaleFactor(0.6)
            ProgressView(value: min(entry.milliliters / max(entry.goal, 1), 1)).tint(.cyan)
            Text("из \(Int(entry.goal)) мл")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .containerBackground(.fill.tertiary, for: .widget)
    }
}

struct WaterWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "WaterWidget", provider: WaterProvider()) { entry in
            WaterWidgetView(entry: entry)
        }
        .configurationDisplayName("Вода")
        .description("Сколько воды выпито сегодня.")
        .supportedFamilies([.systemSmall])
    }
}

@main
struct PulseLifeWidgets: WidgetBundle {
    var body: some Widget {
        WaterWidget()
    }
}
