import WidgetKit
import SwiftUI

// Усложнения циферблата: остаток калорий и вода. Данные — снимок дня, который пишет приложение на часах.

struct DayEntry: TimelineEntry {
    let date: Date
    let day: DaySnapshot
}

struct DayProvider: TimelineProvider {
    func placeholder(in context: Context) -> DayEntry {
        var sample = DaySnapshot()
        sample.kcal = 1350
        sample.waterMl = 1250
        return DayEntry(date: Date(), day: sample)
    }

    func getSnapshot(in context: Context, completion: @escaping (DayEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : DayEntry(date: Date(), day: GroupStore.snapshot))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<DayEntry>) -> Void) {
        completion(Timeline(entries: [DayEntry(date: Date(), day: GroupStore.snapshot)], policy: .after(Day.end())))
    }
}

struct DayComplicationView: View {
    @Environment(\.widgetFamily) private var family
    let entry: DayEntry

    private var left: Int { Int(entry.day.kcalLeft.rounded()) }
    private var kcalProgress: Double { min(max(entry.day.kcal / max(entry.day.kcalGoal, 1), 0), 1) }
    private var waterProgress: Double { min(max(entry.day.waterMl / max(entry.day.waterGoal, 1), 0), 1) }

    var body: some View {
        switch family {
        case .accessoryCircular:
            Gauge(value: kcalProgress) {
                Image(systemName: "flame.fill")
            } currentValueLabel: {
                Text("\(left)")
            }
            .gaugeStyle(.accessoryCircular)
            .tint(left < 0 ? .orange : .red)
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 1) {
                Text(left < 0 ? "Сверх \(-left) ккал" : "Осталось \(left) ккал")
                    .font(.headline)
                Text("Вода \(Int(entry.day.waterMl)) / \(Int(entry.day.waterGoal)) мл")
                    .font(.caption)
                Text("Кофе \(Int(entry.day.cups)) · \(Int(entry.day.caffeineMg)) мг")
                    .font(.caption).foregroundStyle(.secondary)
            }
        case .accessoryInline:
            Text("\(left) ккал · \(Int(entry.day.waterMl)) мл")
        case .accessoryCorner:
            Text("\(left)")
                .widgetCurvesContent()
                .widgetLabel("ккал осталось")
        default:
            Text("\(left)")
        }
    }
}

struct DayComplication: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "DayComplication", provider: DayProvider()) { entry in
            DayComplicationView(entry: entry)
                .containerBackground(.clear, for: .widget)
        }
        .configurationDisplayName("Остаток дня")
        .description("Сколько калорий осталось, вода и кофе.")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryInline, .accessoryCorner])
    }
}

struct WaterComplicationView: View {
    let entry: DayEntry

    var body: some View {
        Gauge(value: min(max(entry.day.waterMl / max(entry.day.waterGoal, 1), 0), 1)) {
            Image(systemName: "drop.fill")
        } currentValueLabel: {
            Text((entry.day.waterMl / 1000).formatted(.number.precision(.fractionLength(1))))
        }
        .gaugeStyle(.accessoryCircular)
        .tint(.cyan)
    }
}

struct WaterComplication: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "WaterComplication", provider: DayProvider()) { entry in
            WaterComplicationView(entry: entry)
                .containerBackground(.clear, for: .widget)
        }
        .configurationDisplayName("Вода")
        .description("Выпито за день, литры.")
        .supportedFamilies([.accessoryCircular])
    }
}

@main
struct PulseLifeWatchWidgets: WidgetBundle {
    var body: some Widget {
        DayComplication()
        WaterComplication()
    }
}
