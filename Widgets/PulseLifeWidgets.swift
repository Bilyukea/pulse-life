import WidgetKit
import SwiftUI
import AppIntents

// Виджеты iPhone читают снимок дня из общей группы — базу не открывают.

struct DayEntry: TimelineEntry {
    let date: Date
    let day: DaySnapshot
}

struct DayProvider: TimelineProvider {
    func placeholder(in context: Context) -> DayEntry {
        var sample = DaySnapshot()
        sample.kcal = 1350
        sample.protein = 90
        sample.fat = 45
        sample.carbs = 150
        sample.waterMl = 1250
        sample.cups = 2
        sample.caffeineMg = 160
        sample.lastCoffee = Date()
        return DayEntry(date: Date(), day: sample)
    }

    func getSnapshot(in context: Context, completion: @escaping (DayEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : DayEntry(date: Date(), day: GroupStore.snapshot))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<DayEntry>) -> Void) {
        // Обновление в полночь: счётчики дня обнуляются сами.
        completion(Timeline(entries: [DayEntry(date: Date(), day: GroupStore.snapshot)], policy: .after(Day.end())))
    }
}

/// Кнопка «+ вода» прямо на виджете. Запись попадает в очередь, приложение переносит её в базу.
struct AddWaterWidgetIntent: AppIntent {
    static let title: LocalizedStringResource = "Добавить воду"

    @Parameter(title: "Миллилитры")
    var milliliters: Int

    init() {}

    init(milliliters: Int) {
        self.milliliters = milliliters
    }

    func perform() async throws -> some IntentResult {
        GroupStore.addPendingWater(Double(milliliters))
        WidgetCenter.shared.reloadAllTimelines()
        return .result()
    }
}

// MARK: - Вода

struct WaterWidgetView: View {
    let entry: DayEntry

    var body: some View {
        let day = entry.day
        VStack(alignment: .leading, spacing: 4) {
            Label("Вода", systemImage: "drop.fill")
                .font(.caption).foregroundStyle(.cyan)
            Text("\(Int(day.waterMl)) мл")
                .font(.title3.bold())
                .minimumScaleFactor(0.6)
            ProgressView(value: min(day.waterMl / max(day.waterGoal, 1), 1)).tint(.cyan)
            Spacer(minLength: 2)
            HStack(spacing: 6) {
                Button(intent: AddWaterWidgetIntent(milliliters: 250)) {
                    Text("+250").font(.caption.bold()).frame(maxWidth: .infinity)
                }
                Button(intent: AddWaterWidgetIntent(milliliters: 500)) {
                    Text("+500").font(.caption.bold()).frame(maxWidth: .infinity)
                }
            }
            .buttonStyle(.bordered)
            .tint(.cyan)
        }
        .containerBackground(.fill.tertiary, for: .widget)
    }
}

struct WaterWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "WaterWidget", provider: DayProvider()) { entry in
            WaterWidgetView(entry: entry)
        }
        .configurationDisplayName("Вода")
        .description("Сколько воды выпито, кнопки +250 и +500 мл.")
        .supportedFamilies([.systemSmall])
    }
}

// MARK: - КБЖУ

struct NutritionWidgetView: View {
    let entry: DayEntry

    var body: some View {
        let day = entry.day
        let left = day.kcalLeft
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                ZStack {
                    Circle().stroke(Color.red.opacity(0.2), lineWidth: 6)
                    Circle()
                        .trim(from: 0, to: min(day.kcal / max(day.kcalGoal, 1), 1))
                        .stroke(left < 0 ? Color.orange : Color.red,
                                style: StrokeStyle(lineWidth: 6, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                .frame(width: 40, height: 40)
                VStack(alignment: .leading, spacing: 0) {
                    Text("\(Int(abs(left).rounded()))").font(.title3.bold())
                    Text(left < 0 ? "ккал сверх" : "ккал осталось")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            macro("Б", day.protein, day.proteinGoal, .blue)
            macro("Ж", day.fat, day.fatGoal, .orange)
            macro("У", day.carbs, day.carbsGoal, .green)
        }
        .containerBackground(.fill.tertiary, for: .widget)
    }

    private func macro(_ title: String, _ value: Double, _ goal: Double, _ color: Color) -> some View {
        HStack(spacing: 4) {
            Text(title).font(.caption2.bold()).frame(width: 12, alignment: .leading)
            ProgressView(value: min(value / max(goal, 1), 1)).tint(color)
            Text("\(Int(value))").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                .frame(width: 26, alignment: .trailing)
        }
    }
}

struct NutritionWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "NutritionWidget", provider: DayProvider()) { entry in
            NutritionWidgetView(entry: entry)
        }
        .configurationDisplayName("КБЖУ")
        .description("Остаток калорий и белки, жиры, углеводы за день.")
        .supportedFamilies([.systemSmall])
    }
}

// MARK: - Кофе

struct CoffeeWidgetView: View {
    let entry: DayEntry

    var body: some View {
        let day = entry.day
        VStack(alignment: .leading, spacing: 4) {
            Label("Кофе", systemImage: "cup.and.saucer.fill")
                .font(.caption).foregroundStyle(.brown)
            Text("\(Int(day.cups)) чаш.").font(.title2.bold())
            Text("\(Int(day.caffeineMg)) мг кофеина").font(.caption).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            if let last = day.lastCoffee {
                Text("Последняя в \(last.formatted(date: .omitted, time: .shortened))")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .containerBackground(.fill.tertiary, for: .widget)
    }
}

struct CoffeeWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "CoffeeWidget", provider: DayProvider()) { entry in
            CoffeeWidgetView(entry: entry)
        }
        .configurationDisplayName("Кофе")
        .description("Чашки и кофеин за день, время последней чашки.")
        .supportedFamilies([.systemSmall])
    }
}

@main
struct PulseLifeWidgets: WidgetBundle {
    var body: some Widget {
        NutritionWidget()
        WaterWidget()
        CoffeeWidget()
    }
}
