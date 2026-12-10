import SwiftUI
import SwiftData

/// Прошлая ночь на экране дня: длительность, фазы, время засыпания и последний кофе накануне.
struct SleepSection: View {
    @Query private var yesterdayCoffee: [CaffeineEntry]
    @AppStorage(Prefs.sleepTarget) private var target = Prefs.defaultSleepTarget
    @State private var night: SleepNight?
    @State private var loaded = false

    init() {
        let to = Day.start()
        let from = Calendar.current.date(byAdding: .day, value: -1, to: to) ?? to
        _yesterdayCoffee = Query(filter: #Predicate<CaffeineEntry> { $0.date >= from && $0.date < to },
                                 sort: \CaffeineEntry.date)
    }

    var body: some View {
        Section {
            if let night, night.asleep > 0 {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(formatHours(night.asleep)).font(.title3.bold())
                        if let start = night.start, let end = night.end {
                            Text("\(start.formatted(date: .omitted, time: .shortened)) – \(end.formatted(date: .omitted, time: .shortened))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    let ratio = night.asleep / 3600 / max(target, 1)
                    Text(ratio >= 1 ? "норма" : "недосып \(formatHours(target * 3600 - night.asleep))")
                        .font(.caption)
                        .foregroundStyle(ratio >= 1 ? .green : .orange)
                }
                ProgressView(value: min(night.asleep / 3600 / max(target, 1), 1)).tint(.indigo)
                if night.hasStages {
                    HStack {
                        stage("Глубокий", night.deep)
                        stage("REM", night.rem)
                        stage("Базовый", night.core)
                        stage("Пробуждения", night.awake)
                    }
                }
                if let last = yesterdayCoffee.last, let start = night.start, start > last.date {
                    let hours = start.timeIntervalSince(last.date) / 3600
                    Text("Последний кофе — за \(hours.formatted(.number.precision(.fractionLength(0...1)))) ч до сна")
                        .font(.caption)
                        .foregroundStyle(hours < 8 ? .orange : .secondary)
                }
            } else if loaded {
                Text("Нет данных о сне за прошлую ночь. Спите в Apple Watch или включите «Режим сна».")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        } header: {
            Text("Сон")
        }
        .task {
            let nights = await HealthKitService.shared.sleepNights(days: 2)
            night = nights.first { Calendar.current.isDateInToday($0.day) }
            loaded = true
        }
    }

    private func stage(_ title: String, _ value: TimeInterval) -> some View {
        VStack(spacing: 2) {
            Text(formatHours(value).replacingOccurrences(of: " мин", with: "")).font(.caption.bold())
            Text(title).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}
