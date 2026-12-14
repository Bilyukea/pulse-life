import SwiftUI
import SwiftData
import Charts

/// Аналитика: питание, тело и сон за выбранный период.
struct AnalyticsView: View {
    enum Period: Int, CaseIterable, Identifiable {
        case week = 7, month = 30, quarter = 90
        var id: Int { rawValue }
        var title: String {
            switch self {
            case .week: return "7 дней"
            case .month: return "30 дней"
            case .quarter: return "90 дней"
            }
        }
    }

    @State private var period = Period.month

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Период", selection: $period) {
                        ForEach(Period.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
                NutritionAnalytics(days: period.rawValue)
                    .id("food-\(period.rawValue)")
                BodyAnalytics(days: period.rawValue)
                    .id("body-\(period.rawValue)")
                SleepAnalytics(days: period.rawValue)
                    .id("sleep-\(period.rawValue)")
            }
            .navigationTitle("Аналитика")
        }
    }
}

/// Итоги одного дня.
struct DayTotals: Identifiable {
    let day: Date
    var kcal: Double = 0
    var protein: Double = 0
    var fat: Double = 0
    var carbs: Double = 0
    var water: Double = 0
    var caffeine: Double = 0
    var id: Date { day }
}

private struct MacroPoint: Identifiable {
    let id = UUID()
    let day: Date
    let grams: Double
    let macro: String
}

struct ValuePoint: Identifiable {
    let id = UUID()
    let date: Date
    let value: Double
}

private struct SharePoint: Identifiable {
    let id = UUID()
    let name: String
    let kcal: Double
}

// MARK: - Питание

struct NutritionAnalytics: View {
    let days: Int

    @Query private var food: [FoodEntry]
    @Query private var water: [WaterEntry]
    @Query private var coffee: [CaffeineEntry]
    @Query(sort: \DailyGoal.updatedAt, order: .reverse) private var goals: [DailyGoal]
    @AppStorage(Prefs.caffeineLimit) private var caffeineLimit = Prefs.defaultCaffeineLimit
    @ObservedObject private var health = HealthKitService.shared

