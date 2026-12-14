import SwiftUI
import Charts

struct WorkoutDetailView: View {
    let log: WorkoutLog

    var body: some View {
        Group {
            if log.isStrength, let session = log.strength {
                StrengthDetail(log: log, session: session)
            } else if let summary = log.treadmill {
                RunAnalysisView(log: log, summary: summary)
            } else {
                ContentUnavailableView("Нет данных", systemImage: "exclamationmark.triangle")
            }
        }
        .navigationTitle(log.title)
        .navigationBarTitleDisplayMode(.inline)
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
