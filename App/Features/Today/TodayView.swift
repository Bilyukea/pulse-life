import SwiftUI
import SwiftData
import WidgetKit

struct TodayView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var day = Day.start()

    var body: some View {
        NavigationStack {
            DayContent(day: day)
                .navigationTitle("Сегодня")
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { day = Day.start() }   // после полуночи показываем новый день
        }
    }
}

private struct DayContent: View {
    @Environment(\.modelContext) private var context
    @Query private var food: [FoodEntry]
    @Query private var water: [WaterEntry]
    @Query private var coffee: [CaffeineEntry]
    @Query(sort: \DailyGoal.updatedAt, order: .reverse) private var goals: [DailyGoal]

    init(day: Date) {
        let from = day
        let to = Day.end(of: day)
        _food = Query(filter: #Predicate<FoodEntry> { $0.date >= from && $0.date < to },
                      sort: \FoodEntry.date)
        _water = Query(filter: #Predicate<WaterEntry> { $0.date >= from && $0.date < to },
                       sort: \WaterEntry.date)
        _coffee = Query(filter: #Predicate<CaffeineEntry> { $0.date >= from && $0.date < to },
                        sort: \CaffeineEntry.date)
    }

    private var goalKcal: Double { goals.first?.kcal ?? 2200 }
    private var goalProtein: Double { goals.first?.protein ?? 140 }
    private var goalFat: Double { goals.first?.fat ?? 70 }
    private var goalCarbs: Double { goals.first?.carbs ?? 240 }
    private var goalWater: Double { goals.first?.waterMl ?? 2500 }

    private var kcal: Double { food.reduce(0) { $0 + $1.kcal } }
    private var protein: Double { food.reduce(0) { $0 + $1.protein } }
    private var fat: Double { food.reduce(0) { $0 + $1.fat } }
    private var carbs: Double { food.reduce(0) { $0 + $1.carbs } }
    private var waterMl: Double { water.reduce(0) { $0 + $1.milliliters } }
    private var cups: Double { coffee.reduce(0) { $0 + $1.cups } }
    private var caffeine: Double { coffee.reduce(0) { $0 + $1.caffeineMg } }

    var body: some View {
        List {
            Section {
                HStack(spacing: 20) {
                    Ring(value: kcal, goal: goalKcal, color: .red, lineWidth: 12) {
                        VStack(spacing: 0) {
                            Text("\(Int(max(goalKcal - kcal, 0)))").font(.title2.bold())
                            Text("ккал осталось").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 120, height: 120)
                    VStack(alignment: .leading, spacing: 10) {
                        MacroBar(title: "Белки", value: protein, goal: goalProtein, color: .blue)
                        MacroBar(title: "Жиры", value: fat, goal: goalFat, color: .orange)
                        MacroBar(title: "Углеводы", value: carbs, goal: goalCarbs, color: .green)
                    }
                }
                .padding(.vertical, 6)
            }

            Section("Вода") {
                HStack {
                    VStack(alignment: .leading) {
                        Text("\(Int(waterMl)) мл").font(.title3.bold())
                        Text("цель \(Int(goalWater)) мл").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("+250") { addWater(250) }.buttonStyle(.bordered)
                    Button("+500") { addWater(500) }.buttonStyle(.bordered)
                }
                ProgressView(value: min(waterMl / max(goalWater, 1), 1)).tint(.cyan)
                if let last = water.last {
                    Button("Отменить последнюю (\(Int(last.milliliters)) мл)", role: .destructive) {
                        context.delete(last)
                        refreshWidgets()
                    }
                    .font(.footnote)
                }
            }

            Section("Кофе") {
                HStack {
                    VStack(alignment: .leading) {
                        Text("\(cups.formatted()) чашек").font(.title3.bold())
                        Text("\(Int(caffeine)) мг кофеина" + lastCupText)
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("+ чашка") {
                        context.insert(CaffeineEntry(drink: "Эспрессо", caffeineMg: 80))
                    }
                    .buttonStyle(.bordered)
                }
            }

            Section("Приёмы пищи") {
                if food.isEmpty {
                    Text("Пока ничего не записано. Добавление еды появится в следующей сборке.")
                        .font(.footnote).foregroundStyle(.secondary)
                } else {
                    ForEach(food) { entry in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(entry.product?.name ?? "Без названия")
                                Text("\(entry.meal.title), \(entry.date.formatted(date: .omitted, time: .shortened))")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text("\(Int(entry.kcal)) ккал").foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    private var lastCupText: String {
        guard let last = coffee.last else { return "" }
        return ", последняя в \(last.date.formatted(date: .omitted, time: .shortened))"
    }

    private func addWater(_ ml: Double) {
        context.insert(WaterEntry(milliliters: ml))
        refreshWidgets()
    }

    private func refreshWidgets() {
        try? context.save()
        WidgetCenter.shared.reloadAllTimelines()
    }
}

struct Ring<Label: View>: View {
    let value: Double
    let goal: Double
    let color: Color
    var lineWidth: CGFloat = 10
    @ViewBuilder var label: () -> Label

    var body: some View {
        ZStack {
            Circle().stroke(color.opacity(0.2), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: min(value / max(goal, 1), 1))
                .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
            label()
        }
        .padding(lineWidth / 2)
    }
}

private struct MacroBar: View {
    let title: String
    let value: Double
    let goal: Double
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title).font(.caption)
                Spacer()
                Text("\(Int(value)) / \(Int(goal)) г").font(.caption).foregroundStyle(.secondary)
            }
            ProgressView(value: min(value / max(goal, 1), 1)).tint(color)
        }
    }
}