    init(days: Int) {
        self.days = days
        let from = Calendar.current.date(byAdding: .day, value: -(days - 1), to: Day.start()) ?? Day.start()
        _food = Query(filter: #Predicate<FoodEntry> { $0.date >= from })
        _water = Query(filter: #Predicate<WaterEntry> { $0.date >= from })
        _coffee = Query(filter: #Predicate<CaffeineEntry> { $0.date >= from })
    }

    private var totals: [DayTotals] {
        var byDay: [Date: DayTotals] = [:]
        for offset in 0..<days {
            if let day = Calendar.current.date(byAdding: .day, value: -offset, to: Day.start()) {
                byDay[day] = DayTotals(day: day)
            }
        }
        for entry in food {
            let day = Day.start(of: entry.date)
            byDay[day]?.kcal += entry.kcal
            byDay[day]?.protein += entry.protein
            byDay[day]?.fat += entry.fat
            byDay[day]?.carbs += entry.carbs
        }
        for entry in water { byDay[Day.start(of: entry.date)]?.water += entry.milliliters }
        for entry in coffee { byDay[Day.start(of: entry.date)]?.caffeine += entry.caffeineMg }
        return byDay.values.sorted { $0.day < $1.day }
    }

    var body: some View {
        let all = totals
        let logged = all.filter { $0.kcal > 0 }
        let goal = goals.first
        let goalKcal = goal?.kcal ?? 2200
        let avgKcal = logged.isEmpty ? 0 : logged.reduce(0) { $0 + $1.kcal } / Double(logged.count)
        let avgProtein = logged.isEmpty ? 0 : logged.reduce(0) { $0 + $1.protein } / Double(logged.count)
        let avgFat = logged.isEmpty ? 0 : logged.reduce(0) { $0 + $1.fat } / Double(logged.count)
        let avgCarbs = logged.isEmpty ? 0 : logged.reduce(0) { $0 + $1.carbs } / Double(logged.count)
        let onTarget = logged.filter { abs($0.kcal - goalKcal) <= goalKcal * 0.1 }.count
        let weight = health.weights.last?.kg

        Section {
            Chart {
                ForEach(all) { day in
                    BarMark(x: .value("День", day.day, unit: .day), y: .value("ккал", day.kcal))
                        .foregroundStyle(day.kcal > goalKcal * 1.1 ? Color.orange : Color.red)
                }
                RuleMark(y: .value("Цель", goalKcal))
                    .foregroundStyle(.secondary)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4]))
            }
            .frame(height: 180)
            LabeledContent("В среднем", value: "\(Int(avgKcal)) ккал")
            LabeledContent("Дней с записями", value: "\(logged.count) из \(days)")
            LabeledContent("В пределах ±10 % от цели", value: "\(onTarget) дн.")
        } header: {
            Text("Калории")
        } footer: {
            if logged.isEmpty { Text("За период нет записей еды.") }
        }

        if !logged.isEmpty {
            Section("Белки, жиры, углеводы") {
                Chart(macroPoints(all)) { point in
                    BarMark(x: .value("День", point.day, unit: .day), y: .value("г", point.grams))
                        .foregroundStyle(by: .value("Макро", point.macro))
                }
                .chartForegroundStyleScale(["Белки": Color.blue, "Жиры": Color.orange, "Углеводы": Color.green])
                .frame(height: 180)

                let shares = [
                    SharePoint(name: "Белки", kcal: avgProtein * 4),
                    SharePoint(name: "Жиры", kcal: avgFat * 9),
                    SharePoint(name: "Углеводы", kcal: avgCarbs * 4),
                ]
                let shareTotal = max(shares.reduce(0) { $0 + $1.kcal }, 1)
                HStack(alignment: .center, spacing: 16) {
                    Chart(shares) { share in
                        SectorMark(angle: .value("ккал", share.kcal), innerRadius: .ratio(0.55))
                            .foregroundStyle(by: .value("Макро", share.name))
                    }
                    .chartForegroundStyleScale(["Белки": Color.blue, "Жиры": Color.orange, "Углеводы": Color.green])
                    .chartLegend(.hidden)
                    .frame(width: 110, height: 110)
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(shares) { share in
                            Text("\(share.name): \(Int(share.kcal / shareTotal * 100)) %")
                                .font(.subheadline)
                        }
                        Text("доля калорий в среднем за день").font(.caption).foregroundStyle(.secondary)
                    }
                }
                LabeledContent("Белок в среднем", value: "\(Int(avgProtein)) г из \(Int(goal?.protein ?? 140))")
                if let weight, weight > 0 {
                    LabeledContent("Белок на кг веса", value: "\((avgProtein / weight).formatted(.number.precision(.fractionLength(1)))) г/кг")
                }
            }
        }

        Section {
            Chart {
                ForEach(all) { day in
                    BarMark(x: .value("День", day.day, unit: .day), y: .value("мл", day.water))
                        .foregroundStyle(.cyan)
                }
                RuleMark(y: .value("Цель", goal?.waterMl ?? 2500))
                    .foregroundStyle(.secondary)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4]))
            }
            .frame(height: 140)
            Chart {
                ForEach(all) { day in
                    BarMark(x: .value("День", day.day, unit: .day), y: .value("мг", day.caffeine))
                        .foregroundStyle(.brown)
                }
                RuleMark(y: .value("Предел", Double(caffeineLimit)))
                    .foregroundStyle(.red.opacity(0.6))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4]))
            }
            .frame(height: 120)
            let caffeineDays = all.filter { $0.caffeine > 0 }
            if !caffeineDays.isEmpty {
                LabeledContent("Кофеин в среднем",
                               value: "\(Int(caffeineDays.reduce(0) { $0 + $1.caffeine } / Double(caffeineDays.count))) мг")
                LabeledContent("Дней выше предела \(caffeineLimit) мг",
                               value: "\(caffeineDays.filter { $0.caffeine > Double(caffeineLimit) }.count)")
            }
        } header: {
            Text("Вода и кофеин")
        }
    }

    private func macroPoints(_ days: [DayTotals]) -> [MacroPoint] {
        days.flatMap { day in
            [MacroPoint(day: day.day, grams: day.protein, macro: "Белки"),
             MacroPoint(day: day.day, grams: day.fat, macro: "Жиры"),
             MacroPoint(day: day.day, grams: day.carbs, macro: "Углеводы")]
        }
    }
}

