import SwiftUI
import Charts

struct WorkoutDetailView: View {
    let log: WorkoutLog

    var body: some View {
        Group {
            if log.isStrength, let session = log.strength {
                StrengthDetail(log: log, session: session)
            } else if let summary = log.treadmill {
                TreadmillDetail(summary: summary)
            } else {
                ContentUnavailableView("Нет данных", systemImage: "exclamationmark.triangle")
            }
        }
        .navigationTitle(log.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Дорожка

private struct ChartPoint: Identifiable {
    let id = UUID()
    let minutes: Double
    let value: Double
    let series: String
}

private struct TreadmillDetail: View {
    let summary: TreadmillSummary
    @AppStorage(Prefs.z2Low) private var z2Low = Prefs.defaultZ2Low
    @AppStorage(Prefs.z2High) private var z2High = Prefs.defaultZ2High

    /// Скорость и наклон ступеньками до конца тренировки.
    private var modePoints: [ChartPoint] {
        var points: [ChartPoint] = []
        for (index, point) in summary.timeline.enumerated() {
            let end = index + 1 < summary.timeline.count ? summary.timeline[index + 1].t : summary.duration
            for t in [point.t, end] {
                points.append(ChartPoint(minutes: t / 60, value: point.speed, series: "Скорость, км/ч"))
                points.append(ChartPoint(minutes: t / 60, value: point.incline, series: "Наклон, %"))
            }
        }
        return points
    }

    var body: some View {
        List {
            Section {
                LabeledContent("Начало", value: summary.start.formatted(date: .abbreviated, time: .shortened))
                LabeledContent("Длительность", value: formatClock(summary.duration))
                if summary.avgHR > 0 {
                    LabeledContent("Пульс средний", value: "\(Int(summary.avgHR)) уд/мин")
                    LabeledContent("Пульс максимальный", value: "\(Int(summary.maxHR)) уд/мин")
                }
            }

            if !summary.hr.isEmpty {
                Section("Пульс") {
                    Chart {
                        RuleMark(y: .value("Z2 низ", z2Low)).foregroundStyle(.green.opacity(0.5))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4]))
                        RuleMark(y: .value("Z2 верх", z2High)).foregroundStyle(.green.opacity(0.5))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4]))
                        ForEach(summary.hr) { point in
                            LineMark(x: .value("Минута", point.t / 60), y: .value("Пульс", point.bpm))
                                .foregroundStyle(.red)
                        }
                    }
                    .chartYScale(domain: .automatic(includesZero: false))
                    .chartXAxisLabel("мин")
                    .frame(height: 200)
                }
            }

            if !summary.timeline.isEmpty {
                Section("Дорожка") {
                    Chart(modePoints) { point in
                        LineMark(x: .value("Минута", point.minutes), y: .value("Значение", point.value),
                                 series: .value("Ряд", point.series))
                            .foregroundStyle(by: .value("Ряд", point.series))
                    }
                    .chartForegroundStyleScale(["Скорость, км/ч": Color.blue, "Наклон, %": Color.orange])
                    .chartXAxisLabel("мин")
                    .frame(height: 160)
                }
            }

            if !summary.transitions.isEmpty {
                Section("Переключения") {
                    ForEach(summary.transitions) { entry in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(formatClock(entry.at)) → \(entry.toSegment ?? "конец")")
                            Text(entry.reason.title + (entry.heartRate.map { ", пульс \(Int($0))" } ?? ""))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Силовая

private struct StrengthDetail: View {
    let log: WorkoutLog
    let session: StrengthSession

    var body: some View {
        List {
            Section {
                LabeledContent("Начало", value: log.start.formatted(date: .abbreviated, time: .shortened))
                LabeledContent("Длительность", value: formatClock(log.duration))
                LabeledContent("Объём", value: "\(Int(session.exercises.reduce(0) { $0 + $1.volume })) кг")
            }
            ForEach(session.exercises) { exercise in
                Section(exercise.name) {
                    ForEach(Array(exercise.sets.enumerated()), id: \.offset) { index, set in
                        LabeledContent("Подход \(index + 1)", value: "\(set.weight.short) кг × \(set.reps)")
                    }
                }
            }
        }
    }
}