// MARK: - Тело

struct BodyAnalytics: View {
    let days: Int

    @Query private var measurements: [BodyMeasurement]
    @Query private var readings: [ScaleReading]
    @AppStorage(Prefs.heightCm) private var height = Prefs.defaultHeight
    @State private var weights: [WeightPoint] = []
    @State private var fat: [WeightPoint] = []

    init(days: Int) {
        self.days = days
        let from = Calendar.current.date(byAdding: .day, value: -days, to: Date()) ?? Date()
        _measurements = Query(filter: #Predicate<BodyMeasurement> { $0.date >= from }, sort: \BodyMeasurement.date)
        _readings = Query(filter: #Predicate<ScaleReading> { $0.date >= from }, sort: \ScaleReading.date)
    }

    var body: some View {
        Section {
            if let last = weights.last {
                LabeledContent("Вес", value: last.kg.bodyMassText)
                if let first = weights.first, weights.count > 1 {
                    let change = last.kg - first.kg
                    LabeledContent("Изменение за период",
                                   value: "\(change > 0 ? "+" : "")\(change.roundedTo50g.formatted(.number.precision(.fractionLength(2)))) кг")
                    let weeks = max(last.date.timeIntervalSince(first.date) / (7 * 86400), 1)
                    LabeledContent("Темп",
                                   value: "\((change / weeks).formatted(.number.precision(.fractionLength(2)))) кг/нед")
                }
                if height > 100 {
                    let bmi = last.kg / pow(height / 100, 2)
                    LabeledContent("Индекс массы тела", value: bmi.formatted(.number.precision(.fractionLength(1))))
                }
                if weights.count > 1 {
                    Chart(weights) { point in
                        LineMark(x: .value("Дата", point.date), y: .value("кг", point.kg))
                            .interpolationMethod(.monotone)
                        PointMark(x: .value("Дата", point.date), y: .value("кг", point.kg))
                            .symbolSize(12)
                    }
                    .chartYScale(domain: .automatic(includesZero: false))
                    .frame(height: 160)
                }
            } else {
                Text("Нет данных о весе. Взвесьтесь на весах из раздела «Тело и весы» или в Zepp Life.")
                    .foregroundStyle(.secondary)
            }

            if fat.count > 1 {
                Chart(fat) { point in
                    LineMark(x: .value("Дата", point.date), y: .value("%", point.kg))
                        .foregroundStyle(.orange)
                        .interpolationMethod(.monotone)
                }
                .chartYScale(domain: .automatic(includesZero: false))
                .frame(height: 120)
                if let last = fat.last {
                    LabeledContent("Жир", value: "\(last.kg.formatted(.number.precision(.fractionLength(1)))) %")
                }
            }

            let waist = measurements.compactMap { m in m.waist.map { ValuePoint(date: m.date, value: $0) } }
            if !waist.isEmpty {
                Chart(waist) { item in
                    LineMark(x: .value("Дата", item.date), y: .value("см", item.value))
                        .foregroundStyle(.purple)
                    PointMark(x: .value("Дата", item.date), y: .value("см", item.value))
                        .foregroundStyle(.purple)
                }
                .chartYScale(domain: .automatic(includesZero: false))
                .frame(height: 120)
                LabeledContent("Талия", value: "\(waist.last?.value.formatted() ?? "") см")
            }

            NavigationLink {
                BodyView()
            } label: {
                Label("Тело и весы", systemImage: "scalemass")
            }
            NavigationLink {
                PressureView()
            } label: {
                Label("Давление", systemImage: "heart.text.square")
            }
        } header: {
            Text("Тело")
        } footer: {
            Text("Вес и процент жира — из «Здоровья» (весы Pulse Life и другие приложения), талия — из замеров.")
        }
        .task {
            weights = await HealthKitService.shared.series(.weight, days: days)
            fat = await HealthKitService.shared.series(.fatPercent, days: days)
        }
    }
}

// MARK: - Сон

struct SleepAnalytics: View {
    let days: Int

    @Query private var coffee: [CaffeineEntry]
    @AppStorage(Prefs.sleepTarget) private var target = Prefs.defaultSleepTarget
    @AppStorage(Prefs.coffeeCutoffHour) private var cutoff = Prefs.defaultCoffeeCutoff
    @State private var nights: [SleepNight] = []

    init(days: Int) {
        self.days = days
        let from = Calendar.current.date(byAdding: .day, value: -(days + 1), to: Day.start()) ?? Day.start()
        _coffee = Query(filter: #Predicate<CaffeineEntry> { $0.date >= from })
    }

    /// Средний сон после дней с поздним и ранним кофе.
    private var coffeeEffect: (late: Double, early: Double, lateCount: Int, earlyCount: Int)? {
        var late: [Double] = []
        var early: [Double] = []
        for night in nights where night.asleep > 0 {
            guard let previous = Calendar.current.date(byAdding: .day, value: -1, to: night.day) else { continue }
            let cups = coffee.filter { Calendar.current.isDate($0.date, inSameDayAs: previous) }
            guard let last = cups.map(\.date).max() else { continue }
            if Calendar.current.component(.hour, from: last) >= cutoff {
                late.append(night.asleep)
            } else {
                early.append(night.asleep)
            }
        }
        guard !late.isEmpty, !early.isEmpty else { return nil }
        return (late.reduce(0, +) / Double(late.count), early.reduce(0, +) / Double(early.count),
                late.count, early.count)
    }

    var body: some View {
        Section {
            if nights.isEmpty {
                Text("Нет данных о сне. Спите в Apple Watch или включите «Режим сна» в «Здоровье».")
                    .foregroundStyle(.secondary)
            } else {
                Chart {
                    ForEach(nights) { night in
                        BarMark(x: .value("Ночь", night.day, unit: .day), y: .value("ч", night.asleep / 3600))
                            .foregroundStyle(night.asleep / 3600 >= target ? Color.indigo : Color.indigo.opacity(0.5))
                    }
                    RuleMark(y: .value("Цель", target))
                        .foregroundStyle(.secondary)
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4]))
                }
                .frame(height: 160)
                let asleep = nights.map(\.asleep).filter { $0 > 0 }
                if !asleep.isEmpty {
                    LabeledContent("В среднем", value: formatHours(asleep.reduce(0, +) / Double(asleep.count)))
                    LabeledContent("Ночей не меньше цели",
                                   value: "\(asleep.filter { $0 / 3600 >= target }.count) из \(asleep.count)")
                }
                let withStages = nights.filter(\.hasStages)
                if !withStages.isEmpty {
                    let count = Double(withStages.count)
                    LabeledContent("Глубокий сон", value: formatHours(withStages.reduce(0) { $0 + $1.deep } / count))
                    LabeledContent("Быстрый сон (REM)", value: formatHours(withStages.reduce(0) { $0 + $1.rem } / count))
                }
                if let bed = averageClock(nights.compactMap(\.start)) {
                    LabeledContent("Засыпание в среднем", value: bed)
                }
                if let wake = averageClock(nights.compactMap(\.end)) {
                    LabeledContent("Подъём в среднем", value: wake)
                }
                if let effect = coffeeEffect {
                    LabeledContent("Сон после кофе до \(cutoff):00",
                                   value: "\(formatHours(effect.early)) (\(effect.earlyCount))")
                    LabeledContent("Сон после кофе позже \(cutoff):00",
                                   value: "\(formatHours(effect.late)) (\(effect.lateCount))")
                }
            }
        } header: {
            Text("Сон")
        } footer: {
            Text("Сон — из «Здоровья», записи часов и iPhone объединяются без двойного счёта.")
        }
        .task { nights = await HealthKitService.shared.sleepNights(days: days) }
    }

    /// Среднее время суток; ночные часы считаются вокруг полуночи.
    private func averageClock(_ dates: [Date]) -> String? {
        guard !dates.isEmpty else { return nil }
        let minutes = dates.map { date -> Int in
            let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
            var value = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
            if value < 12 * 60 { value += 24 * 60 }
            return value
        }
        let average = minutes.reduce(0, +) / minutes.count % (24 * 60)
        return String(format: "%d:%02d", average / 60, average % 60)
    }
}
